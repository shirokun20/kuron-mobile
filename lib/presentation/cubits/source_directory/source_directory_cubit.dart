// ignore_for_file: prefer_initializing_formals
import 'package:collection/collection.dart';
import 'package:kuron_core/kuron_core.dart' show Content;
import 'package:logger/logger.dart';

import '../../../data/models/content_model.dart';
import '../../../core/services/source_directory_cache_service.dart';
import '../../../domain/entities/search_filter.dart';
import '../../../domain/entities/video_rail_section.dart';
import '../../../domain/repositories/content_repository.dart';
import '../base/base_cubit.dart';
import 'source_directory_state.dart';

/// Loads a searchable side-menu directory list (`ui.directory`) for one
/// captured [DirectorySpec].
///
/// * `azIndex`: one full-list fetch (`patternKey`), local title filter.
/// * `letter`: one fetch per letter (`letterPatternKey` + `letter` param),
///   each letter cached separately; local title filter per letter.
/// * `paginated`: page-by-page fetch (`patternKey`) with load-more;
///   the search bar filters loaded pages locally, with an explicit
///   server-search action when the local result is empty.
///
/// Every async completion is fenced by [SourceDirectoryState.requestGeneration]:
/// rapid letter switches / source changes / [close] never paint stale
/// items. Local JSON cache ([SourceDirectoryCacheService]) serves instant
/// first paint when fresh; pull-to-refresh bypasses it.
class SourceDirectoryCubit extends BaseCubit<SourceDirectoryState> {
  SourceDirectoryCubit({
    required ContentRepository contentRepository,
    required SourceDirectoryCacheService cacheService,
    Logger? logger,
  }) : _contentRepository = contentRepository,
       _cacheService = cacheService,
       super(
         initialState: const SourceDirectoryState(),
         logger: logger ?? Logger(),
       );

  final ContentRepository _contentRepository;
  final SourceDirectoryCacheService _cacheService;

  int _generation = 0;

  /// Loads [spec] (no-op when already loaded unless [forceRefresh]).
  ///
  /// [forceRefresh] invalidates the local cache entry and refetches.
  /// When [letter] is given in `letter` mode it becomes the selected
  /// letter; otherwise the first configured letter is used.
  Future<void> load(
    DirectorySpec spec, {
    bool forceRefresh = false,
    String? letter,
  }) async {
    final normalizedSource = spec.sourceId.trim();
    if (normalizedSource.isEmpty || spec.patternKey.trim().isEmpty) return;

    final sameSpec =
        state.spec?.sourceId == normalizedSource &&
        state.spec?.patternKey == spec.patternKey &&
        state.spec?.mode == spec.mode;
    final sameLetter =
        letter == null ||
        letter.trim().isEmpty ||
        letter.trim() == state.selectedLetter;
    if (!forceRefresh &&
        sameSpec &&
        sameLetter &&
        !state.isLoading &&
        state.items.isNotEmpty &&
        state.errorMessage == null) {
      return;
    }

    final generation = ++_generation;
    final initialLetter = spec.isLetterMode
        ? (letter?.trim().isNotEmpty == true
              ? letter!.trim()
              : spec.letters.firstOrNull ?? '')
        : '';

    emit(
      SourceDirectoryState(
        spec: spec,
        searchQuery: state.searchQuery,
        selectedLetter: initialLetter,
        isLoading: true,
        requestGeneration: generation,
      ),
    );

    if (!forceRefresh) {
      final cached = await _readCache(spec, initialLetter);
      if (generation != _generation || isClosed) return;
      if (cached != null && cached.isNotEmpty) {
        emit(
          state.copyWith(
            items: cached,
            filteredItems: _applyFilter(cached, state.searchQuery),
            currentPage: 1,
            hasNextPage: false,
            isLoading: false,
            errorMessage: null,
          ),
        );
        logInfo('Directory cache hit for $normalizedSource (${cached.length})');
        return;
      }
    } else {
      await _cacheService.invalidate(
        sourceId: normalizedSource,
        patternKey: _cachePatternKey(spec, initialLetter),
        letter: spec.isLetterMode ? initialLetter : null,
      );
    }

    await _fetch(spec, initialLetter, 1, generation, replace: true);
  }

  /// Switches the active letter (`letter` mode only) and loads it,
  /// preferring cache.
  ///
  /// Never blocked by an in-flight load: the superseded fetch is fenced
  /// out by generation, and the fresh `load` emits `isLoading` with empty
  /// items so the screen shows loading feedback immediately.
  Future<void> selectLetter(String letter) async {
    final spec = state.spec;
    if (spec == null || !spec.isLetterMode) return;
    final normalized = letter.trim();
    if (normalized.isEmpty) return;
    if (normalized == state.selectedLetter &&
        (state.items.isNotEmpty || state.isLoading)) {
      return;
    }
    await load(spec, letter: normalized);
  }

  /// Updates the local title filter instantly (no network).
  ///
  /// Typing leaves server-search mode: the visible rows become the local
  /// filter over already-loaded items, and `loadMore` is disabled until
  /// the next browse fetch or server search (their page cursors no longer
  /// describe these rows).
  void setSearchQuery(String query) {
    if (isClosed) return;
    final exitingServerMode =
        state.serverQuery.isNotEmpty && query.trim() != state.serverQuery;
    emit(
      state.copyWith(
        searchQuery: query,
        filteredItems: _applyFilter(state.items, query),
        serverQuery: exitingServerMode ? '' : state.serverQuery,
        hasNextPage: exitingServerMode ? false : state.hasNextPage,
      ),
    );
  }

  /// Loads the next page (`paginated` mode only).
  ///
  /// While [SourceDirectoryState.serverQuery] is set, paginates the active
  /// server search instead of the browse route, so the two result sets
  /// never mix.
  Future<void> loadMore() async {
    final spec = state.spec;
    if (spec == null ||
        !spec.isPaginatedMode ||
        state.isLoading ||
        state.isLoadingMore ||
        !state.hasNextPage) {
      return;
    }
    final generation = ++_generation;
    emit(state.copyWith(isLoadingMore: true, requestGeneration: generation));
    if (state.serverQuery.isNotEmpty) {
      await _fetchServerPage(state.serverQuery, generation);
      return;
    }
    await _fetch(
      spec,
      state.selectedLetter,
      state.currentPage + 1,
      generation,
      replace: false,
    );
  }

  /// Pull-to-refresh: drops the cache entry and refetches page one.
  ///
  /// Takes over any in-flight load via the generation fence.
  Future<void> refresh() async {
    final spec = state.spec;
    if (spec == null) return;
    await load(spec, forceRefresh: true, letter: state.selectedLetter);
  }

  /// Explicit server search (`paginated` mode fallback when the local
  /// filter is empty). Routes through the ambient active source, which
  /// matches [DirectorySpec.sourceId] when opened from its drawer entry.
  ///
  /// The active query is recorded in [SourceDirectoryState.serverQuery]
  /// so [loadMore] paginates it instead of mixing in browse-route pages.
  Future<void> searchOnServer(String query) async {
    final spec = state.spec;
    if (spec == null || state.isLoading) return;
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final generation = ++_generation;
    emit(
      state.copyWith(
        searchQuery: trimmed,
        serverQuery: trimmed,
        isLoading: true,
        isLoadingMore: false,
        errorMessage: null,
        requestGeneration: generation,
      ),
    );
    try {
      final result = await _contentRepository.searchContent(
        SearchFilter(query: trimmed, page: 1),
      );
      if (generation != _generation || isClosed) return;
      emit(
        state.copyWith(
          items: result.contents,
          filteredItems: result.contents,
          currentPage: 1,
          hasNextPage: result.hasNext,
          isLoading: false,
          errorMessage: null,
        ),
      );
    } catch (e, stackTrace) {
      if (generation != _generation || isClosed) return;
      handleError(e, stackTrace, 'searchOnServer');
      emit(
        state.copyWith(
          isLoading: false,
          // Keep any previously shown rows; only surface the error when
          // there is nothing to show.
          errorMessage: state.items.isEmpty ? e.toString() : null,
        ),
      );
    }
  }

  @override
  Future<void> close() {
    // Fence out any in-flight fetch: its completion is discarded.
    _generation++;
    return super.close();
  }

  String _cachePatternKey(DirectorySpec spec, String letter) {
    if (spec.isLetterMode) {
      return (spec.letterPatternKey ?? spec.patternKey).trim();
    }
    return spec.patternKey.trim();
  }

  Future<List<Content>?> _readCache(DirectorySpec spec, String letter) async {
    final cached = await _cacheService.read(
      sourceId: spec.sourceId,
      patternKey: _cachePatternKey(spec, letter),
      letter: spec.isLetterMode ? letter : '',
      cacheTtlHours: spec.cacheTtlHours,
    );
    return cached;
  }

  Future<void> _fetch(
    DirectorySpec spec,
    String letter,
    int page,
    int generation, {
    required bool replace,
  }) async {
    final params = <String, dynamic>{
      if (spec.isLetterMode && letter.isNotEmpty) 'letter': letter,
    };
    try {
      final result = await _contentRepository.browseRailForSource(
        sourceId: spec.sourceId,
        patternKey: spec.isLetterMode
            ? (spec.letterPatternKey ?? spec.patternKey).trim()
            : spec.patternKey.trim(),
        params: params,
        page: page,
      );
      if (generation != _generation || isClosed) return;
      final merged = replace
          ? result.contents
          : [...state.items, ...result.contents];
      emit(
        state.copyWith(
          items: merged,
          filteredItems: _applyFilter(merged, state.searchQuery),
          currentPage: page,
          hasNextPage: result.hasNext,
          isLoading: false,
          isLoadingMore: false,
          errorMessage: null,
        ),
      );
      if (replace && page == 1) {
        await _cacheService.write(
          sourceId: spec.sourceId,
          patternKey: _cachePatternKey(spec, letter),
          letter: spec.isLetterMode ? letter : '',
          cacheTtlHours: spec.cacheTtlHours,
          items: result.contents.map(ContentModel.fromEntity).toList(),
        );
      }
    } catch (e, stackTrace) {
      if (generation != _generation || isClosed) return;
      handleError(e, stackTrace, 'fetch directory page $page');
      // Stale cache fallback: keep previously shown items when paging fails.
      if (!replace && state.items.isNotEmpty) {
        emit(state.copyWith(isLoading: false, isLoadingMore: false));
      } else {
        emit(
          state.copyWith(
            isLoading: false,
            isLoadingMore: false,
            errorMessage: e.toString(),
          ),
        );
      }
    }
  }

  /// Appends the next page of the active server search ([serverQuery]).
  /// Never touches the browse route, so server and browse rows cannot mix.
  Future<void> _fetchServerPage(String serverQuery, int generation) async {
    final nextPage = state.currentPage + 1;
    try {
      final result = await _contentRepository.searchContent(
        SearchFilter(query: serverQuery, page: nextPage),
      );
      if (generation != _generation || isClosed) return;
      final merged = [...state.items, ...result.contents];
      emit(
        state.copyWith(
          items: merged,
          // Server rows arrive already query-filtered; keep the raw merge
          // so paging never drops rows the server returned.
          filteredItems: merged,
          currentPage: nextPage,
          hasNextPage: result.hasNext,
          isLoading: false,
          isLoadingMore: false,
          errorMessage: null,
        ),
      );
    } catch (e, stackTrace) {
      if (generation != _generation || isClosed) return;
      handleError(e, stackTrace, 'fetch server search page $nextPage');
      // Keep the rows already shown; surface the error only when empty.
      emit(
        state.copyWith(
          isLoadingMore: false,
          errorMessage: state.items.isEmpty ? e.toString() : null,
        ),
      );
    }
  }

  static List<Content> _applyFilter(List<Content> items, String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return List<Content>.of(items);
    return items.where((e) => e.title.toLowerCase().contains(needle)).toList();
  }
}
