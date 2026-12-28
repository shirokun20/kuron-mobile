import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:dio/dio.dart';
import 'package:native_dio_adapter/native_dio_adapter.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nhasixapp/data/datasources/local/database_helper.dart';
import 'package:nhasixapp/data/datasources/local/local_data_source.dart';
import 'package:nhasixapp/data/datasources/remote/cloudflare_bypass_no_webview.dart';
import 'package:nhasixapp/core/services/anomaly/anomaly_store.dart';
import 'package:nhasixapp/presentation/pages/settings/anomaly/anomaly_store_adapter.dart';
import 'package:nhasixapp/presentation/pages/settings/anomaly/anomaly_store_contract.dart';
import 'package:nhasixapp/presentation/pages/settings/anomaly/error_log_adapter.dart';
import 'package:nhasixapp/presentation/pages/settings/anomaly/error_log_contract.dart';
import 'package:nhasixapp/core/services/error_log/error_log.dart';
import 'package:nhasixapp/core/services/error_log/video_diagnostic_bridge.dart';
import 'package:nhasixapp/presentation/reader/state/reader_cubit.dart';
import 'package:nhasixapp/presentation/reader/state/reader_prefetch_cubit.dart';
import 'package:nhasixapp/presentation/reader/state/reader_translation_cubit.dart';
import 'package:nhasixapp/presentation/cubits/favorite/favorite_cubit.dart';
import 'package:nhasixapp/presentation/cubits/recommendations/recommendation_cubit.dart';
import 'package:nhasixapp/presentation/cubits/recommendations/recommendation_refresh_bus.dart';

import 'package:nhasixapp/core/services/offline_series_detail_service.dart';
import 'package:nhasixapp/core/services/favorite_cover_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:logger/logger.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_special/kuron_special.dart';

import 'package:kuron_native/kuron_native.dart';

// Core Network
import 'package:nhasixapp/core/network/http_client_manager.dart';
import 'package:nhasixapp/core/network/kuron_user_agent.dart';

// Core Utils
import 'package:nhasixapp/core/utils/tag_data_manager.dart';
import 'package:nhasixapp/core/utils/native_theme_helper.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/core/config/source_loader.dart';
import 'package:nhasixapp/core/network/source_health_monitor.dart';
import 'package:nhasixapp/core/di/webview_session_registry.dart';

// Data Sources
import 'package:nhasixapp/data/datasources/remote/remote_data_source.dart';
import 'package:nhasixapp/data/datasources/remote/anti_detection.dart';
import 'package:nhasixapp/data/datasources/remote/nhentai_scraper.dart';
import 'package:nhasixapp/data/datasources/remote/tags/tags_remote_data_source.dart';
import 'package:nhasixapp/data/datasources/local/tag_data_source.dart';
import 'package:nhasixapp/data/datasources/remote/request_rate_manager.dart';
import 'package:nhasixapp/data/datasources/local/doujin_list_dao.dart';
import 'package:nhasixapp/data/repositories/ai_provider_repository_impl.dart';
import 'package:nhasixapp/data/repositories/ai/ai_model_catalog.dart';
import 'package:nhasixapp/data/repositories/reader_image_repository_impl.dart';
import 'package:nhasixapp/data/repositories/translation_cache_repository_impl.dart';
import 'package:nhasixapp/data/repositories/glossary_repository_impl.dart';
import 'package:nhasixapp/data/repositories/ai/mosaic_builder.dart';
import 'package:nhasixapp/data/repositories/ai/fallback_image_handler.dart';
import 'package:nhasixapp/data/repositories/ai/ai_provider_factory.dart';

// BLoCs
import 'package:nhasixapp/presentation/blocs/splash/splash_bloc.dart';
import 'package:nhasixapp/presentation/blocs/home/home_bloc.dart';
import 'package:nhasixapp/presentation/blocs/content/content_bloc.dart';
import 'package:nhasixapp/presentation/search/state/search/search_bloc.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';

// Cubits
import 'package:nhasixapp/presentation/cubits/cubits.dart';
import 'package:nhasixapp/presentation/cubits/offline_search/offline_search_cubit.dart';
import 'package:nhasixapp/presentation/cubits/theme/theme_cubit.dart';
import 'package:nhasixapp/presentation/cubits/update/update_cubit.dart';
import 'package:nhasixapp/presentation/cubits/crotpedia_feature/crotpedia_feature_cubit.dart';
import 'package:nhasixapp/presentation/cubits/tag_detail/tag_detail_cubit.dart';
import 'package:nhasixapp/presentation/cubits/comments/comments_cubit.dart';

// Repositories
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/repositories/crotpedia/crotpedia_feature_repository.dart';
import 'package:nhasixapp/domain/repositories/tag_repository.dart';
import 'package:nhasixapp/data/repositories/content_repository_impl.dart';
import 'package:nhasixapp/data/repositories/user_data_repository_impl.dart';
import 'package:nhasixapp/data/repositories/video_playback_repository_impl.dart';
import 'package:nhasixapp/domain/repositories/video_playback_repository.dart';
import 'package:nhasixapp/data/repositories/recommendation_repository_impl.dart';
import 'package:nhasixapp/data/repositories/combined_home_repository_impl.dart';
import 'package:nhasixapp/data/repositories/global_search_repository_impl.dart';
import 'package:nhasixapp/domain/repositories/global_search_repository.dart';
import 'package:nhasixapp/domain/usecases/search/global_search_usecase.dart';
import 'package:nhasixapp/presentation/search/state/global_search/global_search_cubit.dart';
import 'package:nhasixapp/data/repositories/settings_repository_impl.dart';
import 'package:nhasixapp/data/repositories/reader_settings_repository_impl.dart';
import 'package:nhasixapp/data/repositories/reader_repository_impl.dart';
import 'package:nhasixapp/data/repositories/crotpedia/crotpedia_feature_repository_impl.dart';
import 'package:nhasixapp/data/repositories/tag_repository_impl.dart';

// Use Cases
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/reader/get_reader_position_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_reader_position_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/clear_all_reader_positions_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/get_reader_settings_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_reader_settings_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_glossary_entry_usecase.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/content/get_comments_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/favorites_usecases.dart';
import 'package:nhasixapp/domain/usecases/favorites/get_favorite_collections_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/create_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/rename_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/delete_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/add_to_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/add_batch_to_favorite_collections_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/remove_batch_from_favorite_collection_usecase.dart';
import 'package:nhasixapp/domain/usecases/downloads/downloads_usecases.dart';
import 'package:nhasixapp/domain/usecases/history/add_to_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader_identity/reader_identity_usecases.dart';
import 'package:nhasixapp/presentation/cubits/streak/streak_cubit.dart';
import 'package:nhasixapp/domain/usecases/recommendations/recommendations_usecases.dart';
import 'package:nhasixapp/domain/usecases/combined_home/combined_home_usecases.dart';
import 'package:nhasixapp/domain/usecases/history/get_all_chapter_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/get_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/clear_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/watch_progress_usecases.dart';
import 'package:nhasixapp/domain/usecases/history/remove_history_item_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/get_history_count_usecase.dart';
import 'package:nhasixapp/domain/usecases/settings/get_user_preferences_usecase.dart';
import 'package:nhasixapp/domain/usecases/settings/save_user_preferences_usecase.dart';
import 'package:nhasixapp/domain/usecases/crotpedia/get_genre_list_usecase.dart';
import 'package:nhasixapp/domain/usecases/crotpedia/get_doujin_list_usecase.dart';
import 'package:nhasixapp/domain/usecases/crotpedia/get_request_list_usecase.dart';
import 'package:nhasixapp/domain/usecases/imports/import_zip_usecase.dart';
import 'package:nhasixapp/domain/usecases/imports/import_nclient_backup_usecase.dart';
import 'package:nhasixapp/domain/usecases/exports/export_kuron_backup_usecase.dart';
import 'package:nhasixapp/domain/usecases/exports/kuron_backup_parser.dart';
import 'package:nhasixapp/domain/usecases/exports/restore_kuron_backup_usecase.dart';
import 'package:nhasixapp/domain/usecases/tags/get_tags_by_type_usecase.dart';
import 'package:nhasixapp/domain/usecases/tags/get_tag_autocomplete_usecase.dart';
import 'package:nhasixapp/domain/usecases/tags/get_tag_detail_usecase.dart';

// Services
import 'package:nhasixapp/core/services/native_download_service.dart';
import 'package:nhasixapp/core/services/native_pdf_service.dart';
import 'package:nhasixapp/core/services/native_backup_service.dart';
import 'package:nhasixapp/core/services/native_zip_import_service.dart';
import 'package:nhasixapp/core/services/native_pdf_reader_service.dart';
import 'package:nhasixapp/core/services/download_service.dart';

import 'package:nhasixapp/core/services/github_release_stats_service.dart';
import 'package:nhasixapp/core/services/update_service.dart';
import 'package:nhasixapp/core/services/language_service.dart';
import 'package:nhasixapp/core/services/video_download_coordinator.dart';
import 'package:nhasixapp/core/services/hls_download_service.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/pdf_conversion_service.dart';
import 'package:nhasixapp/core/services/pdf_conversion_queue_manager.dart';
import 'package:nhasixapp/core/services/history_cleanup_service.dart';
import 'package:nhasixapp/core/services/preferences_service.dart';
import 'package:nhasixapp/core/services/analytics_service.dart';
import 'package:nhasixapp/core/services/detail_cache_service.dart';
import 'package:nhasixapp/core/services/source_directory_cache_service.dart';
import 'package:nhasixapp/core/services/request_deduplication_service.dart';
import 'package:nhasixapp/core/services/app_update_service.dart';
import 'package:nhasixapp/core/services/image_cache_service.dart';
import 'package:nhasixapp/core/services/memory_budget_coordinator.dart';
import 'package:nhasixapp/core/services/header_inspector_service.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';
import 'package:nhasixapp/core/services/export_service.dart';
import 'package:nhasixapp/core/services/legal_content_service.dart';
import 'package:nhasixapp/core/services/source_auth_service.dart';
import 'package:nhasixapp/core/services/tag_blacklist_service.dart';
import 'package:nhasixapp/core/services/app_privacy_overlay_service.dart';
import 'package:nhasixapp/core/services/source_installer_service.dart';
import 'package:nhasixapp/data/datasources/reader_image_pipeline.dart';
import 'package:nhasixapp/data/datasources/remote/ehentai_reader_datasource.dart';
import 'package:nhasixapp/data/datasources/remote/search/dynamic_form_remote_option_datasource.dart';
import 'package:nhasixapp/presentation/search/state/dynamic_form_search/dynamic_form_search_cubit.dart';
import 'package:nhasixapp/data/repositories/app_lock_repository_impl.dart';
import 'package:nhasixapp/domain/repositories/app_lock_repository.dart';
import 'package:nhasixapp/core/services/cache/cache_manager.dart'
    as multi_cache;

final getIt = GetIt.instance;

// Initialize all dependencies
Future<void> setupLocator() async {
  // Item 208 — kuron_special cannot read the app ThemeCubit (package
  // boundary), so hand it live theme-color providers once at startup.
  // Plain function pointers: no BuildContext, no listener retention.
  WebViewThemeColors.backgroundProvider = () =>
      NativeThemeHelper.backgroundColorHex;
  WebViewThemeColors.textProvider = () => NativeThemeHelper.textColorHex;
  await _setupExternalDependencies();
  _setupCore();
  _setupServices();
  _setupDataSources();
  _setupRepositories();
  _setupUseCases();
  _setupBlocs();
  _setupCubits();
  // Item #227 — app-lifetime sink for native Web Page diagnostics.
  // Attach is opt-in gated inside the bridge (no subscription and no
  // native collection while ErrorLog is disabled); teardown via
  // teardownLocator() detaches cleanly.
  unawaited(
    getIt<VideoDiagnosticBridge>().attach(
      KuronNative.instance.videoDiagnosticEvents,
    ),
  );
}

/// Tears down the locator: detaches the diagnostic bridge subscription
/// (and native collection flag) before resetting registrations, so no
/// stream subscription or enabled-listener leaks across resets.
Future<void> teardownLocator() async {
  if (getIt.isRegistered<VideoDiagnosticBridge>()) {
    await getIt<VideoDiagnosticBridge>().detach();
  }
  await getIt.reset();
}

// Setup external dependencies that require async initialization
Future<void> _setupExternalDependencies() async {
  // SharedPreferences
  final sharedPreferences = await SharedPreferences.getInstance();
  getIt.registerSingleton<SharedPreferences>(sharedPreferences);

  final packageInfo = await PackageInfo.fromPlatform();
  getIt.registerSingleton<PackageInfo>(packageInfo);

  // PreferencesService - Wrapper for SharedPreferences
  getIt.registerLazySingleton<PreferencesService>(
    () =>
        PreferencesService(getIt<SharedPreferences>(), logger: getIt<Logger>()),
  );

  // Connectivity
  getIt.registerLazySingleton<Connectivity>(() => Connectivity());
}

// Setup core utilities and services
void _setupCore() {
  // Logger - Using Singleton (not LazySingleton) to ensure it's immediately available
  final logger = Logger(
    // Hybrid output: single-line for routine traffic (debug/info/warning),
    // full boxes only for errors. Kills logcat flooding from hot paths
    // (per-image HTTP logs, prefetch, path resolution) while keeping
    // rich error context with stack traces.
    printer: HybridPrinter(
      SimplePrinter(),
      error: PrettyPrinter(
        methodCount: 2,
        errorMethodCount: 8,
        lineLength: 120,
        colors: true,
        printEmojis: true,
        dateTimeFormat: DateTimeFormat.onlyTimeAndSinceStart,
      ),
    ),
  );
  getIt.registerSingleton<Logger>(logger);

  // HTTP Client (Dio) - Using singleton manager
  final packageInfo = getIt<PackageInfo>();
  final dio = HttpClientManager.initializeHttpClient(
    logger: logger,
    userAgent: KuronUserAgent.fromPackageInfo(packageInfo),
  );
  getIt.registerSingleton<Dio>(dio);

  // Favorite cover store (Item #229): durable covers under app-support.
  getIt.registerLazySingleton<FavoriteCoverStore>(
    () => FavoriteCoverStore(
      // No Dio: the store owns a dedicated IO Dio pinned to validated
      // addresses (shared Cronet Dio cannot bind by validated IP).
      registry: getIt<ContentSourceRegistry>(),
      logger: getIt<Logger>(),
    ),
  );

  // AI Dio — clean instance without browser headers (Accept: text/html etc.)
  // Used only for AI provider APIs (chat completions + model listing).
  // Keeps AI requests fast and avoids content-negotiation overhead.
  // Timeouts: 30s connect, 90s receive (Cohere can be slow on cold start).
  final aiDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 90),
      sendTimeout: const Duration(seconds: 30),
      responseType: ResponseType.json,
      headers: {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      },
    ),
  )..httpClientAdapter = NativeAdapter();
  getIt.registerSingleton<Dio>(aiDio, instanceName: 'aiDio');

  // Source Health Monitor - per-source reachability checks
  getIt.registerLazySingleton<SourceHealthMonitor>(
    () => SourceHealthMonitor(
      registry: getIt<ContentSourceRegistry>(),
      dio: getIt<Dio>(),
      logger: getIt<Logger>(),
    ),
  );

  // Tag Data Manager
  getIt.registerLazySingleton<TagDataManager>(
    () => TagDataManager(logger: getIt<Logger>(), dio: getIt<Dio>()),
  );

  // Dynamic form remote options (Batch 3.2: search option loading)
  getIt.registerLazySingleton<DynamicFormRemoteOptionDataSource>(
    () => DynamicFormRemoteOptionDataSource(
      dio: getIt<Dio>(),
      configService: getIt<RemoteConfigService>(),
      tagDataManager: getIt<TagDataManager>(),
    ),
  );
  getIt.registerFactory<DynamicFormSearchCubit>(
    () => DynamicFormSearchCubit(
      remoteOptionDataSource: getIt<DynamicFormRemoteOptionDataSource>(),
      userDataRepository: getIt<UserDataRepository>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      logger: getIt<Logger>(),
    ),
  );

  // Language Service — loads language metadata from assets/configs/languages.json
  getIt.registerLazySingleton<LanguageService>(
    () => LanguageService(logger: getIt<Logger>()),
  );

  // Remote Config Service (Assets-based configs, Remote tags download)
  getIt.registerLazySingleton<RemoteConfigService>(
    () => RemoteConfigService(dio: getIt<Dio>(), logger: getIt<Logger>()),
  );

  // Source Video Profile Resolver — resolves presentation layout per source
  getIt.registerLazySingleton<SourceVideoProfileResolver>(
    () => SourceVideoProfileResolver(
      remoteConfigService: getIt<RemoteConfigService>(),
      bypassUserAgentForUrl: WebViewSessionAdapter.getCachedUserAgentForUrl,
    ),
  );

  // Source Loader — applies manifest-driven enable/maintenance flags to registry
  getIt.registerLazySingleton<SourceLoader>(
    () => SourceLoader(
      configService: getIt<RemoteConfigService>(),
      logger: getIt<Logger>(),
    ),
  );

  // Request Rate Manager
  getIt.registerLazySingleton<RequestRateManager>(
    () => RequestRateManager(
      remoteConfigService: getIt<RemoteConfigService>(),
      logger: getIt<Logger>(),
    ),
  );
}

// Setup services
void _setupServices() {
  getIt.registerLazySingleton<AppPrivacyOverlayService>(
    () => AppPrivacyOverlayService(),
  );

  // Notification Service
  getIt.registerLazySingleton<NotificationService>(
    () => NotificationService(logger: getIt<Logger>()),
  );

  // Native PDF Service
  getIt.registerLazySingleton<NativePdfService>(() => NativePdfService());

  // Native Services
  getIt.registerLazySingleton<NativeBackupService>(() => NativeBackupService());
  getIt.registerLazySingleton<NativeZipImportService>(
    () => NativeZipImportService(),
  );
  getIt.registerLazySingleton<NativePdfReaderService>(
    () => NativePdfReaderService(),
  );

  // PDF Conversion Service - High-level orchestration service for background PDF processing
  getIt.registerLazySingleton<PdfConversionService>(
    () => PdfConversionService(
      notificationService: getIt<NotificationService>(),
      nativePdfService: getIt<NativePdfService>(),
      logger: getIt<Logger>(),
    ),
  );

  // PDF Conversion Queue Manager - Sequential queue for PDF conversions
  getIt.registerLazySingleton<PdfConversionQueueManager>(
    () => PdfConversionQueueManager()
      ..initialize(
        conversionService: getIt<PdfConversionService>(),
        notificationService: getIt<NotificationService>(),
        logger: getIt<Logger>(),
      ),
  );
  // Offline Series Detail Service
  getIt.registerLazySingleton<OfflineSeriesDetailService>(
    () => OfflineSeriesDetailService(
      offlineManager: getIt<OfflineContentManager>(),
      getReaderPositionUseCase: getIt<GetReaderPositionUseCase>(),
      queueManager: getIt<PdfConversionQueueManager>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      logger: getIt<Logger>(),
    ),
  );

  // Download Service - Core download logic with MediaStore support
  getIt.registerLazySingleton<DownloadService>(
    () => DownloadService(
      httpClient: getIt<Dio>(),
      notificationService: getIt<NotificationService>(),
      sourceRegistry: getIt<ContentSourceRegistry>(), // NEW
      logger: getIt<Logger>(),
    ),
  );

  // Native Download Service
  getIt.registerLazySingleton<NativeDownloadService>(
    () => NativeDownloadService(),
  );

  // History Cleanup Service
  getIt.registerLazySingleton<HistoryCleanupService>(
    () => HistoryCleanupService(
      preferencesService: getIt<PreferencesService>(),
      clearHistoryUseCase: getIt<ClearHistoryUseCase>(),
      getHistoryCountUseCase: getIt<GetHistoryCountUseCase>(),
      userDataRepository: getIt<UserDataRepository>(),
      logger: getIt<Logger>(),
    ),
  );

  // Analytics Service - Privacy-first local analytics tracking
  getIt.registerLazySingleton<AnalyticsService>(() => AnalyticsService());

  // Detail Cache Service - Performance optimization for content details
  getIt.registerLazySingleton<DetailCacheService>(() => DetailCacheService());

  // Request Deduplication Service - Prevents redundant API calls
  getIt.registerLazySingleton<RequestDeduplicationService>(
    () => RequestDeduplicationService(),
  );

  // App Update Service - Handles cache clearing on app updates
  getIt.registerLazySingleton<AppUpdateService>(() => AppUpdateService());

  // Image Cache Service - Advanced image caching with TTL and size management
  getIt.registerLazySingleton<ImageCacheService>(() => ImageCacheService());

  // Memory Budget Coordinator - Device-aware resource governor
  getIt.registerLazySingleton<MemoryBudgetCoordinator>(
    () => MemoryBudgetCoordinator(),
  );

  // Header Inspector Service - centralized dedup + cache for file header inspect
  getIt.registerLazySingleton<HeaderInspectorService>(
    () => HeaderInspectorService(),
  );

  // Global reader-active notifier — used by coordinator + DownloadManager
  getIt.registerLazySingleton<ValueNotifier<bool>>(
    () => ValueNotifier<bool>(false),
    instanceName: 'globalReaderActive',
  );

  // Global online reader-active notifier — used by coordinator + DownloadBloc
  getIt.registerLazySingleton<ValueNotifier<bool>>(
    () => ValueNotifier<bool>(false),
    instanceName: 'globalOnlineReaderActive',
  );

  // Github Update Service
  getIt.registerLazySingleton<UpdateService>(
    () => UpdateService(logger: getIt<Logger>()),
  );

  // Github Release Download Counter (About screen)
  getIt.registerLazySingleton<GithubReleaseStatsService>(
    () => GithubReleaseStatsService(
      prefs: getIt<SharedPreferences>(),
      logger: getIt<Logger>(),
    ),
  );

  // Image Metadata Service - Handles image metadata generation and validation
  getIt.registerLazySingleton<ImageMetadataService>(
    () => ImageMetadataService(getIt<OfflineContentManager>(), getIt<Logger>()),
  );

  // Multi-layer Cache Manager for Content - Memory + Disk caching -- USING MAP to prevent serialization issues
  getIt.registerLazySingleton<multi_cache.CacheManager<Map<String, dynamic>>>(
    () => multi_cache.CacheManager<Map<String, dynamic>>.standard(
      namespace: 'content',
      memoryMaxEntries: 50,
      diskMaxSizeMB: 30,
      memoryTTL: const Duration(hours: 1),
      diskTTL: const Duration(days: 1),
    )..initialize(),
  );

  // Multi-layer Cache Manager for Tag Lists
  getIt.registerLazySingleton<multi_cache.CacheManager<List<Tag>>>(
    () => multi_cache.CacheManager<List<Tag>>.standard(
      namespace: 'tags',
      memoryMaxEntries: 20,
      diskMaxSizeMB: 10,
      memoryTTL: const Duration(hours: 2),
      diskTTL: const Duration(days: 7),
    )..initialize(),
  );

  // Legal Content Service - Fetch legal docs from GitHub with local fallback
  getIt.registerLazySingleton<LegalContentService>(
    () => LegalContentService(
      dio: getIt<Dio>(),
      prefs: getIt<SharedPreferences>(),
    ),
  );

  // Source Auth Service - Config-driven token API auth for generic sources
  getIt.registerLazySingleton<SourceAuthService>(
    () => SourceAuthService(
      configService: getIt<RemoteConfigService>(),
      dio: getIt<Dio>(),
      logger: getIt<Logger>(),
    ),
  );

  getIt.registerLazySingleton<TagBlacklistService>(
    () => TagBlacklistService(
      sourceAuthService: getIt<SourceAuthService>(),
      logger: getIt<Logger>(),
      prefs: getIt<SharedPreferences>(),
    ),
  );

  // App Lock Repository
  getIt.registerLazySingleton<AppLockRepository>(
    () => AppLockRepositoryImpl(storage: const FlutterSecureStorage()),
  );
}

// Setup data sources (Remote and Local)
void _setupDataSources() {
  // Anti-Detection
  getIt.registerLazySingleton<AntiDetection>(
    () => AntiDetection(logger: getIt<Logger>()),
  );

  // Cloudflare Bypass
  getIt.registerLazySingleton<CloudflareBypassNoWebView>(
    () => CloudflareBypassNoWebView(
      httpClient: getIt<Dio>(),
      logger: getIt<Logger>(),
    ),
  );

  // Nhentai Scraper
  getIt.registerLazySingleton<NhentaiScraper>(
    () => NhentaiScraper(
      logger: getIt<Logger>(),
      remoteConfigService: getIt<RemoteConfigService>(),
    ),
  );

  // Remote Data Source (scraper-only — NhentaiApiClient removed in Step 3)
  getIt.registerLazySingleton<RemoteDataSource>(
    () => RemoteDataSource(
      httpClient: getIt<Dio>(),
      scraper: getIt<NhentaiScraper>(),
      cloudflareBypass: getIt<CloudflareBypassNoWebView>(),
      antiDetection: getIt<AntiDetection>(),
      rateManager: getIt<RequestRateManager>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      logger: getIt<Logger>(),
    ),
  );

  // Secure cookie jar wrapper: GenericCookieStorage backs onto
  // FlutterSecureValueStore (secure wrapper). Fire-and-forget migration of
  // legacy plaintext cookie dirs on first use per source (same instance
  // the jar reads/writes through, so migration runs once per source).
  PersistCookieJar secureCookieJar(String sourceId) {
    final storage = GenericCookieStorage(
      sourceId,
      secureStore: const FlutterSecureValueStore(),
    );
    // Best-effort, non-blocking (was GenericCookieStorage.migrateLegacyPlaintextFiles).
    getApplicationDocumentsDirectory().then(
      (dir) => cleanLegacyCookieDir(sourceId, dir.path),
    );
    return PersistCookieJar(storage: storage);
  }

  // Config-driven per-source bypass sessions (spec: source-bypass-session).
  // New bypass sources only declare `network.requiresBypass` in JSON — no
  // per-source registration needed. The 3 legacy instanceNames below
  // delegate here, preserving their inline overrides.
  getIt.registerLazySingleton<WebViewSessionRegistry>(
    () => WebViewSessionRegistry(
      configService: getIt<RemoteConfigService>(),
      dio: getIt<Dio>(),
      logger: getIt<Logger>(),
      cookieJarFactory: secureCookieJar,
    ),
  );

  // Crotpedia WebView Session Adapter
  // Replaces legacy CrotpediaCookieStore + CrotpediaAuthManager + CrotpediaSource.
  // Provides CF bypass + auth via WebViewSessionAdapter for multi-source arch.
  // NOTE: intentionally NOT registry-backed — CrotpediaSourceFactory
  // retains this instance for its lifetime, while the installer
  // invalidates registry sessions on reinstall; a registry-backed
  // adapter here would diverge (retained stale object vs fresh
  // registry session on the same jar key). ReaderCubit resolves this
  // default registration for 'crotpedia' seeding instead.
  getIt.registerLazySingleton<WebViewSessionAdapter>(() {
    final rawConfig =
        getIt<RemoteConfigService>().getRawConfig('crotpedia') ?? {};
    final baseUrl =
        (rawConfig['api'] is Map<String, dynamic>
                ? rawConfig['api'] as Map<String, dynamic>
                : null)?['baseUrl']
            as String? ??
        rawConfig['baseUrl']?.toString() ??
        'https://crotpedia.net';
    final cookieJar = secureCookieJar('crotpedia');
    return WebViewSessionAdapter(
      dio: getIt<Dio>(),
      cookieJar: cookieJar,
      config: WebViewSessionConfig.fromJson(rawConfig),
      baseUrl: baseUrl,
      logger: getIt<Logger>(),
    );
  });

  // DoujinDesu v2 WebView Session Adapter — legacy alias.
  // Delegates to WebViewSessionRegistry; behavior identical to the previous
  // inline factory (isolated cookie storage per source, no cookie leakage).
  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'doujindesuv2',
    () {
      final adapter = getIt<WebViewSessionRegistry>().get(
        'doujindesuv2',
        baseUrlFallback: 'https://doujindesu.tv',
      );
      if (adapter != null) return adapter;
      // Fallback: configs not loaded yet (eager resolution during setup).
      // Replicates the legacy inline factory byte-for-byte.
      final rawConfig =
          getIt<RemoteConfigService>().getRawConfig('doujindesuv2') ?? {};
      final baseUrl =
          rawConfig['baseUrl']?.toString() ?? 'https://doujindesu.tv';
      final cookieJar = secureCookieJar('doujindesuv2');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
      );
    },
  );

  // Komiktap WebView Session Adapter — legacy alias.
  // Delegates to WebViewSessionRegistry. Sucuri overrides stay inline here
  // per controller ruling (not moved to JSON extension config).
  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'komiktap',
    () {
      final adapter = getIt<WebViewSessionRegistry>().get(
        'komiktap',
        baseUrlFallback: 'https://komiktap.info',
        mutateRawConfig: (rawCopy) {
          final network = Map<String, dynamic>.from(
            (rawCopy['network'] is Map ? rawCopy['network'] as Map : null)
                    ?.cast<String, dynamic>() ??
                const {},
          );
          final siteProtection = Map<String, dynamic>.from(
            (network['siteProtection'] is Map
                        ? network['siteProtection'] as Map
                        : null)
                    ?.cast<String, dynamic>() ??
                const {},
          );
          network['requiresBypass'] = true;
          siteProtection.putIfAbsent(
            'autoCloseOnCookie',
            () => 'sucuri_cloudproxy_',
          );
          network['siteProtection'] = siteProtection;
          rawCopy['network'] = network;
          return rawCopy;
        },
      );
      if (adapter != null) return adapter;
      // Fallback: configs not loaded yet (eager resolution during setup).
      // Replicates the legacy inline factory byte-for-byte.
      final rawConfig = Map<String, dynamic>.from(
        getIt<RemoteConfigService>().getRawConfig('komiktap') ?? {},
      );
      final network = Map<String, dynamic>.from(
        (rawConfig['network'] is Map ? rawConfig['network'] as Map : null)
                ?.cast<String, dynamic>() ??
            const {},
      );
      final siteProtection = Map<String, dynamic>.from(
        (network['siteProtection'] is Map
                    ? network['siteProtection'] as Map
                    : null)
                ?.cast<String, dynamic>() ??
            const {},
      );
      network['requiresBypass'] = true;
      siteProtection.putIfAbsent(
        'autoCloseOnCookie',
        () => 'sucuri_cloudproxy_',
      );
      network['siteProtection'] = siteProtection;
      rawConfig['network'] = network;
      final baseUrl =
          rawConfig['baseUrl']?.toString() ?? 'https://komiktap.info';
      final cookieJar = secureCookieJar('komiktap');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
      );
    },
  );

  // PersistCookieJar for EHentai — cookie persistence for auth & session mgmt
  getIt.registerLazySingleton<PersistCookieJar>(() {
    return secureCookieJar('ehentai');
  });

  // ── Cloudflare-protected generic source sessions ─────────────────────────

  Map<String, dynamic> turnstileConfig(String sourceId) {
    final raw = Map<String, dynamic>.from(
      (getIt<RemoteConfigService>().getRawConfig(sourceId) ?? {})
          .cast<String, dynamic>(),
    );
    // Turnstile sites set cf_clearance pre-challenge; disable auto-close
    // so WebView stays open until user solves the interactive challenge
    // and presses back.
    final network = Map<String, dynamic>.from(
      (raw['network'] is Map ? raw['network'] as Map : null)
              ?.cast<String, dynamic>() ??
          {},
    );
    final cf = Map<String, dynamic>.from(
      (network['cloudflare'] is Map ? network['cloudflare'] as Map : null)
              ?.cast<String, dynamic>() ??
          {},
    );
    cf['autoCloseOnCookie'] = '';
    network['cloudflare'] = cf;
    raw['network'] = network;
    return raw;
  }

  // HentaiRead WebView Session Adapter — legacy alias.
  // Delegates to WebViewSessionRegistry. Turnstile overrides stay inline here
  // per controller ruling (not moved to JSON extension config). Jar key
  // remains `cf_hentairead` so existing persisted cookies keep working.
  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'cf_hentairead',
    () {
      final adapter = getIt<WebViewSessionRegistry>().get(
        'hentairead',
        cookieJarKey: 'cf_hentairead',
        baseUrlFallback: 'https://hentairead.com',
        mutateRawConfig: (rawCopy) {
          // Turnstile sites set cf_clearance pre-challenge; disable
          // auto-close so WebView stays open until user solves the
          // interactive challenge and presses back.
          final network = Map<String, dynamic>.from(
            (rawCopy['network'] is Map ? rawCopy['network'] as Map : null)
                    ?.cast<String, dynamic>() ??
                {},
          );
          final cf = Map<String, dynamic>.from(
            (network['cloudflare'] is Map ? network['cloudflare'] as Map : null)
                    ?.cast<String, dynamic>() ??
                {},
          );
          cf['autoCloseOnCookie'] = '';
          network['cloudflare'] = cf;
          rawCopy['network'] = network;
          return rawCopy;
        },
        bypassOptionsBuilder: (url, config) =>
            WebViewReaderSourceFactory.buildBypassOptions(
              url,
              config,
              readerPagePattern: '/english/p/',
              captureHost: 'henread.xyz',
              previewHost: 'hencover.xyz',
            ),
      );
      if (adapter != null) return adapter;
      // Fallback: configs not loaded yet (eager resolution during setup).
      // Replicates the legacy inline factory byte-for-byte.
      final rawConfig = turnstileConfig('hentairead');
      final baseUrl =
          rawConfig['baseUrl']?.toString() ?? 'https://hentairead.com';
      final cookieJar = secureCookieJar('cf_hentairead');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
        bypassOptionsBuilder: (url, config) =>
            WebViewReaderSourceFactory.buildBypassOptions(
              url,
              config,
              readerPagePattern: '/english/p/',
              captureHost: 'henread.xyz',
              previewHost: 'hencover.xyz',
            ),
      );
    },
  );

  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'cf_manhwaread',
    () {
      final rawConfig = turnstileConfig('manhwaread');
      final baseUrl =
          rawConfig['baseUrl']?.toString() ?? 'https://manhwaread.com';
      final cookieJar = secureCookieJar('cf_manhwaread');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
        bypassOptionsBuilder: (url, config) =>
            WebViewReaderSourceFactory.buildBypassOptions(
              url,
              config,
              readerPagePattern: '/chapter-',
              captureHost: 'manread.xyz',
              previewHost: 'mancover.xyz',
            ),
      );
    },
  );

  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'cf_hentaicosplay',
    () {
      final rawConfig = turnstileConfig('hentaicosplay');
      final baseUrl =
          rawConfig['baseUrl']?.toString() ?? 'https://hentaicosplay.com';
      final cookieJar = secureCookieJar('cf_hentaicosplay');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
      );
    },
  );

  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'cf_spyfakku',
    () {
      final rawConfig = turnstileConfig('spyfakku');
      final baseUrl =
          rawConfig['baseUrl']?.toString() ?? 'https://spyfakku.com';
      final cookieJar = secureCookieJar('cf_spyfakku');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
      );
    },
  );

  // Register shared cookie jar so ViHentaiSourceFactory can inject it.
  getIt.registerLazySingleton<PersistCookieJar>(
    instanceName: 'vihentai_jar',
    () {
      return secureCookieJar('cf_vihentai');
    },
  );

  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'cf_vihentai',
    () {
      final rawConfig = turnstileConfig('vihentai');
      final baseUrl =
          rawConfig['baseUrl']?.toString() ?? 'https://vi-hentai.moe';
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: getIt<PersistCookieJar>(instanceName: 'vihentai_jar'),
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
      );
    },
  );

  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'cf_mangaforfree',
    () {
      final rawConfig =
          getIt<RemoteConfigService>().getRawConfig('mangaforfree') ?? {};
      final baseUrl =
          rawConfig['baseUrl']?.toString() ?? 'https://mangaforfree.com';
      final cookieJar = secureCookieJar('cf_mangaforfree');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
        bypassOptionsBuilder: (url, config) => const WebViewBypassOptions(
          autoCloseOnCookie: 'cf_clearance',
          preferCapturedHtml: true,
        ),
      );
    },
  );

  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'cf_komiku',
    () {
      final rawConfig =
          getIt<RemoteConfigService>().getRawConfig('komiku') ?? {};
      final baseUrl = rawConfig['baseUrl']?.toString() ?? 'https://komiku.org';
      final cookieJar = secureCookieJar('cf_komiku');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
        bypassOptionsBuilder: (url, config) => const WebViewBypassOptions(
          autoCloseOnCookie: 'cf_clearance',
          preferCapturedHtml: true,
        ),
      );
    },
  );

  getIt.registerLazySingleton<WebViewSessionAdapter>(
    instanceName: 'cf_beauty3600000',
    () {
      final rawConfig =
          getIt<RemoteConfigService>().getRawConfig('beauty3600000') ?? {};
      final baseUrl = rawConfig['baseUrl']?.toString() ?? 'https://3600000.xyz';
      final cookieJar = secureCookieJar('cf_beauty3600000');
      return WebViewSessionAdapter(
        dio: getIt<Dio>(),
        cookieJar: cookieJar,
        config: WebViewSessionConfig.fromJson(rawConfig),
        baseUrl: baseUrl,
        logger: getIt<Logger>(),
        bypassOptionsBuilder: (url, config) => const WebViewBypassOptions(
          autoCloseOnCookie: 'cf_clearance',
          preferCapturedHtml: true,
        ),
      );
    },
  );

  // Generic Source Factory — catch-all factory for config-driven providers
  getIt.registerLazySingleton<GenericSourceFactory>(
    () => GenericSourceFactory(
      dio: getIt<Dio>(),
      logger: getIt<Logger>(),
      scopedClientProvider: HttpClientManager.scopedClientForSource,
      videoStreamSniffer: Platform.isAndroid
          ? ({
              required String url,
              Map<String, String>? headers,
              int? timeoutMs,
              List<String>? allowedHosts,
              List<String>? extraAdHosts,
              List<String>? enforceAllowedHosts,
              Map<String, dynamic>? sniffQueryStrip,
              List<String>? sniffTriggerSelectors,
              bool? requiresBypass,
            }) {
              // Item #242 Fix A: UA precedence applies ONLY under the
              // owning source's explicit bypass policy — non-bypass
              // sniffing keeps its config headers untouched (a cached UA
              // from an unrelated source must never leak in via Referer).
              // Under bypass policy the stored UA is selected solely by
              // the sniff TARGET url host, validated (no CR/LF/control),
              // and wins over the config UA; with no valid stored UA the
              // config UA is stripped so the stock WebView UA applies.
              final effectiveHeaders = <String, String>{...?headers};
              if (requiresBypass == true) {
                effectiveHeaders.removeWhere(
                  (key, _) => key.trim().toLowerCase() == 'user-agent',
                );
                final cached =
                    WebViewSessionAdapter.getCachedUserAgentForUrl(url)
                        ?.trim() ??
                    '';
                final valid =
                    cached.isNotEmpty &&
                    !cached.codeUnits.any((u) => u < 0x20 || u == 0x7F);
                if (valid) {
                  effectiveHeaders['User-Agent'] = cached;
                }
              }
              return KuronNative.instance.sniffVideoStreams(
                url: url,
                headers: effectiveHeaders,
                timeoutMs: timeoutMs ?? 20000,
                allowedHosts: allowedHosts ?? const [],
                extraAdHosts: extraAdHosts ?? const [],
                enforceAllowedHosts: enforceAllowedHosts ?? const [],
                sniffQueryStrip: sniffQueryStrip,
                sniffTriggerSelectors: sniffTriggerSelectors ?? const [],
              );
            }
          : null,
      // Keep multi-page webviewDom extraction disabled by default until
      // single-session native pagination is complete; ordinary visible
      // WebView reading + quiet Back remain active via WebViewDomReaderSource.
      webViewDomPageExtractor: null,
    ),
  );

  // GenericHttpSource for nhentai — config-driven primary source.
  // Source ID is 'nhentai' (taken directly from nhentai-config.json, no override).
  // This replaces NhentaiSource as the primary content source after Step 2 promotion.
  //
  // CRITICAL: Requires RemoteConfigService.smartInitialize() to have completed before
  // this lazy singleton is first accessed.
  //
  // ANTI-DETECTION: HeadersGenerator + DelayApplier mirror NhentaiApiClient behavior.
  getIt.registerLazySingleton<GenericHttpSource>(() {
    final logger = getIt<Logger>();
    final rawConfig = getIt<RemoteConfigService>().getRawConfig('nhentai');

    if (rawConfig == null || rawConfig.isEmpty) {
      logger.e(
        'nhentai generic DI: Config not ready! RemoteConfigService.smartInitialize() must be called first.',
      );
      throw StateError(
        'nhentai config not loaded. Ensure RemoteConfigService.smartInitialize() completes before accessing sources.',
      );
    }

    // Deep clone to avoid shared-reference mutations across the app.
    final config = jsonDecode(jsonEncode(rawConfig)) as Map<String, dynamic>;

    logger.d(
      'nhentai generic DI: source=${config['source']}, '
      'has_api=${config.containsKey('api')}',
    );

    // Get AntiDetection instance for header generation and rate limiting.
    final antiDetection = getIt<AntiDetection>();

    return GenericHttpSource(
      rawConfig: config,
      dio: HttpClientManager.scopedClientForSource('nhentai'),
      logger: logger,
      delayApplier: antiDetection.applyRandomDelay,
      headersGenerator: ({String? referer}) =>
          antiDetection.getRandomHeaders(referer: referer),
    );
  });

  // Comix-family per-origin WebView proxy engines. One instance per
  // origin keeps cipher caches isolated (comix vs mangafire.to).
  getIt.registerLazySingleton<WebViewProxyEngine>(() {
    final raw = getIt<RemoteConfigService>().getRawConfig('comix') ?? const {};
    final baseUrl = raw['baseUrl'] as String? ?? '';
    final parsedHost = Uri.tryParse(baseUrl)?.host ?? '';
    return WebViewProxyEngine(
      sourceHost: parsedHost.isNotEmpty ? parsedHost : 'comix.li',
      allowedHosts: comixAllowedHosts,
    );
  }, instanceName: 'comix');
  getIt.registerLazySingleton<WebViewProxyEngine>(
    () => WebViewProxyEngine(
      sourceHost: 'mangafire.to',
      allowedHosts: mangafireAllowedHosts,
    ),
    instanceName: 'mangafire',
  );

  // Source Factory Resolver
  getIt.registerLazySingleton<SourceFactoryResolver>(() {
    return SourceFactoryResolver(
      factories: [
        CrotpediaSourceFactory(
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(),
          logger: getIt<Logger>(),
        ),
        DoujindesuSourceFactory(
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'doujindesuv2',
          ),
          logger: getIt<Logger>(),
        ),
        KomiktapSourceFactory(
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'komiktap',
          ),
          logger: getIt<Logger>(),
        ),
        EHentaiSourceFactory(
          dio: getIt<Dio>(),
          cookieJar: getIt<PersistCookieJar>(),
          logger: getIt<Logger>(),
        ),
        HentaiNexusSourceFactory(dio: getIt<Dio>(), logger: getIt<Logger>()),
        HitomiSourceFactory(dio: getIt<Dio>(), logger: getIt<Logger>()),
        HanimeSourceFactory(
          dio: getIt<Dio>(),
          logger: getIt<Logger>(),
          playbackExtractor: Platform.isAndroid
              ? ({
                  required String episodeUrl,
                  required String slug,
                  Map<String, dynamic>? rawConfig,
                  CancelToken? cancelToken,
                }) async {
                  final sniffed = await KuronNative.instance.sniffVideoStreams(
                    url: episodeUrl,
                    headers: const {'Referer': 'https://hanime.tv/'},
                    timeoutMs: 20000,
                    allowedHosts: const [
                      'hanime.tv',
                      'auth.hanime.tv',
                      'htv-services.com',
                      'ct.htv-services.com',
                    ],
                    extraAdHosts: WebPlayerConfig.fromRawConfig(rawConfig)
                        .extraAdHosts,
                    enforceAllowedHosts: const [
                      'hanime.tv',
                      'auth.hanime.tv',
                      'htv-services.com',
                      'ct.htv-services.com',
                    ],
                    profile: 'hanime',
                    requestId: 'hanime-$slug',
                  );
                  return [
                    for (var i = 0; i < sniffed.length; i++)
                      if ((sniffed[i]['url']?.toString().trim() ?? '')
                          .isNotEmpty)
                        VideoStreamSource(
                          id: 'hanime-$i',
                          label: (() {
                            final h = (sniffed[i]['qualityHeight'] as num?)
                                ?.toInt();
                            if (h != null && h > 0) return '${h}p';
                            return sniffed.length > 1
                                ? 'Stream ${i + 1}'
                                : 'Native HLS';
                          })(),
                          url: sniffed[i]['url'].toString().trim(),
                          kind: VideoStreamKind.hls,
                          mimeType:
                              sniffed[i]['mimeHint']?.toString() ??
                              'application/x-mpegURL',
                          qualityHeight: (sniffed[i]['qualityHeight'] as num?)
                              ?.toInt(),
                          referer:
                              sniffed[i]['referer']?.toString() ??
                              'https://hanime.tv/',
                        ),
                  ];
                }
              : null,
        ),
        // CF-protected generic sources
        WebViewReaderSourceFactory(
          sourceId: 'hentairead',
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'cf_hentairead',
          ),
          logger: getIt<Logger>(),
        ),
        WebViewReaderSourceFactory(
          sourceId: 'manhwaread',
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'cf_manhwaread',
          ),
          logger: getIt<Logger>(),
        ),
        GenericBypassSourceFactory(
          sourceId: 'hentaicosplay',
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'cf_hentaicosplay',
          ),
          logger: getIt<Logger>(),
        ),
        GenericBypassSourceFactory(
          sourceId: 'spyfakku',
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'cf_spyfakku',
          ),
          logger: getIt<Logger>(),
        ),
        GenericBypassSourceFactory(
          sourceId: 'mangaforfree',
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'cf_mangaforfree',
          ),
          logger: getIt<Logger>(),
        ),
        GenericBypassSourceFactory(
          sourceId: 'komiku',
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'cf_komiku',
          ),
          logger: getIt<Logger>(),
        ),
        GenericBypassSourceFactory(
          sourceId: 'beauty3600000',
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'cf_beauty3600000',
          ),
          logger: getIt<Logger>(),
        ),
        ViHentaiSourceFactory(
          dio: getIt<Dio>(),
          sessionAdapter: getIt<WebViewSessionAdapter>(
            instanceName: 'cf_vihentai',
          ),
          logger: getIt<Logger>(),
          cookieJar: getIt<PersistCookieJar>(instanceName: 'vihentai_jar'),
        ),
        SchaleSourceFactory(
          dio: getIt<Dio>(),
          logger: getIt<Logger>(),
          // macOS dev builds are unsigned → keychain throws -34018.
          // Fallback keeps clearance tokens in prefs so the reader works
          // and tokens survive restarts; on signed builds/Android the
          // secure primary never throws so the fallback stays untouched.
          secureStorage: FallbackSecureValueStore(
            primary: const FlutterSecureValueStore(),
            fallback: PreferencesValueStore(prefs: getIt<SharedPreferences>()),
          ),
          // Hybrid webviewDom configs delegate to GenericBypassSourceFactory
          // with the config-driven registry session (lazy: no DI cycle).
          sessionAdapterProvider: () =>
              getIt<WebViewSessionRegistry>().get('schale-network'),
          videoStreamSniffer: getIt<GenericSourceFactory>().videoStreamSniffer,
          webViewDomPageExtractor:
              getIt<GenericSourceFactory>().webViewDomPageExtractor,
        ),
        SchaleSourceFactory(
          sourceId: 'hdoujin',
          dio: getIt<Dio>(),
          logger: getIt<Logger>(),
          secureStorage: FallbackSecureValueStore(
            primary: const FlutterSecureValueStore(),
            fallback: PreferencesValueStore(prefs: getIt<SharedPreferences>()),
          ),
          sessionAdapterProvider: () =>
              getIt<WebViewSessionRegistry>().get('hdoujin'),
          videoStreamSniffer: getIt<GenericSourceFactory>().videoStreamSniffer,
          webViewDomPageExtractor:
              getIt<GenericSourceFactory>().webViewDomPageExtractor,
        ),
        DoujinDesuXxxSourceFactory(dio: getIt<Dio>(), logger: getIt<Logger>()),
        ComixSourceFactory(
          dio: getIt<Dio>(),
          engine: getIt<WebViewProxyEngine>(instanceName: 'comix'),
          logger: getIt<Logger>(),
        ),
        MangafireSourceFactory(
          dio: getIt<Dio>(),
          engine: getIt<WebViewProxyEngine>(instanceName: 'mangafire'),
          logger: getIt<Logger>(),
        ),
      ],
      defaultFactory: getIt<GenericSourceFactory>(),
    );
  });

  // Source installer (Batch 3.3: download/verify/write off-widget)
  getIt.registerLazySingleton<SourceInstallerService>(
    () => SourceInstallerService(
      dio: getIt<Dio>(),
      remoteConfig: getIt<RemoteConfigService>(),
      registry: getIt<ContentSourceRegistry>(),
      resolver: getIt<SourceFactoryResolver>(),
      genericFactory: getIt<GenericSourceFactory>(),
      logger: getIt<Logger>(),
      sessionRegistry: getIt<WebViewSessionRegistry>(),
      cookieJarFactory: secureCookieJar,
      appVersion: getIt<PackageInfo>().version,
    ),
  );

  // Content Source Registry
  // GenericHttpSource (nhentai) registered first → primary source.
  getIt.registerLazySingleton<ContentSourceRegistry>(() {
    final logger = getIt<Logger>();
    final registry = ContentSourceRegistry();
    final remoteConfig = getIt<RemoteConfigService>();
    final resolver = getIt<SourceFactoryResolver>();

    // nhentai — primary (config-driven via GenericHttpSource)
    registry.register(getIt<GenericHttpSource>());

    // Register all loaded non-bundled sources from RemoteConfigService.
    // This keeps manual Link/ZIP installed sources available after hot restart,
    // even when manifest/CDN mode is disabled.
    final loadedSources = remoteConfig.getAllSourceConfigsRaw();
    for (final source in loadedSources) {
      if (source.source == 'nhentai') continue;

      final rawConfig = remoteConfig.getRawConfig(source.source);
      if (rawConfig == null || rawConfig.isEmpty) continue;

      final config = jsonDecode(jsonEncode(rawConfig)) as Map<String, dynamic>;
      try {
        // Bypass routing (OPSI A): no explicit factory + bypass declared in
        // config → GenericBypassSourceFactory with the isolated
        // WebViewSessionRegistry session, so installed CF sources work
        // without a per-source code registration.
        final resolved = resolver.resolve(config);
        if (resolved is GenericSourceFactory &&
            sourceRequiresBypass(rawConfig)) {
          final adapter = getIt<WebViewSessionRegistry>().get(source.source);
          // Fallback: never throw during setup (Wave 1C alias pattern) —
          // replicate the session inline when the registry has none yet.
          final sessionAdapter =
              adapter ??
              WebViewSessionAdapter(
                dio: getIt<Dio>(),
                cookieJar: secureCookieJar(source.source),
                config: WebViewSessionConfig.fromJson(config),
                baseUrl:
                    config['baseUrl']?.toString() ?? 'https://${source.source}',
                logger: getIt<Logger>(),
              );
          final bypassFactory = GenericBypassSourceFactory(
            sourceId: source.source,
            dio: getIt<Dio>(),
            sessionAdapter: sessionAdapter,
            logger: getIt<Logger>(),
            videoStreamSniffer:
                getIt<GenericSourceFactory>().videoStreamSniffer,
            webViewDomPageExtractor:
                getIt<GenericSourceFactory>().webViewDomPageExtractor,
          );
          registry.register(bypassFactory.create(config));
        } else {
          final sourceInstance = resolver.createSource(config);
          registry.register(sourceInstance);
        }
        logger.d('Dynamically registered source: ${source.source}');
      } catch (e) {
        logger.e('Failed to register dynamic source ${source.source}: $e');
      }
    }

    return registry;
  });

  // Database Helper
  getIt.registerLazySingleton<DatabaseHelper>(() => DatabaseHelper.instance);

  // Local Data Source
  getIt.registerLazySingleton<LocalDataSource>(
    () => LocalDataSource(getIt<DatabaseHelper>()),
  );

  // Tag Data Source
  getIt.registerLazySingleton<TagDataSource>(
    () => TagDataSource(logger: getIt<Logger>()),
  );

  // Crotpedia Doujin List DAO
  getIt.registerLazySingleton<DoujinListDao>(
    () => DoujinListDao(getIt<DatabaseHelper>()),
  );
}

// Setup repository implementations
bool _isRuntimeSourceDisabled(String sourceId) =>
    (getIt.isRegistered<SourceLoader>() &&
        getIt<SourceLoader>().isDisabled(sourceId)) ||
    (getIt.isRegistered<SourceInstallerCubit>() &&
        getIt<SourceInstallerCubit>().state.disabledSourceIds.contains(
          sourceId,
        ));

void _setupRepositories() {
  // Content Repository with multi-layer cache integration
  getIt.registerLazySingleton<ContentRepository>(
    () => ContentRepositoryImpl(
      contentSourceRegistry: getIt<ContentSourceRegistry>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      remoteDataSource: getIt<RemoteDataSource>(),
      detailCacheService: getIt<DetailCacheService>(),
      requestDeduplicationService: getIt<RequestDeduplicationService>(),
      contentCacheManager:
          getIt<multi_cache.CacheManager<Map<String, dynamic>>>(),
      tagCacheManager: getIt<multi_cache.CacheManager<List<Tag>>>(),
      // localDataSource: getIt<LocalDataSource>(),
      logger: getIt<Logger>(),
      isSourceDisabled: _isRuntimeSourceDisabled,
    ),
  );

  // User Data Repository
  getIt.registerLazySingleton<UserDataRepository>(
    () => UserDataRepositoryImpl(
      localDataSource: getIt(),
      logger: getIt(),
      videoProfileResolver: getIt<SourceVideoProfileResolver>(),
    ),
  );

  // Video Playback Repository
  getIt.registerLazySingleton<VideoPlaybackRepository>(
    () => VideoPlaybackRepositoryImpl(),
  );

  // Item #227 — native Web Page diagnostics -> ErrorLog (bypassExclusion).
  // Item 237 — informational native playback events go to the
  // registered app Logger only (never ErrorLog rows).
  getIt.registerSingleton<VideoDiagnosticBridge>(
    VideoDiagnosticBridge(infoLogger: (message) => getIt<Logger>().i(message)),
  );

  // Recommendation Repository (local content-based engine)
  getIt.registerLazySingleton<RecommendationRepository>(
    () => RecommendationRepositoryImpl(
      contentRepository: getIt<ContentRepository>(),
      userDataRepository: getIt<UserDataRepository>(),
      logger: getIt<Logger>(),
    ),
  );

  // Combined Home Repository (Home "Semua" ranked feed)
  getIt.registerLazySingleton<CombinedHomeRepository>(
    () => CombinedHomeRepositoryImpl(
      userDataRepository: getIt<UserDataRepository>(),
      contentSourceRegistry: getIt<ContentSourceRegistry>(),
      logger: getIt<Logger>(),
      isSourceDisabled: _isRuntimeSourceDisabled,
    ),
  );

  // Reader Settings Repository
  getIt.registerLazySingleton<ReaderSettingsEntityRepository>(
    () => ReaderSettingsEntityRepositoryImpl(getIt<SharedPreferences>()),
  );

  // Reader Repository
  getIt.registerLazySingleton<ReaderRepository>(
    () => ReaderRepositoryImpl(localDataSource: getIt<LocalDataSource>()),
  );

  // Reader Image Repository (download-first resolver)
  getIt.registerLazySingleton<ReaderImageRepository>(
    () => ReaderImageRepositoryImpl(
      logger: getIt<Logger>(),
      dedup: getIt<RequestDeduplicationService>(),
      registry: getIt<ContentSourceRegistry>(),
    ),
  );

  // Reader image pipeline (Batch 3.1: scraping/cache/convert off-widget)
  getIt.registerLazySingleton<EhentaiReaderDataSource>(
    () => EhentaiReaderDataSource(dio: getIt<Dio>(), logger: getIt<Logger>()),
  );
  getIt.registerLazySingleton<ReaderImagePipeline>(
    () => ReaderImagePipeline(
      repository: getIt<ReaderImageRepository>(),
      ehentaiDataSource: getIt<EhentaiReaderDataSource>(),
      headerInspector: getIt<HeaderInspectorService>(),
      offlineContentManager: getIt<OfflineContentManager>(),
      logger: getIt<Logger>(),
    ),
  );

  // Settings Repository
  // Settings Repository
  getIt.registerLazySingleton<SettingsRepository>(
    () => SettingsRepositoryImpl(
      sharedPreferences: getIt(),
      nativeBackupService: getIt(),
      databaseHelper: DatabaseHelper.instance,
      logger: getIt(),
    ),
  );

  // Offline Content Manager (depends on UserDataRepository)
  getIt.registerLazySingleton<OfflineContentManager>(
    () => OfflineContentManager(
      userDataRepository: getIt<UserDataRepository>(),
      logger: getIt<Logger>(),
    ),
  );

  // Export Service (depends on UserDataRepository, OfflineContentManager)
  getIt.registerLazySingleton<ExportService>(
    () => ExportService(
      userDataRepository: getIt<UserDataRepository>(),
      offlineContentManager: getIt<OfflineContentManager>(),
      logger: getIt<Logger>(),
    ),
  );

  // Crotpedia Feature Repository
  getIt.registerLazySingleton<CrotpediaFeatureRepository>(
    () => CrotpediaFeatureRepositoryImpl(
      sessionAdapter: getIt<WebViewSessionAdapter>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      doujinListDao: getIt<DoujinListDao>(),
      sharedPreferences: getIt<SharedPreferences>(),
      logger: getIt<Logger>(),
    ),
  );

  // Tags Remote Data Source
  getIt.registerLazySingleton<TagsRemoteDataSource>(
    () => TagsRemoteDataSource(
      dio: getIt<Dio>(),
      logger: getIt<Logger>(),
      configService: getIt<RemoteConfigService>(),
    ),
  );

  // Tag Repository
  getIt.registerLazySingleton<TagRepository>(
    () => TagRepositoryImpl(
      remoteDataSource: getIt<TagsRemoteDataSource>(),
      tagDataManager: getIt<TagDataManager>(),
      configService: getIt<RemoteConfigService>(),
      logger: getIt<Logger>(),
    ),
  );

  // ── AI Translation (reader-ai-learning-mode) ────────────────────────
  getIt.registerLazySingleton<AiProviderRepository>(
    () => AiProviderRepositoryImpl(
      storage: const FlutterSecureStorage(),
      logger: getIt<Logger>(),
    ),
  );
  getIt.registerLazySingleton<TranslationCacheRepository>(
    () => TranslationCacheRepositoryImpl(
      databaseProvider: () => DatabaseHelper.instance.database,
      logger: getIt<Logger>(),
    ),
  );
  getIt.registerLazySingleton<AiPreferencesRepository>(
    () => AiPreferencesRepositoryImpl(prefs: getIt<SharedPreferences>()),
  );
  getIt.registerLazySingleton<GlossaryRepository>(
    () => GlossaryRepositoryImpl(prefs: getIt<SharedPreferences>()),
  );
  getIt.registerLazySingleton<SaveGlossaryEntryUsecase>(
    () => SaveGlossaryEntryUsecase(getIt<GlossaryRepository>()),
  );

  // Provider factory: builds the right provider implementation for a config.
  getIt.registerLazySingleton<AiProviderFactory>(
    () => AiProviderFactoryImpl(
      dio: getIt<Dio>(instanceName: 'aiDio'),
      logger: getIt<Logger>(),
    ),
  );
  // Model catalog: live GET /models LOV for the provider settings form.
  getIt.registerLazySingleton<AiModelCatalogRepository>(
    () => AiModelCatalogRepositoryImpl(
      dio: getIt<Dio>(instanceName: 'aiDio'),
      logger: getIt<Logger>(),
    ),
  );
  getIt.registerLazySingleton<MosaicBuilder>(() => MosaicBuilder());
  getIt.registerLazySingleton<FallbackImageHandler>(
    () => FallbackImageHandler(),
  );
  getIt.registerFactory<ReaderTranslationCubit>(
    () => ReaderTranslationCubit(
      providerRepository: getIt<AiProviderRepository>(),
      providerFactory: getIt<AiProviderFactory>(),
      preferencesRepository: getIt<AiPreferencesRepository>(),
      cacheRepository: getIt<TranslationCacheRepository>(),
      mosaicBuilder: getIt<MosaicBuilder>(),
      fallbackHandler: getIt<FallbackImageHandler>(),
      logger: getIt<Logger>(),
    ),
  );
}

// Setup use cases
void _setupUseCases() {
  // Settings Use Cases
  getIt.registerLazySingleton<GetUserPreferencesUseCase>(
    () => GetUserPreferencesUseCase(getIt<SettingsRepository>()),
  );
  getIt.registerLazySingleton<SaveUserPreferencesUseCase>(
    () => SaveUserPreferencesUseCase(getIt<SettingsRepository>()),
  );

  // Crotpedia Use Cases
  getIt.registerLazySingleton<GetGenreListUseCase>(
    () => GetGenreListUseCase(getIt<CrotpediaFeatureRepository>()),
  );
  getIt.registerLazySingleton<GetDoujinListUseCase>(
    () => GetDoujinListUseCase(getIt<CrotpediaFeatureRepository>()),
  );
  getIt.registerLazySingleton<GetRequestListUseCase>(
    () => GetRequestListUseCase(getIt<CrotpediaFeatureRepository>()),
  );

  // Import Use Cases
  getIt.registerLazySingleton<ImportZipUseCase>(
    () => ImportZipUseCase(
      kuronNative: KuronNative.instance,
      userDataRepository: getIt<UserDataRepository>(),
    ),
  );
  getIt.registerLazySingleton<ImportNclientBackupUseCase>(
    () => ImportNclientBackupUseCase(
      kuronNative: KuronNative.instance,
      userDataRepository: getIt<UserDataRepository>(),
      readerRepository: getIt<ReaderRepository>(),
    ),
  );

  // Kuron Full Backup (export + restore)
  getIt.registerLazySingleton<ExportKuronBackupUseCase>(
    () => ExportKuronBackupUseCase(
      userDataRepository: getIt<UserDataRepository>(),
      readerRepository: getIt<ReaderRepository>(),
      settingsRepository: getIt<SettingsRepository>(),
    ),
  );
  getIt.registerLazySingleton<RestoreKuronBackupUseCase>(
    () => RestoreKuronBackupUseCase(
      userDataRepository: getIt<UserDataRepository>(),
      readerRepository: getIt<ReaderRepository>(),
      settingsRepository: getIt<SettingsRepository>(),
    ),
  );
  getIt.registerLazySingleton<KuronBackupParser>(() => KuronBackupParser());

  // Tag Use Cases
  getIt.registerLazySingleton<GetTagsByTypeUseCase>(
    () => GetTagsByTypeUseCase(getIt<TagRepository>()),
  );
  getIt.registerLazySingleton<GetTagAutocompleteUseCase>(
    () => GetTagAutocompleteUseCase(getIt<TagRepository>()),
  );
  getIt.registerLazySingleton<GetTagDetailUseCase>(
    () => GetTagDetailUseCase(getIt<TagRepository>()),
  );

  // Content Use Cases
  getIt.registerLazySingleton<GetContentListUseCase>(
    () => GetContentListUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetContentDetailUseCase>(
    () => GetContentDetailUseCase(getIt()),
  );
  getIt.registerLazySingleton<SearchContentUseCase>(
    () => SearchContentUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetChapterImagesUseCase>(
    () => GetChapterImagesUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetCommentsUseCase>(
    () => GetCommentsUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetRandomGalleriesUseCase>(
    () => GetRandomGalleriesUseCase(contentRepository: getIt()),
  );
  getIt.registerLazySingleton<GetContentByTagUseCase>(
    () => GetContentByTagUseCase(contentRepository: getIt()),
  );
  getIt.registerLazySingleton<GetContentChaptersUseCase>(
    () => GetContentChaptersUseCase(contentRepository: getIt()),
  );
  getIt.registerLazySingleton<GetRelatedContentUseCase>(
    () => GetRelatedContentUseCase(contentRepository: getIt()),
  );
  getIt.registerLazySingleton<GetPopularContentUseCase>(
    () => GetPopularContentUseCase(contentRepository: getIt()),
  );
  // Reader Use Cases
  getIt.registerLazySingleton<GetReaderPositionUseCase>(
    () => GetReaderPositionUseCase(readerRepository: getIt()),
  );
  getIt.registerLazySingleton<SaveReaderPositionUseCase>(
    () => SaveReaderPositionUseCase(getIt<ReaderRepository>()),
  );
  getIt.registerLazySingleton<ClearAllReaderPositionsUseCase>(
    () => ClearAllReaderPositionsUseCase(getIt<ReaderRepository>()),
  );
  getIt.registerLazySingleton<GetReaderSettingsUseCase>(
    () => GetReaderSettingsUseCase(getIt<ReaderSettingsEntityRepository>()),
  );
  getIt.registerLazySingleton<SaveReaderSettingsUseCase>(
    () => SaveReaderSettingsUseCase(getIt<ReaderSettingsEntityRepository>()),
  );

  // Favorites Use Cases
  getIt.registerLazySingleton<AddToFavoritesUseCase>(
    () => AddToFavoritesUseCase(
      getIt(),
      favoriteCoverStore: getIt<FavoriteCoverStore>(),
    ),
  );
  getIt.registerLazySingleton<RemoveFromFavoritesUseCase>(
    () => RemoveFromFavoritesUseCase(
      getIt(),
      favoriteCoverStore: getIt<FavoriteCoverStore>(),
    ),
  );
  getIt.registerLazySingleton<GetFavoritesUseCase>(
    () => GetFavoritesUseCase(getIt(), getIt()),
  );
  getIt.registerLazySingleton<GetFavoriteCollectionsUseCase>(
    () => GetFavoriteCollectionsUseCase(getIt()),
  );
  getIt.registerLazySingleton<CreateFavoriteCollectionUseCase>(
    () => CreateFavoriteCollectionUseCase(getIt()),
  );
  getIt.registerLazySingleton<RenameFavoriteCollectionUseCase>(
    () => RenameFavoriteCollectionUseCase(getIt()),
  );
  getIt.registerLazySingleton<DeleteFavoriteCollectionUseCase>(
    () => DeleteFavoriteCollectionUseCase(getIt()),
  );
  getIt.registerLazySingleton<AddToFavoriteCollectionUseCase>(
    () => AddToFavoriteCollectionUseCase(getIt()),
  );
  getIt.registerLazySingleton<AddBatchToFavoriteCollectionsUseCase>(
    () => AddBatchToFavoriteCollectionsUseCase(getIt()),
  );
  getIt.registerLazySingleton<RemoveBatchFromFavoriteCollectionUseCase>(
    () => RemoveBatchFromFavoriteCollectionUseCase(getIt()),
  );

  // Download Use Cases
  getIt.registerLazySingleton<DownloadContentUseCase>(
    () => DownloadContentUseCase(
      getIt<UserDataRepository>(),
      getIt<NativeDownloadService>(),
      logger: getIt<Logger>(),
    ),
  );
  getIt.registerLazySingleton<GetDownloadStatusUseCase>(
    () => GetDownloadStatusUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetAllDownloadsUseCase>(
    () => GetAllDownloadsUseCase(getIt()),
  );

  // History Use Cases
  getIt.registerLazySingleton<AddToHistoryUseCase>(
    () => AddToHistoryUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetHistoryUseCase>(
    () => GetHistoryUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetAllChapterHistoryUseCase>(
    () => GetAllChapterHistoryUseCase(getIt()),
  );
  getIt.registerLazySingleton<ClearHistoryUseCase>(
    () => ClearHistoryUseCase(getIt()),
  );
  getIt.registerLazySingleton<RemoveHistoryItemUseCase>(
    () => RemoveHistoryItemUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetHistoryCountUseCase>(
    () => GetHistoryCountUseCase(getIt()),
  );
  getIt.registerLazySingleton<SaveWatchProgressUseCase>(
    () => SaveWatchProgressUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetWatchProgressUseCase>(
    () => GetWatchProgressUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetWatchEpisodesUseCase>(
    () => GetWatchEpisodesUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetWatchHistoryUseCase>(
    () => GetWatchHistoryUseCase(getIt()),
  );
  getIt.registerLazySingleton<RemoveWatchHistoryUseCase>(
    () => RemoveWatchHistoryUseCase(getIt()),
  );
  getIt.registerLazySingleton<ClearWatchHistoryUseCase>(
    () => ClearWatchHistoryUseCase(getIt()),
  );

  // Recommendation Use Cases
  getIt.registerLazySingleton<GetRecommendationsUseCase>(
    () => GetRecommendationsUseCase(getIt()),
  );
  getIt.registerLazySingleton<GetSimilarContentUseCase>(
    () => GetSimilarContentUseCase(getIt()),
  );
  getIt.registerLazySingleton<RecordRecommendationEventUseCase>(
    () => RecordRecommendationEventUseCase(getIt()),
  );

  // Combined Home Use Case (Home "Semua" feed)
  getIt.registerLazySingleton<GetCombinedHomeUseCase>(
    () => GetCombinedHomeUseCase(getIt<CombinedHomeRepository>()),
  );

  // Reader Identity Use Case
  getIt.registerLazySingleton<GetReaderBadgeUseCase>(
    () => GetReaderBadgeUseCase(
      userDataRepository: getIt(),
      sourceRegistry: getIt(),
    ),
  );

  // Reading Streak Use Case — streak card + launcher widget share one read path
  getIt.registerLazySingleton<GetReadingStreakUseCase>(
    () => GetReadingStreakUseCase(userDataRepository: getIt()),
  );
}

// Setup BLoCs
void _setupBlocs() {
  // Splash BLoC
  getIt.registerFactory<SplashBloc>(
    () => SplashBloc(
      remoteConfigService: getIt<RemoteConfigService>(),
      remoteDataSource: getIt<RemoteDataSource>(),
      userDataRepository: getIt<UserDataRepository>(),
      logger: getIt<Logger>(),
      connectivity: getIt<Connectivity>(),
      tagDataManager: getIt<TagDataManager>(),
      // REMOVED: contentSourceRegistry - accessed via getIt after config loads
    ),
  );

  // Home BLoC
  getIt.registerFactory<HomeBloc>(
    () => HomeBloc(service: getIt<DownloadService>()),
  );

  // Register ContentBloc as singleton to preserve state across widget rebuilds
  // IMPORTANT: Changed from registerFactory to registerLazySingleton
  // to fix pagination retry bug where state was reset on widget rebuild
  getIt.registerLazySingleton<ContentBloc>(
    () => ContentBloc(
      getContentListUseCase: getIt<GetContentListUseCase>(),
      searchContentUseCase: getIt<SearchContentUseCase>(),
      getContentByTagUseCase: getIt<GetContentByTagUseCase>(),
      getPopularContentUseCase: getIt<GetPopularContentUseCase>(),
      logger: getIt<Logger>(),
    ),
  );

  // Register SearchBloc
  getIt.registerFactory<SearchBloc>(
    () => SearchBloc(
      searchContentUseCase: getIt<SearchContentUseCase>(),
      userDataRepository: getIt<UserDataRepository>(),
      tagRepository: getIt<TagRepository>(),
      logger: getIt<Logger>(),
    ),
  );

  // Register DownloadBloc
  getIt.registerLazySingleton<DownloadBloc>(
    () => DownloadBloc(
      downloadContentUseCase: getIt<DownloadContentUseCase>(),
      getContentDetailUseCase: getIt<GetContentDetailUseCase>(),
      getChapterImagesUseCase: getIt<GetChapterImagesUseCase>(),
      userDataRepository: getIt<UserDataRepository>(),
      offlineContentManager: getIt<OfflineContentManager>(),
      logger: getIt<Logger>(),
      connectivity: getIt<Connectivity>(),
      networkCubit: getIt<NetworkCubit>(),
      notificationService: getIt<NotificationService>(),
      pdfConversionService: getIt<PdfConversionService>(),
      pdfConversionQueueManager: getIt<PdfConversionQueueManager>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      appLocalizations: null, // Initialized during main setup
      readerActiveNotifier: getIt<ValueNotifier<bool>>(
        instanceName: 'globalReaderActive',
      ),
      onlineReaderActiveNotifier: getIt<ValueNotifier<bool>>(
        instanceName: 'globalOnlineReaderActive',
      ),
      sourceRegistry: getIt<ContentSourceRegistry>(),
      pdfReaderService: getIt<NativePdfReaderService>(),
    ),
  );

  // Register other BLoCs when implemented
  // getIt.registerFactory<FavoriteBloc>(() => FavoriteBloc(getIt()));
  // getIt.registerFactory<SettingsBloc>(() => SettingsBloc(getIt()));
}

// Setup Cubits (Simple State Management)
void _setupCubits() {
  // NetworkCubit - App-wide connectivity monitoring
  getIt.registerLazySingleton<NetworkCubit>(
    () => NetworkCubit(
      connectivity: getIt<Connectivity>(),
      logger: getIt<Logger>(),
    ),
  );

  // SourceCubit - Content Source Management (app-wide state = singleton)
  getIt.registerLazySingleton<SourceCubit>(
    () => SourceCubit(
      registry: getIt<ContentSourceRegistry>(),
      prefs: getIt<SharedPreferences>(),
      logger: getIt<Logger>(),
      isSourceDisabled: _isRuntimeSourceDisabled,
    ),
  );

  // SourceInstallerCubit - Manifest filtering, sorting & one-click updates
  getIt.registerLazySingleton<SourceInstallerCubit>(
    () => SourceInstallerCubit(
      installerService: getIt<SourceInstallerService>(),
      logger: getIt<Logger>(),
    ),
  );

  // SettingsCubit - App-wide settings management
  getIt.registerLazySingleton<SettingsCubit>(
    () => SettingsCubit(
      preferencesService: getIt<PreferencesService>(),
      logger: getIt<Logger>(),
      settingsRepository: getIt<SettingsRepository>(),
    ),
  );
  // Source-anomaly diagnostics (Grup 6 integration): UI contracts bound to
  // real stores. Screens resolve these via GetIt with NoOp fallback.
  getIt.registerLazySingleton<AnomalyStoreContract>(
    () => AnomalyStoreAdapter(AnomalyStore.instance),
  );
  getIt.registerLazySingleton<ErrorLogContract>(() => ErrorLogAdapter());
  // kuron_generic fetch failures arrive here as empty results (UI stays
  // stable); report the real error to the log. Exclusions (CF/403/login)
  // are enforced inside ErrorLog.record. Anomaly stays silent: a dead host
  // is a network outage, not a config bug.
  FetchErrorReporter.onError = (error, {sourceId, feature, url, statusCode}) {
    unawaited(
      ErrorLog.record(
        sourceId: sourceId ?? 'unknown',
        feature: feature ?? 'list',
        statusCode: statusCode,
        message: error.toString(),
        urlPath: url,
      ),
    );
  };

  // ThemeCubit - App-wide theme management
  getIt.registerLazySingleton<ThemeCubit>(
    () => ThemeCubit(
      settingsCubit: getIt<SettingsCubit>(),
      logger: getIt<Logger>(),
    ),
  );

  getIt.registerLazySingleton<VideoDownloadCoordinator>(
    () => VideoDownloadCoordinator(
      userDataRepository: getIt<UserDataRepository>(),
      notificationService: getIt<NotificationService>(),
      onDownloadRecorded: () {
        if (getIt.isRegistered<DownloadBloc>()) {
          getIt<DownloadBloc>().add(const DownloadRefreshEvent());
        }
      },
      logger: getIt<Logger>(),
    ),
  );

  getIt.registerLazySingleton<HlsDownloadService>(
    () => HlsDownloadService(
      preferences: getIt<UserDataRepository>(),
      coordinator: getIt<VideoDownloadCoordinator>(),
    ),
  );

  // DetailCubit - Content detail management
  getIt.registerFactory<DetailCubit>(
    () => DetailCubit(
      getContentDetailUseCase: getIt<GetContentDetailUseCase>(),
      getRelatedContentUseCase: getIt<GetRelatedContentUseCase>(),
      getContentChaptersUseCase: getIt<GetContentChaptersUseCase>(),
      addToFavoritesUseCase: getIt<AddToFavoritesUseCase>(),
      removeFromFavoritesUseCase: getIt<RemoveFromFavoritesUseCase>(),
      userDataRepository: getIt<UserDataRepository>(),
      imageMetadataService: getIt<ImageMetadataService>(),
      contentSourceRegistry: getIt<ContentSourceRegistry>(),
      offlineContentManager: getIt<OfflineContentManager>(),
      sourceAuthService: getIt<SourceAuthService>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      languageService: getIt<LanguageService>(),
      commentsCubitFactory: () => getIt<CommentsCubit>(),
      sourceVideoProfileResolver: getIt<SourceVideoProfileResolver>(),
      getWatchEpisodesUseCase: getIt<GetWatchEpisodesUseCase>(),
      getChapterImagesUseCase: getIt<GetChapterImagesUseCase>(),
      notificationService: getIt<NotificationService>(),
      hlsDownloads: getIt<HlsDownloadService>(),
      isSourceDisabled: _isRuntimeSourceDisabled,
      logger: getIt<Logger>(),
    ),
  );

  // CrotpediaAuthCubit - Crotpedia login management
  getIt.registerLazySingleton<CrotpediaAuthCubit>(
    () => CrotpediaAuthCubit(
      adapter: getIt<WebViewSessionAdapter>(),
      logger: getIt<Logger>(),
    ),
  );

  // SourceAuthCubit - Generic config-driven source login management
  getIt.registerFactory<SourceAuthCubit>(
    () => SourceAuthCubit(
      sourceAuthService: getIt<SourceAuthService>(),
      logger: getIt<Logger>(),
    ),
  );

  // CrotpediaFeatureCubit - Crotpedia features (Genre, Doujin, Request lists)
  getIt.registerFactory<CrotpediaFeatureCubit>(
    () => CrotpediaFeatureCubit(
      getGenreListUseCase: getIt<GetGenreListUseCase>(),
      getDoujinListUseCase: getIt<GetDoujinListUseCase>(),
      getRequestListUseCase: getIt<GetRequestListUseCase>(),
      logger: getIt<Logger>(),
    ),
  );

  // FilterDataCubit - Filter data screen management
  getIt.registerFactory<FilterDataCubit>(
    () => FilterDataCubit(
      tagDataManager: getIt<TagDataManager>(),
      getTagsByTypeUseCase: getIt<GetTagsByTypeUseCase>(),
      getTagAutocompleteUseCase: getIt<GetTagAutocompleteUseCase>(),
      logger: getIt<Logger>(),
    ),
  );

  // ReaderCubit - Reader screen management
  getIt.registerFactory<ReaderCubit>(
    () => ReaderCubit(
      getContentDetailUseCase: getIt<GetContentDetailUseCase>(),
      getChapterImagesUseCase: getIt<GetChapterImagesUseCase>(),
      addToHistoryUseCase: getIt<AddToHistoryUseCase>(),
      getReaderSettingsUseCase: getIt<GetReaderSettingsUseCase>(),
      saveReaderSettingsUseCase: getIt<SaveReaderSettingsUseCase>(),
      saveReaderPositionUseCase: getIt<SaveReaderPositionUseCase>(),
      clearAllReaderPositionsUseCase: getIt<ClearAllReaderPositionsUseCase>(),
      getReaderPositionUseCase: getIt<GetReaderPositionUseCase>(),
      readerSettingsEntityRepository: getIt<ReaderSettingsEntityRepository>(),
      readerRepository: getIt<ReaderRepository>(),
      offlineContentManager: getIt<OfflineContentManager>(),
      networkCubit: getIt<NetworkCubit>(),
      imageMetadataService: getIt<ImageMetadataService>(),
      httpClient: getIt<Dio>(),
      contentSourceRegistry: getIt<ContentSourceRegistry>(),
      ehentaiCookieJar: getIt<PersistCookieJar>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      notificationService: getIt<NotificationService>(),
      webViewSessionRegistry: getIt<WebViewSessionRegistry>(),
      hlsDownloads: getIt<HlsDownloadService>(),
      logger: getIt<Logger>(),
    ),
  );

  // ReaderPrefetchCubit - prefetch download engine
  getIt.registerFactory<ReaderPrefetchCubit>(
    () => ReaderPrefetchCubit(
      logger: getIt<Logger>(),
      repository: getIt<ReaderImageRepository>(),
    ),
  );

  // OfflineSearchCubit - Offline content search (Singleton to persist state)
  getIt.registerLazySingleton<OfflineSearchCubit>(
    () => OfflineSearchCubit(
      offlineContentManager: getIt<OfflineContentManager>(),
      userDataRepository: getIt<UserDataRepository>(),
      prefs: getIt<SharedPreferences>(),
      logger: getIt<Logger>(),
      isVideoSource: getIt<SourceVideoProfileResolver>().isVideoSource,
    ),
  );

  // FavoriteCubit - Favorites management
  getIt.registerFactory<FavoriteCubit>(
    () => FavoriteCubit(
      addToFavoritesUseCase: getIt<AddToFavoritesUseCase>(),
      getFavoritesUseCase: getIt<GetFavoritesUseCase>(),
      removeFromFavoritesUseCase: getIt<RemoveFromFavoritesUseCase>(),
      getFavoriteCollectionsUseCase: getIt<GetFavoriteCollectionsUseCase>(),
      createFavoriteCollectionUseCase: getIt<CreateFavoriteCollectionUseCase>(),
      renameFavoriteCollectionUseCase: getIt<RenameFavoriteCollectionUseCase>(),
      deleteFavoriteCollectionUseCase: getIt<DeleteFavoriteCollectionUseCase>(),
      addToFavoriteCollectionUseCase: getIt<AddToFavoriteCollectionUseCase>(),
      addBatchToFavoriteCollectionsUseCase:
          getIt<AddBatchToFavoriteCollectionsUseCase>(),
      removeBatchFromFavoriteCollectionUseCase:
          getIt<RemoveBatchFromFavoriteCollectionUseCase>(),
      userDataRepository: getIt<UserDataRepository>(),
      logger: getIt<Logger>(),
      videoProfileResolver: getIt<SourceVideoProfileResolver>(),
    ),
  );

  // HistoryCubit - History management (using static factory)
  getIt.registerFactory<HistoryCubit>(() => HistoryCubitFactory.create());

  // Recommendation refresh bus (app-wide singleton signal)
  getIt.registerLazySingleton<RecommendationRefreshBus>(
    () => RecommendationRefreshBus(),
  );

  // RecommendationCubit - one instance per screen (home + detail separate)
  getIt.registerFactory<RecommendationCubit>(
    () => RecommendationCubit(
      getRecommendationsUseCase: getIt<GetRecommendationsUseCase>(),
      getSimilarContentUseCase: getIt<GetSimilarContentUseCase>(),
      recordEventUseCase: getIt<RecordRecommendationEventUseCase>(),
      logger: getIt<Logger>(),
    ),
  );

  // CombinedHomeCubit - Home "Semua" combined feed (one per Home screen)
  getIt.registerFactory<CombinedHomeCubit>(
    () => CombinedHomeCubit(
      getCombinedHomeUseCase: getIt<GetCombinedHomeUseCase>(),
      logger: getIt<Logger>(),
    ),
  );

  // GlobalSearchRepository / UseCase / Cubit — bounded wave-based cross-source search
  getIt.registerLazySingleton<GlobalSearchRepository>(
    () => GlobalSearchRepositoryImpl(
      registry: getIt<ContentSourceRegistry>(),
      remoteConfigService: getIt<RemoteConfigService>(),
      sourceLoader: getIt<SourceLoader>(),
      healthMonitor: getIt<SourceHealthMonitor>(),
      canAccessSource: (sourceId) =>
          getIt<WatchHubCubit>().canAccessSource(sourceId),
      hasBypassClearance: (sourceId) {
        final raw = getIt<RemoteConfigService>().getRawConfig(sourceId);
        final baseUrl = raw?['baseUrl'] as String? ?? '';
        if (baseUrl.isEmpty) return false;
        final cookieHeader = WebViewSessionAdapter.getCachedCookieHeaderForUrl(
          baseUrl,
        );
        return hasValidCfClearanceHeader(cookieHeader);
      },
      logger: getIt<Logger>(),
    ),
  );
  getIt.registerLazySingleton<GlobalSearchUseCase>(
    () => GlobalSearchUseCase(repository: getIt<GlobalSearchRepository>()),
  );
  getIt.registerFactory<GlobalSearchCubit>(
    () => GlobalSearchCubit(
      globalSearchUseCase: getIt<GlobalSearchUseCase>(),
      logger: getIt<Logger>(),
    ),
  );

  // UpdateCubit - App update checking
  getIt.registerFactory<UpdateCubit>(
    () => UpdateCubit(
      updateService: getIt<UpdateService>(),
      logger: getIt<Logger>(),
    ),
  );

  // CommentsCubit
  getIt.registerFactory<CommentsCubit>(
    () => CommentsCubit(
      getCommentsUseCase: getIt<GetCommentsUseCase>(),
      sourceAuthService: getIt<SourceAuthService>(),
      logger: getIt<Logger>(),
    ),
  );

  // TagDetailCubit
  getIt.registerFactory<TagDetailCubit>(
    () => TagDetailCubit(
      logger: getIt<Logger>(),
      getTagDetail: getIt<GetTagDetailUseCase>(),
    ),
  );

  // AppLockCubit — init() runs from AppLockGate after splash.
  getIt.registerLazySingleton<AppLockCubit>(
    () => AppLockCubit(
      appLockRepository: getIt<AppLockRepository>(),
      logger: getIt<Logger>(),
    ),
  );
  // StreakCubit — per-StreakCard instance (card owns and closes it)
  getIt.registerFactory<StreakCubit>(
    () => StreakCubit(
      getReadingStreakUseCase: getIt<GetReadingStreakUseCase>(),
      logger: getIt<Logger>(),
    ),
  );

  // WatchPlaybackCubit — app-wide single tracked playback owner
  getIt.registerLazySingleton<WatchPlaybackCubit>(
    () => WatchPlaybackCubit(
      videoPlaybackRepository: getIt<VideoPlaybackRepository>(),
      userDataRepository: getIt<UserDataRepository>(),
      getChapterImagesUseCase: getIt<GetChapterImagesUseCase>(),
      sourceVideoProfileResolver: getIt<SourceVideoProfileResolver>(),
      settingsRepository: getIt<SettingsRepository>(),
      logger: getIt<Logger>(),
    ),
  );
  // WatchHistoryCubit — app-wide watch history list (rail + Watching tab)
  getIt.registerLazySingleton<WatchHistoryCubit>(
    () => WatchHistoryCubit(
      getWatchHistoryUseCase: getIt<GetWatchHistoryUseCase>(),
      removeWatchHistoryUseCase: getIt<RemoveWatchHistoryUseCase>(),
      clearWatchHistoryUseCase: getIt<ClearWatchHistoryUseCase>(),
      logger: getIt<Logger>(),
    ),
  );

  // WatchHubCubit — app-wide RBAC authorization (Anime & Donghua,
  // Movies & Drama, 18+ Adult). Singleton so routes, drawer, history and
  // watchlist share one adult-session state.
  getIt.registerLazySingleton<WatchHubCubit>(
    () => WatchHubCubit(
      preferencesService: getIt<PreferencesService>(),
      appLockRepository: getIt<AppLockRepository>(),
      profileResolver: getIt<SourceVideoProfileResolver>(),
      registry: getIt<ContentSourceRegistry>(),
      isSourceDisabled: _isRuntimeSourceDisabled,
      logger: getIt<Logger>(),
    ),
  );

  // VideoHomeRailsCubit — one per video home (route-owned, disposed with
  // the screen) so stale generations die with the route.
  getIt.registerFactory<VideoHomeRailsCubit>(
    () => VideoHomeRailsCubit(
      contentRepository: getIt<ContentRepository>(),
      profileResolver: getIt<SourceVideoProfileResolver>(),
      logger: getIt<Logger>(),
    ),
  );

  // SourceDirectoryCacheService — file-backed JSON cache for `ui.directory`
  // lists (per source + pattern + letter, TTL from the directory spec).
  getIt.registerLazySingleton<SourceDirectoryCacheService>(
    () => SourceDirectoryCacheService(logger: getIt<Logger>()),
  );

  // SourceDirectoryCubit — one per directory screen (route-owned, disposed
  // with the screen) so stale generations die with the route.
  getIt.registerFactory<SourceDirectoryCubit>(
    () => SourceDirectoryCubit(
      contentRepository: getIt<ContentRepository>(),
      cacheService: getIt<SourceDirectoryCacheService>(),
      logger: getIt<Logger>(),
    ),
  );
}

// Clean up all registered dependencies. Single disposing teardown
// path: detaches the diagnostic bridge (subscription + native flag)
// before resetting registrations — never bypasses teardownLocator.
Future<void> cleanupLocator() => teardownLocator();
