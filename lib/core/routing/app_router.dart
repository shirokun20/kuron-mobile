import 'package:material_ui/material_ui.dart';
import 'package:logger/logger.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:kuron_core/kuron_core.dart' show ContentSourceRegistry;
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/core/routing/app_route.dart';
import 'package:nhasixapp/core/routing/reader_route_extra.dart';
import 'package:nhasixapp/presentation/reader/state/reader_cubit.dart';
import 'package:nhasixapp/presentation/reader/reader_screen.dart';
import 'package:nhasixapp/presentation/reader/reader_pdf_screen.dart';
import 'package:nhasixapp/presentation/pages/settings/settings_screen.dart';
import 'package:nhasixapp/presentation/pages/splash/splash_screen.dart';
import 'package:nhasixapp/presentation/pages/main/main_screen_scrollable.dart';
import 'package:nhasixapp/presentation/search/search_screen.dart';
import 'package:nhasixapp/presentation/search/global_search_screen.dart';
import 'package:nhasixapp/presentation/search/state/global_search/global_search_cubit.dart';
import 'package:nhasixapp/presentation/pages/content_by_tag/content_by_tag_screen.dart';
import 'package:nhasixapp/presentation/detail/detail_screen.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';
import 'package:nhasixapp/presentation/cubits/favorite/favorite_cubit.dart';
import 'package:nhasixapp/core/services/tag_blacklist_service.dart';
import 'package:nhasixapp/presentation/pages/filter_data/filter_data_screen.dart';
import 'package:nhasixapp/presentation/pages/favorites/favorites_screen.dart';
import 'package:nhasixapp/presentation/downloads/downloads_screen.dart';
import 'package:nhasixapp/presentation/pages/download_range/download_range_screen.dart';
import 'package:nhasixapp/presentation/pages/offline/offline_content_screen.dart';
import 'package:nhasixapp/presentation/pages/offline/offline_series_detail_screen.dart';
import 'package:nhasixapp/core/services/offline_series_detail_service.dart';
import 'package:nhasixapp/presentation/cubits/offline_search/offline_search_cubit.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/cubits/source_auth/source_auth_cubit.dart';
import 'package:nhasixapp/presentation/pages/history/history_screen.dart';
import 'package:nhasixapp/presentation/cubits/source_directory/source_directory_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_hub/watch_hub_cubit.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/pages/about/about_screen.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/presentation/pages/auth/captcha_solver_page.dart';
import 'package:nhasixapp/presentation/pages/auth/source_login_page.dart';

import 'package:nhasixapp/core/models/image_metadata.dart';
import 'package:nhasixapp/core/utils/app_animations.dart';
import 'package:nhasixapp/core/utils/uri_component_utils.dart';
import 'package:nhasixapp/presentation/models/content_group.dart';
import 'package:nhasixapp/presentation/pages/crotpedia/genre_list_screen.dart'; // NEW
import 'package:nhasixapp/presentation/pages/crotpedia/doujin_list_screen.dart'; // NEW
import 'package:nhasixapp/presentation/pages/crotpedia/request_list_screen.dart'; // NEW
import 'package:nhasixapp/presentation/pages/source_directory/source_directory_screen.dart';
import 'package:nhasixapp/presentation/pages/tag_detail/tag_detail_screen.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:nhasixapp/presentation/pages/settings/doh_test_page.dart';

class AppRouter {
  // Global navigator key untuk Cloudflare bypass dialog
  static final navigatorKey = GlobalKey<NavigatorState>();

  /// Whether the active single source resolves to a video profile.
  /// Combined/unknown/no-service states fall back to `false`
  /// (Reading/Bookmarks default).
  static bool _activeSourceIsVideo() {
    try {
      final sourceId = getIt<SourceCubit>().state.activeSource?.id;
      if (sourceId == null) return false;
      return getIt<SourceVideoProfileResolver>().isVideoSource(sourceId);
    } catch (_) {
      return false;
    }
  }

  /// Central RBAC gate for deep links / detail / reader navigation.
  /// Fail-open when the cubit is unavailable (widget tests, early boot):
  /// locked adult/mixedAdult sources return `false` only when the gate
  /// is present and the session is locked.
  static bool isSourceAccessible(String? sourceId) {
    try {
      final id = sourceId?.trim() ?? '';
      if (id.isEmpty) return true;
      if (!getIt.isRegistered<WatchHubCubit>()) return true;
      return getIt<WatchHubCubit>().canAccessSource(id);
    } catch (_) {
      return true;
    }
  }

  static final GoRouter router = GoRouter(
    initialLocation: AppRoute.defaultRoute,
    debugLogDiagnostics: true,
    navigatorKey: navigatorKey,
    routes: [
      // Splash Screen
      GoRoute(
        path: AppRoute.splash,
        name: AppRoute.splashName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const SplashScreen(),
          kind: RouteKind.tab,
        ),
      ),

      // Home Screen
      GoRoute(
        path: AppRoute.home,
        name: AppRoute.homeName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const MainScreenScrollable(),
          kind: RouteKind.tab,
        ),
      ),

      // Search Screen
      GoRoute(
        path: AppRoute.search,
        name: AppRoute.searchName,
        pageBuilder: (context, state) {
          final query = state.uri.queryParameters['q'];
          final fromGlobal = state.uri.queryParameters['from'] == 'global';
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            SearchScreen(query: query, returnToHomeOnApply: fromGlobal),
            kind: RouteKind.forward,
          );
        },
      ),

      // Filter Data Screen
      GoRoute(
        path: AppRoute.filterData,
        name: AppRoute.filterDataName,
        pageBuilder: (context, state) {
          final filterType = state.uri.queryParameters['type'] ?? 'tag';
          final sourceId = state.uri.queryParameters['source'] ?? 'nhentai';
          final hideOtherTabs =
              state.uri.queryParameters['hideOtherTabs'] == 'true';
          final supportsExclude =
              state.uri.queryParameters['supportsExclude'] != 'false';

          // Safe type casting for List<FilterItem>
          List<FilterItem> selectedFilters = [];
          if (state.extra != null) {
            try {
              if (state.extra is List<FilterItem>) {
                selectedFilters = state.extra is List<FilterItem>
                    ? state.extra as List<FilterItem>
                    : <FilterItem>[];
              } else if (state.extra is List<dynamic>) {
                // Convert List<dynamic> to List<FilterItem>
                final dynamicList = state.extra as List<dynamic>?;
                selectedFilters = (dynamicList ?? <dynamic>[])
                    .whereType<FilterItem>()
                    .toList();
              }
            } catch (e) {
              // If casting fails, use empty list
              selectedFilters = [];
            }
          }

          return AppAnimations.animatedPageBuilder(
            context,
            state,
            FilterDataScreen(
              filterType: filterType,
              sourceId: sourceId,
              selectedFilters: selectedFilters,
              hideOtherTabs: hideOtherTabs,
              supportsExclude: supportsExclude,
            ),
            kind: RouteKind.upward,
          );
        },
      ),

      // Global Search Screen (must stay BEFORE '/search/:query')
      GoRoute(
        path: AppRoute.globalSearch,
        name: AppRoute.globalSearchName,
        pageBuilder: (context, state) {
          final query = state.uri.queryParameters['q'];
          final openedFromLocal = state.uri.queryParameters['from'] == 'local';
          final watchHub = getIt.isRegistered<WatchHubCubit>()
              ? getIt<WatchHubCubit>()
              : null;
          final child = GlobalSearchScreen(
            initialQuery: query,
            openedFromLocal: openedFromLocal,
            remoteConfigService: getIt<RemoteConfigService>(),
            sourceRegistry: getIt<ContentSourceRegistry>(),
            canAccessSourceOverride: watchHub?.canAccessSource,
            onSeeAllTap: (sourceId, activeQuery) async {
              watchHub?.exitCombinedHome();
              getIt<SourceCubit>().switchSource(sourceId);
              final trimmed = activeQuery.trim();
              final location = trimmed.isEmpty
                  ? '${AppRoute.search}?from=global'
                  : '${AppRoute.search}?q=${Uri.encodeComponent(trimmed)}&from=global';
              final applied = await context.push<bool>(location);
              if (applied == true && context.mounted) {
                context.pop(true);
              }
            },
          );
          final providers = <BlocProvider<dynamic>>[
            BlocProvider<GlobalSearchCubit>(
              create: (_) => getIt<GlobalSearchCubit>(),
            ),
            if (watchHub != null)
              BlocProvider<WatchHubCubit>.value(value: watchHub),
          ];
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            MultiBlocProvider(providers: providers, child: child),
            kind: RouteKind.forward,
          );
        },
      ),

      GoRoute(
        path: '${AppRoute.search}/:query',
        name: AppRoute.searchNameWithQuery,
        pageBuilder: (context, state) {
          final query = state.pathParameters['query']!;
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            SearchScreen(query: query),
            kind: RouteKind.forward,
          );
        },
      ),

      // Content by Tag Screen
      GoRoute(
        path: AppRoute.contentByTag,
        name: AppRoute.contentByTagName,
        pageBuilder: (context, state) {
          final query = state.uri.queryParameters['q'] ?? '';
          final displayLabel = state.uri.queryParameters['label'];
          final sourceId = resolveContentByTagSourceId(
            state.uri.queryParameters['src'],
          );
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            ContentByTagScreen(
              tagQuery: query,
              displayLabel: displayLabel,
              sourceId: sourceId,
            ),
            kind: RouteKind.forward,
          );
        },
      ),

      // Content Detail Screen
      GoRoute(
        path: AppRoute.contentDetail,
        name: AppRoute.contentDetailName,
        pageBuilder: (context, state) {
          final encodedId = state.pathParameters['id']!;
          final contentId = UriComponentUtils.safeDecode(encodedId);
          final sourceId = state.uri.queryParameters['sourceId'];
          final requestedLanguages = _parseRequestedLanguages(
            state.uri.queryParameters['langs'],
          );
          final preloaded = state.extra is Content
              ? state.extra as Content
              : null;
          // Central gate: locked sources render the lock notice instead of
          // the detail screen (deep links included).
          if (!isSourceAccessible(sourceId ?? preloaded?.sourceId)) {
            return AppAnimations.animatedPageBuilder(
              context,
              state,
              const _LockedSourceScreen(),
              kind: RouteKind.forward,
            );
          }
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            DetailScreen(
              contentId: contentId,
              sourceId: sourceId,
              preloadedContent: preloaded,
              requestedTranslatedLanguages: requestedLanguages,
              detailCubit: getIt<DetailCubit>(),
              favoriteCubitFactory: () => getIt<FavoriteCubit>(),
              tagBlacklistService: getIt<TagBlacklistService>(),
            ),
            kind: RouteKind.forward,
          );
        },
      ),

      // Reader Screen
      GoRoute(
        path: AppRoute.reader,
        name: AppRoute.readerName,
        pageBuilder: (context, state) {
          final contentId = UriComponentUtils.safeDecode(
            state.pathParameters['id'] ?? '',
          );
          final page =
              int.tryParse(state.uri.queryParameters['page'] ?? '1') ?? 1;
          final forceStartFromBeginning =
              state.uri.queryParameters['forceStartFromBeginning'] == 'true';
          final sourceId = state.uri.queryParameters['sourceId'];
          final extra = asReaderRouteExtra(state.extra);

          // Extract content, imageMetadata, and chapterData from extra
          final content = readReaderContent(extra?['content'] ?? state.extra);
          final imageMetadata = readReaderImageMetadata(
            extra?['imageMetadata'],
          );
          final chapterData = readReaderChapterData(extra?['chapterData']);
          final parentContent = readReaderContent(extra?['parentContent']);
          // Central gate: locked sources render the lock notice instead of
          // opening the reader (deep links & history resume included).
          if (!isSourceAccessible(
            sourceId ?? content?.sourceId ?? parentContent?.sourceId,
          )) {
            return AppAnimations.animatedPageBuilder(
              context,
              state,
              const _LockedSourceScreen(),
              kind: RouteKind.forward,
            );
          }
          final allChapters = readReaderChapters(extra?['allChapters']);
          final currentChapter = readReaderChapter(extra?['currentChapter']);
          final activeChapterLanguage = readReaderActiveChapterLanguage(
            extra?['activeChapterLanguage'],
          );
          final fromOffline =
              state.uri.queryParameters['fromOffline'] == 'true' ||
              readReaderFromOffline(extra?['fromOffline']);

          return AppAnimations.animatedPageBuilder(
            context,
            state,
            BlocProvider<ReaderCubit>(
              create: (_) => getIt<ReaderCubit>(),
              child: ReaderScreen(
                contentId: contentId,
                sourceId: sourceId,
                initialPage: page,
                forceStartFromBeginning: forceStartFromBeginning,
                preloadedContent: content,
                imageMetadata: imageMetadata,
                chapterData: chapterData,
                parentContent: parentContent,
                allChapters: allChapters,
                currentChapter: currentChapter,
                activeChapterLanguage: activeChapterLanguage,
                fromOffline: fromOffline,
              ),
            ),
            kind: RouteKind.forward,
          );
        },
      ),

      // Reader PDF Screen
      GoRoute(
        path: '/reader_pdf',
        name: 'reader_pdf',
        pageBuilder: (context, state) {
          final extra = state.extra is Map<String, dynamic>
              ? state.extra as Map<String, dynamic>
              : <String, dynamic>{};
          final filePath = extra['filePath'] as String? ?? '';
          final contentId = extra['contentId'] as String? ?? '';
          final title = extra['title'] as String? ?? '';

          return AppAnimations.animatedPageBuilder(
            context,
            state,
            ReaderPdfScreen(
              filePath: filePath,
              contentId: contentId,
              title: title,
            ),
            kind: RouteKind.forward,
          );
        },
      ),

      // Favorites Screen (Bookmarks vs Watchlist via `?tab=`).
      GoRoute(
        path: AppRoute.favorites,
        name: AppRoute.favoritesName,
        pageBuilder: (context, state) {
          final tab = state.uri.queryParameters['tab']?.toLowerCase();
          final initialScope = switch (tab) {
            'watchlist' => FavoritesMediaScope.watchlist,
            'bookmarks' => FavoritesMediaScope.bookmarks,
            _ =>
              _activeSourceIsVideo()
                  ? FavoritesMediaScope.watchlist
                  : FavoritesMediaScope.bookmarks,
          };
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            FavoritesScreen(initialScope: initialScope),
            kind: RouteKind.tab,
          );
        },
      ),

      // Downloads Screen
      GoRoute(
        path: AppRoute.downloads,
        name: AppRoute.downloadsName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          DownloadsScreen(
            remoteConfigService: getIt<RemoteConfigService>(),
            offlineContentManager: getIt<OfflineContentManager>(),
          ),
          kind: RouteKind.tab,
        ),
      ),
      GoRoute(
        path: AppRoute.downloadRange,
        name: AppRoute.downloadRangeName,
        pageBuilder: (context, state) {
          final args = state.extra as Map<String, dynamic>? ?? const {};
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            DownloadRangeScreen(
              totalPages: (args['totalPages'] as int?) ?? 1,
              contentTitle: (args['contentTitle'] as String?) ?? '',
              scopeTitle: args['scopeTitle'] as String?,
              scopeDescription: args['scopeDescription'] as String?,
            ),
          );
        },
      ),

      // Offline Content Screen
      GoRoute(
        path: AppRoute.offline,
        name: AppRoute.offlineName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const OfflineContentScreen(),
          kind: RouteKind.tab,
        ),
      ),
      GoRoute(
        path: AppRoute.offlineSeriesDetail,
        name: AppRoute.offlineSeriesDetailName,
        pageBuilder: (context, state) {
          final contentGroup = state.extra;
          final typedContentGroup = contentGroup is ContentGroup
              ? contentGroup
              : null;
          final sourceId = state.uri.queryParameters['source'];
          final baseTitle = state.uri.queryParameters['title'];
          if (typedContentGroup == null &&
              (sourceId == null ||
                  sourceId.isEmpty ||
                  baseTitle == null ||
                  baseTitle.isEmpty)) {
            throw ArgumentError(
              'Offline series detail requires ContentGroup or source/title query params.',
            );
          }

          return AppAnimations.animatedPageBuilder(
            context,
            state,
            OfflineSeriesDetailScreen(
              initialContentGroup: typedContentGroup,
              sourceId:
                  sourceId ?? typedContentGroup!.representativeContent.sourceId,
              baseTitle: baseTitle ?? typedContentGroup!.baseTitle,
              service: getIt<OfflineSeriesDetailService>(),
              offlineSearchCubit: getIt<OfflineSearchCubit>(),
              downloadBloc: getIt<DownloadBloc>(),
            ),
            kind: RouteKind.forward,
          );
        },
      ),

      // History Screen (Reading vs Watching via `?tab=`).
      GoRoute(
        path: AppRoute.history,
        name: AppRoute.historyName,
        pageBuilder: (context, state) {
          final tab = state.uri.queryParameters['tab']?.toLowerCase();
          final sourceFilter = state.uri.queryParameters['source'];
          final initialTab = switch (tab) {
            'watching' => HistoryTab.watching,
            'reading' => HistoryTab.reading,
            _ =>
              _activeSourceIsVideo() ? HistoryTab.watching : HistoryTab.reading,
          };
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            HistoryScreen(
              initialTab: initialTab,
              initialSourceId: sourceFilter,
            ),
            kind: RouteKind.tab,
          );
        },
      ),

      // Settings Screen
      GoRoute(
        path: AppRoute.settings,
        name: AppRoute.settingsName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const SettingsScreen(),
          kind: RouteKind.upward,
        ),
      ),

      // Tags Screen
      GoRoute(
        path: AppRoute.tags,
        name: AppRoute.tagsName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          Scaffold(
            body: Center(
              child: Text(AppLocalizations.of(context)!.tagsScreenPlaceholder),
            ),
          ),
          kind: RouteKind.tab,
        ),
      ),

      // Artists Screen
      GoRoute(
        path: AppRoute.artists,
        name: AppRoute.artistsName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          Scaffold(
            body: Center(
              child: Text(
                AppLocalizations.of(context)!.artistsScreenPlaceholder,
              ),
            ),
          ),
          kind: RouteKind.tab,
        ),
      ),

      // Tag Detail Screen
      GoRoute(
        path: AppRoute.tagDetail,
        name: AppRoute.tagDetailName,
        pageBuilder: (context, state) {
          final tagType = state.uri.queryParameters['tagType'] ?? 'tag';
          final slug = state.uri.queryParameters['slug'] ?? '';
          final sourceId = state.uri.queryParameters['sourceId'] ?? 'nhentai';
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            TagDetailScreen(tagType: tagType, slug: slug, sourceId: sourceId),
            kind: RouteKind.forward,
          );
        },
      ),

      // Status Screen
      GoRoute(
        path: AppRoute.status,
        name: AppRoute.statusName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          Scaffold(
            body: Center(
              child: Text(
                AppLocalizations.of(context)!.statusScreenPlaceholder,
              ),
            ),
          ),
          kind: RouteKind.tab,
        ),
      ),

      // About Screen
      GoRoute(
        path: AppRoute.about,
        name: AppRoute.aboutName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const AboutScreen(),
          kind: RouteKind.upward,
        ),
      ),

      // DoH Test Screen
      GoRoute(
        path: AppRoute.dohTest,
        name: AppRoute.dohTestName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const DohTestPage(),
          kind: RouteKind.forward,
        ),
      ),
      // Legacy Main Screen route for backward compatibility
      GoRoute(
        path: AppRoute.main,
        name: AppRoute.mainName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const MainScreenScrollable(),
          kind: RouteKind.tab,
        ),
      ),

      // Crotpedia Login Screen
      GoRoute(
        path: AppRoute.crotpediaLogin,
        name: 'crotpedia-login',
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          SourceLoginPage(
            sourceId: 'crotpedia',
            sourceAuthCubitFactory: () => getIt<SourceAuthCubit>(),
          ),
          kind: RouteKind.forward,
        ),
      ),

      // Generic Source Login Screen (config-driven)
      GoRoute(
        path: AppRoute.sourceLogin,
        name: AppRoute.sourceLoginName,
        pageBuilder: (context, state) {
          final sourceId = state.uri.queryParameters['source'] ?? 'nhentai';
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            SourceLoginPage(
              sourceId: sourceId,
              sourceAuthCubitFactory: () => getIt<SourceAuthCubit>(),
            ),
            kind: RouteKind.forward,
          );
        },
      ),
      GoRoute(
        path: AppRoute.captchaSolver,
        name: AppRoute.captchaSolverName,
        pageBuilder: (context, state) {
          final extra = state.extra;
          if (extra is! Map<String, dynamic>) {
            throw ArgumentError(
              'Captcha solver requires provider/siteKey route extra.',
            );
          }

          final provider = extra['provider'] as String?;
          final siteKey = extra['siteKey'] as String?;
          final baseUrl = extra['baseUrl'] as String?;
          if (provider == null || siteKey == null) {
            throw ArgumentError(
              'Captcha solver route extra must include provider and siteKey.',
            );
          }

          return AppAnimations.animatedPageBuilder(
            context,
            state,
            CaptchaSolverPage(
              provider: provider,
              siteKey: siteKey,
              baseUrl: baseUrl,
            ),
            kind: RouteKind.upward,
          );
        },
      ),

      // Source directory list (`ui.directory` side-menu entry).
      GoRoute(
        path: AppRoute.sourceDirectory,
        name: AppRoute.sourceDirectoryName,
        pageBuilder: (context, state) {
          final sourceId = state.uri.queryParameters['sourceId']?.trim() ?? '';
          if (sourceId.isEmpty || !isSourceAccessible(sourceId)) {
            return AppAnimations.animatedPageBuilder(
              context,
              state,
              _SourceUnavailableScreen(
                messageKey: AppLocalizations.of(context)!
                    .directorySourceNotAccessible,
              ),
              kind: RouteKind.forward,
            );
          }
          DirectorySpec? spec;
          try {
            spec = getIt<SourceVideoProfileResolver>().directoryFor(sourceId);
          } catch (_) {
            spec = null;
          }
          if (spec == null) {
            return AppAnimations.animatedPageBuilder(
              context,
              state,
              _SourceUnavailableScreen(
                messageKey: AppLocalizations.of(context)!.directoryNotAvailable,
              ),
              kind: RouteKind.forward,
            );
          }
          // Route-owned cubit: created once per navigation and closed
          // with the route, so screen rebuilds can never leak
          // or recreate it. Copied to a non-nullable local so the
          // provider closure captures a promoted value.
          final directorySpec = spec;
          return AppAnimations.animatedPageBuilder(
            context,
            state,
            BlocProvider(
              create: (_) {
                final cubit = getIt<SourceDirectoryCubit>();
                cubit.load(directorySpec);
                return cubit;
              },
              child: SourceDirectoryScreen(spec: directorySpec),
            ),
            kind: RouteKind.forward,
          );
        },
      ),

      // Crotpedia Genre List
      GoRoute(
        path: AppRoute.crotpediaGenreList,
        name: AppRoute.crotpediaGenreListName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const CrotpediaGenreListScreen(),
          kind: RouteKind.forward,
        ),
      ),

      // Crotpedia Doujin List
      GoRoute(
        path: AppRoute.crotpediaDoujinList,
        name: AppRoute.crotpediaDoujinListName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const CrotpediaDoujinListScreen(),
          kind: RouteKind.forward,
        ),
      ),

      // Crotpedia Request List
      GoRoute(
        path: AppRoute.crotpediaRequestList,
        name: AppRoute.crotpediaRequestListName,
        pageBuilder: (context, state) => AppAnimations.animatedPageBuilder(
          context,
          state,
          const CrotpediaRequestListScreen(),
          kind: RouteKind.forward,
        ),
      ),

      // Crotpedia Donation (Handler)
      GoRoute(
        path: AppRoute.crotpediaDonation,
        name: AppRoute.crotpediaDonationName,
        redirect: (context, state) {
          // This is a bit hacky for a route, but useful for menu consistency
          // Better handled in the onTap handler, but here for completeness if deep linked
          launchUrl(
            Uri.parse('https://trakteer.id/crotpedia/tip'),
            mode: LaunchMode.externalApplication,
          );
          return null;
        },
      ),
    ],

    // Error handling
    errorBuilder: (context, state) => Scaffold(
      appBar: AppBar(title: Text(AppLocalizations.of(context)!.pageNotFound)),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 64, color: Colors.red),
            const SizedBox(height: 16),
            Text(
              AppLocalizations.of(context)!
                  .pageNotFoundWithUri(state.uri.toString()),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: () => context.go(AppRoute.home),
              child: Text(AppLocalizations.of(context)!.goHome),
            ),
          ],
        ),
      ),
    ),
  );

  // Navigation helper methods
  static void goToHome(BuildContext context) {
    context.go(AppRoute.home);
  }

  static void goToSearch(BuildContext context) {
    context.push(AppRoute.search);
  }

  /// Resolve a `src` query value for ContentByTag deep links: honored only
  /// when the source is registered AND accessible (RBAC). Locked or
  /// unknown ids fall back to the active source (null) — never dispatch to
  /// an unregistered/inaccessible source from a crafted link.
  @visibleForTesting
  static String? resolveContentByTagSourceId(String? src) {
    final id = src?.trim();
    if (id == null || id.isEmpty) return null;
    try {
      if (!getIt.isRegistered<ContentSourceRegistry>()) return null;
      if (!getIt<ContentSourceRegistry>().hasSource(id)) return null;
    } catch (_) {
      return null;
    }
    if (!isSourceAccessible(id)) return null;
    return id;
  }

  static void goToContentByTag(
    BuildContext context,
    String tagQuery, {
    String? displayLabel,
    String? sourceId,
  }) {
    final encodedQuery = Uri.encodeQueryComponent(tagQuery);
    final encodedLabel = displayLabel == null
        ? null
        : Uri.encodeQueryComponent(displayLabel);
    final labelQuery = (encodedLabel == null || encodedLabel.isEmpty)
        ? ''
        : '&label=$encodedLabel';
    final src = sourceId?.trim() ?? '';
    final srcQuery = src.isEmpty ? '' : '&src=${Uri.encodeQueryComponent(src)}';
    context.push(
      '${AppRoute.contentByTag}?q=$encodedQuery$labelQuery$srcQuery',
    );
  }

  static Future<SearchFilter?> goToContentDetail(
    BuildContext context,
    String contentId, {
    String? sourceId,
    Content? content,
    List<String>? requestedTranslatedLanguages,
  }) async {
    // Central gate: locked sources never navigate (callers may show the
    // lock notice; the route builder renders one as a backstop).
    if (!isSourceAccessible(sourceId ?? content?.sourceId)) return null;
    final encodedContentId = Uri.encodeComponent(contentId);
    final langsParam = (requestedTranslatedLanguages ?? const <String>[])
        .map((l) => l.trim().toLowerCase())
        .where((l) => l.isNotEmpty)
        .join(',');
    final params = <String, String>{};
    if (sourceId != null) params['sourceId'] = sourceId;
    if (langsParam.isNotEmpty) params['langs'] = langsParam;
    final location = params.isEmpty
        ? '/content/$encodedContentId'
        : Uri(
            path: '/content/$encodedContentId',
            queryParameters: params,
          ).toString();
    return await context.push<SearchFilter>(location, extra: content);
  }

  /// Parses the `langs` query parameter (`en,id`) back into normalized
  /// language codes. Visible for testing.
  @visibleForTesting
  static List<String>? parseRequestedLanguagesForTesting(String? raw) =>
      _parseRequestedLanguages(raw);

  static List<String>? _parseRequestedLanguages(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final langs = raw
        .split(',')
        .map((l) => l.trim().toLowerCase())
        .where((l) => l.isNotEmpty)
        .toList();
    return langs.isEmpty ? null : langs;
  }

  static Future<void> goToReader(
    BuildContext context,
    String contentId, {
    String? sourceId,
    int page = 1,
    bool forceStartFromBeginning = false,
    Content? content,
    List<ImageMetadata>? imageMetadata,
    ChapterData? chapterData,
    Content? parentContent, // Parent series for chapter mode
    List<Chapter>? allChapters, // All chapters for navigation
    Chapter? currentChapter,
    String? activeChapterLanguage,
    bool fromOffline = false,
  }) {
    // Current chapter being read
    final encodedContentId = Uri.encodeComponent(contentId);
    final offlineParam = fromOffline ? '&fromOffline=true' : '';
    final sourceParam = (sourceId != null && sourceId.trim().isNotEmpty)
        ? '&sourceId=${Uri.encodeComponent(sourceId.trim())}'
        : '';
    return context.push(
      '/reader/$encodedContentId?page=$page&forceStartFromBeginning=$forceStartFromBeginning$offlineParam$sourceParam',
      extra: buildReaderRouteExtra(
        content: content,
        imageMetadata: imageMetadata,
        chapterData: chapterData,
        parentContent: parentContent,
        allChapters: allChapters,
        currentChapter: currentChapter,
        activeChapterLanguage: activeChapterLanguage,
        fromOffline: fromOffline,
      ),
    );
  }

  static void goToReaderPdf(
    BuildContext context, {
    required String filePath,
    required String contentId,
    required String title,
  }) {
    context.push(
      '/reader_pdf',
      extra: {'filePath': filePath, 'contentId': contentId, 'title': title},
    );
  }

  static void goToFavorites(BuildContext context, {String? tab}) {
    final location = tab == null
        ? AppRoute.favorites
        : Uri(
            path: AppRoute.favorites,
            queryParameters: {'tab': tab},
          ).toString();
    context.go(location);
  }

  static void goToDownloads(BuildContext context) {
    context.go(AppRoute.downloads);
  }

  /// Opens the searchable side-menu directory list for [sourceId].
  /// No-op when the source is gated (locked watch role, unknown id).
  static void goToSourceDirectory(BuildContext context, String sourceId) {
    if (!isSourceAccessible(sourceId)) return;
    try {
      final spec = getIt<SourceVideoProfileResolver>().directoryFor(sourceId);
      if (spec == null) return;
    } catch (_) {
      return;
    }
    context.push(
      Uri(
        path: AppRoute.sourceDirectory,
        queryParameters: {'sourceId': sourceId},
      ).toString(),
    );
  }

  static Future<(int, int)?> goToDownloadRange(
    BuildContext context, {
    required int totalPages,
    required String contentTitle,
    String? scopeTitle,
    String? scopeDescription,
  }) {
    return context.push<(int, int)>(
      AppRoute.downloadRange,
      extra: {
        'totalPages': totalPages,
        'contentTitle': contentTitle,
        'scopeTitle': scopeTitle,
        'scopeDescription': scopeDescription,
      },
    );
  }

  static void goToOffline(BuildContext context) {
    context.go(AppRoute.offline);
  }

  static Future<bool?> goToOfflineSeriesDetail(
    BuildContext context,
    ContentGroup contentGroup,
  ) {
    final location = Uri(
      path: AppRoute.offlineSeriesDetail,
      queryParameters: {
        'source': contentGroup.representativeContent.sourceId,
        'title': contentGroup.baseTitle,
      },
    ).toString();
    return context.push<bool>(location, extra: contentGroup);
  }

  static void goToHistory(
    BuildContext context, {
    String? tab,
    String? sourceId,
  }) {
    final params = <String, String>{
      'tab': ?tab,
      if (sourceId != null && sourceId.isNotEmpty) 'source': sourceId,
    };
    final location = params.isEmpty
        ? AppRoute.history
        : Uri(path: AppRoute.history, queryParameters: params).toString();
    context.go(location);
  }

  static void goToSettings(BuildContext context) {
    context.go(AppRoute.settings);
  }

  static void goToDohTest(BuildContext context) {
    context.push(AppRoute.dohTest);
  }

  static void goToTags(BuildContext context) {
    context.go(AppRoute.tags);
  }

  static void goToArtists(BuildContext context) {
    context.go(AppRoute.artists);
  }

  static void goToStatus(BuildContext context) {
    context.go(AppRoute.status);
  }

  static void goToAbout(BuildContext context) {
    context.go(AppRoute.about);
  }

  static void goToCrotpediaLogin(BuildContext context) {
    context.push(AppRoute.crotpediaLogin);
  }

  static void goToSourceLogin(BuildContext context, String sourceId) {
    context.push('${AppRoute.sourceLogin}?source=$sourceId');
  }

  static Future<String?> goToCaptchaSolver(
    BuildContext context, {
    required String provider,
    required String siteKey,
    String? baseUrl,
  }) {
    return context.push<String>(
      AppRoute.captchaSolver,
      extra: <String, dynamic>{
        'provider': provider,
        'siteKey': siteKey,
        'baseUrl': baseUrl,
      },
    );
  }

  static Future<List<FilterItem>?> goToFilterData(
    BuildContext context, {
    required String filterType,
    required List<FilterItem> selectedFilters,
    String sourceId = 'nhentai',
    bool hideOtherTabs = false,
    bool supportsExclude = true,
  }) async {
    try {
      final result = await context.push(
        '${AppRoute.filterData}?type=$filterType&source=$sourceId&hideOtherTabs=$hideOtherTabs&supportsExclude=$supportsExclude',
        extra: selectedFilters,
      );

      // Ensure result is properly typed
      if (result is List<FilterItem>) {
        return result;
      } else if (result is List) {
        return result.whereType<FilterItem>().toList();
      }

      return null;
    } catch (e) {
      // Log error and return null
      Logger().e('AppRouter.goToFilterData error: $e');
      return null;
    }
  }

  // Additional navigation helper methods for better navigation flow
  static void goBackWithResult<T>(BuildContext context, T result) {
    context.pop(result);
  }

  static void goBack(BuildContext context) {
    context.pop();
  }

  static bool canPop(BuildContext context) {
    return context.canPop();
  }

  // Navigation method specifically for returning from FilterDataScreen
  static void returnFromFilterData(
    BuildContext context,
    List<FilterItem> selectedFilters,
  ) {
    try {
      // Ensure we're passing the correct type
      final typedFilters = List<FilterItem>.from(selectedFilters);
      context.pop(typedFilters);
    } catch (e) {
      Logger().e('AppRouter.returnFromFilterData error: $e');
      context.pop(<FilterItem>[]);
    }
  }

  // Navigation method for canceling FilterDataScreen
  static void cancelFilterData(BuildContext context) {
    context.pop();
  }
}

/// Generic unavailable notice for guarded routes (e.g. the `/directory`
/// route when the source is locked or has no `ui.directory` entry).
class _SourceUnavailableScreen extends StatelessWidget {
  const _SourceUnavailableScreen({required this.messageKey});

  final String messageKey;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.list_alt_rounded,
                size: 64,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 16),
              Text(
                messageKey,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => context.go(AppRoute.home),
                child: Text(l10n.goHome),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Lock notice rendered by the content-detail route when the central RBAC
/// gate refuses the source (locked adult/mixedAdult deep link).
class _LockedSourceScreen extends StatelessWidget {
  const _LockedSourceScreen();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_rounded,
                size: 64,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 16),
              Text(
                l10n.contentLockedMessage,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => context.go(AppRoute.home),
                child: Text(l10n.goHome),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
