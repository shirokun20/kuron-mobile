import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/routing/app_router.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/presentation/blocs/content/content_bloc.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/presentation/widgets/content_list_widget.dart';
import 'package:nhasixapp/presentation/widgets/app_scaffold_with_offline.dart';
import 'package:nhasixapp/presentation/widgets/pagination_widget.dart';
import 'package:nhasixapp/presentation/widgets/sorting_widget.dart';
import 'package:nhasixapp/presentation/widgets/offline_indicator_widget.dart';
import 'package:nhasixapp/presentation/widgets/progress_indicator_widget.dart';
import 'package:nhasixapp/core/utils/tag_blacklist_utils.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/core/services/tag_blacklist_service.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';

// Screen for browsing content by specific tag
///
// URL format: /search?q=[tag-name]
// Simple UI: Back button + Title + Filter + Content List + Pagination
// No database save, no highlight effects
class ContentByTagScreen extends StatefulWidget {
  const ContentByTagScreen({
    super.key,
    required this.tagQuery,
    this.displayLabel,
    this.sourceId,
  });

  final String tagQuery;
  final String? displayLabel;

  /// Owning source from the detail tap (router-gated `src`); null keeps
  /// the ambient active-source behavior.
  final String? sourceId;
  @override
  State<ContentByTagScreen> createState() => _ContentByTagScreenState();

  /// True only for a strictly-typed [ContentErrorType.notFound] error.
  /// Message heuristics are deliberately absent: the bloc classifies 404s
  /// strictly (typed exception / HTTP status), and this screen trusts
  /// that single source instead of re-guessing from copy.
  @visibleForTesting
  static bool isNotFoundErrorState(ContentState state) =>
      state is ContentError && state.errorType == ContentErrorType.notFound;

  /// Split an incoming tag query into typed filter items.
  ///
  /// `author:name` / `artist:name` / `uploader:name` / `studio:name`
  /// keep their creator type (routed to authorSearch / artistSearch /
  /// uploaderSearch / studioSearch — scraper routes only); plain names
  /// become untyped tags.
  /// `hasTagRoute` mirrors the engine: at least one taxonomy pattern must
  /// exist or everything stays a text query.
  @visibleForTesting
  static ({List<FilterItem> tags, List<FilterItem> artists}) splitTagQuery(
    String tagQuery, {
    required bool hasTagRoute,
    bool preserveRaw = false,
  }) {
    final trimmed = tagQuery.trim();
    final normalized = trimmed.toLowerCase();
    if (!hasTagRoute || normalized.isEmpty || normalized.startsWith('raw:')) {
      return (tags: const [], artists: const []);
    }
    final creatorMatch = RegExp(
      r'^(author|artist|uploader|studio):(.*)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (creatorMatch != null && creatorMatch.group(2)!.trim().isNotEmpty) {
      final type = creatorMatch.group(1)!.toLowerCase();
      final rawVal = creatorMatch.group(2)!.trim();
      final value = preserveRaw
          ? rawVal
          : rawVal.toLowerCase().replaceAll(' ', '-');
      return (
        tags: const [],
        artists: [FilterItem.include(value, tagType: type)],
      );
    }
    final tagMatch = RegExp(
      r'^(genre|tag):(.*)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (tagMatch != null && tagMatch.group(2)!.trim().isNotEmpty) {
      final type = tagMatch.group(1)!.toLowerCase();
      final rawVal = tagMatch.group(2)!.trim();
      final value = preserveRaw
          ? rawVal
          : rawVal.toLowerCase().replaceAll(' ', '-');
      return (
        tags: [FilterItem.include(value, tagType: type)],
        artists: const [],
      );
    }
    if (!normalized.contains(':')) {
      final value = preserveRaw ? trimmed : normalized.replaceAll(' ', '-');
      return (tags: [FilterItem.include(value)], artists: const []);
    }
    return (tags: const [], artists: const []);
  }

  /// Whether a tag tap degrades to a misleading plain keyword search.
  ///
  /// True only when the active source genuinely offers no taxonomy route
  /// ([hasTagRoute] is false) AND the incoming [tagQuery] cannot be honored
  /// any other way. Explicit `raw:` queries (nhentai `tag_id`, e-hentai
  /// `f_search`, mapped `tagQueryMapping` params) are routed by the adapter
  /// itself, `'{query}'`/empty means browse-all, and `comix`/`ehentai` keep
  /// their intentional keyword semantics (comix genre path is unreachable by
  /// design, e-hentai's search box speaks its own namespace language).
  /// Everything else (plain names, `genre:`/`tag:` prefixes the engine
  /// cannot resolve) would silently become `/api/search?q={genre}` and must
  /// not be dispatched.
  @visibleForTesting
  static bool isTagBrowsingUnsupported({
    required String? sourceId,
    required String tagQuery,
    required bool hasTagRoute,
    Map<String, dynamic>? rawConfig,
  }) {
    final query = tagQuery.trim();
    if (query.isEmpty || query == '{query}') {
      return false;
    }
    if (query.toLowerCase().startsWith('raw:')) {
      return false;
    }
    // Creator-prefixed queries need their own scraper pattern; a genre or
    // tag route cannot honor them. Runs after the raw: exemption but
    // before the comix/ehentai exemptions. REST-primary sources dispatch
    // to the REST adapter, which honors no scraper creator pattern.
    final lower = query.toLowerCase();
    String? creatorPattern;
    if (lower.startsWith('author:') && lower.substring(7).trim().isNotEmpty) {
      creatorPattern = 'authorSearch';
    } else if (lower.startsWith('artist:') &&
        lower.substring(7).trim().isNotEmpty) {
      creatorPattern = 'artistSearch';
    } else if (lower.startsWith('uploader:') &&
        lower.substring(9).trim().isNotEmpty) {
      creatorPattern = 'uploaderSearch';
    } else if (lower.startsWith('studio:') &&
        lower.substring(7).trim().isNotEmpty) {
      creatorPattern = 'studioSearch';
    }
    if (creatorPattern != null) {
      // Missing config = no demonstrable creator route. Never let the
      // comix/ehentai keyword exemptions below wave a typed creator
      // query through on an unknown source shape.
      if (rawConfig == null) return true;
      final urlPatterns = _safeUrlPatterns(rawConfig);
      final apiRaw = rawConfig['api'];
      final apiCfg = apiRaw is Map ? apiRaw : null;
      final restPrimary =
          apiCfg?['enabled'] == true && !urlPatterns.containsKey('home');
      if (restPrimary) return true;
      // Malformed or browse-unusable creator pattern (empty URL, no
      // list block reachable — the adapter rejects both) counts as
      // absent: honest unsupported state instead of a dispatch that
      // throws, mis-slugifies, or silently returns nothing.
      return !_isUsableBrowsePattern(urlPatterns, creatorPattern);
    }
    if (hasTagRoute) {
      return false;
    }
    final id = (sourceId ?? '').trim().toLowerCase();
    if (id == 'comix' || id == 'ehentai') {
      return false;
    }
    return true;
  }

  /// Whether [urlPatterns] holds a browse-usable pattern for [key]:
  /// non-empty URL template plus a list block reachable directly or
  /// through the bounded `inherits` walk (mirrors the scraper browse
  /// adapter's empty-URL / missing-list rejection).
  static bool _isUsableBrowsePattern(
    Map<String, dynamic> urlPatterns,
    String key,
  ) {
    final entry = urlPatterns[key];
    if (entry is! Map) return false;
    final url = entry['url'];
    if (url is! String || url.trim().isEmpty) return false;
    final transform = entry['tagTransform'];
    if (transform != null && transform is! String) return false;
    if (_listBlockUsable(entry['list'])) return true;
    final seen = <String>{key};
    Object? parent = entry['inherits'];
    var depth = 0;
    while (parent is String && depth < 16 && seen.add(parent)) {
      final ancestor = urlPatterns[parent];
      if (ancestor is Map && _listBlockUsable(ancestor['list'])) return true;
      parent = ancestor is Map ? ancestor['inherits'] : null;
      depth++;
    }
    return false;
  }

  /// A list block only yields items with a DOM container selector or a
  /// script-JSON extraction config (the adapter's two list paths);
  /// an empty/marker list map parses nothing.
  static bool _listBlockUsable(Object? list) {
    if (list is! Map) return false;
    final container = list['container'];
    if (container is String && container.trim().isNotEmpty) return true;
    final scriptJson = list['scriptJson'];
    return scriptJson is Map && scriptJson.isNotEmpty;
  }

  /// URL patterns of [rawConfig] with exotic shapes degraded to empty
  /// instead of throwing (config decoders are not trusted here).
  static Map<String, dynamic> _safeUrlPatterns(Map<String, dynamic> rawConfig) {
    final scraper = rawConfig['scraper'];
    if (scraper is! Map) return const <String, dynamic>{};
    final patterns = scraper['urlPatterns'];
    if (patterns is! Map) return const <String, dynamic>{};
    return {
      for (final e in patterns.entries)
        if (e.key is String) e.key as String: e.value,
    };
  }

  /// Whether [rawConfig] offers a taxonomy route for tag taps.
  ///
  /// Scraper `urlPatterns` routes count, and so do REST `api.endpoints`
  /// taxonomy routes — hybrid sources (animeidhentai, hentai.tv) expose
  /// tag search through `api.endpoints` even when the scraper block has no
  /// taxonomy route. Uploader/studio are scraper-only: an api
  /// `uploaderSearch`/`studioSearch` endpoint does not count (the REST
  /// adapter has no creator routing for them).
  @visibleForTesting
  static bool hasTagRouteForConfig(Map<String, dynamic>? rawConfig) {
    final urlPatterns =
        ((rawConfig?['scraper'] as Map<String, dynamic>?)?['urlPatterns']
            as Map<String, dynamic>?) ??
        const <String, dynamic>{};
    final apiEndpoints =
        ((rawConfig?['api'] as Map<String, dynamic>?)?['endpoints']
            as Map<String, dynamic>?) ??
        const <String, dynamic>{};
    final features =
        (rawConfig?['features'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};
    return urlPatterns.containsKey('tagSearch') ||
        urlPatterns.containsKey('genreSearch') ||
        urlPatterns.containsKey('authorSearch') ||
        urlPatterns.containsKey('artistSearch') ||
        urlPatterns.containsKey('uploaderSearch') ||
        urlPatterns.containsKey('studioSearch') ||
        urlPatterns.containsKey('tag') ||
        apiEndpoints.containsKey('tagSearch') ||
        apiEndpoints.containsKey('genreSearch') ||
        (features['contentByTag'] == true && rawConfig?['scraper'] == null);
  }

  @visibleForTesting
  static bool shouldPreserveRawTag(
    String tagQuery,
    Map<String, dynamic> urlPatterns, {
    Map<String, dynamic>? rawConfig,
  }) {
    final trimmed = tagQuery.trim().toLowerCase();
    String? patternKey;
    if (trimmed.startsWith('author:')) {
      patternKey = 'authorSearch';
    } else if (trimmed.startsWith('artist:')) {
      patternKey = 'artistSearch';
    } else if (trimmed.startsWith('uploader:')) {
      patternKey = 'uploaderSearch';
    } else if (trimmed.startsWith('studio:')) {
      patternKey = 'studioSearch';
    } else if (trimmed.startsWith('genre:')) {
      patternKey = 'genreSearch';
    } else if (trimmed.startsWith('tag:')) {
      patternKey = 'tagSearch';
    } else {
      patternKey = urlPatterns.containsKey('tagSearch')
          ? 'tagSearch'
          : 'genreSearch';
    }
    final pattern = urlPatterns[patternKey];
    if (pattern is Map) {
      final rawTransform = pattern['tagTransform'];
      final transform = rawTransform is String ? rawTransform.trim() : '';
      if (transform == 'urlEncode' || transform == 'base64') return true;
    }
    // Exact-case taxonomy configs (detail field `preserveCase: true` or a
    // `preserveCase` REST endpoint): the resolver emits the display name
    // verbatim and the REST/genre endpoint keys on it, so splitting must
    // not lowercase+hyphenate it into a slug that matches nothing.
    if ((patternKey == 'genreSearch' || patternKey == 'tagSearch') &&
        rawConfig != null &&
        _configPreservesTaxonomyCase(rawConfig)) {
      return true;
    }
    return false;
  }

  /// Whether [rawConfig] declares exact-case taxonomy names: any scraper
  /// detail field with `preserveCase: true`, or a REST taxonomy endpoint
  /// map carrying `preserveCase: true`.
  static bool _configPreservesTaxonomyCase(Map<String, dynamic> rawConfig) {
    final scraper = rawConfig['scraper'];
    if (scraper is Map) {
      final selectors = scraper['selectors'];
      if (selectors is Map) {
        final detail = selectors['detail'];
        if (detail is Map) {
          final fields = detail['fields'];
          if (fields is Map) {
            for (final field in fields.values) {
              if (field is Map && field['preserveCase'] == true) return true;
            }
          }
        }
      }
    }
    final api = rawConfig['api'];
    if (api is Map) {
      final endpoints = api['endpoints'];
      if (endpoints is Map) {
        for (final key in const ['genreSearch', 'tagSearch']) {
          final endpoint = endpoints[key];
          if (endpoint is Map && endpoint['preserveCase'] == true) {
            return true;
          }
        }
      }
    }
    return false;
  }
}

class _ContentByTagScreenState extends State<ContentByTagScreen> {
  late final ContentBloc _contentBloc;
  late final TagBlacklistService _tagBlacklistService;
  late final Set<String> _screenBlacklistTokens;
  bool _tagRouteUnsupported = false;
  SearchFilter? _currentSearchFilter;
  SortOption _currentSortOption = SortOption.newest;
  final Set<String> _syncedBlacklistSources = <String>{};

  String get _screenTitle {
    final label = widget.displayLabel?.trim();
    if (label != null && label.isNotEmpty) {
      return label;
    }

    final raw = widget.tagQuery.trim();
    if (raw.startsWith('raw:')) {
      final query = raw.substring(4);
      final idx = query.indexOf('=');
      if (idx > 0) {
        final key = query.substring(0, idx).replaceAll('[]', '');
        final value = query.substring(idx + 1);
        final shortValue = value.length > 16
            ? '${value.substring(0, 16)}...'
            : value;
        return '$key: $shortValue';
      }
      return AppLocalizations.of(context)!.filteredResults;
    }

    return raw;
  }

  @override
  void initState() {
    super.initState();
    // Use a fresh ContentBloc instance to avoid polluting the global/home ContentBloc state
    // This fixes the bug where returning to Home shows the tag search results
    _contentBloc = ContentBloc(
      getContentListUseCase: getIt<GetContentListUseCase>(),
      searchContentUseCase: getIt<SearchContentUseCase>(),
      getContentByTagUseCase: getIt<GetContentByTagUseCase>(),
      getPopularContentUseCase: getIt<GetPopularContentUseCase>(),
      logger: getIt<Logger>(),
    );
    _tagBlacklistService = getIt<TagBlacklistService>()
      ..addListener(_handleBlacklistChanged);
    _screenBlacklistTokens = _buildScreenBlacklistTokens();
    _initializeContent();
    unawaited(_refreshOnlineBlacklist());
  }

  // Initialize content with tag search
  Future<void> _initializeContent() async {
    String? effectiveSourceId;
    try {
      // Load saved sorting preference (isolated: a preference-store
      // failure must not demote typed dispatch to the catch fallback).
      final userDataRepository = getIt<UserDataRepository>();
      try {
        _currentSortOption = await userDataRepository.getSortingPreference();
      } catch (e) {
        getIt<Logger>().w(
          'ContentByTagScreen: sorting preference unavailable, using default: $e',
        );
      }
      if (!mounted) return;

      final explicitSourceId = widget.sourceId?.trim();
      final routerSourceId =
          (explicitSourceId != null && explicitSourceId.isNotEmpty)
          ? explicitSourceId
          : null;
      final sourceId =
          routerSourceId ?? context.read<SourceCubit>().state.activeSource?.id;
      effectiveSourceId = sourceId;
      final rawConfig = sourceId == null
          ? null
          : getIt<RemoteConfigService>().getRawConfig(sourceId);
      final urlPatterns =
          ((rawConfig?['scraper'] as Map<String, dynamic>?)?['urlPatterns']
              as Map<String, dynamic>?) ??
          const <String, dynamic>{};
      final features =
          (rawConfig?['features'] as Map<String, dynamic>?) ??
          const <String, dynamic>{};
      final hasTagRoute = ContentByTagScreen.hasTagRouteForConfig(rawConfig);

      // Sources without a tag/genre route (e.g. SekteDoujin) cannot honor
      // this navigation: dispatching it would silently degrade to a plain
      // keyword search. Show the honest unsupported state instead.
      if (ContentByTagScreen.isTagBrowsingUnsupported(
        sourceId: sourceId,
        tagQuery: widget.tagQuery,
        hasTagRoute: hasTagRoute,
        rawConfig: rawConfig,
      )) {
        _tagRouteUnsupported = true;
        setState(() {});
        return;
      }

      final split = ContentByTagScreen.splitTagQuery(
        widget.tagQuery,
        hasTagRoute: hasTagRoute,
        preserveRaw:
            ContentByTagScreen.shouldPreserveRawTag(
              widget.tagQuery,
              urlPatterns,
              rawConfig: rawConfig,
            ) ||
            (features['contentByTag'] == true && rawConfig?['scraper'] == null),
      );

      final hasStructuredTag =
          split.tags.isNotEmpty || split.artists.isNotEmpty;

      // Create search filter for the tag
      final searchFilter = SearchFilter(
        query: hasStructuredTag || widget.tagQuery == '{query}'
            ? null
            : widget.tagQuery,
        tags: split.tags,
        artists: split.artists,
        sortBy: _currentSortOption,
        source: SearchSource.detailScreen,
        // Only the router-supplied source is pinned explicit; ambient
        // dispatch stays legacy (null) and follows the active source.
        explicitSourceId: routerSourceId,
      );

      _currentSearchFilter = searchFilter;
      _contentBloc.add(ContentSearchEvent(searchFilter));

      setState(() {});
    } catch (e) {
      getIt<Logger>().e('ContentByTagScreen: Error initializing content: $e');
      if (!mounted) return;
      // Route validation still applies on the fallback path: a creator
      // query without its pattern lands on the unsupported state, never
      // an unvalidated plain-keyword search. Validation itself is
      // failure-isolated: exotic config shapes degrade to no-config.
      String? failSourceId = effectiveSourceId ?? widget.sourceId?.trim();
      Map<String, dynamic>? failConfig;
      var failHasTagRoute = false;
      var failUnsupported = false;
      try {
        failSourceId ??= context.read<SourceCubit>().state.activeSource?.id;
        failConfig = failSourceId == null
            ? null
            : getIt<RemoteConfigService>().getRawConfig(failSourceId);
        failHasTagRoute = ContentByTagScreen.hasTagRouteForConfig(failConfig);
        failUnsupported = ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: failSourceId,
          tagQuery: widget.tagQuery,
          hasTagRoute: failHasTagRoute,
          rawConfig: failConfig,
        );
      } catch (_) {
        failConfig = null;
        failHasTagRoute = false;
        failUnsupported = ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: failSourceId,
          tagQuery: widget.tagQuery,
          hasTagRoute: false,
        );
      }
      if (failUnsupported) {
        _tagRouteUnsupported = true;
        setState(() {});
        return;
      }
      // Mirror the normal typed dispatch (structured split included);
      // only the router-supplied source is pinned explicit.
      final failPatterns = failConfig == null
          ? const <String, dynamic>{}
          : ContentByTagScreen._safeUrlPatterns(failConfig);
      final failFeaturesRaw = failConfig?['features'];
      final failFeatures = failFeaturesRaw is Map ? failFeaturesRaw : null;
      final split = ContentByTagScreen.splitTagQuery(
        widget.tagQuery,
        hasTagRoute: failHasTagRoute,
        preserveRaw:
            ContentByTagScreen.shouldPreserveRawTag(
              widget.tagQuery,
              failPatterns,
              rawConfig: failConfig,
            ) ||
            (failFeatures?['contentByTag'] == true &&
                failConfig?['scraper'] == null),
      );
      final hasStructuredTag =
          split.tags.isNotEmpty || split.artists.isNotEmpty;
      final routerSourceId = widget.sourceId?.trim();
      final searchFilter = SearchFilter(
        query: hasStructuredTag || widget.tagQuery == '{query}'
            ? null
            : widget.tagQuery,
        tags: split.tags,
        artists: split.artists,
        sortBy: _currentSortOption,
        source: SearchSource.detailScreen,
        explicitSourceId: (routerSourceId != null && routerSourceId.isNotEmpty)
            ? routerSourceId
            : null,
      );
      _currentSearchFilter = searchFilter;
      _contentBloc.add(ContentSearchEvent(searchFilter));
    }
  }

  @override
  void dispose() {
    _tagBlacklistService.removeListener(_handleBlacklistChanged);
    // Close the local ContentBloc instance
    _contentBloc.close();
    super.dispose();
  }

  void _handleBlacklistChanged() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  Future<void> _refreshOnlineBlacklist() async {
    final sourceId = context.read<SourceCubit>().state.activeSource?.id;
    if (sourceId == null || sourceId.isEmpty) {
      return;
    }

    await _syncBlacklistForSource(sourceId);
  }

  Future<void> _syncBlacklistForSource(String sourceId) async {
    if (sourceId.isEmpty || _syncedBlacklistSources.contains(sourceId)) {
      return;
    }

    _syncedBlacklistSources.add(sourceId);
    await _tagBlacklistService.syncOnlineEntries(sourceId);
  }

  void _ensureBlacklistForLoadedSource(String sourceId) {
    if (sourceId.isEmpty || _syncedBlacklistSources.contains(sourceId)) {
      return;
    }

    unawaited(_syncBlacklistForSource(sourceId));
  }

  @override
  Widget build(BuildContext context) {
    context.watch<SettingsCubit>().state;

    return BlocProvider.value(
      value: _contentBloc,
      child: AppScaffoldWithOffline(
        title: _screenTitle.toUpperCase(),
        appBar: AppBar(
          title: Text(
            _screenTitle.toUpperCase(),
            style: TextStyleConst.headingMedium.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => context.pop(),
          ),
          backgroundColor: Theme.of(context).colorScheme.surface,
          elevation: DesignTokens.elevationSm,
        ),
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    // Honest empty state for sources without a tag/genre route: no search
    // was dispatched (see _initializeContent), so there is nothing to list.
    // Mirrors the ContentEmpty visuals in ContentListWidget.
    if (_tagRouteUnsupported) {
      final l10n = AppLocalizations.of(context)!;
      return Container(
        color: Theme.of(context).colorScheme.surface,
        child: Column(
          children: [
            // Offline banner
            const OfflineBanner(),
            Expanded(
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.tag_outlined,
                      size: 64,
                      color: Theme.of(context).colorScheme.onSurface
                          .withValues(alpha: 0.6),
                    ),
                    const SizedBox(height: DesignTokens.spaceLg),
                    Text(
                      l10n.tagBrowsingNotSupported,
                      textAlign: TextAlign.center,
                      style: TextStyleConst.bodyMedium.copyWith(
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: DesignTokens.spaceSm),
                    Text(
                      l10n.tryBrowsingOtherTags,
                      textAlign: TextAlign.center,
                      style: TextStyleConst.placeholderText.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Container(
      color: Theme.of(context).colorScheme.surface,
      child: BlocBuilder<ContentBloc, ContentState>(
        builder: (context, state) {
          if (state is ContentLoaded && state.contents.isNotEmpty) {
            _ensureBlacklistForLoadedSource(state.contents.first.sourceId);
          }

          // Explicit 404: a missing tag/page must not fall through to the
          // generic list (silent empty state). Dedicated not-found surface.
          if (ContentByTagScreen.isNotFoundErrorState(state)) {
            return Column(
              children: [
                const OfflineBanner(),
                Expanded(
                  child: _buildNotFoundState(context, state as ContentError),
                ),
              ],
            );
          }

          // Show loading indicator when loading
          if (state is ContentLoading) {
            return Column(
              children: [
                // Offline banner
                const OfflineBanner(),
                // Loading indicator
                Expanded(
                  child: Center(
                    child: AppProgressIndicator(
                      message: _resolveLoadingMessage(
                        state.message,
                        pageNumber: state.pageNumber,
                      ),
                      size: 40,
                    ),
                  ),
                ),
              ],
            );
          }

          return Column(
            children: [
              // Offline banner
              const OfflineBanner(),
              // Sorting widget - only visible when there's data
              if (_shouldShowSorting(state))
                SortingWidget(
                  currentSort: _currentSortOption,
                  onSortChanged: _onSortingChanged,
                ),

              // Content area
              Expanded(
                child: Container(
                  color: Theme.of(context).colorScheme.surface,
                  child: ContentListWidget(
                    onContentTap: _onContentTap,
                    enablePullToRefresh: true,
                    enableInfiniteScroll: false,
                    blurThumbnails: _isBlurThumbnailsEnabled(),
                    shouldBlurContent: _shouldBlurContent,
                  ),
                ),
              ),

              // Pagination footer
              _buildContentFooter(state),
            ],
          );
        },
      ),
    );
  }

  Widget _buildNotFoundState(BuildContext context, ContentError state) {
    final l10n = AppLocalizations.of(context)!;
    return Center(
      key: const Key('contentByTagNotFound'),
      child: Padding(
        padding: const EdgeInsets.all(DesignTokens.spaceLg),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.search_off_outlined,
              size: 64,
              color: Theme.of(context).colorScheme.onSurface
                  .withValues(alpha: 0.6),
            ),
            const SizedBox(height: DesignTokens.spaceLg),
            Text(
              l10n.noContentForTag,
              textAlign: TextAlign.center,
              style: TextStyleConst.bodyMedium.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: DesignTokens.spaceLg),
            ElevatedButton(
              onPressed: () =>
                  context.read<ContentBloc>().add(const ContentRetryEvent()),
              child: Text(l10n.tryAgain),
            ),
          ],
        ),
      ),
    );
  }

  String _resolveLoadingMessage(String message, {int? pageNumber}) {
    final l10n = AppLocalizations.of(context)!;

    switch (message) {
      case 'loadingPageNum':
      case 'loadingPageNumber':
        return pageNumber != null
            ? l10n.loadingPageNum(pageNumber)
            : l10n.loading;
      case 'refreshingContentMsg':
        return l10n.refreshingContentMsg;
      case 'searchingContentMsg':
        return l10n.searchingContentMsg;
      case 'loadingPopularContent':
        return l10n.loadingPopularContent;
      case 'loadingContentByTag':
        return l10n.loadingContentByTag;
      case 'clearingSearchMsg':
        return l10n.clearingSearchMsg;
      case 'retryingMsg':
        return l10n.retryingMsg;
      default:
        return message.isNotEmpty ? message : l10n.loading;
    }
  }

  // Handle content tap to navigate to detail screen
  void _onContentTap(Content content) {
    AppRouter.goToContentDetail(
      context,
      content.id,
      sourceId: content.sourceId,
      content: content,
    );
  }

  // Handle sorting option change
  Future<void> _onSortingChanged(SortOption newSort) async {
    if (_currentSortOption == newSort) return;

    setState(() {
      _currentSortOption = newSort;
    });

    try {
      // Apply sorting and reload content
      if (_currentSearchFilter != null) {
        final newFilter = _currentSearchFilter!.copyWith(
          sortBy: newSort,
          page: 1, // Reset to first page when sorting changes
        );
        _currentSearchFilter = newFilter;
        _contentBloc.add(ContentSearchEvent(newFilter));
      }
    } catch (e) {
      getIt<Logger>().e('ContentByTagScreen: Error changing sorting: $e');
      // Revert sort option on error
      setState(() {
        _currentSortOption = _currentSortOption;
      });
    }
  }

  // Check if sorting should be shown
  bool _shouldShowSorting(ContentState state) {
    // Check active source - only Nhentai supports sorting
    final sourceCubit = context.read<SourceCubit>();
    final activeSource = sourceCubit.state.activeSource;

    // Only show sorting for Nhentai
    if (activeSource?.id != 'nhentai') {
      return false;
    }

    // Hide sorting for Crotpedia genre browsing (genre: prefix)
    if (widget.tagQuery.startsWith('genre:')) {
      return false;
    }

    // Show sorting only when there's data
    if (state is ContentLoaded && state.contents.isNotEmpty) {
      return true;
    }
    // Also show when loading more or refreshing (to maintain UI consistency)
    if (state is ContentLoadingMore || state is ContentRefreshing) {
      return true;
    }
    return false;
  }

  // Determine if content should be blurred (excluded content)
  bool _shouldBlurContent(Content content) {
    if (content.sourceId.toLowerCase() != 'nhentai') {
      return false;
    }

    final settingsState = context.read<SettingsCubit>().state;
    if (settingsState is! SettingsLoaded) {
      return false;
    }

    final localBlacklistEntries = settingsState.preferences.blacklistedTags;

    if (_isCurrentScreenBlacklisted(
      sourceId: content.sourceId,
      localBlacklistEntries: localBlacklistEntries,
    )) {
      return true;
    }

    if (_currentSearchFilter != null) {
      final filter = _currentSearchFilter!;

      for (final tagFilter in filter.tags.where((t) => t.isExcluded)) {
        if (content.tags.any(
          (tag) => tag.name.toLowerCase() == tagFilter.value.toLowerCase(),
        )) {
          return true;
        }
      }

      for (final groupFilter in filter.groups.where((g) => g.isExcluded)) {
        if (content.groups.any(
          (group) => group.toLowerCase() == groupFilter.value.toLowerCase(),
        )) {
          return true;
        }
      }

      for (final charFilter in filter.characters.where((c) => c.isExcluded)) {
        if (content.characters.any(
          (char) => char.toLowerCase() == charFilter.value.toLowerCase(),
        )) {
          return true;
        }
      }

      for (final parodFilter in filter.parodies.where((p) => p.isExcluded)) {
        if (content.parodies.any(
          (parod) => parod.toLowerCase() == parodFilter.value.toLowerCase(),
        )) {
          return true;
        }
      }

      for (final artistFilter in filter.artists.where((a) => a.isExcluded)) {
        if (content.artists.any(
          (artist) => artist.toLowerCase() == artistFilter.value.toLowerCase(),
        )) {
          return true;
        }
      }
    }

    return _tagBlacklistService.isContentBlacklisted(
      content,
      localEntries: localBlacklistEntries,
    );
  }

  bool _isBlurThumbnailsEnabled() {
    final settingsState = context.read<SettingsCubit>().state;
    if (settingsState is! SettingsLoaded) {
      return false;
    }

    return settingsState.preferences.blurThumbnails;
  }

  bool _isCurrentScreenBlacklisted({
    required String sourceId,
    required List<String> localBlacklistEntries,
  }) {
    if (_screenBlacklistTokens.isEmpty) {
      return false;
    }

    final mergedEntries = _tagBlacklistService.getMergedEntries(
      sourceId: sourceId,
      localEntries: localBlacklistEntries,
    );

    if (mergedEntries.isEmpty) {
      return false;
    }

    final mergedSet = mergedEntries.toSet();
    return _screenBlacklistTokens.any(mergedSet.contains);
  }

  Set<String> _buildScreenBlacklistTokens() {
    final tokens = <String>{};

    void addToken(String raw) {
      final normalized = TagBlacklistUtils.normalizeEntry(raw);
      if (normalized.isNotEmpty) {
        tokens.add(normalized);

        final dequoted = _stripQuotes(normalized);
        if (dequoted.isNotEmpty && dequoted != normalized) {
          tokens.add(dequoted);
        }

        for (final variant in _valueVariants(dequoted)) {
          tokens.add(variant);
        }
      }
    }

    final query = widget.tagQuery.trim();
    if (query.isEmpty) {
      return tokens;
    }

    if (query.startsWith('raw:')) {
      final payload = query.substring(4);
      try {
        final params = Uri.splitQueryString(payload);
        if (params.isEmpty) {
          addToken(payload);
          return tokens;
        }

        for (final entry in params.entries) {
          final key = entry.key.trim().toLowerCase().replaceAll('[]', '');
          final value = entry.value.trim();
          if (value.isEmpty || !_isTagLikeQueryKey(key)) {
            continue;
          }

          addToken(value);
          if (key == 'q') {
            final parsedIndex = value.indexOf(':');
            if (parsedIndex > 0 && parsedIndex < value.length - 1) {
              final parsedType = value.substring(0, parsedIndex).trim();
              final parsedValue = value.substring(parsedIndex + 1).trim();
              if (parsedType.isNotEmpty && parsedValue.isNotEmpty) {
                addToken(parsedValue);
                _addTypedQueryTokens(tokens, parsedType, parsedValue);
              }
            }
          }
          _addTypedQueryTokens(tokens, key, value);
        }
      } catch (_) {
        addToken(payload);
      }

      return tokens;
    }

    addToken(query);
    if (!query.contains(':')) {
      _addTypedQueryTokens(tokens, 'tag', query);
      _addTypedQueryTokens(tokens, 'genre', query);
    }

    final separatorIndex = query.indexOf(':');
    if (separatorIndex > 0 && separatorIndex < query.length - 1) {
      final key = query.substring(0, separatorIndex).trim().toLowerCase();
      final value = query.substring(separatorIndex + 1).trim();
      if (value.isNotEmpty) {
        addToken(value);
        _addTypedQueryTokens(tokens, key, value);
      }
    }

    return tokens;
  }

  void _addTypedQueryTokens(
    Set<String> tokens,
    String rawType,
    String rawValue,
  ) {
    final type = TagBlacklistUtils.normalizeEntry(rawType);
    final value = TagBlacklistUtils.normalizeEntry(rawValue);
    if (type.isEmpty || value.isEmpty) {
      return;
    }

    final valueVariants = _valueVariants(_stripQuotes(value));
    if (valueVariants.isEmpty) {
      return;
    }

    final aliases = _tagTypeAliases(type);
    for (final variant in valueVariants) {
      tokens.add('$type:$variant');
      for (final alias in aliases) {
        tokens.add('$alias:$variant');
      }
    }
  }

  String _stripQuotes(String input) {
    return input.replaceAll('"', '').replaceAll("'", '').trim();
  }

  Set<String> _valueVariants(String input) {
    final normalized = TagBlacklistUtils.normalizeEntry(input);
    if (normalized.isEmpty) {
      return const <String>{};
    }

    final variants = <String>{normalized};
    final spaced = normalized.replaceAll('-', ' ');
    final slugged = normalized.replaceAll(' ', '-');
    variants.add(spaced);
    variants.add(slugged);
    return variants.where((v) => v.isNotEmpty).toSet();
  }

  Set<String> _tagTypeAliases(String type) {
    switch (type) {
      case 'tag':
      case 'tags':
        return {'tag', 'tags'};
      case 'genre':
      case 'genres':
        return {'genre', 'genres', 'tag', 'tags'};
      case 'artist':
      case 'artists':
        return {'artist', 'artists'};
      case 'group':
      case 'groups':
        return {'group', 'groups'};
      case 'character':
      case 'characters':
        return {'character', 'characters'};
      case 'parody':
      case 'parodies':
        return {'parody', 'parodies'};
      default:
        return {type};
    }
  }

  bool _isTagLikeQueryKey(String key) {
    switch (key) {
      case 'q':
      case 'tag':
      case 'tags':
      case 'genre':
      case 'artist':
      case 'artists':
      case 'group':
      case 'groups':
      case 'character':
      case 'characters':
      case 'parody':
      case 'parodies':
      case 'language':
      case 'id':
      case 'tag_id':
      case 'tagid':
        return true;
      default:
        return false;
    }
  }

  Widget _buildContentFooter(ContentState state) {
    if (state is! ContentLoaded) {
      return const SizedBox.shrink();
    }

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          top: BorderSide(
            color: Theme.of(context).colorScheme.outline,
            width: 1,
          ),
        ),
      ),
      child: PaginationWidget(
        currentPage: state.currentPage,
        totalPages: state.totalPages,
        hasNext: state.hasNext,
        hasPrevious: state.hasPrevious,
        onNextPage: () {
          if (_currentSearchFilter != null) {
            final newFilter = _currentSearchFilter!.copyWith(
              page: state.currentPage + 1,
              sortBy: _currentSortOption,
            );
            _contentBloc.add(ContentSearchEvent(newFilter));
          }
        },
        onPreviousPage: () {
          if (_currentSearchFilter != null) {
            final newFilter = _currentSearchFilter!.copyWith(
              page: state.currentPage - 1,
              sortBy: _currentSortOption,
            );
            _contentBloc.add(ContentSearchEvent(newFilter));
          }
        },
        onGoToPage: (page) {
          if (_currentSearchFilter != null) {
            final newFilter = _currentSearchFilter!.copyWith(
              page: page,
              sortBy: _currentSortOption,
            );
            _contentBloc.add(ContentSearchEvent(newFilter));
          }
        },
        showProgressBar: true,
        showPercentage: true,
        showPageInput: true,
      ),
    );
  }
}
