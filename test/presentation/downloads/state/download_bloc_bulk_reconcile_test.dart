import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart' show ContentSourceRegistry;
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

class _MockDownloadContentUseCase extends Mock
    implements DownloadContentUseCase {}

class _MockGetContentDetailUseCase extends Mock
    implements GetContentDetailUseCase {}

class _MockGetChapterImagesUseCase extends Mock
    implements GetChapterImagesUseCase {}

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockLogger extends Mock implements Logger {}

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

/// Cold-start reconcile: Pause/Cancel All taps made while the MethodChannel
/// was absent are natively queued with tokens, then replayed into the DB in
/// tap order during [DownloadInitializeEvent]. These tests pin replay
/// ordering, duplicate collapse, unknown-action passthrough, per-intent
/// acknowledgement, and the drain-failure fallback.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  const downloadingA = DownloadStatus(
    contentId: 'cold-a',
    state: DownloadState.downloading,
    downloadedPages: 3,
    totalPages: 10,
    title: 'Cold A',
    sourceId: 'src',
  );
  const queuedB = DownloadStatus(
    contentId: 'cold-b',
    state: DownloadState.queued,
    downloadedPages: 0,
    totalPages: 10,
    title: 'Cold B',
    sourceId: 'src',
  );
  const pausedC = DownloadStatus(
    contentId: 'cold-c',
    state: DownloadState.paused,
    downloadedPages: 5,
    totalPages: 10,
    title: 'Cold C',
    sourceId: 'src',
  );

  group('replayBulkIntents ordering and dedupe', () {
    test('pause then cancel cancels the paused row like live dispatch', () {
      final effects = replayBulkIntents(
        downloads: const [downloadingA, queuedB, pausedC],
        intents: const [
          {'token': 't1', 'action': 'pause_all'},
          {'token': 't2', 'action': 'cancel_all'},
        ],
      );

      expect(effects.map((e) => e.token), ['t1', 't2']);
      // Pause hits only the downloading row.
      expect(effects[0].updates.map((d) => d.contentId), ['cold-a']);
      expect(effects[0].updates.single.state, DownloadState.paused);
      // Cancel consumes the paused row, the queued row, and the old paused
      // row — Cancel All covers the whole non-terminal queue.
      expect(effects[1].updates.map((d) => d.contentId), [
        'cold-a',
        'cold-b',
        'cold-c',
      ]);
      expect(
        effects[1].updates.every((d) => d.state == DownloadState.cancelled),
        isTrue,
      );
    });

    test('cancel then pause leaves rows cancelled', () {
      final effects = replayBulkIntents(
        downloads: const [downloadingA, queuedB],
        intents: const [
          {'token': 't1', 'action': 'cancel_all'},
          {'token': 't2', 'action': 'pause_all'},
        ],
      );

      expect(effects[0].updates.map((d) => d.contentId), ['cold-a', 'cold-b']);
      // Nothing downloading anymore: pause is consumed but empty.
      expect(effects[1].token, 't2');
      expect(effects[1].updates, isEmpty);
    });

    test('duplicate tokens collapse to a single effect', () {
      final effects = replayBulkIntents(
        downloads: const [downloadingA],
        intents: const [
          {'token': 't1', 'action': 'pause_all'},
          {'token': 't1', 'action': 'pause_all'},
          {'token': 't1', 'action': 'id.nhasix.app.ACTION_KURON_PAUSE_ALL'},
        ],
      );

      expect(effects, hasLength(1));
      expect(effects.single.updates.single.state, DownloadState.paused);
    });

    test('unknown actions and empty tokens are never consumed', () {
      final effects = replayBulkIntents(
        downloads: const [downloadingA],
        intents: const [
          {'token': 't-bad', 'action': 'view_queue'},
          {'token': '', 'action': 'pause_all'},
          {'action': 'pause_all'},
        ],
      );

      expect(effects, isEmpty);
    });

    test('intent with no eligible rows is consumed with empty updates', () {
      final effects = replayBulkIntents(
        downloads: const [pausedC],
        intents: const [
          {'token': 't1', 'action': 'pause_all'},
        ],
      );

      expect(effects, hasLength(1));
      expect(effects.single.updates, isEmpty);
    });

    test('cancel consumes paused rows too', () {
      final effects = replayBulkIntents(
        downloads: const [downloadingA, queuedB, pausedC],
        intents: const [
          {'token': 't1', 'action': 'cancel_all'},
        ],
      );

      expect(effects, hasLength(1));
      expect(effects.single.updates.map((d) => d.contentId), [
        'cold-a',
        'cold-b',
        'cold-c',
      ]);
      expect(
        effects.single.updates.every((d) => d.state == DownloadState.cancelled),
        isTrue,
      );
    });

    test('resume replays paused rows to queued with cleared endTime', () {
      final effects = replayBulkIntents(
        downloads: const [downloadingA, pausedC],
        intents: const [
          {'token': 't1', 'action': 'resume_all'},
        ],
      );

      expect(effects, hasLength(1));
      expect(effects.single.updates.map((d) => d.contentId), ['cold-c']);
      expect(effects.single.updates.single.state, DownloadState.queued);
      expect(effects.single.updates.single.endTime, isNull);
    });

    test('full lifecycle pause, resume, cancel replays in order', () {
      final effects = replayBulkIntents(
        downloads: const [downloadingA, queuedB],
        intents: const [
          {'token': 't1', 'action': 'pause_all'},
          {'token': 't2', 'action': 'resume_all'},
          {'token': 't3', 'action': 'cancel_all'},
        ],
      );

      expect(effects.map((e) => e.token), ['t1', 't2', 't3']);
      // Pause hits downloading only.
      expect(effects[0].updates.map((d) => d.contentId), ['cold-a']);
      // Resume re-queues the paused row.
      expect(effects[1].updates.map((d) => d.contentId), ['cold-a']);
      expect(effects[1].updates.single.state, DownloadState.queued);
      // Cancel then consumes the re-queued row and the queued row.
      expect(effects[2].updates.map((d) => d.contentId), ['cold-a', 'cold-b']);
    });
  });

  group('DownloadInitializeEvent cold-start reconcile', () {
    late DownloadBloc bloc;
    late _MockUserDataRepository mockRepo;
    late _MockNotificationService mockNotificationService;
    late _MockRemoteConfigService mockRemoteConfigService;
    late StreamController<DownloadProgressUpdate> progressController;

    setUp(() async {
      mockRepo = _MockUserDataRepository();
      mockNotificationService = _MockNotificationService();
      mockRemoteConfigService = _MockRemoteConfigService();
      final mockDownloadManager = _MockDownloadManager();
      progressController = StreamController<DownloadProgressUpdate>.broadcast();

      registerFallbackValue(downloadingA);

      when(() => mockDownloadManager.progressStream)
          .thenAnswer((_) => progressController.stream);
      when(() => mockDownloadManager.unregisterTask(any())).thenReturn(null);

      when(() => mockRepo.getUserPreferences())
          .thenAnswer((_) async => const UserPreferences());
      when(() => mockRepo.saveDownloadStatus(any()))
          .thenAnswer((_) async => {});

      when(() => mockNotificationService.initialize())
          .thenAnswer((_) async => {});
      when(
        () => mockNotificationService.setCallbacks(
          onDownloadPause: any(named: 'onDownloadPause'),
          onDownloadResume: any(named: 'onDownloadResume'),
          onDownloadCancel: any(named: 'onDownloadCancel'),
          onDownloadRetry: any(named: 'onDownloadRetry'),
          onPdfRetry: any(named: 'onPdfRetry'),
          onCancelPdf: any(named: 'onCancelPdf'),
          onOpenDownload: any(named: 'onOpenDownload'),
          onNavigateToDownloads: any(named: 'onNavigateToDownloads'),
          onPauseAll: any(named: 'onPauseAll'),
          onCancelAll: any(named: 'onCancelAll'),
          onResumeAll: any(named: 'onResumeAll'),
        ),
      ).thenReturn(null);
      when(() => mockNotificationService.drainPendingBulkActions())
          .thenAnswer((_) async => const <Map<String, dynamic>>[]);
      when(() => mockNotificationService.acknowledgeBulkAction(any()))
          .thenAnswer((_) async => {});

      await getIt.reset();
      getIt.registerSingleton<RemoteConfigService>(mockRemoteConfigService);
      getIt.registerSingleton<ContentSourceRegistry>(ContentSourceRegistry());

      bloc = DownloadBloc(
        downloadContentUseCase: _MockDownloadContentUseCase(),
        getContentDetailUseCase: _MockGetContentDetailUseCase(),
        getChapterImagesUseCase: _MockGetChapterImagesUseCase(),
        userDataRepository: mockRepo,
        offlineContentManager: _MockOfflineContentManager(),
        logger: _MockLogger(),
        connectivity: _MockConnectivity(),
        networkCubit: _MockNetworkCubit(),
        notificationService: mockNotificationService,
        pdfConversionService: _MockPdfConversionService(),
        remoteConfigService: mockRemoteConfigService,
        downloadManager: mockDownloadManager,
        pdfConversionQueueManager: _MockPdfConversionQueueManager(),
      );
    });

    tearDown(() async {
      await progressController.close();
      await bloc.close();
      await getIt.reset();
    });

    blocTest<DownloadBloc, DownloadBlocState>(
      'replays drained pause then cancel in order and acks both',
      build: () {
        when(
          () => mockRepo.getAllDownloads(
            state: any(named: 'state'),
            sourceId: any(named: 'sourceId'),
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
          ),
        ).thenAnswer((_) async => [downloadingA, queuedB]);
        when(() => mockNotificationService.drainPendingBulkActions())
            .thenAnswer(
              (_) async => const [
                {'token': 't1', 'action': 'pause_all'},
                {'token': 't2', 'action': 'cancel_all'},
              ],
            );
        return bloc;
      },
      act: (b) => b.add(const DownloadInitializeEvent()),
      wait: const Duration(milliseconds: 300),
      verify: (b) {
        // Pause hits downloading; cancel then consumes the paused row and
        // the queued row (Cancel All covers paused rows).
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    d.contentId == 'cold-a' && d.state == DownloadState.paused,
              ),
            ),
          ),
        ).called(1);
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    (d.contentId == 'cold-a' || d.contentId == 'cold-b') &&
                    d.state == DownloadState.cancelled,
              ),
            ),
          ),
        ).called(2);
        verifyInOrder([
          () => mockNotificationService.acknowledgeBulkAction('t1'),
          () => mockNotificationService.acknowledgeBulkAction('t2'),
        ]);
        final state = b.state;
        expect(state, isA<DownloadLoaded>());
        final rows = (state as DownloadLoaded).downloads;
        expect(
          rows.where((d) => d.contentId == 'cold-a').single.state,
          DownloadState.cancelled,
        );
        expect(
          rows.where((d) => d.contentId == 'cold-b').single.state,
          DownloadState.cancelled,
        );
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'replays drained resume intent to queued rows and acks it',
      build: () {
        when(
          () => mockRepo.getAllDownloads(
            state: any(named: 'state'),
            sourceId: any(named: 'sourceId'),
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
          ),
        ).thenAnswer((_) async => [pausedC]);
        when(() => mockRepo.getUserPreferences())
            .thenAnswer((_) async => const UserPreferences(wifiOnly: true));
        when(() => mockNotificationService.drainPendingBulkActions())
            .thenAnswer(
              (_) async => const [
                {'token': 't9', 'action': 'resume_all'},
              ],
            );
        return bloc;
      },
      act: (b) => b.add(const DownloadInitializeEvent()),
      wait: const Duration(milliseconds: 300),
      verify: (b) {
        // wifiOnly defers _processQueue: rows wait queued for connectivity.
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    d.contentId == 'cold-c' && d.state == DownloadState.queued,
              ),
            ),
          ),
        ).called(1);
        verify(() => mockNotificationService.acknowledgeBulkAction('t9'))
            .called(1);
        final state = b.state;
        expect(state, isA<DownloadLoaded>());
        expect(
          (state as DownloadLoaded).downloads
              .where((d) => d.contentId == 'cold-c')
              .single
              .state,
          DownloadState.queued,
        );
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'drain failure falls back to existing zombie reset',
      build: () {
        when(
          () => mockRepo.getAllDownloads(
            state: any(named: 'state'),
            sourceId: any(named: 'sourceId'),
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
          ),
        ).thenAnswer((_) async => [downloadingA]);
        when(() => mockNotificationService.drainPendingBulkActions())
            .thenThrow(Exception('channel gone'));
        return bloc;
      },
      act: (b) => b.add(const DownloadInitializeEvent()),
      wait: const Duration(milliseconds: 300),
      verify: (b) {
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    d.contentId == 'cold-a' && d.state == DownloadState.paused,
              ),
            ),
          ),
        ).called(1);
        verifyNever(() => mockNotificationService.acknowledgeBulkAction(any()));
        expect(b.state, isA<DownloadLoaded>());
      },
    );
  });
}
