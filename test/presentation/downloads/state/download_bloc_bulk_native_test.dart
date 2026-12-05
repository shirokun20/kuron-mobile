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

/// Focused regression tests for Android system notification group actions.
///
/// Pins two behaviors:
/// 1. [DownloadBloc] wires `onPauseAll`/`onCancelAll` notification callbacks
///    to [DownloadBulkActionEvent]s (previously unwired: group buttons dead).
/// 2. Bulk pause/cancel reaches the native WorkManager worker per eligible
///    item through [DownloadManager]; a native failure never marks its item
///    (or the whole batch) as successfully paused/cancelled in the database.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late DownloadBloc bloc;
  late _MockUserDataRepository mockRepo;
  late _MockDownloadManager mockDownloadManager;
  late _MockNotificationService mockNotificationService;
  late _MockRemoteConfigService mockRemoteConfigService;
  late StreamController<DownloadProgressUpdate> progressController;

  /// Callbacks captured from DownloadBloc._setupNotificationCallbacks.
  late Map<Symbol, Object?> capturedCallbacks;

  const downloadingA = DownloadStatus(
    contentId: 'bulk-a',
    state: DownloadState.downloading,
    downloadedPages: 3,
    totalPages: 10,
    title: 'Bulk A',
    sourceId: 'src',
  );
  const downloadingB = DownloadStatus(
    contentId: 'bulk-b',
    state: DownloadState.downloading,
    downloadedPages: 1,
    totalPages: 10,
    title: 'Bulk B',
    sourceId: 'src',
  );
  const pausedC = DownloadStatus(
    contentId: 'bulk-c',
    state: DownloadState.paused,
    downloadedPages: 5,
    totalPages: 10,
    title: 'Bulk C',
    sourceId: 'src',
  );
  const completedD = DownloadStatus(
    contentId: 'bulk-d',
    state: DownloadState.completed,
    downloadedPages: 10,
    totalPages: 10,
    title: 'Bulk D',
    sourceId: 'src',
  );
  const queuedE = DownloadStatus(
    contentId: 'bulk-e',
    state: DownloadState.queued,
    downloadedPages: 0,
    totalPages: 10,
    title: 'Bulk E',
    sourceId: 'src',
  );

  DownloadLoaded seedWith(
    List<DownloadStatus> downloads, {
    bool wifiOnly = false,
    bool notifications = false,
  }) => DownloadLoaded(
    downloads: downloads,
    settings: DownloadSettings(
      autoRetry: false,
      enableNotifications: notifications,
      wifiOnly: wifiOnly,
    ),
    lastUpdated: DateTime.now(),
  );

  setUp(() async {
    mockRepo = _MockUserDataRepository();
    mockDownloadManager = _MockDownloadManager();
    mockNotificationService = _MockNotificationService();
    mockRemoteConfigService = _MockRemoteConfigService();
    progressController = StreamController<DownloadProgressUpdate>.broadcast();
    capturedCallbacks = {};

    registerFallbackValue(downloadingA);

    when(() => mockDownloadManager.progressStream)
        .thenAnswer((_) => progressController.stream);
    when(() => mockDownloadManager.unregisterTask(any())).thenReturn(null);
    when(() => mockDownloadManager.pauseDownload(any()))
        .thenAnswer((_) async {});
    when(() => mockDownloadManager.cancelDownload(any()))
        .thenAnswer((_) async {});
    when(() => mockNotificationService.acknowledgeBulkAction(any()))
        .thenAnswer((_) async {});
    when(() => mockNotificationService.releaseBulkActionToken(any()))
        .thenReturn(null);

    when(
      () => mockRepo.getAllDownloads(
        state: any(named: 'state'),
        sourceId: any(named: 'sourceId'),
        limit: any(named: 'limit'),
        offset: any(named: 'offset'),
      ),
    ).thenAnswer((_) async => const <DownloadStatus>[]);
    when(() => mockRepo.getUserPreferences())
        .thenAnswer((_) async => const UserPreferences());
    when(() => mockRepo.saveDownloadStatus(any())).thenAnswer((_) async => {});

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
    ).thenAnswer((invocation) {
      capturedCallbacks = Map<Symbol, Object?>.from(invocation.namedArguments);
    });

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

  group('bulk notification callback wiring', () {
    test('bulk callbacks are wired to bulk events', () {
      expect(capturedCallbacks[#onPauseAll], isNotNull);
      expect(capturedCallbacks[#onCancelAll], isNotNull);
      expect(capturedCallbacks[#onResumeAll], isNotNull);
    });

    blocTest<DownloadBloc, DownloadBlocState>(
      'invoking wired onPauseAll pauses every downloading item natively',
      build: () => bloc,
      seed: () => seedWith(const [downloadingA, downloadingB, pausedC]),
      act: (b) => (capturedCallbacks[#onPauseAll]! as void Function(String?))(
        'tok-live-pause',
      ),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        verify(() => mockDownloadManager.pauseDownload('bulk-a')).called(1);
        verify(() => mockDownloadManager.pauseDownload('bulk-b')).called(1);
        verifyNever(() => mockDownloadManager.pauseDownload('bulk-c'));
        verify(
          () => mockNotificationService.acknowledgeBulkAction('tok-live-pause'),
        ).called(1);
        expect(b.state, isA<DownloadLoaded>());
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'invoking wired onCancelAll cancels downloading and queued items natively',
      build: () => bloc,
      seed: () => seedWith(const [downloadingA, queuedE, completedD]),
      act: (b) => (capturedCallbacks[#onCancelAll]! as void Function(String?))(
        'tok-live-cancel',
      ),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        verify(() => mockDownloadManager.cancelDownload('bulk-a')).called(1);
        verify(() => mockDownloadManager.cancelDownload('bulk-e')).called(1);
        verifyNever(() => mockDownloadManager.cancelDownload('bulk-d'));
        verify(
          () =>
              mockNotificationService.acknowledgeBulkAction('tok-live-cancel'),
        ).called(1);
        expect(b.state, isA<DownloadLoaded>());
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'invoking wired onResumeAll requeues paused items and clears bookkeeping',
      build: () => bloc,
      // wifiOnly defers _processQueue so the test pins requeue intent
      // (queued rows + cleared pause bookkeeping) without starting workers.
      seed: () => seedWith(const [pausedC, downloadingA], wifiOnly: true),
      act: (b) => (capturedCallbacks[#onResumeAll]! as void Function(String?))(
        'tok-live-resume',
      ),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        verify(() => mockDownloadManager.resumeDownload('bulk-c')).called(1);
        verifyNever(() => mockDownloadManager.resumeDownload('bulk-a'));
        verify(
          () =>
              mockNotificationService.acknowledgeBulkAction('tok-live-resume'),
        ).called(1);
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    d.contentId == 'bulk-c' && d.state == DownloadState.queued,
              ),
            ),
          ),
        ).called(1);
        expect(b.state, isA<DownloadLoaded>());
      },
    );
  });

  group('ack lifecycle: ack only after completed work', () {
    var gate = Completer<void>();
    var failBulkB = true;

    blocTest<DownloadBloc, DownloadBlocState>(
      'does not acknowledge before the bulk operation completes',
      build: () {
        gate = Completer<void>();
        when(() => mockDownloadManager.pauseDownload(any()))
            .thenAnswer((invocation) async {
              final id = invocation.positionalArguments.first as String;
              if (id == 'bulk-a') await gate.future;
            });
        return bloc;
      },
      seed: () => seedWith(const [downloadingA, downloadingB]),
      act: (b) async {
        b.add(
          const DownloadBulkActionEvent(BulkAction.pauseAll, token: 'tok-gate'),
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));
        // Still blocked inside the native call: nothing persisted and, in
        // particular, the durable intent must not be acknowledged yet — a
        // kill here has to redeliver.
        verifyNever(() => mockRepo.saveDownloadStatus(any()));
        verifyNever(() => mockNotificationService.acknowledgeBulkAction(any()));
        gate.complete();
      },
      wait: const Duration(milliseconds: 400),
      verify: (b) {
        verify(() => mockNotificationService.acknowledgeBulkAction('tok-gate'))
            .called(1);
        expect(b.state, isA<DownloadLoaded>());
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'all-failed bulk with token emits error and retains the intent',
      build: () {
        when(() => mockDownloadManager.pauseDownload(any()))
            .thenThrow(Exception('native worker gone'));
        return bloc;
      },
      seed: () => seedWith(const [downloadingA, downloadingB]),
      act: (b) => b.add(
        const DownloadBulkActionEvent(BulkAction.pauseAll, token: 'tok-fail'),
      ),
      wait: const Duration(milliseconds: 200),
      expect: () => [isA<DownloadProcessing>(), isA<DownloadError>()],
      verify: (_) {
        verifyNever(() => mockRepo.saveDownloadStatus(any()));
        verifyNever(() => mockNotificationService.acknowledgeBulkAction(any()));
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'partial failure retains the intent; redelivery retries only the failed row',
      build: () {
        failBulkB = true;
        final db = <String, DownloadStatus>{
          'bulk-a': downloadingA,
          'bulk-b': downloadingB,
        };
        when(
          () => mockRepo.getAllDownloads(
            state: any(named: 'state'),
            sourceId: any(named: 'sourceId'),
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
          ),
        ).thenAnswer((_) async => db.values.toList());
        when(() => mockRepo.saveDownloadStatus(any()))
            .thenAnswer((invocation) async {
              final updated =
                  invocation.positionalArguments.first as DownloadStatus;
              db[updated.contentId] = updated;
            });
        when(() => mockDownloadManager.pauseDownload(any()))
            .thenAnswer((invocation) async {
              final id = invocation.positionalArguments.first as String;
              if (id == 'bulk-b' && failBulkB) {
                throw Exception('native worker gone');
              }
            });
        return bloc;
      },
      seed: () => seedWith(const [downloadingA, downloadingB]),
      act: (b) async {
        b.add(
          const DownloadBulkActionEvent(
            BulkAction.pauseAll,
            token: 'tok-retain',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
        failBulkB = false;
        b.add(
          const DownloadBulkActionEvent(
            BulkAction.pauseAll,
            token: 'tok-retain',
          ),
        );
      },
      wait: const Duration(milliseconds: 500),
      verify: (b) {
        // First pass applied bulk-a; the retry only re-ran bulk-b instead
        // of executing everything twice.
        verify(() => mockDownloadManager.pauseDownload('bulk-a')).called(1);
        verify(() => mockDownloadManager.pauseDownload('bulk-b')).called(2);
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    d.contentId == 'bulk-b' && d.state == DownloadState.paused,
              ),
            ),
          ),
        ).called(1);
        // Exactly one ack, after the retry completed everything.
        verify(
          () => mockNotificationService.acknowledgeBulkAction('tok-retain'),
        ).called(1);
        expect(b.state, isA<DownloadLoaded>());
      },
    );
  });

  group('bulk native invocation', () {
    Map<Symbol, Object?>? groupArgs;

    blocTest<DownloadBloc, DownloadBlocState>(
      'pauseAll pauses each downloading item natively and in DB',
      build: () => bloc,
      seed: () =>
          seedWith(const [downloadingA, downloadingB, pausedC, completedD]),
      act: (b) => b.add(const DownloadBulkActionEvent(BulkAction.pauseAll)),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        verify(() => mockDownloadManager.pauseDownload('bulk-a')).called(1);
        verify(() => mockDownloadManager.pauseDownload('bulk-b')).called(1);
        verifyNever(() => mockDownloadManager.pauseDownload(any()));
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    (d.contentId == 'bulk-a' || d.contentId == 'bulk-b') &&
                    d.state == DownloadState.paused,
              ),
            ),
          ),
        ).called(2);
        verifyNever(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) => d.contentId == 'bulk-c' || d.contentId == 'bulk-d',
              ),
            ),
          ),
        );
        expect(b.state, isA<DownloadLoaded>());
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'cancelAll cancels downloading and queued items natively and in DB',
      build: () => bloc,
      seed: () => seedWith(const [downloadingA, queuedE, completedD]),
      act: (b) => b.add(const DownloadBulkActionEvent(BulkAction.cancelAll)),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        verify(() => mockDownloadManager.cancelDownload('bulk-a')).called(1);
        verify(() => mockDownloadManager.cancelDownload('bulk-e')).called(1);
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    (d.contentId == 'bulk-a' || d.contentId == 'bulk-e') &&
                    d.state == DownloadState.cancelled,
              ),
            ),
          ),
        ).called(2);
        expect(b.state, isA<DownloadLoaded>());
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'cancelAll also cancels paused items natively and in DB',
      build: () => bloc,
      seed: () => seedWith(const [downloadingA, pausedC, completedD]),
      act: (b) => b.add(const DownloadBulkActionEvent(BulkAction.cancelAll)),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        verify(() => mockDownloadManager.cancelDownload('bulk-a')).called(1);
        verify(() => mockDownloadManager.cancelDownload('bulk-c')).called(1);
        verifyNever(() => mockDownloadManager.cancelDownload('bulk-d'));
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    (d.contentId == 'bulk-a' || d.contentId == 'bulk-c') &&
                    d.state == DownloadState.cancelled,
              ),
            ),
          ),
        ).called(2);
        expect(b.state, isA<DownloadLoaded>());
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'resumeAll requeues paused items and clears pause bookkeeping',
      build: () => bloc,
      // wifiOnly defers _processQueue so the test pins the requeue handoff
      // without starting native workers.
      seed: () => seedWith(const [pausedC, downloadingA], wifiOnly: true),
      act: (b) => b.add(const DownloadBulkActionEvent(BulkAction.resumeAll)),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        verify(() => mockDownloadManager.resumeDownload('bulk-c')).called(1);
        verifyNever(() => mockDownloadManager.resumeDownload(any()));
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    d.contentId == 'bulk-c' &&
                    d.state == DownloadState.queued &&
                    d.endTime == null,
              ),
            ),
          ),
        ).called(1);
        verifyNever(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>((d) => d.contentId == 'bulk-a'),
            ),
          ),
        );
        expect(b.state, isA<DownloadLoaded>());
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'refresh after bulk pause renders the paused group card',
      build: () {
        when(
          () => mockRepo.getAllDownloads(
            state: any(named: 'state'),
            sourceId: any(named: 'sourceId'),
            limit: any(named: 'limit'),
            offset: any(named: 'offset'),
          ),
        ).thenAnswer((_) async => [pausedC]);
        when(
          () => mockNotificationService.updateDownloadGroupProgress(
            activeCount: any(named: 'activeCount'),
            totalProgress: any(named: 'totalProgress'),
            activeTitle: any(named: 'activeTitle'),
            queuePages: any(named: 'queuePages'),
            queueTotalPages: any(named: 'queueTotalPages'),
            upNextText: any(named: 'upNextText'),
            pausedCount: any(named: 'pausedCount'),
            status: any(named: 'status'),
          ),
        ).thenAnswer((invocation) async {
          groupArgs = Map<Symbol, Object?>.from(invocation.namedArguments);
        });
        return bloc;
      },
      seed: () => seedWith(const [downloadingA], notifications: true),
      act: (b) => b.add(const DownloadBulkActionEvent(BulkAction.pauseAll)),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        final args = groupArgs;
        expect(args, isNotNull);
        expect(args![#activeCount], 0);
        expect(args[#pausedCount], 1);
        expect(args[#status], 'paused');
        expect(args[#totalProgress], 50);
        expect((args[#activeTitle] as String).contains('Resume All'), isTrue);
        expect(b.state, isA<DownloadLoaded>());
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'pauseAll with one native failure saves only the successful item',
      build: () {
        when(() => mockDownloadManager.pauseDownload(any()))
            .thenAnswer((invocation) async {
              final id = invocation.positionalArguments.first as String;
              if (id == 'bulk-b') throw Exception('native worker gone');
            });
        return bloc;
      },
      seed: () => seedWith(const [downloadingA, downloadingB]),
      act: (b) => b.add(const DownloadBulkActionEvent(BulkAction.pauseAll)),
      wait: const Duration(milliseconds: 200),
      verify: (b) {
        verify(() => mockDownloadManager.pauseDownload('bulk-a')).called(1);
        verify(() => mockDownloadManager.pauseDownload('bulk-b')).called(1);
        verify(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>(
                (d) =>
                    d.contentId == 'bulk-a' && d.state == DownloadState.paused,
              ),
            ),
          ),
        ).called(1);
        verifyNever(
          () => mockRepo.saveDownloadStatus(
            any(
              that: predicate<DownloadStatus>((d) => d.contentId == 'bulk-b'),
            ),
          ),
        );
        // Partial success still refreshes; it must not surface as a total
        // failure that hides the item that did pause.
        expect(b.state, isNot(isA<DownloadError>()));
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'pauseAll with every native call failing emits an error and saves nothing',
      build: () {
        when(() => mockDownloadManager.pauseDownload(any()))
            .thenThrow(Exception('native worker gone'));
        return bloc;
      },
      seed: () => seedWith(const [downloadingA, downloadingB]),
      act: (b) => b.add(const DownloadBulkActionEvent(BulkAction.pauseAll)),
      wait: const Duration(milliseconds: 200),
      expect: () => [isA<DownloadProcessing>(), isA<DownloadError>()],
      verify: (_) {
        verifyNever(() => mockRepo.saveDownloadStatus(any()));
      },
    );

    blocTest<DownloadBloc, DownloadBlocState>(
      'tokenized bulk action with no eligible targets still acknowledges token',
      build: () => bloc,
      seed: () => seedWith(const [completedD]),
      act: (b) {
        b.add(
          const DownloadBulkActionEvent(BulkAction.pauseAll, token: 'tok-p'),
        );
        b.add(
          const DownloadBulkActionEvent(BulkAction.resumeAll, token: 'tok-r'),
        );
        b.add(
          const DownloadBulkActionEvent(BulkAction.cancelAll, token: 'tok-c'),
        );
      },
      wait: const Duration(milliseconds: 100),
      verify: (_) {
        verify(() => mockNotificationService.acknowledgeBulkAction('tok-p'))
            .called(1);
        verify(() => mockNotificationService.acknowledgeBulkAction('tok-r'))
            .called(1);
        verify(() => mockNotificationService.acknowledgeBulkAction('tok-c'))
            .called(1);
      },
    );
  });
}
