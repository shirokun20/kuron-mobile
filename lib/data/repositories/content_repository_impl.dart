import 'dart:async';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/models/content_model.dart';

import '../../core/config/remote_config_service.dart';
import '../../domain/entities/entities.dart';
import '../../domain/repositories/content_repository.dart';
import '../../domain/usecases/base_usecase.dart' hide NetworkException;
import '../../domain/value_objects/value_objects.dart';
import '../datasources/remote/remote_data_source.dart';
import '../../core/services/cache/cache_manager.dart' as multi_cache;
import '../models/tag_model.dart';
import '../../core/services/anomaly/anomaly_store.dart';
import '../../core/services/error_log/error_log.dart';
import '../../core/services/detail_cache_service.dart';
import '../datasources/remote/exceptions.dart';
import '../../core/services/request_deduplication_service.dart';

import 'package:kuron_core/kuron_core.dart' as core;
import 'package:kuron_generic/kuron_generic.dart';

// Implementation of ContentRepository with caching strategy and offline-first architecture
class ContentRepositoryImpl implements ContentRepository {
  ContentRepositoryImpl({
    required this.contentSourceRegistry,
    required this.remoteConfigService,
    required this.remoteDataSource, // Keep for legacy tag ops for now
    required this.detailCacheService,
    required this.requestDeduplicationService,
    required this.contentCacheManager,
    required this.tagCacheManager,
    Logger? logger,
    AnomalyStore? anomalyStore,
    SourceHealthTracker? healthTracker,
    this._isSourceDisabled,
  }) : _logger = logger ?? Logger(),
       _anomalyStore = anomalyStore ?? AnomalyStore.instance,
       _healthTracker = healthTracker ?? SourceHealthTracker.instance;

  final core.ContentSourceRegistry contentSourceRegistry;
  final RemoteConfigService remoteConfigService;
  final RemoteDataSource remoteDataSource;
  final DetailCacheService detailCacheService;
  final RequestDeduplicationService requestDeduplicationService;
  final multi_cache.CacheManager<Map<String, dynamic>> contentCacheManager;
  final multi_cache.CacheManager<List<Tag>> tagCacheManager;
  final Logger _logger;
  final AnomalyStore _anomalyStore;
  final SourceHealthTracker _healthTracker;
  final bool Function(String sourceId)? _isSourceDisabled;

  static const Duration cacheExpiration = Duration(hours: 6);
  static const int defaultPageSize = 20;

  /// Runs a source fetch, converting Dio cancellation into the domain-level
  /// [OperationCancelledException] so it propagates through usecases to the
  /// bloc instead of being recorded as an error or wrapped in `Network`.
  Future<T> _guardCancel<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        // Preserve the cancellation reason (e.g. `webview_dom_user_cancelled`
        // from the interactive reader fallback) so blocs can tell an
        // explicit user Back apart from a superseded fetch. Plain token
        // cancels keep the default message.
        throw OperationCancelledException(
          e.error?.toString() ?? e.message ?? 'Operation cancelled by caller',
        );
      }
      rethrow;
    }
  }

  /// Bridges an [OnCancelRegister] hook to a Dio token owned by the
  /// repository (used for the request-deduplication waiter). Delegates to
  /// the single shared [bridgeOnCancel] helper so the repository and the
  /// source adapter build tokens from the same code path — invoking the
  /// hook cancels both. Null when no hook is registered.
  CancelToken? _bridgeOnCancel(core.OnCancelRegister? onCancel) =>
      bridgeOnCancel(onCancel);

  core.ContentSource get _activeSource {
    final source = contentSourceRegistry.currentSource;
    if (source == null) {
      throw Exception('No active content source found');
    }
    return source;
  }

  @override
  Future<ContentListResult> getContentList({
    int page = 1,
    SortOption sortBy = SortOption.newest,
    core.OnCancelRegister? onCancel,
  }) async {
    try {
      _logger.i('Getting content list - page: $page, sort: $sortBy');

      try {
        // Map SortOption
        core.SortOption coreSort = core.SortOption.newest;
        if (sortBy == SortOption.popular) coreSort = core.SortOption.popular;
        if (sortBy == SortOption.popularWeek) {
          coreSort = core.SortOption.popularWeek;
        }
        if (sortBy == SortOption.popularToday) {
          coreSort = core.SortOption.popularToday;
        }
        if (sortBy == SortOption.rating) coreSort = core.SortOption.rating;

        final coreResult = await _guardCancel(
          () => _activeSource.getList(
            page: page,
            sort: coreSort,
            onCancel: onCancel,
          ),
        );

        // Cache individual content items
        final entities = coreResult.contents.map(_mapToAppContent).toList();

        final activeSourceId = _activeSource.id;
        for (final content in entities) {
          final itemSourceId = content.sourceId.isNotEmpty
              ? content.sourceId
              : activeSourceId;
          final cacheKey = _homeCacheKey(itemSourceId, content.id);
          // Convert to ContentModel and then to JSON Map (including tags)
          final model = ContentModel.fromEntity(content);
          await contentCacheManager.set(cacheKey, model.toJson());
        }

        _logger.i(
          'Fetched and cached ${entities.length} contents from ${_activeSource.id}',
        );

        if (entities.isNotEmpty) {
          _markSourceHealthy(_activeSource.id, 'list');
          await _anomalyStore.resetFeature(_activeSource.id, 'home-empty');
        } else if (page == 1) {
          await _detectHomeEmpty(_activeSource.id);
        }

        return _mapToAppContentListResult(coreResult);
      } catch (e) {
        _logger.w('Failed to fetch from source: $e');
        if (e is! OperationCancelledException) {
          _recordError(
            sourceId: _sourceIdFor(null),
            feature: 'getContentList',
            error: e,
          );
        }
        rethrow;
      }
    } catch (e, stackTrace) {
      // Same error as the inner catch above — recorded once there.
      _logger.e('Failed to get content list', error: e, stackTrace: stackTrace);
      rethrow;
    }
  }

  /// Home page 1 came back empty. Recorded only when another feature
  /// already proved this source alive this session (detail/reader OK):
  /// an empty homepage on a live source is config drift, while empty
  /// home + everything failing is a network outage (correctly silent).
  /// Page > 1 is excluded — reaching a catalog's end is legitimate.
  Future<void> _detectHomeEmpty(String sourceId) async {
    try {
      if (!_healthTracker.isHealthy(sourceId)) return;
      await _anomalyStore.recordEvent(
        sourceId: sourceId,
        feature: 'home-empty',
        kind: 'empty',
        configVersion: _configVersionOf(sourceId),
      );
    } catch (e) {
      _logger.w('Home-empty detector failed: $e');
    }
  }

  String _encodeCacheKeyPart(String value) => Uri.encodeComponent(value);

  String _detailDedupKey(String sourceId, String contentId) =>
      'content_detail:${_encodeCacheKeyPart(sourceId)}:${_encodeCacheKeyPart(contentId)}';

  String _detailCacheKey(String sourceId, String contentId) =>
      'detail:${_encodeCacheKeyPart(sourceId)}:${_encodeCacheKeyPart(contentId)}';

  String _homeCacheKey(String sourceId, String contentId) =>
      'home:${_encodeCacheKeyPart(sourceId)}:${_encodeCacheKeyPart(contentId)}';

  @override
  Future<Content> getContentDetail(
    ContentId contentId, {
    String? sourceId,
    core.OnCancelRegister? onCancel,
  }) async {
    final normalizedSourceId = (sourceId != null && sourceId.trim().isNotEmpty)
        ? sourceId.trim()
        : null;
    final requestedSource = normalizedSourceId != null
        ? contentSourceRegistry.getSource(normalizedSourceId)
        : _activeSource;

    if (requestedSource == null) {
      final missingError = Exception(
        'Source not found for ID: $normalizedSourceId',
      );
      _recordError(
        sourceId: _sourceIdFor(normalizedSourceId),
        feature: 'getContentDetail',
        error: missingError,
      );
      _logger.w('Failed to fetch detail from source: $missingError');
      throw NetworkException('Failed to fetch content detail: $missingError');
    }

    final effectiveSourceId = requestedSource.id;
    final requestKey = _detailDedupKey(effectiveSourceId, contentId.value);
    final cacheKey = _detailCacheKey(effectiveSourceId, contentId.value);
    final detailTimeout = requestedSource is GenericHttpSource
        ? requestedSource.detailTimeout
        : null;

    return requestDeduplicationService.deduplicate(
      requestKey,
      (CancelToken sharedToken) async {
        try {
          _logger.i('Getting content detail for ID: ${contentId.value}');

          final multiLayerCached = await contentCacheManager.get(cacheKey);

          if (multiLayerCached != null) {
            try {
              final cachedModel = ContentModel.fromJson(multiLayerCached);
              if (cachedModel.sourceId == effectiveSourceId &&
                  cachedModel.imageUrls.isNotEmpty &&
                  !_shouldBypassDetailCache(
                    cachedModel.toEntity(),
                    requestedSourceId: effectiveSourceId,
                  )) {
                return cachedModel.toEntity();
              }
              _logger.i(
                'Bypassing multi-layer detail cache for ${contentId.value} '
                '(source=${cachedModel.sourceId}) to refresh expiring image URLs',
              );
            } catch (e) {
              _logger.w('Failed to parse cached content for $contentId: $e');
              // Proceed to fallback
            }
          }

          final legacyCached = await detailCacheService.getCachedDetail(
            contentId.value,
            sourceId: effectiveSourceId,
          );
          if (legacyCached != null) {
            if (legacyCached.sourceId == effectiveSourceId &&
                legacyCached.imageUrls.isNotEmpty &&
                !_shouldBypassDetailCache(
                  legacyCached,
                  requestedSourceId: effectiveSourceId,
                )) {
              await contentCacheManager.set(
                cacheKey,
                ContentModel.fromEntity(legacyCached).toJson(),
              );
              return legacyCached;
            }
            _logger.i(
              'Bypassing legacy detail cache for ${contentId.value} '
              '(source=${legacyCached.sourceId}) to refresh expiring image URLs',
            );
          }

          _logger.d('Cache MISS for content detail: ${contentId.value}');
          if (_isSourceDisabled?.call(requestedSource.id) ?? false) {
            throw Exception('Source is disabled: ${requestedSource.id}');
          }
          try {
            // Transport cancellation follows the shared dedup token
            // (cancelled on timeout or when the last waiter leaves),
            // never an individual waiter's token: one superseded
            // waiter must not abort the shared fetch under its peers,
            // and the dedup deadline must be able to stop transport.
            final coreContent = await _guardCancel(
              () => requestedSource.getDetail(
                contentId.value,
                onCancel: (abort) {
                  if (sharedToken.isCancelled) {
                    abort();
                  } else {
                    sharedToken.whenCancel.then((_) => abort());
                  }
                },
              ),
            );
            final entity = _mapToAppContent(coreContent);

            await _detectDetailParse(
              sourceId: requestedSource.id,
              entity: entity,
            );

            await Future.wait([
              contentCacheManager.set(
                cacheKey,
                ContentModel.fromEntity(entity).toJson(),
              ),
              detailCacheService.cacheDetail(entity),
            ]);

            return entity;
          } on OperationCancelledException {
            rethrow;
          } catch (e) {
            _recordError(
              sourceId: _sourceIdFor(effectiveSourceId),
              feature: 'getContentDetail',
              error: e,
            );
            if (e is core.LoginRequiredException) {
              rethrow;
            }
            _logger.w('Failed to fetch detail from source: $e');
            throw NetworkException('Failed to fetch content detail: $e');
          }
        } on OperationCancelledException {
          // Caller superseded this fetch: propagate, never record or wrap.
          rethrow;
        } catch (e, stackTrace) {
          // Already recorded by the inner catch — no duplicate row.
          _logger.e(
            'Failed to get content detail',
            error: e,
            stackTrace: stackTrace,
          );
          rethrow;
        }
      },
      timeout: detailTimeout,
      cancelToken: _bridgeOnCancel(onCancel),
    );
  }

  @override
  Future<ContentListResult> searchContent(
    SearchFilter filter, {
    core.OnCancelRegister? onCancel,
  }) async {
    try {
      _logger.i('Searching content with filter: ${filter.query}');
      try {
        // Capture the target before any await (browseRail precedent):
        // explicitSourceId dispatches to the owning source even when the
        // ambient active source changed since navigation.
        final explicitId = filter.explicitSourceId?.trim();
        final explicitSource = (explicitId != null && explicitId.isNotEmpty)
            ? contentSourceRegistry.getSource(explicitId)
            : null;
        final target = explicitSource ?? _activeSource;
        final coreFilter = _mapToCoreSearchFilter(filter);
        final coreResult = await _guardCancel(
          () => target.search(coreFilter, onCancel: onCancel),
        );

        if (coreResult.contents.isNotEmpty) {
          _markSourceHealthy(target.id, 'search');
        }

        return _mapToAppContentListResult(coreResult);
      } on OperationCancelledException {
        rethrow;
      } catch (e) {
        _logger.w('Search failed: $e');
        _recordError(sourceId: _sourceIdFor(null), feature: 'search', error: e);
        rethrow;
      }
    } catch (e, stackTrace) {
      // Same error as the inner catch above — recorded once there.
      _logger.e('Failed to search content', error: e, stackTrace: stackTrace);
      rethrow;
    }
  }

  @override
  Future<ContentListResult> getPopularContent({
    PopularTimeframe timeframe = PopularTimeframe.allTime,
    int page = 1,
    core.OnCancelRegister? onCancel,
  }) async {
    try {
      core.PopularTimeframe coreTimeframe = core.PopularTimeframe.allTime;
      if (timeframe == PopularTimeframe.today) {
        coreTimeframe = core.PopularTimeframe.today;
      }
      if (timeframe == PopularTimeframe.week) {
        coreTimeframe = core.PopularTimeframe.week;
      }

      final coreResult = await _guardCancel(
        () => _activeSource.getPopular(
          timeframe: coreTimeframe,
          page: page,
          onCancel: onCancel,
        ),
      );

      return _mapToAppContentListResult(coreResult);
    } on OperationCancelledException {
      rethrow;
    } catch (e) {
      _logger.w('Failed to fetch popular content from source: $e');
      _recordError(
        sourceId: _sourceIdFor(null),
        feature: 'getPopularContent',
        error: e,
      );
      rethrow;
    }
  }

  @override
  Future<ContentListResult> getContentByTag({
    required Tag tag,
    int page = 1,
    SortOption sortBy = SortOption.newest,
    core.OnCancelRegister? onCancel,
  }) async {
    try {
      _logger.i('Getting content by tag: ${tag.name}, page: $page');

      // Map tag type to the appropriate filter category
      final List<FilterItem> tags = [];
      final List<FilterItem> artists = [];
      final List<FilterItem> characters = [];
      final List<FilterItem> parodies = [];
      final List<FilterItem> groups = [];

      // The href slug is the exact archive key the site publishes
      // (`/manga-author/hanse/`), so it wins over re-slugifying the display
      // name. Only then fall back to the name. #69.
      final slug = tag.slug?.trim();
      final rawValue = (slug != null && slug.isNotEmpty) ? slug : tag.name;

      // We pass the raw slug as well using a special prefix so the scraper knows the exact type if it needs it.
      // E.g. 'artist:', 'magazine:'
      final mappedItem = FilterItem.include(
        '${tag.type}:$rawValue',
        tagType: tag.type,
        tagName: tag.name,
        tagSlug: rawValue == tag.name ? null : rawValue,
      );

      // `author` has no dedicated bucket in the app filter; it rides the
      // artist channel but must keep its own type so the scraper picks
      // `authorSearch` instead of `artistSearch`.
      switch (tag.type) {
        case TagType.artist:
        case 'author':
          artists.add(mappedItem);
          break;
        case TagType.character:
          characters.add(mappedItem);
          break;
        case TagType.parody:
          parodies.add(mappedItem);
          break;
        case TagType.group:
          groups.add(mappedItem);
          break;
        case 'magazine':
          // Put magazine in tags but with a prefix
          tags.add(mappedItem);
          break;
        default:
          // Keep the `type:value` prefix (e.g. `tag:sparkle`) so the
          // generic scraper can route via `tagSearch`/`genreSearch`
          // instead of degrading to an untyped text query.
          tags.add(mappedItem);
      }

      final filter = SearchFilter(
        tags: tags,
        artists: artists,
        characters: characters,
        parodies: parodies,
        groups: groups,
        page: page,
        sortBy: sortBy,
      );

      final result = await searchContent(filter, onCancel: onCancel);
      await _detectTagListEmpty(tag: tag, result: result);
      return result;
    } on OperationCancelledException {
      // searchContent propagates cancellation unchanged; don't log it.
      rethrow;
    } catch (e, stackTrace) {
      // searchContent (called above) already recorded this error.
      _logger.e(
        'Failed to get content by tag',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<ContentListResult> browseRailForSource({
    required String sourceId,
    required String patternKey,
    Map<String, dynamic> params = const {},
    int page = 1,
    core.OnCancelRegister? onCancel,
  }) async {
    final normalizedSourceId = sourceId.trim();
    if (normalizedSourceId.isEmpty) {
      throw ArgumentError.value(sourceId, 'sourceId', 'must not be blank');
    }
    final trimmedPatternKey = patternKey.trim();
    if (trimmedPatternKey.isEmpty) {
      throw ArgumentError.value(patternKey, 'patternKey', 'must not be blank');
    }

    // Capture everything mutable BEFORE the first await: the resolved
    // source instance, its id, and the installed config version. Nothing
    // below may read `_activeSource` or the registry's current source, so
    // concurrent rail fetches for different sources cannot be misattributed
    // when the user switches sources mid-flight.
    final target = contentSourceRegistry.getSource(normalizedSourceId);
    if (target == null) {
      final missingError = Exception(
        'Source not found for ID: $normalizedSourceId',
      );
      _recordError(
        sourceId: normalizedSourceId,
        feature: 'browseRail',
        error: missingError,
      );
      throw NetworkException('Failed to fetch rail: $missingError');
    }
    final capturedSourceId = target.id;
    final capturedVersion = _configVersionOf(capturedSourceId);
    final safePage = page < 1 ? 1 : page;
    final filter = SearchFilter(
      query: _buildRailRawQuery(patternKey: trimmedPatternKey, params: params),
      page: safePage,
    );

    try {
      _logger.i(
        'Browsing rail "$trimmedPatternKey" for $capturedSourceId '
        '(page $safePage, config $capturedVersion)',
      );
      final coreFilter = _mapToCoreSearchFilter(filter);
      final coreResult = await _guardCancel(
        () => target.search(coreFilter, onCancel: onCancel),
      );

      if (coreResult.contents.isNotEmpty) {
        _markSourceHealthy(capturedSourceId, 'browseRail');
      }
      return _mapToAppContentListResult(coreResult);
    } on OperationCancelledException {
      rethrow;
    } catch (e) {
      _logger.w('Rail fetch failed ($capturedSourceId): $e');
      _recordError(sourceId: capturedSourceId, feature: 'browseRail', error: e);
      rethrow;
    }
  }

  /// Builds the `raw:` query driving one rail fetch. Scraper rails address
  /// their route via the `patternKey` override understood by `_searchRaw`;
  /// `adapter:<capability>` rails target adapter catalogs, where the
  /// capability selects the adapter sort unless `params` sets `sort`.
  /// Same encoding as the dynamic form UI (`Uri.encodeComponent` pairs
  /// joined by `&`, repeated keys for lists).
  String _buildRailRawQuery({
    required String patternKey,
    required Map<String, dynamic> params,
  }) {
    final parts = <String>[];
    var skipSortCapability = false;

    const adapterPrefix = 'adapter:';
    if (patternKey.toLowerCase().startsWith(adapterPrefix)) {
      final capability = patternKey.substring(adapterPrefix.length).trim();
      for (final entry in params.entries) {
        if (entry.key.trim().toLowerCase() == 'sort') {
          skipSortCapability = true;
          break;
        }
      }
      if (capability.isNotEmpty && !skipSortCapability) {
        parts.add('sort=${Uri.encodeComponent(capability)}');
      }
    } else {
      parts.add('patternKey=${Uri.encodeComponent(patternKey)}');
    }

    for (final entry in params.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      final value = entry.value;
      if (value is String) {
        final v = value.trim();
        if (v.isEmpty) continue;
        parts.add('${Uri.encodeComponent(key)}=${Uri.encodeComponent(v)}');
      } else if (value is List) {
        for (final item in value) {
          if (item is String) {
            final v = item.trim();
            if (v.isEmpty) continue;
            parts.add('${Uri.encodeComponent(key)}=${Uri.encodeComponent(v)}');
          }
        }
      }
    }
    return 'raw:${parts.join('&')}';
  }

  @override
  Future<List<Content>> getRelatedContent({
    required ContentId contentId,
    int limit = 10,
    String? sourceId,
    core.OnCancelRegister? onCancel,
  }) async {
    try {
      _logger.i(
        'Getting related content for: ${contentId.value} (source: $sourceId)',
      );
      // Route to the owning source when known — ids are meaningless on any
      // other source. Falls back to the active source for legacy callers.
      final source = sourceId != null
          ? contentSourceRegistry.getSource(sourceId)
          : null;
      final target = source ?? _activeSource;
      try {
        final coreRelated = await _guardCancel(
          () => target.getRelated(contentId.value, onCancel: onCancel),
        );
        if (coreRelated.isNotEmpty) {
          return coreRelated.take(limit).map(_mapToAppContent).toList();
        }
      } on OperationCancelledException {
        rethrow;
      } catch (e) {
        _logger.w('Related content failed: $e');
        _recordError(
          sourceId: _sourceIdFor(sourceId),
          feature: 'getRelatedContent',
          error: e,
        );
      }
      return [];
    } on OperationCancelledException {
      rethrow;
    } catch (e, stackTrace) {
      // Same error as the inner catch above — recorded once there.
      _logger.e(
        'Failed to get related content',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<List<Content>> getRandomGalleries({
    String? sourceId,
    int count = 1,
  }) async {
    try {
      _logger.i(
        'Getting random galleries (sourceId: $sourceId, count: $count)',
      );
      final source = sourceId != null
          ? contentSourceRegistry.getSource(sourceId)
          : _activeSource;

      if (source == null) {
        _logger.w('Source not found: $sourceId');
        return [];
      }

      final coreRandom = await source.getRandom(count: count);
      return coreRandom.map(_mapToAppContent).toList();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get random galleries',
        error: e,
        stackTrace: stackTrace,
      );
      _recordError(
        sourceId: _sourceIdFor(sourceId),
        feature: 'getRandomGalleries',
        error: e,
      );
      return [];
    }
  }

  @override
  Future<List<Tag>> getAllTags({
    String? type,
    TagSortOption sortBy = TagSortOption.count,
  }) async {
    try {
      // Generate cache key based on type and sort
      final cacheKey = 'tags_${type ?? 'all'}_${sortBy.name}';

      // Try cache first
      final cached = await tagCacheManager.get(cacheKey);
      if (cached != null) {
        _logger.i('Cache HIT for tags: $cacheKey (${cached.length} tags)');
        return cached;
      }

      // Cache MISS - fetch from remote
      _logger.d('Cache MISS for tags: $cacheKey');
      List<TagModel> remoteTags;
      if (type != null) {
        remoteTags = await remoteDataSource.getTagsByType(type);
      } else {
        remoteTags = await remoteDataSource.getAllTags();
      }

      final entities = remoteTags.map((model) => model.toEntity()).toList();
      _sortTags(entities, sortBy);

      // Cache the sorted result
      await tagCacheManager.set(cacheKey, entities);

      _logger.i('Fetched and cached ${entities.length} tags from remote');
      return entities;
    } catch (e) {
      _logger.w('Failed to fetch tags from remote: $e');
      _recordError(
        sourceId: _sourceIdFor(null),
        feature: 'getAllTags',
        error: e,
      );
      rethrow;
    }
  }

  @override
  Future<bool> verifyContentExists(ContentId contentId) async {
    try {
      await remoteDataSource.getContentDetailViaApi(contentId.value);
      return true;
    } catch (e) {
      // Deliberately not recorded: a missing/unpublished content id is a
      // valid answer, not a real error response.
      _logger.d('Content verification failed: $e');
      return false;
    }
  }

  @override
  Future<ChapterData> getChapterImages(
    ContentId chapterId, {
    String? sourceId,
    core.OnCancelRegister? onCancel,
  }) async {
    try {
      _logger.d(
        'Getting chapter images for: ${chapterId.value}, source: $sourceId',
      );
      final source = sourceId != null
          ? contentSourceRegistry.getSource(sourceId)
          : _activeSource;

      if (source == null) {
        throw Exception('Source not found for ID: $sourceId');
      }

      // Call getChapterImages on whatever source implements it (works for
      // GenericHttpSource, KomiktapSource, CrotpediaSource, or any future source).
      final result = await _guardCancel(
        () => source.getChapterImages(chapterId.value, onCancel: onCancel),
      );
      if (result == null) {
        // Null = source does not support chapter images → NOT an anomaly.
        _logger.w(
          'Source ${source.displayName} does not support chapter images',
        );
        return const ChapterData(images: []);
      }

      await _detectReaderEmpty(
        sourceId: source.id,
        chapterId: chapterId.value,
        result: result,
      );
      return result;
    } on OperationCancelledException {
      // Superseded by a newer fetch: propagate, never record or mask.
      rethrow;
    } catch (e) {
      _logger.e('Failed to get chapter images: $e');
      _recordError(
        sourceId: _sourceIdFor(sourceId),
        feature: 'getChapterImages',
        error: e,
      );
      return const ChapterData(images: []);
    }
  }

  @override
  Future<List<Chapter>> getContentChapters(
    ContentId contentId, {
    String? sourceId,
    String? language,
    List<String>? languages,
    String? scanGroup,
    int? page,
    int? offset,
    int? limit,
  }) async {
    final source = sourceId != null
        ? contentSourceRegistry.getSource(sourceId)
        : _activeSource;
    if (source == null) {
      return const [];
    }

    return source.getChapters(
      contentId.value,
      language: language,
      languages: languages,
      scanGroup: scanGroup,
      page: page,
      offset: offset,
      limit: limit,
    );
  }

  @override
  Future<List<Comment>> getComments(String contentId) async {
    try {
      _logger.i('Getting comments for: $contentId');
      return await _activeSource.getComments(contentId);
    } catch (e, stackTrace) {
      _logger.e('Failed to get comments', error: e, stackTrace: stackTrace);
      _recordError(
        sourceId: _sourceIdFor(null),
        feature: 'getComments',
        error: e,
      );
      return [];
    }
  }

  // Sort tags based on sort option
  void _sortTags(List<Tag> tags, TagSortOption sortBy) {
    switch (sortBy) {
      case TagSortOption.count:
        tags.sort((a, b) => b.count.compareTo(a.count));
        break;
      case TagSortOption.name:
        tags.sort((a, b) => a.name.compareTo(b.name));
        break;
      case TagSortOption.recent:
        tags.sort((a, b) => b.count.compareTo(a.count));
        break;
    }
  }

  // --- Error-response recording (Grup 5) ---
  //
  // Fire-and-forget: [ErrorLog.record] never throws and never changes the
  // return value of the catch block it sits in. CF/challenge pages, 403
  // WAF, login-walls and valid-empty answers are filtered inside the
  // store, so these hooks only report *candidate* real errors. Failures
  // already owned by the anomaly discriminators never reach here — those
  // paths return normally instead of throwing.

  String _sourceIdFor(String? preferred) {
    try {
      return preferred ?? _activeSource.id;
    } catch (_) {
      return preferred ?? 'unknown';
    }
  }

  int? _statusCodeOf(Object error) {
    if (error is RemoteDataSourceException) {
      final parsed = int.tryParse(error.code ?? '');
      if (parsed != null) return parsed;
    }
    final match = RegExp(r'\b(?:HTTP\s*)?([45]\d{2})\b')
        .firstMatch(error.toString());
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  void _recordError({
    required String sourceId,
    required String feature,
    required Object error,
    String? urlPath,
  }) {
    try {
      unawaited(
        ErrorLog.record(
          sourceId: sourceId,
          feature: feature,
          statusCode: _statusCodeOf(error),
          message: error.toString(),
          urlPath: urlPath,
        ),
      );
    } catch (e) {
      _logger.d('Error-log hook failed: $e');
    }
  }

  // --- Source-anomaly detectors (Grup 1+2) ---
  //
  // Every detector checks [SourceHealthTracker] first: when all features
  // fail it is a network outage, not a config bug — zero records.
  // Detectors never throw and never log errors (error logging is owned
  // by the Grup 5 worker); a storage failure only skips the record.

  void _markSourceHealthy(String sourceId, String feature) {
    try {
      _healthTracker.markSuccess(sourceId, feature);
    } catch (e) {
      _logger.w('Health signal failed: $e');
    }
  }

  String _configVersionOf(String sourceId) {
    try {
      return remoteConfigService.getInstalledVersion(sourceId) ?? 'unknown';
    } catch (_) {
      return 'unknown';
    }
  }

  Future<void> _detectReaderEmpty({
    required String sourceId,
    required String chapterId,
    required ChapterData result,
  }) async {
    try {
      if (result.images.isNotEmpty ||
          result.videoUrls.isNotEmpty ||
          result.isTextChapter) {
        _healthTracker.markSuccess(sourceId, 'reader');
        await _anomalyStore.resetFeature(sourceId, 'reader-empty');
        return;
      }
      // Empty reader candidate. External/unavailable chapters never reach
      // here (DetailCubit routes them to the browser instead of fetching).
      if (!_healthTracker.isHealthy(sourceId)) return;
      await _anomalyStore.recordEvent(
        sourceId: sourceId,
        feature: 'reader-empty',
        kind: 'empty',
        contextJson: {'chapterId': chapterId},
        configVersion: _configVersionOf(sourceId),
      );
    } catch (e) {
      _logger.w('Reader-empty detector failed: $e');
    }
  }

  Future<void> _detectTagListEmpty({
    required Tag tag,
    required ContentListResult result,
  }) async {
    try {
      final sourceId = _activeSource.id;
      if (result.contents.isNotEmpty) {
        _healthTracker.markSuccess(sourceId, 'tag-list');
        await _anomalyStore.resetFeature(sourceId, 'tag-list-empty');
        return;
      }
      if (!_healthTracker.isHealthy(sourceId)) return;
      await _anomalyStore.recordEvent(
        sourceId: sourceId,
        feature: 'tag-list-empty',
        kind: 'empty',
        contextJson: {'tagType': tag.type, 'tagName': tag.name},
        configVersion: _configVersionOf(sourceId),
      );
    } catch (e) {
      _logger.w('Tag-list-empty detector failed: $e');
    }
  }

  Future<void> _detectDetailParse({
    required String sourceId,
    required Content entity,
  }) async {
    try {
      final titleBad = _isInvalidCachedTitle(entity.title);
      if (!titleBad) {
        final chapters = entity.chapters;
        // Non-empty chapter lists are always fine — even when every entry
        // is declared external/unavailable (Keputusan 10: legitimate).
        if (chapters == null ||
            !remoteConfigService.isFeatureEnabled(
              sourceId,
              (f) => f.chapters,
            ) ||
            chapters.isNotEmpty) {
          await _markDetailHealthy(sourceId);
          return;
        }
        // Fresh fetch with zero chapters on a chapter-enabled source
        // falls through to the anomaly candidate below.
      }
      if (!_healthTracker.isHealthy(sourceId)) return;
      await _anomalyStore.recordEvent(
        sourceId: sourceId,
        feature: 'detail-parse',
        kind: 'parse-failed',
        contextJson: {'reason': titleBad ? 'empty-title' : 'empty-chapters'},
        configVersion: _configVersionOf(sourceId),
      );
    } catch (e) {
      _logger.w('Detail-parse detector failed: $e');
    }
  }

  Future<void> _markDetailHealthy(String sourceId) async {
    _healthTracker.markSuccess(sourceId, 'detail');
    await _anomalyStore.resetFeature(sourceId, 'detail-parse');
  }

  // --- Mappers ---

  ContentListResult _mapToAppContentListResult(
    core.ContentListResult coreResult,
  ) {
    return ContentListResult(
      contents: coreResult.contents,
      currentPage: coreResult.currentPage,
      totalPages: coreResult.totalPages,
      totalCount: coreResult.totalCount,
      hasNext: coreResult.hasNext,
      hasPrevious: coreResult.hasPrevious,
    );
  }

  // Return core Content directly (no mapping needed since types are unified)
  Content _mapToAppContent(core.Content coreContent) => coreContent;

  bool _shouldBypassDetailCache(Content content, {String? requestedSourceId}) {
    final source = (requestedSourceId ?? content.sourceId).toLowerCase();
    if (_isInvalidCachedTitle(content.title)) {
      return true;
    }

    if (_isChapterCacheIncomplete(source, content)) {
      return true;
    }

    // Backward-compat cache healing: older nhentai detail cache entries were
    // saved before favorites mapping was fixed, so force refresh when zero.
    if (source == 'nhentai' && content.favorites == 0) {
      return true;
    }

    if (source == 'hentainexus' ||
        source == 'schale-network' ||
        source == 'hdoujin' ||
        source == 'nicomanga') {
      return true;
    }

    if (source == 'hitomi') {
      return true;
    }

    if (content.coverUrl.contains('gold-usergeneratedcontent.net')) {
      return true;
    }

    return content.imageUrls.any(
      (url) => url.contains('gold-usergeneratedcontent.net'),
    );
  }

  bool _isInvalidCachedTitle(String title) {
    final normalized = title.trim().toLowerCase();
    return normalized.isEmpty ||
        normalized == 'unknown' ||
        normalized == 'unknown title';
  }

  bool _isChapterCacheIncomplete(String source, Content content) {
    final hasChapterFeature = remoteConfigService.isFeatureEnabled(
      source,
      (f) => f.chapters,
    );
    if (!hasChapterFeature) {
      return false;
    }

    if (content.chapters == null) {
      return true;
    }

    // Empty chapter lists for chapter-enabled sources are usually stale/bad cache.
    if (content.chapters!.isEmpty) {
      return true;
    }

    return false;
  }

  core.SearchFilter _mapToCoreSearchFilter(SearchFilter appFilter) {
    // Map SortOption
    core.SortOption coreSort = core.SortOption.newest;
    if (appFilter.sortBy == SortOption.popular) {
      coreSort = core.SortOption.popular;
    }
    if (appFilter.sortBy == SortOption.popularWeek) {
      coreSort = core.SortOption.popularWeek;
    }
    if (appFilter.sortBy == SortOption.popularToday) {
      coreSort = core.SortOption.popularToday;
    }
    if (appFilter.sortBy == SortOption.rating) {
      coreSort = core.SortOption.rating;
    }

    // Convert FilterItems to core.FilterItem
    final includeTags = <core.FilterItem>[];
    final excludeTags = <core.FilterItem>[];

    void process(List<FilterItem> items, String type) {
      for (final item in items) {
        // Preserve explicit item.tagType (e.g. `author` vs `artist`, `genre` vs
        // `tag`) so the scraper routes to authorSearch/genreSearch/tagSearch.
        final explicitType = item.tagType?.trim();
        final resolvedType = (explicitType != null && explicitType.isNotEmpty)
            ? explicitType
            : type;
        final coreItem = core.FilterItem(
          id: 0, // App doesn't store ID for filter items
          name: item.value,
          type: resolvedType,
          isExcluded: item.isExcluded,
        );
        if (item.isExcluded) {
          excludeTags.add(coreItem);
        } else {
          includeTags.add(coreItem);
        }
      }
    }

    process(appFilter.tags, 'tag');
    process(appFilter.artists, 'artist');
    process(appFilter.characters, 'character');
    process(appFilter.parodies, 'parody');
    process(appFilter.groups, 'group');

    // Config-driven genre-route support:
    // Convert `<genrePrefix><slug>` query into includeTags so generic scraper
    // can use `genreSearch` URL pattern from source config.
    var mappedQuery = appFilter.query ?? '';
    final explicitId = appFilter.explicitSourceId?.trim();
    final activeSourceId =
        (explicitId != null &&
            explicitId.isNotEmpty &&
            contentSourceRegistry.hasSource(explicitId))
        ? explicitId
        : contentSourceRegistry.currentSource?.id;
    final rawConfig = activeSourceId == null
        ? null
        : remoteConfigService.getRawConfig(activeSourceId);
    final navigation = rawConfig?['navigation'];
    final genrePrefix = navigation is Map<String, dynamic>
        ? (navigation['genreQueryPrefix'] as String? ?? 'genre:')
        : 'genre:';
    final genreTagType = navigation is Map<String, dynamic>
        ? (navigation['genreTagType'] as String? ?? 'genre')
        : 'genre';

    final urlPatterns =
        (rawConfig?['scraper'] as Map<String, dynamic>?)?['urlPatterns']
            as Map<String, dynamic>?;
    bool preservesRawTag(String patternKey) {
      final pattern = urlPatterns?[patternKey];
      final rawTransform = pattern is Map ? pattern['tagTransform'] : null;
      final transform = rawTransform is String ? rawTransform.trim() : '';
      if (transform == 'urlEncode' || transform == 'base64') return true;
      // Exact-case taxonomy configs (`preserveCase` detail field or REST
      // endpoint) key the taxonomy endpoint on the verbatim display name.
      if (patternKey != 'genreSearch' && patternKey != 'tagSearch') {
        return false;
      }
      final selectors = (rawConfig?['scraper'] as Map?)?['selectors'];
      if (selectors is Map) {
        final fields = (selectors['detail'] as Map?)?['fields'];
        if (fields is Map) {
          for (final field in fields.values) {
            if (field is Map && field['preserveCase'] == true) return true;
          }
        }
      }
      // Any taxonomy endpoint declaring preserveCase marks the source
      // exact-case (mirrors resolver + ContentByTagScreen semantics).
      final endpoints =
          (rawConfig?['api'] as Map?)?['endpoints'] as Map? ?? const {};
      for (final key in const ['genreSearch', 'tagSearch']) {
        final endpoint = endpoints[key];
        if (endpoint is Map && endpoint['preserveCase'] == true) return true;
      }
      return false;
    }

    if (mappedQuery.startsWith(genrePrefix)) {
      final rawSlug = mappedQuery.substring(genrePrefix.length).trim();
      final normalizedSlug = preservesRawTag('genreSearch')
          ? rawSlug
          : rawSlug
                .toLowerCase()
                .replaceAll(RegExp(r'\s+'), '-')
                .replaceAll(RegExp(r'^-|-$'), '');

      if (normalizedSlug.isNotEmpty) {
        includeTags.add(
          core.FilterItem(
            id: 0,
            name: normalizedSlug,
            type: genreTagType,
            isExcluded: false,
          ),
        );
        mappedQuery = '';
      }
    } else {
      // `<tagPrefix><slug>` queries (e.g. "tag:sparkle") map to a plain-tag
      // includeTags entry; the scraper routes these via the tagSearch URL
      // pattern when the source has a separate /tag/ taxonomy.
      final tagPrefix = navigation is Map<String, dynamic>
          ? (navigation['tagQueryPrefix'] as String? ?? 'tag:')
          : 'tag:';
      if (tagPrefix.isNotEmpty && mappedQuery.startsWith(tagPrefix)) {
        final rawSlug = mappedQuery.substring(tagPrefix.length).trim();
        final normalizedSlug = preservesRawTag('tagSearch')
            ? rawSlug
            : rawSlug
                  .toLowerCase()
                  .replaceAll(RegExp(r'\s+'), '-')
                  .replaceAll(RegExp(r'^-|-$'), '');

        if (normalizedSlug.isNotEmpty) {
          includeTags.add(
            core.FilterItem(
              id: 0,
              name: normalizedSlug,
              type: 'tag',
              isExcluded: false,
            ),
          );
          mappedQuery = '';
        }
      }
    }

    return core.SearchFilter(
      query: mappedQuery,
      page: appFilter.page,
      sort: coreSort,
      includeTags: includeTags,
      excludeTags: excludeTags,
      language: appFilter.language,
      category: appFilter.category,
      radioGroupSelections: appFilter.radioGroupSelections,
    );
  }
}
