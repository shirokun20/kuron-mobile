import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart' show Content, ContentSourceRegistry;
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/services/download_manager.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/pdf_conversion_queue_manager.dart';
import 'package:nhasixapp/core/services/pdf_conversion_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/downloads/downloads_usecases.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Mocks (mirrors download_bloc_test.dart harness).
class MockDownloadContentUseCase extends Mock
    implements DownloadContentUseCase {}

class MockGetContentDetailUseCase extends Mock
    implements GetContentDetailUseCase {}

class MockGetChapterImagesUseCase extends Mock
    implements GetChapterImagesUseCase {}

class MockUserDataRepository extends Mock implements UserDataRepository {}

class MockLogger extends Mock implements Logger {}

class MockConnectivity extends Mock implements Connectivity {}

class MockNetworkCubit extends Mock implements NetworkCubit {}

class MockNotificationService extends Mock implements NotificationService {}

class MockPdfConversionService extends Mock implements PdfConversionService {}

class MockRemoteConfigService extends Mock implements RemoteConfigService {}

class MockDownloadManager extends Mock implements DownloadManager {}

class MockOfflineContentManager extends Mock implements OfflineContentManager {}

class MockPdfConversionQueueManager extends Mock
    implements PdfConversionQueueManager {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('DownloadBloc final-image in-flight progress across pause/resume', () {
    late DownloadBloc downloadBloc;
    late MockUserDataRepository mockRepo;
    late MockNotificationService mockNotificationService;
    late MockDownloadManager mockDownloadManager;
    late MockRemoteConfigService mockRemoteConfigService;
    late StreamController<DownloadProgressUpdate> progressController;

    const testContentId = 'chapter-19-of-20';

    const seedDownload = DownloadStatus(
      contentId: testContentId,
      state: DownloadState.downloading,
      downloadedPages: 19,
      totalPages: 20,
      title: 'Stall Chapter',
      sourceId: 'src',
      downloadPath: '/tmp/stall-root/nhasix/src/$testContentId',
    );

    DownloadLoaded seedLoaded(List<DownloadStatus> downloads) => DownloadLoaded(
      downloads: downloads,
      settings: const DownloadSettings(
        enableNotifications: true,
        customStorageRoot: '/tmp/stall-root',
      ),
      lastUpdated: DateTime.now(),
    );

    // Twenty stable image URLs so a resume re-start resolves instantly.
    List<String> stallImages() => List<String>.generate(
      20,
      (i) => 'https://example.com/stall/page-${i + 1}.jpg',
    );

    setUp(() async {
      final mockDownloadContentUseCase = MockDownloadContentUseCase();
      final mockGetContentDetailUseCase = MockGetContentDetailUseCase();
      final mockGetChapterImagesUseCase = MockGetChapterImagesUseCase();
      mockRepo = MockUserDataRepository();
      final mockConnectivity = MockConnectivity();
      final mockNetworkCubit = MockNetworkCubit();
      mockNotificationService = MockNotificationService();
      final mockPdfConversionService = MockPdfConversionService();
      mockRemoteConfigService = MockRemoteConfigService();
      mockDownloadManager = MockDownloadManager();
      final mockOfflineContentManager = MockOfflineContentManager();
      final mockPdfConversionQueueManager = MockPdfConversionQueueManager();
      final mockLogger = MockLogger();
      progressController = StreamController<DownloadProgressUpdate>.broadcast();

      registerFallbackValue(
        GetContentDetailParams.fromString('fallback-content-id'),
      );
      registerFallbackValue(
        GetChapterImagesParams.fromString('fallback-chapter-id'),
      );
      registerFallbackValue(
        const DownloadStatus(
          contentId: 'fallback-content-id',
          state: DownloadState.downloading,
        ),
      );
      registerFallbackValue(
        DownloadContentParams.immediate(
          Content(
            id: 'fallback-content-id',
            sourceId: 'fallback-source',
            title: 'Fallback Content',
            coverUrl: '',
            tags: const [],
            artists: const [],
            characters: const [],
            parodies: const [],
            groups: const [],
            language: 'en',
            pageCount: 1,
            imageUrls: const ['https://example.com/page-1.jpg'],
            uploadDate: DateTime(2026, 1, 1),
          ),
          savePath: '/tmp/fallback-content',
        ),
      );

      when(() => mockDownloadManager.progressStream)
          .thenAnswer((_) => progressController.stream);
      when(() => mockDownloadManager.unregisterTask(any())).thenReturn(null);
      when(() => mockDownloadManager.pauseDownload(any()))
          .thenAnswer((_) async => {});
      when(() => mockDownloadManager.resumeDownload(any())).thenReturn(null);

      // Fake DB: tracks saves so pause/resume/refresh round-trips behave
      // like production (refresh reloads the paused row, resume finds it).
      final fakeDb = <String, DownloadStatus>{testContentId: seedDownload};
      when(
        () => mockRepo.getAllDownloads(
          state: any(named: 'state'),
          sourceId: any(named: 'sourceId'),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
        ),
      ).thenAnswer((_) async => fakeDb.values.toList());
      when(() => mockRepo.getDownloadStatus(any()))
          .thenAnswer((inv) async => fakeDb[inv.positionalArguments.single]);
      when(() => mockRepo.getUserPreferences())
          .thenAnswer((_) async => const UserPreferences());
      when(() => mockRepo.saveDownloadStatus(any())).thenAnswer((inv) async {
        final saved = inv.positionalArguments.single as DownloadStatus;
        fakeDb[saved.contentId] = saved;
      });
      when(() => mockNotificationService.initialize())
          .thenAnswer((_) async => {});
      when(
        () => mockNotificationService.setCallbacks(
          onDownloadPause: any(named: 'onDownloadPause'),
          onDownloadResume: any(named: 'onDownloadResume'),
          onDownloadCancel: any(named: 'onDownloadCancel'),
          onDownloadRetry: any(named: 'onDownloadRetry'),
          onPdfRetry: any(named: 'onPdfRetry'),
          onOpenDownload: any(named: 'onOpenDownload'),
          onNavigateToDownloads: any(named: 'onNavigateToDownloads'),
        ),
      ).thenReturn(null);
      // Single-download branch: completed counts + in-flight activity.
      when(
        () => mockNotificationService.updateDownloadProgress(
          contentId: any(named: 'contentId'),
          progress: any(named: 'progress'),
          title: any(named: 'title'),
          isPaused: any(named: 'isPaused'),
          pagesPacked: any(named: 'pagesPacked'),
          totalPages: any(named: 'totalPages'),
          speedText: any(named: 'speedText'),
          activityText: any(named: 'activityText'),
        ),
      ).thenAnswer((_) async => {});
      // Pause/resume direct calls carry no activity payload.
      when(
        () => mockNotificationService.updateDownloadProgress(
          contentId: any(named: 'contentId'),
          progress: any(named: 'progress'),
          title: any(named: 'title'),
          isPaused: any(named: 'isPaused'),
        ),
      ).thenAnswer((_) async => {});
      // Group branch (aggregate): no activity payload.
      when(
        () => mockNotificationService.updateDownloadGroupProgress(
          activeCount: any(named: 'activeCount'),
          totalProgress: any(named: 'totalProgress'),
          speedText: any(named: 'speedText'),
          activeTitle: any(named: 'activeTitle'),
          queuePages: any(named: 'queuePages'),
          queueTotalPages: any(named: 'queueTotalPages'),
          upNextText: any(named: 'upNextText'),
        ),
      ).thenAnswer((_) async => {});
      // Group branch (all paused): no activity payload.
      when(
        () => mockNotificationService.updateDownloadGroupProgress(
          activeCount: any(named: 'activeCount'),
          totalProgress: any(named: 'totalProgress'),
          pausedCount: any(named: 'pausedCount'),
          status: any(named: 'status'),
          activeTitle: any(named: 'activeTitle'),
          queuePages: any(named: 'queuePages'),
          queueTotalPages: any(named: 'queueTotalPages'),
          upNextText: any(named: 'upNextText'),
        ),
      ).thenAnswer((_) async => {});
      when(() => mockNotificationService.cancelDownloadNotification(any()))
          .thenAnswer((_) async => {});
      when(() => mockNotificationService.cancelDownloadGroup())
          .thenAnswer((_) async => {});
      when(() => mockRemoteConfigService.getRawConfig(any()))
          .thenReturn(<String, dynamic>{});
      // Resume re-start chain: detail resolves the same 20 images, the
      // native start is faked as still in flight at 19/20.
      when(() => mockGetContentDetailUseCase.call(any())).thenAnswer(
        (_) async => Content(
          id: testContentId,
          sourceId: 'src',
          title: 'Stall Chapter',
          coverUrl: '',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 20,
          imageUrls: stallImages(),
          uploadDate: DateTime(2026, 1, 1),
        ),
      );
      when(() => mockDownloadContentUseCase.call(any())).thenAnswer(
        (_) async => const DownloadStatus(
          contentId: testContentId,
          state: DownloadState.downloading,
          downloadedPages: 19,
          totalPages: 20,
          title: 'Stall Chapter',
          sourceId: 'src',
        ),
      );

      await getIt.reset();
      getIt.registerSingleton<RemoteConfigService>(mockRemoteConfigService);
      getIt.registerSingleton<ContentSourceRegistry>(ContentSourceRegistry());

      downloadBloc = DownloadBloc(
        downloadContentUseCase: mockDownloadContentUseCase,
        getContentDetailUseCase: mockGetContentDetailUseCase,
        getChapterImagesUseCase: mockGetChapterImagesUseCase,
        userDataRepository: mockRepo,
        offlineContentManager: mockOfflineContentManager,
        logger: mockLogger,
        connectivity: mockConnectivity,
        networkCubit: mockNetworkCubit,
        notificationService: mockNotificationService,
        pdfConversionService: mockPdfConversionService,
        remoteConfigService: mockRemoteConfigService,
        downloadManager: mockDownloadManager,
        pdfConversionQueueManager: mockPdfConversionQueueManager,
      );
    });

    tearDown(() async {
      await progressController.close();
      await downloadBloc.close();
    });

    blocTest<DownloadBloc, DownloadBlocState>(
      'repeated pause/resume during final image: activity visible, count stays 19/20',
      build: () => downloadBloc,
      seed: () => seedLoaded(const [seedDownload]),
      act: (bloc) async {
        // Attempt 1: final image (page 20) streaming with known length.
        progressController.add(
          const DownloadProgressUpdate(
            contentId: testContentId,
            downloadedPages: 19,
            totalPages: 20,
            activePage: 20,
            activeBytes: 102400,
            activeTotal: 409600,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));
        progressController.add(
          const DownloadProgressUpdate(
            contentId: testContentId,
            downloadedPages: 19,
            totalPages: 20,
            activePage: 20,
            activeBytes: 256000,
            activeTotal: 409600,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));

        // Pause interrupts the final image mid-transfer.
        bloc.add(const DownloadPauseEvent(testContentId));
        await Future<void>.delayed(const Duration(milliseconds: 350));

        // Resume: worker restarts, page 20 streams again from byte 0.
        bloc.add(const DownloadResumeEvent(testContentId));
        await Future<void>.delayed(const Duration(milliseconds: 350));
        progressController.add(
          const DownloadProgressUpdate(
            contentId: testContentId,
            downloadedPages: 19,
            totalPages: 20,
            activePage: 20,
            activeBytes: 8192,
            activeTotal: 409600,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));

        // Pause again mid-transfer, then resume with unknown length.
        bloc.add(const DownloadPauseEvent(testContentId));
        await Future<void>.delayed(const Duration(milliseconds: 350));
        bloc.add(const DownloadResumeEvent(testContentId));
        await Future<void>.delayed(const Duration(milliseconds: 350));
        progressController.add(
          const DownloadProgressUpdate(
            contentId: testContentId,
            downloadedPages: 19,
            totalPages: 20,
            activePage: 20,
            activeBytes: 48000,
            activeTotal: -1,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));
      },
      wait: const Duration(milliseconds: 500),
      verify: (_) {
        // Forward movement must be visible: activity surfaced for page 20
        // with byte progress, including after a resume restart and for an
        // unknown-length (indeterminate) transfer.
        final activities = verify(
          () => mockNotificationService.updateDownloadProgress(
            contentId: any(named: 'contentId'),
            progress: any(named: 'progress'),
            title: any(named: 'title'),
            isPaused: any(named: 'isPaused'),
            pagesPacked: any(named: 'pagesPacked'),
            totalPages: any(named: 'totalPages'),
            speedText: any(named: 'speedText'),
            activityText: captureAny(named: 'activityText'),
          ),
        ).captured.cast<String?>();
        final shown = activities.whereType<String>().where(
          (a) => a.contains('20'),
        );
        expect(
          shown.length,
          greaterThanOrEqualTo(2),
          reason: 'expected advancing page-20 activity, got: $activities',
        );
        expect(
          activities.any((a) => a != null && a.contains('63%')),
          isTrue,
          reason:
              'expected byte-percentage movement (256000/409600), got: '
              '$activities',
        );

        // Completed count stays exact: 19/20 is never inflated to 20/20
        // before actual success.
        verifyNever(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    d.contentId == testContentId &&
                    d.downloadedPages >= 20 &&
                    d.state != DownloadState.completed,
              ),
            ),
          ),
        );
        final current = downloadBloc.state;
        expect(current, isA<DownloadLoaded>());
        final download = (current as DownloadLoaded).downloads.firstWhere(
          (d) => d.contentId == testContentId,
        );
        expect(download.downloadedPages, 19);
        expect(download.totalPages, 20);
      },
    );
  });
}
