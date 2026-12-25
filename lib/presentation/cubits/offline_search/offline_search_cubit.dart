import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:logger/logger.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/utils/offline_content_manager.dart';
import '../../../core/utils/download_storage_utils.dart';

import 'package:kuron_core/kuron_core.dart';

import '../../../domain/entities/download_status.dart';
import '../../../domain/repositories/user_data_repository.dart';
import '../../../domain/repositories/reader_repository.dart';
import '../../../core/di/service_locator.dart';

import '../base/base_cubit.dart';
import '../../models/content_group.dart';
import '../../widgets/content_list_widget.dart';
import '../../../core/utils/title_parser_utils.dart';

part 'offline_search_state.dart';

class OfflineSearchCubit extends BaseCubit<OfflineSearchState> {
  OfflineSearchCubit({
    required this._offlineContentManager,
    required this._userDataRepository,
    required this._prefs,
    required super.logger,
    bool Function(String sourceId)? isVideoSource,
  }) : _isVideoSource = isVideoSource ?? _fallbackIsVideoSource,
       super(initialState: const OfflineSearchInitial());

  /// Fallback video-source check when no profile resolver is wired (unit
  /// tests): path/id signals still classify coordinator downloads, this
  /// only adds the well-known Iwara source ids whose rows may store a
  /// directory path. DI wires the full `SourceVideoProfileResolver`.
  static bool _fallbackIsVideoSource(String sourceId) {
    final id = sourceId.trim().toLowerCase();
    return id == 'iwara' || id == 'iwaraai';
  }

  final OfflineContentManager _offlineContentManager;
  final bool Function(String sourceId) _isVideoSource;

  /// Content ids classified as videos from their DB row signals
  /// (`video_` prefix, video `download_path`, video source) plus any
  /// structured `<entity>/video/` folders probed during enrichment.
  /// Reset on every fresh load alongside the page caches.
  final Set<String> _videoContentIds = <String>{};

  /// Monotonic load generation. Every fresh load / scope / source /
  /// query change increments it; an in-flight older load whose token no
  /// longer matches must not overwrite newer state (stale guard checked
  /// after every await and inside the enrich loop).
  int _loadGeneration = 0;

  /// Bounded DB batches fetched per load while filling a scoped page.
  static const int _maxFetchBatchesPerLoad = 10;
  final UserDataRepository _userDataRepository;
  final SharedPreferences _prefs;
  final LinkedHashMap<String, int> _sizeBytesByContentId =
      LinkedHashMap<String, int>();
  static const int _maxSizeBytesCap = 500;
  static const int _maxResultsCap = 2000;

  // Cursor pagination state for getAllOfflineContent
  final Map<String, String?> _allDownloadsPathById = {};
  final List<ContentGroup> _allGroupsCache = [];
  final Set<String> _seenGroupIds = <String>{};
  int _consumedRowCount = 0;
  bool _hasMoreDbRows = true;

  // Cursor pagination state for searchOfflineContent
  final Map<String, String?> _searchPathById = {};
  final List<ContentGroup> _searchGroupsCache = [];
  final Set<String> _seenSearchGroupIds = <String>{};
  int _consumedSearchRowCount = 0;
  int _consumedSearchGroupCount = 0;
  bool _hasMoreSearchDbRows = true;

  /// Source-aware row identity: the same content id under different
  /// sources is a different download, so every per-row map/set (video
  /// classification, download paths, byte sizes) keys by this composite.
  static String _rowKey(String sourceId, String contentId) =>
      '$sourceId::$contentId';

  static String _groupSeenKey(ContentGroup group) =>
      '${group.representativeContent.sourceId}::${group.baseTitle}';

  void _addSizeBytes(String key, int bytes) {
    if (_sizeBytesByContentId.length >= _maxSizeBytesCap) {
      _sizeBytesByContentId.remove(_sizeBytesByContentId.keys.first);
    }
    _sizeBytesByContentId[key] = bytes;
  }

  void _addSeenGroupId(String id) {
    if (_seenGroupIds.length >= _maxResultsCap) {
      _seenGroupIds.remove(_seenGroupIds.first);
    }
    _seenGroupIds.add(id);
  }

  void _addSeenSearchGroupId(String id) {
    if (_seenSearchGroupIds.length >= _maxResultsCap) {
      _seenSearchGroupIds.remove(_seenSearchGroupIds.first);
    }
    _seenSearchGroupIds.add(id);
  }

  /// Drops cached byte sizes for [contentId] under every source.
  void _forgetSizeBytes(String contentId) {
    _sizeBytesByContentId.removeWhere((key, _) => key.endsWith('::$contentId'));
  }

  /// Groups consumed from the front of the full grouped list (pagination
  /// cursor). May exceed visible results when groups are dropped for
  /// missing covers; reset on every fresh (non-loadMore) load.
  int _consumedGroupCount = 0;
  static const String _keySelectedSourceFilter =
      'offline_selected_source_filter';
  static const String _keyIsListMode = 'offline_is_list_mode';
  static const String _keyMediaScope = 'offline_media_scope';

  /// Current scope from the loaded state when present, else prefs.
  OfflineMediaScope get mediaScope {
    final s = state;
    if (s is OfflineSearchLoaded) return s.mediaScope;
    return _scopeFromPrefs();
  }

  OfflineMediaScope _scopeFromPrefs() {
    final name = _prefs.getString(_keyMediaScope);
    return OfflineMediaScope.values.firstWhere(
      (e) => e.name == name,
      orElse: () => OfflineMediaScope.all,
    );
  }

  /// Synchronous video classification from DB-row signals alone.
  bool _isVideoRow(String contentId, String sourceId, String? downloadPath) =>
      contentId.startsWith('video_') ||
      _videoContentIds.contains(_rowKey(sourceId, contentId)) ||
      OfflineContentManager.isVideoDownloadPath(downloadPath) ||
      _isVideoSource(sourceId);

  bool _itemIsVideo(
    Content item,
    String? Function(String sourceId, String contentId) pathOf,
  ) => _isVideoRow(item.id, item.sourceId, pathOf(item.sourceId, item.id));

  /// Per-kind presence inside [group]. A mixed comic+video group has
  /// both, matching what scope-filtered enrichment renders for it.
  ({bool hasComic, bool hasVideo}) _groupKinds(
    ContentGroup group,
    String? Function(String sourceId, String contentId) pathOf,
  ) {
    var hasComic = false;
    var hasVideo = false;
    for (final item in group.items) {
      if (_itemIsVideo(item, pathOf)) {
        hasVideo = true;
      } else {
        hasComic = true;
      }
      if (hasComic && hasVideo) break;
    }
    return (hasComic: hasComic, hasVideo: hasVideo);
  }

  bool _groupMatchesScope(
    ContentGroup group,
    OfflineMediaScope scope,
    String? Function(String sourceId, String contentId) pathOf,
  ) {
    if (scope == OfflineMediaScope.all) return group.items.isNotEmpty;
    final kinds = _groupKinds(group, pathOf);
    return scope == OfflineMediaScope.videos ? kinds.hasVideo : kinds.hasComic;
  }

  /// Matching groups at/after [start] under sync+probed classification.
  /// Drives the scoped paging loop: fetch more batches until a full
  /// page of in-scope groups is cached or the source is exhausted.
  int _matchingAhead(
    List<ContentGroup> cache,
    int start,
    OfflineMediaScope scope,
    String? Function(String sourceId, String contentId) pathOf,
  ) {
    var count = 0;
    for (var i = start.clamp(0, cache.length); i < cache.length; i++) {
      if (_groupMatchesScope(cache[i], scope, pathOf)) count++;
    }
    return count;
  }

  /// Per-source counts over in-scope cache groups only. This is the one
  /// source for header total, storage, and source cards: at every scope
  /// sum(counts.values) == totalResults (matching groups) by construction.
  Map<String, int> _scopedSourceCounts(
    List<ContentGroup> cache,
    OfflineMediaScope scope,
    String? Function(String sourceId, String contentId) pathOf,
  ) {
    final counts = <String, int>{};
    for (final group in cache) {
      if (!_groupMatchesScope(group, scope, pathOf)) continue;
      final src = group.representativeContent.sourceId;
      counts[src] = (counts[src] ?? 0) + 1;
    }
    return counts;
  }

  List<String> _scopedBucketIds(
    List<ContentGroup> cache,
    OfflineMediaScope scope,
    String? Function(String sourceId, String contentId) pathOf,
  ) => _distinctBucketIds([
    for (final group in cache)
      if (_groupMatchesScope(group, scope, pathOf))
        group.representativeContent.sourceId,
  ]);

  bool _matchesScope(bool isVideo, OfflineMediaScope scope) =>
      scope == OfflineMediaScope.all ||
      (scope == OfflineMediaScope.videos) == isVideo;

  /// Per-kind group counts + source sets over [cache] using rows signals
  /// (plus any ids probed during enrichment). [matching] counts groups
  /// visible under [scope] and drives the header total.
  ({
    int comicCount,
    int videoCount,
    int matching,
    Set<String> videoSources,
    Set<String> comicSources,
  })
  _cacheKindStats(
    List<ContentGroup> cache,
    OfflineMediaScope scope,
    String? Function(String sourceId, String contentId) pathOf,
  ) {
    var comics = 0;
    var videos = 0;
    var matching = 0;
    final videoSources = <String>{};
    final comicSources = <String>{};
    for (final group in cache) {
      final kinds = _groupKinds(group, pathOf);
      final src = group.representativeContent.sourceId;
      if (kinds.hasComic) {
        comics++;
        comicSources.add(src);
      }
      if (kinds.hasVideo) {
        videos++;
        videoSources.add(src);
      }
      final hit =
          scope == OfflineMediaScope.all ||
          (scope == OfflineMediaScope.videos ? kinds.hasVideo : kinds.hasComic);
      if (hit) matching++;
    }
    return (
      comicCount: comics,
      videoCount: videos,
      matching: matching,
      videoSources: videoSources,
      comicSources: comicSources,
    );
  }

  /// Switches the media scope, persists it, resets pagination cursors,
  /// and reloads the current query/source under the new scope.
  Future<void> setMediaScope(OfflineMediaScope scope) async {
    // Own the request before the pref write: a newer scope/source/load
    // bumping the generation during the await supersedes this call, and
    // the guarded continuation below must not clobber the newer state.
    final token = ++_loadGeneration;
    await _prefs.setString(_keyMediaScope, scope.name);
    if (isClosed || token != _loadGeneration) return;
    final current = state;
    String query = '';
    String? sourceId;
    if (current is OfflineSearchLoaded) {
      query = current.query;
      sourceId = current.selectedSourceId;
      emit(current.copyWith(mediaScope: scope, results: [], totalResults: 0));
    }
    if (query.isNotEmpty) {
      await searchOfflineContent(query, sourceId: sourceId, mediaScope: scope);
    } else {
      await getAllOfflineContent(sourceId: sourceId, mediaScope: scope);
    }
  }

  /// Groups shown per page (group-level pagination).
  static const int groupPageSize = 20;

  /// Max rows fetched per load for windowed cursor pagination.
  static const int fetchLimit = groupPageSize * 5;
  Future<int> _getDirectorySize(Directory directory) async {
    int size = 0;
    try {
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          size += await entity.length();
        }
      }
    } catch (e) {
      logInfo('Error calculating directory size: $e');
    }
    return size;
  }

  Future<Map<String, String>> _calculateContentSizes(
    List<Content> contents,
  ) async {
    final sizes = <String, String>{};

    for (final content in contents) {
      try {
        // Use the centralized directory lookup which handles Elegant IDs
        final dirPath = await DownloadStorageUtils.getContentDirectory(
          content.id,
          sourceId: content.sourceId,
        );

        final dir = Directory(dirPath);
        if (await dir.exists()) {
          final sizeInBytes = await _getDirectorySize(dir);
          sizes[content.id] = OfflineContentManager.formatStorageSize(
            sizeInBytes,
          );
        } else {
          if (content.imageUrls.isNotEmpty) {
            final firstImagePath = content.imageUrls.first;
            final file = File(firstImagePath);
            final parentDir = file.parent;
            if (await parentDir.exists()) {
              final sizeInBytes = await _getDirectorySize(parentDir);
              sizes[content.id] = OfflineContentManager.formatStorageSize(
                sizeInBytes,
              );
            }
          }
        }
      } catch (e) {
        logInfo('Unable to calculate size for content ${content.id}: $e');
      }
    }

    return sizes;
  }

  Future<void> filterBySource(String? sourceId) async {
    logInfo('Filtering offline content by source: $sourceId');

    // Same ownership rule as setMediaScope: take the generation before
    // the pref write and bail out if a newer request superseded us.
    final token = ++_loadGeneration;
    if (sourceId != null) {
      await _prefs.setString(_keySelectedSourceFilter, sourceId);
    } else {
      await _prefs.remove(_keySelectedSourceFilter);
    }
    if (isClosed || token != _loadGeneration) return;

    final currentState = state;
    String currentQuery = '';

    if (currentState is OfflineSearchLoaded) {
      currentQuery = currentState.query;
      emit(
        currentState.copyWith(
          selectedSourceId: sourceId,
          clearSourceId: sourceId == null,
          // Reset pagination when filter changes
          results: [],
          totalResults: 0,
          offlineSizes: {},
          storageUsage: 0,
          formattedStorageUsage: '0 B',
          currentPage: 1,
          totalPages: 1,
          hasMore: false,
        ),
      );
    } else if (currentState is OfflineSearchEmpty) {
      currentQuery = currentState.query;
    } else if (currentState is OfflineSearchError) {
      currentQuery = currentState.query;
    }

    if (currentQuery.isNotEmpty) {
      await searchOfflineContent(currentQuery, sourceId: sourceId);
    } else {
      await getAllOfflineContent(sourceId: sourceId);
    }
  }

  Future<void> changeSorting({
    required String orderBy,
    required bool descending,
  }) async {
    final currentState = state;
    if (currentState is! OfflineSearchLoaded) return;

    emit(
      currentState.copyWith(
        orderBy: orderBy,
        descending: descending,
        // Clear results to trigger a fresh load
        results: [],
      ),
    );

    if (currentState.query.isNotEmpty) {
      await searchOfflineContent(currentState.query);
    } else {
      await getAllOfflineContent();
    }
  }

  /// Serializes view-mode pref writes: each step flips the then-current
  /// state, so rapid repeated toggles cannot both compute the flip from
  /// the same pre-await snapshot (which collapsed two flips into one).
  Future<void> _toggleViewModeWrite = Future<void>.value();

  // Toggle List/Grid View Mode
  Future<void> toggleViewMode() {
    final run = _toggleViewModeWrite.then((_) => _toggleViewModeOnce());
    _toggleViewModeWrite = run.catchError((_) {});
    return run;
  }

  Future<void> _toggleViewModeOnce() async {
    final currentState = state;
    if (currentState is OfflineSearchLoaded) {
      final newMode = !currentState.isListMode;
      await _prefs.setBool(_keyIsListMode, newMode);
      // Re-read live state: a load may have replaced it during the await.
      final latest = state;
      if (!isClosed && latest is OfflineSearchLoaded) {
        emit(latest.copyWith(isListMode: newMode));
      }
    }
  }

  // Search in offline content - DATABASE ONLY (optimized)
  Future<void> searchOfflineContent(
    String query, {
    bool loadMore = false,
    String? sourceId,
    OfflineMediaScope? mediaScope,
  }) async {
    // Load-more acceptance runs BEFORE allocating a generation: a
    // rejected duplicate must not invalidate the accepted in-flight
    // load (which would exit stale and leave isLoadingMore stuck).
    if (loadMore) {
      final currentState = state;
      if (currentState is! OfflineSearchLoaded) {
        logInfo('Cannot load more: not in loaded state');
        return;
      }
      if (!currentState.hasMore) {
        logInfo('No more search results to load');
        return;
      }
      if (currentState.isLoadingMore) {
        logInfo('Already loading more search results');
        return;
      }
      if (currentState.query != query) {
        logInfo('Query changed, ignoring load more');
        return;
      }
    }

    final token = ++_loadGeneration;
    bool stale() => isClosed || token != _loadGeneration;
    try {
      if (query.trim().isEmpty) {
        // preserve filter if any
        if (state is OfflineSearchLoaded) {
          await getAllOfflineContent(
            sourceId: (state as OfflineSearchLoaded).selectedSourceId,
            mediaScope: mediaScope,
          );
        } else {
          emit(const OfflineSearchInitial());
        }
        return;
      }

      final effectiveScope = mediaScope ?? this.mediaScope;
      String? effectiveSourceId = sourceId;
      if (effectiveSourceId == null && state is OfflineSearchLoaded) {
        effectiveSourceId = (state as OfflineSearchLoaded).selectedSourceId;
      }

      // Determine sorting BEFORE state changes to loading
      String currentOrderBy = 'created_at';
      bool currentDescending = true;
      if (state is OfflineSearchLoaded) {
        currentOrderBy = (state as OfflineSearchLoaded).orderBy;
        currentDescending = (state as OfflineSearchLoaded).descending;
      }

      // Buckets must be captured BEFORE the loading emit below, otherwise the
      // state is OfflineSearchLoading and a filtered load loses the source list.
      final previousBuckets = state is OfflineSearchLoaded
          ? (state as OfflineSearchLoaded).availableSourceIds
          : const <String>[];

      if (loadMore) {
        // Accepted above with no await since, so the state is unchanged.
        emit((state as OfflineSearchLoaded).copyWith(isLoadingMore: true));
      } else {
        logInfo(
          'Searching offline content for: $query (source: $effectiveSourceId)',
        );
        _emitRefreshStarted();
      }

      // Group-level pagination: fetch all filtered rows, group in memory,
      // then slice groupPageSize groups per page. Counts are group-based.
      // Group-level cursor pagination: fetch batch from offset, group in memory,
      // append to cache, then slice groupPageSize groups.
      if (!loadMore) {
        _consumedSearchRowCount = 0;
        _consumedSearchGroupCount = 0;
        _searchGroupsCache.clear();
        _seenSearchGroupIds.clear();
        _searchPathById.clear();
        _videoContentIds.clear();
        _hasMoreSearchDbRows = true;
      }

      if (_searchGroupsCache.isEmpty &&
          loadMore &&
          state is OfflineSearchLoaded) {
        final prevResults = (state as OfflineSearchLoaded).results;
        _searchGroupsCache.addAll(prevResults);
        for (final g in _searchGroupsCache) {
          _seenSearchGroupIds.add(_groupSeenKey(g));
        }
        _consumedSearchGroupCount = prevResults.length;
      }

      String? searchPathOf(String src, String id) =>
          _searchPathById[_rowKey(src, id)];

      // Bounded scoped paging: keep fetching batches until a full page
      // of in-scope groups is cached or the source is exhausted, so a
      // first batch full of out-of-scope rows never strands matches
      // sitting in later batches.
      var searchFetchAttempts = 0;
      while (!stale() &&
          _hasMoreSearchDbRows &&
          searchFetchAttempts < _maxFetchBatchesPerLoad &&
          _matchingAhead(
                _searchGroupsCache,
                _consumedSearchGroupCount,
                effectiveScope,
                searchPathOf,
              ) <
              groupPageSize) {
        searchFetchAttempts++;
        final searchResults = await _userDataRepository.searchDownloads(
          query: query,
          state: DownloadState.completed,
          sourceId: effectiveSourceId,
          limit: fetchLimit,
          offset: _consumedSearchRowCount,
          orderBy: currentOrderBy,
          descending: currentDescending,
        );

        if (stale()) return;
        _consumedSearchRowCount += searchResults.length;
        if (searchResults.length < fetchLimit) {
          _hasMoreSearchDbRows = false;
        }

        final lightContents = <Content>[];
        for (final row in searchResults) {
          final contentId = row['id'] as String;
          final sourceId = row['source_id'] as String? ?? 'nhentai';
          final title = row['title'] as String? ?? contentId;
          final fileSize = row['file_size'] as int? ?? 0;
          final pageCount = row['total_pages'] as int? ?? 0;
          final rowKey = _rowKey(sourceId, contentId);
          _searchPathById[rowKey] = row['download_path'] as String?;
          _addSizeBytes(rowKey, fileSize);
          final rowCover = (row['cover_url'] as String?)?.trim() ?? '';
          final rowPath = _searchPathById[rowKey];
          final rowIsVideo = _isVideoRow(contentId, sourceId, rowPath);
          if (rowIsVideo) _videoContentIds.add(rowKey);

          lightContents.add(
            Content(
              sourceId: sourceId,
              id: contentId,
              title: title,
              coverUrl: rowCover,
              tags: [],
              artists: [],
              characters: [],
              parodies: [],
              groups: [],
              language: '',
              pageCount: pageCount,
              imageUrls: rowIsVideo && rowPath != null ? [rowPath] : const [],
              uploadDate: DateTime.now(),
              favorites: 0,
              englishTitle: null,
              japaneseTitle: null,
            ),
          );
        }

        if (lightContents.isNotEmpty) {
          final newGroups = await _groupContent(
            lightContents,
            itemSizes: _sizeBytesByContentId,
            includeReaderPositions: false,
          );
          if (stale()) return;
          for (final g in newGroups) {
            final seenKey = _groupSeenKey(g);
            if (!_seenSearchGroupIds.contains(seenKey)) {
              _addSeenSearchGroupId(seenKey);
              _searchGroupsCache.add(g);
            }
          }
        }
      }
      final startIndex = _consumedSearchGroupCount;
      final window = await _enrichGroupWindow(
        _searchGroupsCache,
        startIndex,
        groupPageSize,
        downloadPathOf: searchPathOf,
        mediaScope: effectiveScope,
        isStale: stale,
      );
      if (stale()) return;
      _consumedSearchGroupCount = startIndex + window.consumed;

      // Classification (incl. structured probes from enrich) is complete
      // for visited groups before any bytes math, so storage follows
      // the same scoped source as the list and header. Bytes bill per
      // item kind so a mixed group's visible subgroup is never billed
      // to (or dropped from) the wrong scope.
      final allOfflineSizes = <String, String>{};
      var totalStorageUsage = 0;
      for (final g in _searchGroupsCache) {
        for (final item in g.items) {
          final itemIsVideo = _itemIsVideo(item, searchPathOf);
          if (effectiveScope == OfflineMediaScope.videos && !itemIsVideo) {
            continue;
          }
          if (effectiveScope == OfflineMediaScope.comics && itemIsVideo) {
            continue;
          }
          final bytes = g.sizeForContent(item);
          totalStorageUsage += bytes;
          allOfflineSizes[_rowKey(item.sourceId, item.id)] =
              OfflineContentManager.formatStorageSize(bytes);
        }
      }

      var groupedResults = loadMore && state is OfflineSearchLoaded
          ? [...(state as OfflineSearchLoaded).results, ...window.groups]
          : window.groups;

      if (groupedResults.length > _maxResultsCap) {
        groupedResults = groupedResults.sublist(
          groupedResults.length - _maxResultsCap,
        );
      }

      final currentPage = _consumedSearchGroupCount == 0
          ? 1
          : ((_consumedSearchGroupCount - 1) ~/ groupPageSize) + 1;
      final kindStats = _cacheKindStats(
        _searchGroupsCache,
        effectiveScope,
        searchPathOf,
      );
      final totalPages = kindStats.matching == 0
          ? 1
          : ((kindStats.matching - 1) ~/ groupPageSize) + 1;
      final hasMore =
          _consumedSearchGroupCount < _searchGroupsCache.length ||
          _hasMoreSearchDbRows;

      final availableSourceIds = effectiveSourceId == null
          ? _scopedBucketIds(_searchGroupsCache, effectiveScope, searchPathOf)
          : previousBuckets;
      final sourceCounts = _scopedSourceCounts(
        _searchGroupsCache,
        effectiveScope,
        searchPathOf,
      );

      if (stale()) return;
      // Cap hit with zero visible: keep the Loaded state (query, source,
      // sort, scope) and its hasMore continuation instead of dropping
      // pagination into a dead-end Empty state. Only a truly exhausted
      // scan with nothing visible earns the Empty state.
      if (groupedResults.isEmpty && !loadMore && !hasMore) {
        emit(OfflineSearchEmpty(query: query));
        return;
      }

      emit(
        OfflineSearchLoaded(
          query: query,
          results: groupedResults,
          totalResults: kindStats.matching,
          mediaScope: effectiveScope,
          comicCount: kindStats.comicCount,
          videoCount: kindStats.videoCount,
          videoSourceIds: kindStats.videoSources,
          comicSourceIds: kindStats.comicSources,
          offlineSizes: allOfflineSizes,
          storageUsage: totalStorageUsage,
          formattedStorageUsage: OfflineContentManager.formatStorageSize(
            totalStorageUsage,
          ),
          currentPage: currentPage,
          totalPages: totalPages,
          hasMore: hasMore,
          isLoadingMore: false,
          selectedSourceId: effectiveSourceId,
          availableSourceIds: availableSourceIds,
          orderBy: currentOrderBy,
          descending: currentDescending,
          isListMode: _prefs.getBool(_keyIsListMode) ?? false,
          sourceCounts: sourceCounts,
        ),
      );

      logInfo(
        'Search complete: ${groupedResults.length}/${_searchGroupsCache.length} groups for "$query" (source: $effectiveSourceId) '
        '(page $currentPage/$totalPages, hasMore: $hasMore)',
      );
    } catch (e, stackTrace) {
      if (stale()) return;
      handleError(e, stackTrace, 'search offline content');

      if (loadMore && state is OfflineSearchLoaded) {
        emit((state as OfflineSearchLoaded).copyWith(isLoadingMore: false));
      } else {
        emit(OfflineSearchError(message: 'failedSearchOffline', query: query));
      }
    }

    if (query.isNotEmpty && !loadMore) {
      try {
        await _userDataRepository.addSearchHistory(query);
      } catch (e) {
        logInfo('Error saving search history: $e');
      }
    }
  }

  Future<String?> findNhasixBackupFolder() async {
    try {
      final downloadsDir = await getApplicationDocumentsDirectory();
      // Try external storage path first
      final externalDir = await getExternalStorageDirectory();
      if (externalDir != null) {
        final externalRoot = externalDir.path.split('/Android')[0];
        final nhasixPath = '$externalRoot/Download/nhasix';
        final nhasixDir = Directory(nhasixPath);
        if (await nhasixDir.exists()) {
          return nhasixPath;
        }
      }
      // Fallback to app documents
      final appNhasixPath = '${downloadsDir.path}/downloads/nhasix';
      final appNhasixDir = Directory(appNhasixPath);
      if (await appNhasixDir.exists()) {
        return appNhasixPath;
      }
      return null;
    } catch (e) {
      logInfo('Error finding nhasix backup folder: $e');
      return null;
    }
  }

  // Load more search results (pagination)
  ///
  // This is a convenience method for infinite scroll in search
  Future<void> loadMoreSearchResults() async {
    final currentState = state;
    if (currentState is OfflineSearchLoaded && currentState.query.isNotEmpty) {
      await searchOfflineContent(currentState.query, loadMore: true);
    }
  }

  // Get all offline content from DATABASE (primary source)
  // Falls back to file scan only if no database entries exist
  Future<void> getAllOfflineContent({
    String? backupPath,
    bool loadMore = false,
    String? sourceId,
    OfflineMediaScope? mediaScope,
  }) async {
    // Load-more acceptance BEFORE generation allocation (see search).
    if (loadMore) {
      final currentState = state;
      if (currentState is! OfflineSearchLoaded) {
        logInfo('Cannot load more: not in loaded state');
        return;
      }
      if (!currentState.hasMore) {
        logInfo('No more content to load');
        return;
      }
      if (currentState.isLoadingMore) {
        logInfo('Already loading more content');
        return;
      }
    }

    final token = ++_loadGeneration;
    bool stale() => isClosed || token != _loadGeneration;
    try {
      final effectiveScope = mediaScope ?? this.mediaScope;
      String? effectiveSourceId = sourceId;
      if (effectiveSourceId == null && state is OfflineSearchLoaded) {
        // If in loaded state, preserve current filter
        effectiveSourceId = (state as OfflineSearchLoaded).selectedSourceId;
      } else {
        effectiveSourceId ??= _prefs.getString(_keySelectedSourceFilter);
      }

      // Determine sorting BEFORE state changes to loading
      String currentOrderBy = 'created_at';
      bool currentDescending = true;
      if (state is OfflineSearchLoaded) {
        currentOrderBy = (state as OfflineSearchLoaded).orderBy;
        currentDescending = (state as OfflineSearchLoaded).descending;
      }

      // Buckets must be captured BEFORE the loading emit below, otherwise the
      // state is OfflineSearchLoading and a filtered load loses the source list.
      final previousBuckets = state is OfflineSearchLoaded
          ? (state as OfflineSearchLoaded).availableSourceIds
          : const <String>[];

      if (loadMore) {
        // Accepted above with no await since, so the state is unchanged.
        emit((state as OfflineSearchLoaded).copyWith(isLoadingMore: true));
      } else {
        logInfo(
          'Loading all offline content from database (page 1) source: $effectiveSourceId',
        );
        _emitRefreshStarted();
      }

      // Group-level pagination: fetch all filtered rows, group in memory,
      // then slice groupPageSize groups per page. Counts are group-based.
      // Group-level cursor pagination: fetch batch from offset, group in memory,
      // append to cache, then slice groupPageSize groups.
      if (!loadMore) {
        _consumedRowCount = 0;
        _consumedGroupCount = 0;
        _allGroupsCache.clear();
        _seenGroupIds.clear();
        _allDownloadsPathById.clear();
        _videoContentIds.clear();
        _hasMoreDbRows = true;
      }

      if (_allGroupsCache.isEmpty && loadMore && state is OfflineSearchLoaded) {
        final prevResults = (state as OfflineSearchLoaded).results;
        _allGroupsCache.addAll(prevResults);
        for (final g in _allGroupsCache) {
          _seenGroupIds.add(_groupSeenKey(g));
        }
        _consumedGroupCount = prevResults.length;
      }

      String? allPathOf(String src, String id) =>
          _allDownloadsPathById[_rowKey(src, id)];

      // Bounded scoped paging (see search path): fetch until a full
      // page of in-scope groups is cached or rows are exhausted.
      var fetchAttempts = 0;
      while (!stale() &&
          _hasMoreDbRows &&
          fetchAttempts < _maxFetchBatchesPerLoad &&
          _matchingAhead(
                _allGroupsCache,
                _consumedGroupCount,
                effectiveScope,
                allPathOf,
              ) <
              groupPageSize) {
        fetchAttempts++;
        final downloads = await _userDataRepository.getAllDownloads(
          state: DownloadState.completed,
          sourceId: effectiveSourceId,
          limit: fetchLimit,
          offset: _consumedRowCount,
          orderBy: currentOrderBy,
          descending: currentDescending,
        );

        if (stale()) return;
        _consumedRowCount += downloads.length;
        if (downloads.length < fetchLimit) {
          _hasMoreDbRows = false;
        }

        if (downloads.isEmpty) {
          // Exhaustion fetch (e.g. the previous batch was exactly
          // fetchLimit rows): stop paging here and fall through to the
          // emit below with the cache intact. Only a truly zero-row
          // fresh load earns the Empty state.
          _hasMoreDbRows = false;
          if (_allGroupsCache.isEmpty &&
              !loadMore &&
              effectiveSourceId == null) {
            logInfo(
              'No downloads in database. Waiting for user to sync/import.',
            );
            emit(const OfflineSearchEmpty(query: ''));
            return;
          }
          break;
        }

        final lightContents = <Content>[];
        for (final download in downloads) {
          final rowSourceId = download.sourceId ?? 'nhentai';
          final rowKey = _rowKey(rowSourceId, download.contentId);
          _allDownloadsPathById[rowKey] = download.downloadPath;
          _addSizeBytes(rowKey, download.fileSize);
          final rowIsVideo = _isVideoRow(
            download.contentId,
            rowSourceId,
            download.downloadPath,
          );
          if (rowIsVideo) _videoContentIds.add(rowKey);

          lightContents.add(
            Content(
              sourceId: download.sourceId ?? 'nhentai',
              id: download.contentId,
              title: download.title ?? download.contentId,
              coverUrl: download.coverUrl?.trim() ?? '',
              tags: [],
              artists: [],
              characters: [],
              parodies: [],
              groups: [],
              language: '',
              pageCount: download.totalPages,
              imageUrls: rowIsVideo && download.downloadPath != null
                  ? [download.downloadPath!]
                  : const [],
              uploadDate: DateTime.now(),
              favorites: 0,
              englishTitle: download.title,
              japaneseTitle: null,
            ),
          );
        }

        if (lightContents.isNotEmpty) {
          final newGroups = await _groupContent(
            lightContents,
            itemSizes: _sizeBytesByContentId,
            includeReaderPositions: false,
          );
          if (stale()) return;
          for (final g in newGroups) {
            final seenKey = _groupSeenKey(g);
            if (!_seenGroupIds.contains(seenKey)) {
              _addSeenGroupId(seenKey);
              _allGroupsCache.add(g);
            }
          }
        }
      }
      final startIndex = _consumedGroupCount;
      final window = await _enrichGroupWindow(
        _allGroupsCache,
        startIndex,
        groupPageSize,
        downloadPathOf: allPathOf,
        mediaScope: effectiveScope,
        isStale: stale,
      );
      if (stale()) return;
      _consumedGroupCount = startIndex + window.consumed;

      // Bytes after classification/enrichment (see search path): per-item
      // kind filtering keeps mixed-group billing consistent per scope.
      final allOfflineSizes = <String, String>{};
      var totalStorageUsage = 0;
      for (final g in _allGroupsCache) {
        for (final item in g.items) {
          final itemIsVideo = _itemIsVideo(item, allPathOf);
          if (effectiveScope == OfflineMediaScope.videos && !itemIsVideo) {
            continue;
          }
          if (effectiveScope == OfflineMediaScope.comics && itemIsVideo) {
            continue;
          }
          final bytes = g.sizeForContent(item);
          totalStorageUsage += bytes;
          allOfflineSizes[_rowKey(item.sourceId, item.id)] =
              OfflineContentManager.formatStorageSize(bytes);
        }
      }

      var groupedResults = loadMore && state is OfflineSearchLoaded
          ? [...(state as OfflineSearchLoaded).results, ...window.groups]
          : window.groups;

      if (groupedResults.length > _maxResultsCap) {
        groupedResults = groupedResults.sublist(
          groupedResults.length - _maxResultsCap,
        );
      }

      final currentPage = _consumedGroupCount == 0
          ? 1
          : ((_consumedGroupCount - 1) ~/ groupPageSize) + 1;
      final kindStats = _cacheKindStats(
        _allGroupsCache,
        effectiveScope,
        allPathOf,
      );
      final totalPages = kindStats.matching == 0
          ? 1
          : ((kindStats.matching - 1) ~/ groupPageSize) + 1;
      final hasMore =
          _consumedGroupCount < _allGroupsCache.length || _hasMoreDbRows;

      final availableSourceIds = effectiveSourceId == null
          ? _scopedBucketIds(_allGroupsCache, effectiveScope, allPathOf)
          : previousBuckets;
      final sourceCounts = _scopedSourceCounts(
        _allGroupsCache,
        effectiveScope,
        allPathOf,
      );

      if (stale()) return;

      if (groupedResults.isEmpty) {
        // If filtered and empty, we should still show the filtered state, not generic empty.
        // hasMore stays computed: at the scan cap it keeps the cursor's
        // continuation reachable from the empty UI. Totals/bytes/sort use
        // the same scoped sources as the normal branch below: loadMore
        // restores ordering from state, so dropping orderBy/descending
        // here would advance the cursor under the wrong sort.
        emit(
          OfflineSearchLoaded(
            query: '',
            results: [],
            totalResults: kindStats.matching,
            offlineSizes: allOfflineSizes,
            storageUsage: totalStorageUsage,
            formattedStorageUsage: OfflineContentManager.formatStorageSize(
              totalStorageUsage,
            ),
            currentPage: 1,
            totalPages: 1,
            hasMore: hasMore,
            isLoadingMore: false,
            selectedSourceId: effectiveSourceId,
            availableSourceIds: availableSourceIds,
            sourceCounts: sourceCounts,
            orderBy: currentOrderBy,
            descending: currentDescending,
            isListMode: _prefs.getBool(_keyIsListMode) ?? false,
            mediaScope: effectiveScope,
            comicCount: kindStats.comicCount,
            videoCount: kindStats.videoCount,
            videoSourceIds: kindStats.videoSources,
            comicSourceIds: kindStats.comicSources,
          ),
        );
        return;
      }

      emit(
        OfflineSearchLoaded(
          query: '',
          results: groupedResults,
          totalResults: kindStats.matching,
          mediaScope: effectiveScope,
          comicCount: kindStats.comicCount,
          videoCount: kindStats.videoCount,
          videoSourceIds: kindStats.videoSources,
          comicSourceIds: kindStats.comicSources,
          offlineSizes: allOfflineSizes,
          storageUsage: totalStorageUsage,
          formattedStorageUsage: OfflineContentManager.formatStorageSize(
            totalStorageUsage,
          ),
          currentPage: currentPage,
          totalPages: totalPages,
          hasMore: hasMore,
          isLoadingMore: false,
          selectedSourceId: effectiveSourceId,
          availableSourceIds: availableSourceIds,
          orderBy: currentOrderBy,
          descending: currentDescending,
          isListMode: _prefs.getBool(_keyIsListMode) ?? false,
          sourceCounts: sourceCounts,
        ),
      );

      logInfo(
        'Loaded ${groupedResults.length}/${_allGroupsCache.length} groups (source: $effectiveSourceId) '
        '(page $currentPage/$totalPages, hasMore: $hasMore)',
      );
    } catch (e, stackTrace) {
      if (stale()) return;
      handleError(e, stackTrace, 'get all offline content');

      if (loadMore && state is OfflineSearchLoaded) {
        emit((state as OfflineSearchLoaded).copyWith(isLoadingMore: false));
      } else {
        emit(
          const OfflineSearchError(
            message: 'failedLoadOfflineContent',
            query: '',
          ),
        );
      }
    }
  }

  // Manual Import/Sync: Load from file system and populate database
  // This is now EXPLICITLY triggered by the user (not automatic)
  Future<void> importFromBackup([String? backupPath]) async {
    final token = ++_loadGeneration;
    bool stale() => isClosed || token != _loadGeneration;
    String? loadPath = backupPath;
    if (loadPath == null) {
      final nhasixPath = await findNhasixBackupFolder();
      if (stale()) return;
      if (nhasixPath == null) {
        emit(const OfflineSearchEmpty(query: ''));
        return;
      }
      loadPath = nhasixPath;
    }

    final syncSourceId = state is OfflineSearchLoaded
        ? (state as OfflineSearchLoaded).selectedSourceId
        : _prefs.getString(_keySelectedSourceFilter);

    final scanPath = _resolveBackupSourcePath(loadPath, syncSourceId);

    final contents = await _offlineContentManager
        .getAllOfflineContentFromFileSystem(scanPath);

    if (stale()) return;
    if (contents.isEmpty) {
      emit(const OfflineSearchEmpty(query: ''));
      return;
    }

    final offlineSizes = await _calculateContentSizes(contents);

    int totalStorageUsage = 0;
    for (final content in contents) {
      if (content.imageUrls.isNotEmpty) {
        try {
          final file = File(content.imageUrls.first);
          final dirPath = file.parent.path;
          totalStorageUsage += await _getDirectorySize(Directory(dirPath));
        } catch (e) {
          getIt<Logger>().e("OfflineSearch storage calc failed", error: e);
        }
      }
    }

    final List<ContentGroup> groupedResults = await _groupContent(contents);

    if (stale()) return;
    emit(
      OfflineSearchLoaded(
        query: '',
        results: groupedResults,
        totalResults: contents.length,
        offlineSizes: offlineSizes,
        storageUsage: totalStorageUsage,
        formattedStorageUsage: OfflineContentManager.formatStorageSize(
          totalStorageUsage,
        ),
        isListMode: _prefs.getBool(_keyIsListMode) ?? false,
      ),
    );

    logInfo(
      'Loaded ${contents.length} offline content items from file system (fallback)',
    );

    // Auto-sync: rebuild DB after clear app data
    try {
      logInfo(
        'Auto-syncing ${contents.length} items from filesystem to database...',
      );
      final syncResult = await _offlineContentManager.syncBackupToDatabase(
        scanPath,
        sourceId: syncSourceId,
      );
      final synced = syncResult['synced'] ?? 0;
      final updated = syncResult['updated'] ?? 0;
      ContentDownloadCache.clearCache();
      logInfo('Auto-sync complete: $synced new, $updated updated');
    } catch (e) {
      logInfo('Auto-sync failed (non-blocking): $e');
      // Don't throw - content is already displayed, sync is best-effort
    }
  }

  // Load more offline content (pagination)
  ///
  // This smart method calls either searchOfflineContent or getAllOfflineContent
  // depending on whether a search query is active.
  Future<void> loadMoreContent() async {
    final currentState = state;
    if (currentState is OfflineSearchLoaded && currentState.query.isNotEmpty) {
      await searchOfflineContent(currentState.query, loadMore: true);
    } else {
      await getAllOfflineContent(loadMore: true);
    }
  }

  // Force reload content from database
  // Call this after sync operations to ensure UI is up to date
  Future<void> forceRefresh({String? backupPath}) async {
    try {
      logInfo('Force refreshing offline content from database');

      _offlineContentManager.clearCache();
      ContentDownloadCache.clearCache();

      await getAllOfflineContent(backupPath: backupPath);
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'force refresh');
    }
  }

  void clearSearch() {
    emit(const OfflineSearchInitial());
  }

  String _resolveBackupSourcePath(String backupPath, String? sourceId) {
    if (sourceId == null || sourceId.trim().isEmpty) {
      return backupPath;
    }

    final normalizedBackupPath = path.normalize(backupPath);
    final backupBase = path.basename(normalizedBackupPath);
    if (backupBase.toLowerCase() == sourceId.toLowerCase()) {
      return normalizedBackupPath;
    }

    return path.join(backupPath, sourceId);
  }

  // Set loading state (for external triggers like import operations)
  void setLoadingState() {
    emit(const OfflineSearchLoading());
  }

  // Get offline storage statistics
  ///
  // Returns stats based on current state:
  // - When OfflineSearchLoaded (any query): calculate from loaded results
  // - When Initial/Loading/Empty/Error: get from database
  Future<Map<String, dynamic>> getOfflineStats() async {
    try {
      int storageUsage = 0;
      int totalCount = 0;
      bool isSearchResult = false;

      if (state is OfflineSearchLoaded) {
        final loadedState = state as OfflineSearchLoaded;
        if (loadedState.query.isNotEmpty) {
          isSearchResult = true;
          totalCount = loadedState.totalResults;

          // Use optimized DB query for search result size
          storageUsage = await _userDataRepository.getSearchDownloadSize(
            query: loadedState.query,
            state: DownloadState.completed,
          );
        }
      }

      if (!isSearchResult) {
        storageUsage = await _offlineContentManager.getOfflineStorageUsage();
        totalCount = await _userDataRepository.getDownloadsCount(
          state: DownloadState.completed,
        );
      }

      return {
        'totalContent': totalCount,
        'storageUsage': storageUsage,
        'formattedSize': OfflineContentManager.formatStorageSize(storageUsage),
        'isSearchResult': isSearchResult,
      };
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'get offline stats');
      return {
        'totalContent': 0,
        'storageUsage': 0,
        'formattedSize': '0 B',
        'isSearchResult': false,
      };
    }
  }

  Future<void> cleanupOfflineFiles() async {
    try {
      logInfo('Starting cleanup of orphaned offline files');
      await _offlineContentManager.cleanupOrphanedFiles();
      _offlineContentManager.clearCache();
      logInfo('Cleanup completed successfully');
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'cleanup offline files');
      rethrow;
    }
  }

  Future<void> scanBackupContent(String backupPath) async {
    final token = ++_loadGeneration;
    bool stale() => isClosed || token != _loadGeneration;
    try {
      logInfo('Scanning backup folder: $backupPath');
      emit(const OfflineSearchLoading());

      final backupContents = await _offlineContentManager.scanBackupFolder(
        backupPath,
      );

      if (stale()) return;
      if (backupContents.isEmpty) {
        emit(const OfflineSearchEmpty(query: ''));
        return;
      }

      final offlineSizes = await _calculateContentSizes(backupContents);

      int totalStorageUsage = 0;
      for (final content in backupContents) {
        if (content.imageUrls.isNotEmpty) {
          try {
            final file = File(content.imageUrls.first);
            final dirPath = file.parent.path;
            totalStorageUsage += await _getDirectorySize(Directory(dirPath));
          } catch (e) {
            getIt<Logger>().e("OfflineSearch storage calc failed", error: e);
          }
        }
      }

      final List<ContentGroup> groupedResults = await _groupContent(
        backupContents,
      );

      if (stale()) return;
      emit(
        OfflineSearchLoaded(
          query: '',
          results: groupedResults,
          totalResults: backupContents.length,
          offlineSizes: offlineSizes,
          storageUsage: totalStorageUsage,
          formattedStorageUsage: OfflineContentManager.formatStorageSize(
            totalStorageUsage,
          ),
          isListMode: _prefs.getBool(_keyIsListMode) ?? false,
        ),
      );

      logInfo('Found ${backupContents.length} backup content items');
    } catch (e, stackTrace) {
      if (stale()) return;
      handleError(e, stackTrace, 'scan backup content');
      emit(const OfflineSearchError(message: 'failedScanBackup', query: ''));
    }
  }

  Future<List<String>> getSearchHistory() async {
    try {
      return await _userDataRepository.getSearchHistory(limit: 10);
    } catch (e) {
      logInfo('Error getting search history: $e');
      return [];
    }
  }

  Future<void> deleteSearchHistory(String query) async {
    try {
      await _userDataRepository.deleteSearchHistory(query);
    } catch (e) {
      logInfo('Error deleting search history: $e');
    }
  }

  Future<void> deleteOfflineContent(String contentId) async {
    try {
      logInfo('Deleting offline content: $contentId');

      final deleted = await _offlineContentManager.deleteOfflineContent(
        contentId,
      );
      if (!deleted) {
        throw StateError('Offline content not found: $contentId');
      }
      _forgetSizeBytes(contentId);

      if (state is OfflineSearchLoaded) {
        final query = (state as OfflineSearchLoaded).query;
        if (query.isNotEmpty) {
          await searchOfflineContent(query);
        } else {
          await getAllOfflineContent();
        }
      } else {
        await getAllOfflineContent();
      }

      logInfo('Deleted content $contentId');
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'delete offline content');
      rethrow;
    }
  }

  Future<void> bulkDeleteOfflineContent(List<String> contentIds) async {
    try {
      for (final id in contentIds) {
        final deleted = await _offlineContentManager.deleteOfflineContent(id);
        if (deleted) _forgetSizeBytes(id);
      }
      if (state is OfflineSearchLoaded) {
        final query = (state as OfflineSearchLoaded).query;
        if (query.isNotEmpty) {
          await searchOfflineContent(query);
        } else {
          await getAllOfflineContent();
        }
      } else {
        await getAllOfflineContent();
      }
      logInfo('Bulk deleted ${contentIds.length} contents');
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'bulk delete offline content');
    }
  }

  /// Distinct, sorted source buckets from fetched rows. Empty/blank ids
  /// are dropped; callers pass unfiltered rows so the buckets reflect the
  /// whole store rather than the active filter.
  List<String> _distinctBucketIds(Iterable<String?> sourceIds) {
    final ids = <String>{};
    for (final id in sourceIds) {
      final normalized = (id ?? '').trim();
      if (normalized.isNotEmpty) ids.add(normalized);
    }
    return ids.toList()..sort();
  }

  /// Begins a fresh (non-paginated) load. When a loaded snapshot already
  /// exists, its payload (source buckets/counts) is preserved and only
  /// [OfflineSearchLoaded.isRefreshing] is set — otherwise a payload-less
  /// loading state is emitted.
  void _emitRefreshStarted() {
    final current = state;
    if (current is OfflineSearchLoaded) {
      emit(current.copyWith(isRefreshing: true, results: [], totalResults: 0));
    } else {
      emit(const OfflineSearchLoading());
    }
  }

  /// Bounded structured-folder probe (depth 1, at most
  /// [_maxStructuredEntries] entries scanned, no symlink following):
  /// `<base>/video/` direct children only, traversal-guarded with
  /// `isWithin` on normalized paths. Metadata-aware: a sibling
  /// `metadata.json` (≤64KiB) with `media_kind` present and != "video"
  /// vetoes the match; `media_kind == "video"` confirms the kind even
  /// when no playable file is inside the entry bound. Returns the kind
  /// verdict plus the first playable file when found.
  static const int _maxStructuredEntries = 32;
  static const int _maxMetadataBytes = 64 * 1024;

  Future<({bool isVideo, String? file})> _probeStructuredVideo(
    String? downloadPath,
  ) async {
    const notVideo = (isVideo: false, file: null);
    final raw = downloadPath?.trim() ?? '';
    if (raw.isEmpty ||
        raw.toLowerCase().startsWith('content://') ||
        raw.toLowerCase().startsWith('http')) {
      return notVideo;
    }
    try {
      final base = path.normalize(raw);
      if (!await Directory(base).exists()) return notVideo;
      // Canonicalize the entity root first: a symlinked root resolves to
      // its real directory, and every later containment check runs
      // against resolved paths so a symlinked `video/` or
      // `metadata.json` escaping the entity cannot classify or veto.
      final canonicalBase = await Directory(base).resolveSymbolicLinks();
      final videoDirPath = path.join(canonicalBase, 'video');
      if (!path.isWithin(canonicalBase, videoDirPath)) return notVideo;
      final dir = Directory(videoDirPath);
      if (!await dir.exists()) return notVideo;
      final canonicalVideoDir = await dir.resolveSymbolicLinks();
      if (!path.isWithin(canonicalBase, canonicalVideoDir)) {
        return notVideo;
      }

      String? found;
      var scanned = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (++scanned > _maxStructuredEntries) break;
        if (entity is File &&
            OfflineContentManager.isVideoDownloadPath(entity.path)) {
          try {
            final resolved = await entity.resolveSymbolicLinks();
            if (path.isWithin(canonicalVideoDir, resolved)) {
              found = entity.path;
              break;
            }
          } catch (_) {
            // Unresolvable entry: skip it, keep scanning within bound.
          }
        }
      }

      var metadataSaysVideo = false;
      final metadata = File(path.join(canonicalBase, 'metadata.json'));
      var metadataContained = false;
      if (await metadata.exists()) {
        try {
          final resolvedMeta = await metadata.resolveSymbolicLinks();
          metadataContained = path.isWithin(canonicalBase, resolvedMeta);
        } catch (_) {
          metadataContained = false;
        }
      }
      if (metadataContained) {
        final stat = await metadata.stat();
        if (stat.size <= _maxMetadataBytes) {
          try {
            final decoded = jsonDecode(await metadata.readAsString());
            if (decoded is Map && decoded['media_kind'] != null) {
              if (decoded['media_kind'] != 'video') return notVideo;
              metadataSaysVideo = true;
            }
          } catch (_) {
            // Unparseable metadata does not veto a real video file.
          }
        }
      }
      return (isVideo: found != null || metadataSaysVideo, file: found);
    } catch (_) {
      // Best effort: a missing/unreadable leaf means "not structured".
      return notVideo;
    }
  }

  /// Enriches a window of lightweight groups starting at [startIndex]:
  /// resolves covers (file I/O) and reader positions (DB) for up to
  /// [targetCount] displayable groups under [mediaScope]. Comic items
  /// without a first image are skipped; video items are always kept
  /// (cover fallback chain in the body). The window tops up from later
  /// groups. Returns enriched groups plus input groups consumed.
  Future<({List<ContentGroup> groups, int consumed})> _enrichGroupWindow(
    List<ContentGroup> allGroups,
    int startIndex,
    int targetCount, {
    required String? Function(String sourceId, String contentId) downloadPathOf,
    OfflineMediaScope mediaScope = OfflineMediaScope.all,
    bool Function()? isStale,
  }) async {
    bool stale() => isClosed || (isStale?.call() ?? false);
    final visible = <ContentGroup>[];
    var cursor = startIndex.clamp(0, allGroups.length);
    while (visible.length < targetCount && cursor < allGroups.length) {
      if (stale()) break;
      final light = allGroups[cursor];
      cursor++;
      final enrichedItems = <Content>[];
      for (final item in light.items) {
        if (stale()) break;
        final itemPath = downloadPathOf(item.sourceId, item.id);
        var isVideo = _isVideoRow(item.id, item.sourceId, itemPath);
        var playablePath = item.imageUrls.isNotEmpty
            ? item.imageUrls.first
            : itemPath;
        // Structured-folder classification runs for every item whose
        // row signals do not already prove a playable file — never
        // skipped just because a first image happens to exist, and
        // also used to resolve the playable file when a video-classified
        // row stores its entity directory instead of the file.
        final needsProbe =
            !isVideo ||
            playablePath == null ||
            !OfflineContentManager.isVideoDownloadPath(playablePath);
        if (needsProbe) {
          final probed = await _probeStructuredVideo(itemPath);
          // Guard before ANY shared mutation: a superseded load must
          // not leak its classification into the newer load's caches.
          if (stale()) break;
          if (probed.isVideo) {
            isVideo = true;
            _videoContentIds.add(_rowKey(item.sourceId, item.id));
            if (probed.file != null) playablePath = probed.file;
          }
        }
        // Scope gate before cover resolution: out-of-scope rows never
        // pay for first-image scans (incl. directory fallbacks) whose
        // results would be discarded.
        if (!_matchesScope(isVideo, mediaScope)) continue;
        final cover = await _offlineContentManager.getOfflineFirstImagePath(
          item.id,
          downloadPath: itemPath,
        );
        if (stale()) break;
        if (isVideo) {
          // Videos have no manga first page: keep the item with the best
          // available cover instead of dropping it (the original bug).
          final resolvedCover =
              cover ??
              await _offlineContentManager.getOfflineVideoThumbnailPath(
                item.id,
                downloadPath: itemPath,
              ) ??
              (item.coverUrl.trim().isNotEmpty ? item.coverUrl : '');
          enrichedItems.add(
            item.copyWith(
              coverUrl: resolvedCover,
              imageUrls: [
                if (playablePath != null && playablePath.isNotEmpty)
                  playablePath,
              ],
            ),
          );
        } else {
          if (cover == null) continue;
          enrichedItems.add(item.copyWith(coverUrl: cover));
        }
      }
      if (enrichedItems.isEmpty) continue;
      final enriched = await _groupContent(
        enrichedItems,
        itemSizes: _sizeBytesByContentId,
      );
      // A mixed-kind group re-splits by kind after scope filtering; keep
      // every resulting subgroup (same window slot).
      visible.addAll(enriched);
    }
    return (groups: visible, consumed: cursor - startIndex);
  }

  // Groups a flat list of Content into ContentGroup based on sourceId + baseTitle.
  // Reader positions are per-item DB reads — pass [includeReaderPositions]
  // false for the cheap full-library grouping pass, true when enriching the
  // visible window only.
  Future<List<ContentGroup>> _groupContent(
    List<Content> flatItems, {
    Map<String, int> itemSizes = const {},
    bool includeReaderPositions = true,
  }) async {
    final Map<String, List<Content>> groupedMap = {};
    for (final item in flatItems) {
      final baseTitle = TitleParserUtils.getBaseTitle(item.title);
      final groupKey = '${item.sourceId}:::$baseTitle';
      groupedMap.putIfAbsent(groupKey, () => []).add(item);
    }

    dynamic readerPosRepo;
    if (includeReaderPositions) {
      try {
        readerPosRepo = getIt<ReaderRepository>();
      } catch (_) {}
    }

    final List<ContentGroup> groups = [];
    for (final entry in groupedMap.entries) {
      final items = ContentGroup.dedupeItems(entry.value);
      if (items.isEmpty) continue;

      final baseTitle = TitleParserUtils.getBaseTitle(items.first.title);
      final totalSize = items.fold<int>(
        0,
        (sum, item) => sum + (itemSizes[_rowKey(item.sourceId, item.id)] ?? 0),
      );
      final groupItemSizes = {
        for (final item in items)
          _rowKey(item.sourceId, item.id):
              itemSizes[_rowKey(item.sourceId, item.id)] ?? 0,
      };
      double maxProgress = 0.0;
      bool isRead = false;
      bool isReading = false;

      if (includeReaderPositions) {
        for (final item in items) {
          try {
            if (readerPosRepo != null) {
              final position = await readerPosRepo.getReaderPosition(item.id);
              if (position != null && position.totalPages > 0) {
                final double progress =
                    position.currentPage / position.totalPages;
                if (progress > maxProgress) maxProgress = progress;
                if (position.currentPage >= position.totalPages - 1) {
                  isRead = true;
                } else if (position.currentPage > 1) {
                  isReading = true;
                }
              }
            }
          } catch (e) {
            logInfo('Error getting reader position for ${item.id}: $e');
          }
        }
      }

      groups.add(
        ContentGroup(
          baseTitle: baseTitle,
          items: items,
          totalSize: totalSize,
          itemSizes: groupItemSizes,
          readProgress: maxProgress > 1.0 ? 1.0 : maxProgress,
          isRead: isRead,
          isReading: isReading,
        ),
      );
    }
    return groups;
  }
}
