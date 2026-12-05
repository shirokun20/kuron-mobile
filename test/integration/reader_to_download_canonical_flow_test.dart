import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart'
    show
        ChapterData,
        Content,
        ContentSource,
        ContentSourceRegistry,
        OnCancelRegister,
        PageRequestKind,
        ResolvedChapterPages,
        ResolvedPageRequest;
import 'package:kuron_generic/kuron_generic.dart'
    show
        GenericHttpSource,
        NativeReaderExecutor,
        NativeReaderResult,
        NativeReaderResultMapper,
        NativeReaderRoutePolicy;
import 'package:kuron_native/kuron_native.dart' show NativeDownloadPayload;
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/services/anomaly/anomaly_store.dart';
import 'package:nhasixapp/core/services/cache/cache_manager.dart'
    as multi_cache;
import 'package:nhasixapp/core/services/detail_cache_service.dart';
import 'package:nhasixapp/core/services/download_manager.dart';
import 'package:nhasixapp/core/services/native_download_service.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/pdf_conversion_queue_manager.dart';
import 'package:nhasixapp/core/services/pdf_conversion_service.dart';
import 'package:nhasixapp/core/services/request_deduplication_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/data/datasources/remote/remote_data_source.dart';
import 'package:nhasixapp/data/repositories/content_repository_impl.dart';
import 'package:nhasixapp/domain/entities/download_task.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/downloads/downloads_usecases.dart';
import 'package:nhasixapp/presentation/blocs/download/download_bloc.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeEhentaiChunkSource extends Fake implements ContentSource {
  _FakeEhentaiChunkSource(this._chaptersById);

  final Map<String, ChapterData> _chaptersById;

  @override
  String get id => 'ehentai';

  @override
  bool get omitImageReferer => false;

  @override
  Map<String, String> getImageDownloadHeaders({
    required String imageUrl,
    Map<String, String>? cookies,
  }) => const <String, String>{};

  @override
  Future<ChapterData?> getChapterImages(
    String chapterId, {
    OnCancelRegister? onCancel,
  }) async {
    return _chaptersById[chapterId];
  }
}

class _FakeNativeReaderExecutor implements NativeReaderExecutor {
  _FakeNativeReaderExecutor(this._responsesByChapterId);

  final Map<String, Map<String, Object?>> _responsesByChapterId;

  @override
  Future<NativeReaderResult> fetchReader({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String chapterId,
    Map<String, Object?>? sessionContext,
    Future<void> Function()? onAuthRequired,
    OnCancelRegister? onCancel,
  }) async {
    final data = _responsesByChapterId[chapterId];
    if (data == null) {
      throw StateError('Unexpected native reader fetch for $chapterId');
    }
    return NativeReaderResultMapper.fromEngineData(
      data: data,
      sourceId: sourceId,
      chapterId: chapterId,
    );
  }
}

class _MockGetContentDetailUseCase extends Mock
    implements GetContentDetailUseCase {}

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockNativeDownloadService extends Mock
    implements NativeDownloadService {}

class _MockConnectivity extends Mock implements Connectivity {}

class _MockNetworkCubit extends Mock implements NetworkCubit {}

class _MockNotificationService extends Mock implements NotificationService {}

class _MockPdfConversionService extends Mock implements PdfConversionService {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockDownloadManager extends Mock implements DownloadManager {}

class _MockOfflineContentManager extends Mock
    implements OfflineContentManager {}

class _MockPdfConversionQueueManager extends Mock
    implements PdfConversionQueueManager {}

class _MockRemoteDataSource extends Mock implements RemoteDataSource {}

class _MockDetailCacheService extends Mock implements DetailCacheService {}

class _MockRequestDeduplicationService extends Mock
    implements RequestDeduplicationService {}

class _MockContentCacheManager extends Mock
    implements multi_cache.CacheManager<Map<String, dynamic>> {}

class _MockTagCacheManager extends Mock
    implements multi_cache.CacheManager<List<Tag>> {}

class _MockAnomalyStore extends Mock implements AnomalyStore {}

class _MockSourceHealthTracker extends Mock implements SourceHealthTracker {}

class _FakeDownloadTask extends Fake implements DownloadTask {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  const partId = '__ehpart__:123456:tokenabc:1';

  final ehentaiRawConfig = <String, dynamic>{
    'source': 'ehentai',
    'version': '1.0.0',
    'baseUrl': 'https://e-hentai.org',
    'network': {
      'headers': {
        'User-Agent': 'KuronTestAgent/1.0',
        'Cookie': 'ipb_member_id=42; ipb_pass_hash=secret',
      },
    },
    'scraper': {
      'urlPatterns': {'detail': '/g/{id}/'},
    },
  };

  setUpAll(() {
    registerFallbackValue(
      GetContentDetailParams.fromString('fallback-content-id'),
    );
    registerFallbackValue(
      const DownloadStatus(
        contentId: 'fallback-id',
        state: DownloadState.queued,
        totalPages: 0,
      ),
    );
    registerFallbackValue(
      const NativeDownloadPayload(
        contentId: 'fallback-id',
        sourceId: 'ehentai',
        destinationPath: '/tmp/fallback',
        pages: [],
      ),
    );
    registerFallbackValue(_FakeDownloadTask());
  });

  group('Canonical Reader-to-download app integration (OpenSpec 2.3 / 3.4)', () {
    late Directory tempRoot;
    late _MockUserDataRepository userDataRepository;
    late _MockNativeDownloadService nativeDownloadService;
    late _MockGetContentDetailUseCase getContentDetailUseCase;
    late _MockRemoteConfigService remoteConfigService;
    late _MockDownloadManager downloadManager;
    late _MockNetworkCubit networkCubit;
    late _MockConnectivity connectivity;
    late _MockNotificationService notificationService;
    late _MockPdfConversionService pdfConversionService;
    late _MockOfflineContentManager offlineContentManager;
    late _MockPdfConversionQueueManager pdfConversionQueueManager;
    late StreamController<DownloadProgressUpdate> progressController;

    setUp(() async {
      await getIt.reset();
      tempRoot = Directory.systemTemp.createTempSync('reader-dl-int-');
      userDataRepository = _MockUserDataRepository();
      nativeDownloadService = _MockNativeDownloadService();
      getContentDetailUseCase = _MockGetContentDetailUseCase();
      remoteConfigService = _MockRemoteConfigService();
      downloadManager = _MockDownloadManager();
      networkCubit = _MockNetworkCubit();
      connectivity = _MockConnectivity();
      notificationService = _MockNotificationService();
      pdfConversionService = _MockPdfConversionService();
      offlineContentManager = _MockOfflineContentManager();
      pdfConversionQueueManager = _MockPdfConversionQueueManager();
      progressController = StreamController<DownloadProgressUpdate>.broadcast();

      when(() => userDataRepository.saveDownloadStatus(any()))
          .thenAnswer((_) async {});
      when(() => userDataRepository.getDownloadStatus(any()))
          .thenAnswer((_) async => null);
      when(() => userDataRepository.getAllDownloads())
          .thenAnswer((_) async => const []);
      when(() => userDataRepository.getUserPreferences()).thenAnswer(
        (_) async => UserPreferences(customStorageRoot: tempRoot.path),
      );

      when(() => notificationService.initialize()).thenAnswer((_) async {});
      when(
        () => notificationService.setCallbacks(
          onDownloadPause: any(named: 'onDownloadPause'),
          onDownloadResume: any(named: 'onDownloadResume'),
          onDownloadCancel: any(named: 'onDownloadCancel'),
          onDownloadRetry: any(named: 'onDownloadRetry'),
          onPdfRetry: any(named: 'onPdfRetry'),
          onOpenDownload: any(named: 'onOpenDownload'),
          onNavigateToDownloads: any(named: 'onNavigateToDownloads'),
        ),
      ).thenReturn(null);
      when(
        () => notificationService.showDownloadCompleted(
          contentId: any(named: 'contentId'),
          title: any(named: 'title'),
          downloadPath: any(named: 'downloadPath'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => notificationService.showDownloadStarted(
          contentId: any(named: 'contentId'),
          title: any(named: 'title'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => notificationService.updateDownloadGroupProgress(
          activeCount: any(named: 'activeCount'),
          totalProgress: any(named: 'totalProgress'),
          speedText: any(named: 'speedText'),
        ),
      ).thenAnswer((_) async {});
      when(() => notificationService.showDownloadGroupCompleted(any()))
          .thenAnswer((_) async {});
      when(() => notificationService.cancelDownloadNotification(any()))
          .thenAnswer((_) async {});
      when(() => notificationService.cancelDownloadGroup())
          .thenAnswer((_) async {});

      when(() => downloadManager.progressStream)
          .thenAnswer((_) => progressController.stream);
      when(() => downloadManager.registerTask(any())).thenReturn(null);
      when(() => downloadManager.unregisterTask(any())).thenReturn(null);

      when(() => connectivity.checkConnectivity())
          .thenAnswer((_) async => [ConnectivityResult.wifi]);
      when(() => networkCubit.isSuitableForHeavyOperations).thenReturn(true);

      when(() => remoteConfigService.appConfig).thenReturn(null);
      when(() => remoteConfigService.getRawConfig('ehentai'))
          .thenReturn(ehentaiRawConfig);

      when(() => nativeDownloadService.startDownloadV2(any()))
          .thenAnswer((_) async => 'work-v2-id');
      when(
        () => nativeDownloadService.startDownload(
          contentId: any(named: 'contentId'),
          sourceId: any(named: 'sourceId'),
          imageUrls: any(named: 'imageUrls'),
          destinationPath: any(named: 'destinationPath'),
          cookies: any(named: 'cookies'),
          headers: any(named: 'headers'),
          title: any(named: 'title'),
          url: any(named: 'url'),
          coverUrl: any(named: 'coverUrl'),
          language: any(named: 'language'),
          startPage: any(named: 'startPage'),
          endPage: any(named: 'endPage'),
          totalPages: any(named: 'totalPages'),
          enableNotifications: any(named: 'enableNotifications'),
          backupFolderName: any(named: 'backupFolderName'),
          maxParallelImages: any(named: 'maxParallelImages'),
          imageTimeoutMs: any(named: 'imageTimeoutMs'),
        ),
      ).thenAnswer((_) async => 'work-v1-id');

      when(() => getContentDetailUseCase.call(any())).thenAnswer(
        (_) async => Content(
          id: partId,
          sourceId: 'ehentai',
          title: 'Gallery Title - Part 2',
          coverUrl: 'https://e-hentai.org/cover.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 0,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 5),
          url: 'https://e-hentai.org/g/123456/tokenabc/?p=1',
        ),
      );
    });

    tearDown(() async {
      await progressController.close();
      await getIt.reset();
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    });

    DownloadBloc buildDownloadBlocFromChapters(
      Map<String, ChapterData> chaptersById,
    ) {
      final registry = ContentSourceRegistry();
      registry.register(_FakeEhentaiChunkSource(chaptersById));

      getIt.registerSingleton<RemoteConfigService>(remoteConfigService);
      getIt.registerSingleton<ContentSourceRegistry>(registry);
      getIt.registerSingleton<Logger>(Logger(level: Level.off));

      final contentRepository = ContentRepositoryImpl(
        contentSourceRegistry: registry,
        remoteConfigService: remoteConfigService,
        remoteDataSource: _MockRemoteDataSource(),
        detailCacheService: _MockDetailCacheService(),
        requestDeduplicationService: _MockRequestDeduplicationService(),
        contentCacheManager: _MockContentCacheManager(),
        tagCacheManager: _MockTagCacheManager(),
        logger: Logger(level: Level.off),
        anomalyStore: _MockAnomalyStore(),
        healthTracker: _MockSourceHealthTracker(),
      );

      final getChapterImagesUseCase = GetChapterImagesUseCase(
        contentRepository,
      );
      final downloadContentUseCase = DownloadContentUseCase(
        userDataRepository,
        nativeDownloadService,
        logger: Logger(level: Level.off),
      );

      return DownloadBloc(
        downloadContentUseCase: downloadContentUseCase,
        getContentDetailUseCase: getContentDetailUseCase,
        getChapterImagesUseCase: getChapterImagesUseCase,
        userDataRepository: userDataRepository,
        connectivity: connectivity,
        networkCubit: networkCubit,
        notificationService: notificationService,
        pdfConversionService: pdfConversionService,
        remoteConfigService: remoteConfigService,
        downloadManager: downloadManager,
        offlineContentManager: offlineContentManager,
        pdfConversionQueueManager: pdfConversionQueueManager,
        logger: Logger(level: Level.off),
      );
    }

    DownloadBloc buildDownloadBloc(
      Map<String, Map<String, Object?>> engineResponses,
    ) {
      final registry = ContentSourceRegistry();
      final source = GenericHttpSource(
        rawConfig: ehentaiRawConfig,
        dio: Dio(),
        logger: Logger(level: Level.off),
        nativeReaderExecutor: _FakeNativeReaderExecutor(engineResponses),
        nativeReaderPolicy: const NativeReaderRoutePolicy(
          verificationEnabled: true,
          enrolledReaderKeys: {'ehentai@1.0.0:reader'},
        ),
      );
      registry.register(source);

      getIt.registerSingleton<RemoteConfigService>(remoteConfigService);
      getIt.registerSingleton<ContentSourceRegistry>(registry);
      getIt.registerSingleton<Logger>(Logger(level: Level.off));

      final contentRepository = ContentRepositoryImpl(
        contentSourceRegistry: registry,
        remoteConfigService: remoteConfigService,
        remoteDataSource: _MockRemoteDataSource(),
        detailCacheService: _MockDetailCacheService(),
        requestDeduplicationService: _MockRequestDeduplicationService(),
        contentCacheManager: _MockContentCacheManager(),
        tagCacheManager: _MockTagCacheManager(),
        logger: Logger(level: Level.off),
        anomalyStore: _MockAnomalyStore(),
        healthTracker: _MockSourceHealthTracker(),
      );

      final getChapterImagesUseCase = GetChapterImagesUseCase(
        contentRepository,
      );
      final downloadContentUseCase = DownloadContentUseCase(
        userDataRepository,
        nativeDownloadService,
        logger: Logger(level: Level.off),
      );

      final bloc = DownloadBloc(
        downloadContentUseCase: downloadContentUseCase,
        getContentDetailUseCase: getContentDetailUseCase,
        getChapterImagesUseCase: getChapterImagesUseCase,
        userDataRepository: userDataRepository,
        connectivity: connectivity,
        networkCubit: networkCubit,
        notificationService: notificationService,
        pdfConversionService: pdfConversionService,
        remoteConfigService: remoteConfigService,
        downloadManager: downloadManager,
        offlineContentManager: offlineContentManager,
        pdfConversionQueueManager: pdfConversionQueueManager,
        logger: Logger(level: Level.off),
      );

      return bloc;
    }

    test('E-Hentai partial part cannot start a download through the normal app path', () async {
      final bloc = buildDownloadBloc({
        partId: <String, Object?>{
          'chapterId': partId,
          'referer': 'https://e-hentai.org/g/123456/tokenabc/?p=1',
          'globalHeaders': <String, Object?>{
            'Referer': 'https://e-hentai.org/',
          },
          'downloadReady': false,
          'pages': <Object?>[
            <String, Object?>{
              'pageNumber': 3,
              'kind': 'direct',
              'url': 'https://cdn.e-hentai.org/img/part2-p3.jpg',
            },
            <String, Object?>{'pageNumber': 4, 'kind': 'unresolved'},
          ],
        },
      });
      addTearDown(bloc.close);

      final partContent = Content(
        id: partId,
        sourceId: 'ehentai',
        title: 'Gallery Title - Part 2',
        coverUrl: 'https://e-hentai.org/cover.jpg',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'en',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2026, 12, 5),
        url: 'https://e-hentai.org/g/123456/tokenabc/?p=1',
      );

      bloc.emit(
        DownloadLoaded(
          downloads: const [],
          settings: DownloadSettings(
            autoRetry: true,
            enableNotifications: false,
            customStorageRoot: tempRoot.path,
          ),
          lastUpdated: DateTime(2026, 12, 5),
        ),
      );

      bloc.add(DownloadQueueEvent(content: partContent));

      await expectLater(
        bloc.stream,
        emitsThrough(
          predicate<DownloadBlocState>(
            (s) =>
                s is DownloadLoaded &&
                s.getDownload(partId)?.state == DownloadState.failed &&
                (s.getDownload(partId)?.error?.contains('4') ?? false),
          ),
        ),
      );

      verifyNever(() => nativeDownloadService.startDownloadV2(any()));
      verifyNever(
        () => nativeDownloadService.startDownload(
          contentId: any(named: 'contentId'),
          sourceId: any(named: 'sourceId'),
          imageUrls: any(named: 'imageUrls'),
          destinationPath: any(named: 'destinationPath'),
        ),
      );
    });

    test('complete E-Hentai part preserves canonical page positions, range selection, and auth/request headers', () async {
      final bloc = buildDownloadBloc({
        partId: <String, Object?>{
          'chapterId': partId,
          'referer': 'https://e-hentai.org/g/123456/tokenabc/?p=1',
          'globalHeaders': <String, Object?>{
            'Referer': 'https://e-hentai.org/',
          },
          'downloadReady': true,
          'pages': <Object?>[
            <String, Object?>{
              'pageNumber': 3,
              'kind': 'direct',
              'url': 'https://cdn.e-hentai.org/img/part2-p3.jpg',
              'perPageHeaders': <String, Object?>{'X-Page-Token': 'tok-3'},
            },
            <String, Object?>{
              'pageNumber': 4,
              'kind': 'direct',
              'url': 'https://cdn.e-hentai.org/img/part2-p4.jpg',
              'perPageHeaders': <String, Object?>{'X-Page-Token': 'tok-4'},
            },
            <String, Object?>{
              'pageNumber': 5,
              'kind': 'direct',
              'url': 'https://cdn.e-hentai.org/img/part2-p5.jpg',
              'perPageHeaders': <String, Object?>{'X-Page-Token': 'tok-5'},
            },
          ],
        },
      });
      addTearDown(bloc.close);

      final partContent = Content(
        id: partId,
        sourceId: 'ehentai',
        title: 'Gallery Title - Part 2',
        coverUrl: 'https://e-hentai.org/cover.jpg',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'en',
        pageCount: 3,
        imageUrls: const [],
        uploadDate: DateTime(2026, 12, 5),
        url: 'https://e-hentai.org/g/123456/tokenabc/?p=1',
      );

      bloc.emit(
        DownloadLoaded(
          downloads: const [],
          settings: DownloadSettings(
            enableNotifications: false,
            customStorageRoot: tempRoot.path,
          ),
          lastUpdated: DateTime(2026, 12, 5),
        ),
      );

      final payloadCompleter = Completer<NativeDownloadPayload>();
      when(() => nativeDownloadService.startDownloadV2(any()))
          .thenAnswer((inv) async {
            if (!payloadCompleter.isCompleted) {
              payloadCompleter.complete(
                inv.positionalArguments.single as NativeDownloadPayload,
              );
            }
            return 'work-v2-id';
          });

      bloc.add(
        DownloadRangeEvent(content: partContent, startPage: 2, endPage: 3),
      );

      final payload = await payloadCompleter.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw StateError(
          'Timed out waiting for startDownloadV2. Current state: ${bloc.state}',
        ),
      );

      verify(() => nativeDownloadService.startDownloadV2(any())).called(1);
      expect(payload.contentId, partId);
      expect(payload.sourceId, 'ehentai');
      expect(payload.startPage, 2);
      expect(payload.endPage, 3);
      expect(payload.totalPages, 3);
      expect(payload.pages.map((p) => p.pageNumber).toList(), [4, 5]);
      expect(payload.pages.map((p) => p.url).toList(), [
        'https://cdn.e-hentai.org/img/part2-p4.jpg',
        'https://cdn.e-hentai.org/img/part2-p5.jpg',
      ]);
      expect(payload.pages.map((p) => p.headers).toList(), [
        {'X-Page-Token': 'tok-4'},
        {'X-Page-Token': 'tok-5'},
      ]);
      expect(payload.pages.map((p) => p.referer).toList(), [
        'https://e-hentai.org/g/123456/tokenabc/?p=1',
        'https://e-hentai.org/g/123456/tokenabc/?p=1',
      ]);
      expect(payload.globalHeaders['Referer'], 'https://e-hentai.org/');
      expect(payload.globalHeaders['User-Agent'], 'KuronTestAgent/1.0');
      expect(
        payload.globalHeaders['Cookie'],
        'ipb_member_id=42; ipb_pass_hash=secret',
      );
      verifyNever(
        () => nativeDownloadService.startDownload(
          contentId: any(named: 'contentId'),
          sourceId: any(named: 'sourceId'),
          imageUrls: any(named: 'imageUrls'),
          destinationPath: any(named: 'destinationPath'),
        ),
      );
    });

    test('single-chunk E-Hentai gallery preserves canonical ResolvedChapterPages through DownloadBloc', () async {
      const galleryId = '123456/tokenabc';
      when(() => getContentDetailUseCase.call(any())).thenAnswer(
        (_) async => Content(
          id: galleryId,
          sourceId: 'ehentai',
          title: 'Single Chunk Gallery',
          coverUrl: 'https://e-hentai.org/cover.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 2,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 5),
          url: 'https://e-hentai.org/g/123456/tokenabc/',
        ),
      );

      final bloc = buildDownloadBlocFromChapters({
        galleryId: ChapterData(
          images: const [
            'https://cdn.e-hentai.org/img/g-p1.jpg',
            'https://cdn.e-hentai.org/img/g-p2.jpg',
          ],
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: galleryId,
            chapterId: galleryId,
            referer: 'https://e-hentai.org/g/123456/tokenabc/',
            globalHeaders: const {'Referer': 'https://e-hentai.org/'},
            pages: [
              ResolvedPageRequest(
                pageNumber: 1,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/g-p1.jpg',
              ),
              ResolvedPageRequest(
                pageNumber: 2,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/g-p2.jpg',
              ),
            ],
          ),
        ),
      });
      addTearDown(bloc.close);

      final galleryContent = Content(
        id: galleryId,
        sourceId: 'ehentai',
        title: 'Single Chunk Gallery',
        coverUrl: 'https://e-hentai.org/cover.jpg',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: 'en',
        pageCount: 2,
        imageUrls: const [],
        uploadDate: DateTime(2026, 12, 5),
        url: 'https://e-hentai.org/g/123456/tokenabc/',
      );

      bloc.emit(
        DownloadLoaded(
          downloads: const [],
          settings: DownloadSettings(
            enableNotifications: false,
            customStorageRoot: tempRoot.path,
          ),
          lastUpdated: DateTime(2026, 12, 5),
        ),
      );

      final payloadCompleter = Completer<NativeDownloadPayload>();
      when(() => nativeDownloadService.startDownloadV2(any()))
          .thenAnswer((inv) async {
            if (!payloadCompleter.isCompleted) {
              payloadCompleter.complete(
                inv.positionalArguments.single as NativeDownloadPayload,
              );
            }
            return 'work-v2-id';
          });

      bloc.add(DownloadQueueEvent(content: galleryContent));

      final payload = await payloadCompleter.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw StateError(
          'Timed out waiting for startDownloadV2. Current state: ${bloc.state}',
        ),
      );

      expect(payload.contentId, galleryId);
      expect(payload.pages.map((p) => p.pageNumber).toList(), [1, 2]);
      expect(payload.pages.map((p) => p.url).toList(), [
        'https://cdn.e-hentai.org/img/g-p1.jpg',
        'https://cdn.e-hentai.org/img/g-p2.jpg',
      ]);
    });

    test('two complete canonical E-Hentai chunks compose losslessly with headers and positions', () async {
      const galleryId = '123456/tokenabc';
      const chunk2Id = '__ehchunk__:123456:tokenabc:1';

      when(() => getContentDetailUseCase.call(any())).thenAnswer(
        (_) async => Content(
          id: galleryId,
          sourceId: 'ehentai',
          title: 'Multi-Chunk Gallery',
          coverUrl: 'https://e-hentai.org/cover.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 4,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 5),
          url: 'https://e-hentai.org/g/123456/tokenabc/',
        ),
      );

      final bloc = buildDownloadBlocFromChapters({
        galleryId: ChapterData(
          images: const [
            'https://cdn.e-hentai.org/img/p1.jpg',
            'https://cdn.e-hentai.org/img/p2.jpg',
          ],
          nextChapterId: chunk2Id,
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: galleryId,
            chapterId: galleryId,
            globalHeaders: const {
              'Referer': 'https://e-hentai.org/',
              'X-Chunk0-Global': 'g0',
            },
            referer: 'https://e-hentai.org/g/123456/tokenabc/?p=0',
            nextChapterId: chunk2Id,
            pages: [
              ResolvedPageRequest(
                pageNumber: 1,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p1.jpg',
                perPageHeaders: const {'X-Page': '1'},
              ),
              ResolvedPageRequest(
                pageNumber: 2,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p2.jpg',
                perPageHeaders: const {'X-Page': '2'},
              ),
            ],
          ),
        ),
        chunk2Id: ChapterData(
          images: const [
            'https://cdn.e-hentai.org/img/p3.jpg',
            'https://cdn.e-hentai.org/img/p4.jpg',
          ],
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: chunk2Id,
            chapterId: chunk2Id,
            globalHeaders: const {
              'Referer': 'https://e-hentai.org/',
              'X-Chunk1-Global': 'g1',
            },
            referer: 'https://e-hentai.org/g/123456/tokenabc/?p=1',
            pages: [
              ResolvedPageRequest(
                pageNumber: 3,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p3.jpg',
                perPageHeaders: const {'X-Page': '3'},
              ),
              ResolvedPageRequest(
                pageNumber: 4,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p4.jpg',
                perPageHeaders: const {'X-Page': '4'},
              ),
            ],
          ),
        ),
      });
      addTearDown(bloc.close);

      bloc.emit(
        DownloadLoaded(
          downloads: const [],
          settings: DownloadSettings(
            enableNotifications: false,
            customStorageRoot: tempRoot.path,
          ),
          lastUpdated: DateTime(2026, 12, 5),
        ),
      );

      final payloadCompleter = Completer<NativeDownloadPayload>();
      when(() => nativeDownloadService.startDownloadV2(any()))
          .thenAnswer((inv) async {
            if (!payloadCompleter.isCompleted) {
              payloadCompleter.complete(
                inv.positionalArguments.single as NativeDownloadPayload,
              );
            }
            return 'work-v2-id';
          });

      bloc.add(
        DownloadQueueEvent(
          content: Content(
            id: galleryId,
            sourceId: 'ehentai',
            title: 'Multi-Chunk Gallery',
            coverUrl: 'https://e-hentai.org/cover.jpg',
            tags: const [],
            artists: const [],
            characters: const [],
            parodies: const [],
            groups: const [],
            language: 'en',
            pageCount: 4,
            imageUrls: const [],
            uploadDate: DateTime(2026, 12, 5),
            url: 'https://e-hentai.org/g/123456/tokenabc/',
          ),
        ),
      );

      final payload = await payloadCompleter.future.timeout(
        const Duration(seconds: 5),
      );

      expect(payload.pages.map((p) => p.pageNumber).toList(), [1, 2, 3, 4]);
      expect(payload.pages.map((p) => p.url).toList(), [
        'https://cdn.e-hentai.org/img/p1.jpg',
        'https://cdn.e-hentai.org/img/p2.jpg',
        'https://cdn.e-hentai.org/img/p3.jpg',
        'https://cdn.e-hentai.org/img/p4.jpg',
      ]);
      expect(payload.pages[0].headers, {'X-Page': '1'});
      expect(payload.pages[2].headers['X-Page'], '3');
      expect(payload.pages[2].headers['X-Chunk1-Global'], 'g1');
      expect(
        payload.pages[0].referer,
        'https://e-hentai.org/g/123456/tokenabc/?p=0',
      );
      expect(
        payload.pages[2].referer,
        'https://e-hentai.org/g/123456/tokenabc/?p=1',
      );
      expect(payload.globalHeaders['X-Chunk0-Global'], 'g0');
    });

    test('multi-chunk canonical E-Hentai aggregate preserves repeated URLs at distinct positions', () async {
      const galleryId = '123456/tokenabc';
      const chunk2Id = '__ehchunk__:123456:tokenabc:1';
      const sharedUrl = 'https://cdn.e-hentai.org/img/repeated.jpg';

      when(() => getContentDetailUseCase.call(any())).thenAnswer(
        (_) async => Content(
          id: galleryId,
          sourceId: 'ehentai',
          title: 'Repeated URL Gallery',
          coverUrl: 'https://e-hentai.org/cover.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 3,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 5),
          url: 'https://e-hentai.org/g/123456/tokenabc/',
        ),
      );

      final bloc = buildDownloadBlocFromChapters({
        galleryId: ChapterData(
          images: const [sharedUrl, 'https://cdn.e-hentai.org/img/p2.jpg'],
          nextChapterId: chunk2Id,
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: galleryId,
            chapterId: galleryId,
            pages: [
              ResolvedPageRequest(
                pageNumber: 1,
                kind: PageRequestKind.directImage,
                finalImageUrl: sharedUrl,
              ),
              ResolvedPageRequest(
                pageNumber: 2,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p2.jpg',
              ),
            ],
          ),
        ),
        chunk2Id: ChapterData(
          images: const [sharedUrl],
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: chunk2Id,
            chapterId: chunk2Id,
            pages: [
              ResolvedPageRequest(
                pageNumber: 3,
                kind: PageRequestKind.directImage,
                finalImageUrl: sharedUrl,
              ),
            ],
          ),
        ),
      });
      addTearDown(bloc.close);

      bloc.emit(
        DownloadLoaded(
          downloads: const [],
          settings: DownloadSettings(
            enableNotifications: false,
            customStorageRoot: tempRoot.path,
          ),
          lastUpdated: DateTime(2026, 12, 5),
        ),
      );

      final payloadCompleter = Completer<NativeDownloadPayload>();
      when(() => nativeDownloadService.startDownloadV2(any()))
          .thenAnswer((inv) async {
            if (!payloadCompleter.isCompleted) {
              payloadCompleter.complete(
                inv.positionalArguments.single as NativeDownloadPayload,
              );
            }
            return 'work-v2-id';
          });

      bloc.add(
        DownloadQueueEvent(
          content: Content(
            id: galleryId,
            sourceId: 'ehentai',
            title: 'Repeated URL Gallery',
            coverUrl: 'https://e-hentai.org/cover.jpg',
            tags: const [],
            artists: const [],
            characters: const [],
            parodies: const [],
            groups: const [],
            language: 'en',
            pageCount: 3,
            imageUrls: const [],
            uploadDate: DateTime(2026, 12, 5),
            url: 'https://e-hentai.org/g/123456/tokenabc/',
          ),
        ),
      );

      final payload = await payloadCompleter.future.timeout(
        const Duration(seconds: 5),
      );

      expect(payload.pages.map((p) => p.pageNumber).toList(), [1, 2, 3]);
      expect(payload.pages.map((p) => p.url).toList(), [
        sharedUrl,
        'https://cdn.e-hentai.org/img/p2.jpg',
        sharedUrl,
      ]);
    });

    test('later partial canonical E-Hentai chunk blocks download before native scheduling', () async {
      const galleryId = '123456/tokenabc';
      const chunk2Id = '__ehchunk__:123456:tokenabc:1';

      when(() => getContentDetailUseCase.call(any())).thenAnswer(
        (_) async => Content(
          id: galleryId,
          sourceId: 'ehentai',
          title: 'Partial Chunk Gallery',
          coverUrl: 'https://e-hentai.org/cover.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 4,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 5),
          url: 'https://e-hentai.org/g/123456/tokenabc/',
        ),
      );

      final bloc = buildDownloadBlocFromChapters({
        galleryId: ChapterData(
          images: const ['https://cdn.e-hentai.org/img/p1.jpg'],
          nextChapterId: chunk2Id,
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: galleryId,
            chapterId: galleryId,
            pages: [
              ResolvedPageRequest(
                pageNumber: 1,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p1.jpg',
              ),
            ],
          ),
        ),
        chunk2Id: ChapterData(
          images: const ['https://cdn.e-hentai.org/img/p2.jpg'],
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: chunk2Id,
            chapterId: chunk2Id,
            downloadReadyOverride: false,
            pages: [
              ResolvedPageRequest(
                pageNumber: 2,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p2.jpg',
              ),
              ResolvedPageRequest(
                pageNumber: 3,
                kind: PageRequestKind.directImage,
              ),
            ],
          ),
        ),
      });
      addTearDown(bloc.close);

      bloc.emit(
        DownloadLoaded(
          downloads: const [],
          settings: DownloadSettings(
            autoRetry: true,
            enableNotifications: false,
            customStorageRoot: tempRoot.path,
          ),
          lastUpdated: DateTime(2026, 12, 5),
        ),
      );

      bloc.add(
        DownloadQueueEvent(
          content: Content(
            id: galleryId,
            sourceId: 'ehentai',
            title: 'Partial Chunk Gallery',
            coverUrl: 'https://e-hentai.org/cover.jpg',
            tags: const [],
            artists: const [],
            characters: const [],
            parodies: const [],
            groups: const [],
            language: 'en',
            pageCount: 4,
            imageUrls: const [],
            uploadDate: DateTime(2026, 12, 5),
            url: 'https://e-hentai.org/g/123456/tokenabc/',
          ),
        ),
      );

      await expectLater(
        bloc.stream,
        emitsThrough(
          predicate<DownloadBlocState>(
            (s) =>
                s is DownloadLoaded &&
                s.getDownload(galleryId)?.state == DownloadState.failed &&
                (s.getDownload(galleryId)?.error?.contains('3') ?? false),
          ),
        ),
      );

      verifyNever(() => nativeDownloadService.startDownloadV2(any()));
      verifyNever(
        () => nativeDownloadService.startDownload(
          contentId: any(named: 'contentId'),
          sourceId: any(named: 'sourceId'),
          imageUrls: any(named: 'imageUrls'),
          destinationPath: any(named: 'destinationPath'),
        ),
      );
    });

    test('cyclic or ambiguous canonical E-Hentai chunk chain blocks download without falling back to plain imageUrls', () async {
      const galleryId = '123456/tokenabc';
      const chunk2Id = '__ehchunk__:123456:tokenabc:1';

      when(() => getContentDetailUseCase.call(any())).thenAnswer(
        (_) async => Content(
          id: galleryId,
          sourceId: 'ehentai',
          title: 'Cyclic Gallery',
          coverUrl: 'https://e-hentai.org/cover.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 2,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 5),
          url: 'https://e-hentai.org/g/123456/tokenabc/',
        ),
      );

      final cyclicBloc = buildDownloadBlocFromChapters({
        galleryId: ChapterData(
          images: const ['https://cdn.e-hentai.org/img/p1.jpg'],
          nextChapterId: chunk2Id,
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: galleryId,
            chapterId: galleryId,
            pages: [
              ResolvedPageRequest(
                pageNumber: 1,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p1.jpg',
              ),
            ],
          ),
        ),
        chunk2Id: ChapterData(
          images: const ['https://cdn.e-hentai.org/img/p2.jpg'],
          nextChapterId: '__ehchunk__:123456:tokenabc:1',
          resolvedPages: ResolvedChapterPages(
            sourceId: 'ehentai',
            contentId: chunk2Id,
            chapterId: chunk2Id,
            pages: [
              ResolvedPageRequest(
                pageNumber: 2,
                kind: PageRequestKind.directImage,
                finalImageUrl: 'https://cdn.e-hentai.org/img/p2.jpg',
              ),
            ],
          ),
        ),
      });
      addTearDown(cyclicBloc.close);

      cyclicBloc.emit(
        DownloadLoaded(
          downloads: const [],
          settings: DownloadSettings(
            autoRetry: true,
            enableNotifications: false,
            customStorageRoot: tempRoot.path,
          ),
          lastUpdated: DateTime(2026, 12, 5),
        ),
      );

      cyclicBloc.add(
        DownloadQueueEvent(
          content: Content(
            id: galleryId,
            sourceId: 'ehentai',
            title: 'Cyclic Gallery',
            coverUrl: 'https://e-hentai.org/cover.jpg',
            tags: const [],
            artists: const [],
            characters: const [],
            parodies: const [],
            groups: const [],
            language: 'en',
            pageCount: 2,
            imageUrls: const [],
            uploadDate: DateTime(2026, 12, 5),
            url: 'https://e-hentai.org/g/123456/tokenabc/',
          ),
        ),
      );

      await expectLater(
        cyclicBloc.stream,
        emitsThrough(
          predicate<DownloadBlocState>(
            (s) =>
                s is DownloadLoaded &&
                s.getDownload(galleryId)?.state == DownloadState.failed,
          ),
        ),
      );

      verifyNever(() => nativeDownloadService.startDownloadV2(any()));
      verifyNever(
        () => nativeDownloadService.startDownload(
          contentId: any(named: 'contentId'),
          sourceId: any(named: 'sourceId'),
          imageUrls: any(named: 'imageUrls'),
          destinationPath: any(named: 'destinationPath'),
        ),
      );
    });

    test('enrolled Dev __ehchunk__ chain aggregates through NativeReaderResultMapper into DownloadBloc preserving positions, duplicate URLs, and per-chunk headers/referer', () async {
      const chunk0Id = '__ehchunk__:123456:tokenabc:0';
      const chunk1Id = '__ehchunk__:123456:tokenabc:1';
      const sharedUrl = 'https://cdn.e-hentai.org/img/shared.jpg';

      when(() => getContentDetailUseCase.call(any())).thenAnswer(
        (_) async => Content(
          id: chunk0Id,
          sourceId: 'ehentai',
          title: 'Enrolled Chunk Gallery',
          coverUrl: 'https://e-hentai.org/cover.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 4,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 5),
          url: 'https://e-hentai.org/g/123456/tokenabc/',
        ),
      );

      final payloadCompleter = Completer<NativeDownloadPayload>();
      when(() => nativeDownloadService.startDownloadV2(any()))
          .thenAnswer((invocation) async {
            final payload =
                invocation.positionalArguments.first as NativeDownloadPayload;
            if (!payloadCompleter.isCompleted) {
              payloadCompleter.complete(payload);
            }
            return 'work-ehchunk-enrolled';
          });

      final bloc = buildDownloadBloc({
        chunk0Id: <String, Object?>{
          'chapterId': '__ehpart__:123456:tokenabc:0',
          'chapterTitle': 'Part 1',
          'referer': 'https://e-hentai.org/g/123456/tokenabc/?p=0',
          'globalHeaders': <String, Object?>{
            'Referer': 'https://e-hentai.org/',
            'X-Chunk': '0',
          },
          'downloadReady': true,
          'nextChapterId': '__ehpart__:123456:tokenabc:1',
          'nextChapterTitle': 'Part 2',
          'pages': <Object?>[
            <String, Object?>{
              'pageNumber': 1,
              'kind': 'directImage',
              'url': sharedUrl,
              'perPageHeaders': <String, Object?>{'X-Page': '1'},
            },
            <String, Object?>{
              'pageNumber': 2,
              'kind': 'directImage',
              'url': 'https://cdn.e-hentai.org/img/p2.jpg',
              'perPageHeaders': <String, Object?>{'X-Page': '2'},
            },
          ],
        },
        chunk1Id: <String, Object?>{
          'chapterId': '__ehpart__:123456:tokenabc:1',
          'chapterTitle': 'Part 2',
          'referer': 'https://e-hentai.org/g/123456/tokenabc/?p=1',
          'globalHeaders': <String, Object?>{
            'Referer': 'https://e-hentai.org/',
            'X-Chunk': '1',
          },
          'downloadReady': true,
          'prevChapterId': '__ehpart__:123456:tokenabc:0',
          'prevChapterTitle': 'Part 1',
          'pages': <Object?>[
            <String, Object?>{
              'pageNumber': 3,
              'kind': 'directImage',
              'url': sharedUrl,
              'perPageHeaders': <String, Object?>{'X-Page': '3'},
            },
            <String, Object?>{
              'pageNumber': 4,
              'kind': 'directImage',
              'url': 'https://cdn.e-hentai.org/img/p4.jpg',
              'perPageHeaders': <String, Object?>{'X-Page': '4'},
            },
          ],
        },
      });
      addTearDown(bloc.close);

      bloc.emit(
        DownloadLoaded(
          downloads: const [],
          settings: DownloadSettings(
            autoRetry: true,
            enableNotifications: false,
            customStorageRoot: tempRoot.path,
          ),
          lastUpdated: DateTime(2026, 12, 5),
        ),
      );

      bloc.add(
        DownloadQueueEvent(
          content: Content(
            id: chunk0Id,
            sourceId: 'ehentai',
            title: 'Enrolled Chunk Gallery',
            coverUrl: 'https://e-hentai.org/cover.jpg',
            tags: const [],
            artists: const [],
            characters: const [],
            parodies: const [],
            groups: const [],
            language: 'en',
            pageCount: 4,
            imageUrls: const [],
            uploadDate: DateTime(2026, 12, 5),
            url: 'https://e-hentai.org/g/123456/tokenabc/',
          ),
        ),
      );

      final payload = await payloadCompleter.future.timeout(
        const Duration(seconds: 5),
      );

      expect(payload.contentId, chunk0Id);
      expect(payload.globalHeaders['Referer'], 'https://e-hentai.org/');
      expect(payload.globalHeaders['X-Chunk'], '0');
      expect(payload.globalHeaders['User-Agent'], 'KuronTestAgent/1.0');
      expect(payload.pages.map((p) => p.pageNumber).toList(), [1, 2, 3, 4]);
      expect(payload.pages.map((p) => p.url).toList(), [
        sharedUrl,
        'https://cdn.e-hentai.org/img/p2.jpg',
        sharedUrl,
        'https://cdn.e-hentai.org/img/p4.jpg',
      ]);
      expect(payload.pages[0].headers, {'X-Page': '1'});
      expect(payload.pages[2].headers, {
        'Referer': 'https://e-hentai.org/',
        'X-Chunk': '1',
        'X-Page': '3',
      });
      expect(
        payload.pages[2].referer,
        'https://e-hentai.org/g/123456/tokenabc/?p=1',
      );
    });
  });
}
