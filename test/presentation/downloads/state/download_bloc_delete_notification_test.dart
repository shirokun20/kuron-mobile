import 'dart:async';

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
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/downloads/download_content_usecase.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  const items = [
    DownloadStatus(
      contentId: 'delete-1',
      state: DownloadState.completed,
      totalPages: 4,
      title: 'Chapter One',
      sourceId: 'test-source',
    ),
    DownloadStatus(
      contentId: 'delete-2',
      state: DownloadState.completed,
      totalPages: 6,
      title: 'Chapter Two',
      sourceId: 'test-source',
    ),
    DownloadStatus(
      contentId: 'delete-3',
      state: DownloadState.completed,
      totalPages: 8,
      title: 'Chapter Three',
      sourceId: 'test-source',
    ),
  ];

  late DownloadBloc bloc;
  late _MockDownloadContentUseCase downloadContentUseCase;
  late _MockUserDataRepository userDataRepository;
  late _MockNotificationService notificationService;
  late _MockRemoteConfigService remoteConfigService;
  late StreamController<DownloadProgressUpdate> progressController;
  late List<DownloadStatus> storedDownloads;
  late List<String> callOrder;
  late Completer<void> terminalNotificationCalled;

  setUp(() async {
    downloadContentUseCase = _MockDownloadContentUseCase();
    final getContentDetailUseCase = _MockGetContentDetailUseCase();
    final getChapterImagesUseCase = _MockGetChapterImagesUseCase();
    userDataRepository = _MockUserDataRepository();
    notificationService = _MockNotificationService();
    remoteConfigService = _MockRemoteConfigService();
    final downloadManager = _MockDownloadManager();
    progressController = StreamController<DownloadProgressUpdate>.broadcast();
    storedDownloads = [];
    callOrder = [];
    terminalNotificationCalled = Completer<void>();

    when(() => downloadManager.progressStream)
        .thenAnswer((_) => progressController.stream);
    when(() => downloadManager.unregisterTask(any())).thenReturn(null);
    when(() => remoteConfigService.appConfig).thenReturn(null);

    when(
      () => userDataRepository.getAllDownloads(
        state: any(named: 'state'),
        sourceId: any(named: 'sourceId'),
        limit: any(named: 'limit'),
        offset: any(named: 'offset'),
      ),
    ).thenAnswer((_) async => List<DownloadStatus>.from(storedDownloads));
    when(() => userDataRepository.getUserPreferences())
        .thenAnswer((_) async => const UserPreferences());
    when(() => userDataRepository.deleteDownloadStatus(any()))
        .thenAnswer((invocation) async {
          storedDownloads.removeWhere(
            (download) =>
                download.contentId == invocation.positionalArguments.single,
          );
        });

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
        onPauseAll: any(named: 'onPauseAll'),
        onCancelAll: any(named: 'onCancelAll'),
        onResumeAll: any(named: 'onResumeAll'),
        onCancelPdf: any(named: 'onCancelPdf'),
      ),
    ).thenReturn(null);
    when(() => notificationService.drainPendingBulkActions())
        .thenAnswer((_) async => const []);
    when(() => notificationService.cancelDownloadNotification(any()))
        .thenAnswer((_) async {});
    when(() => notificationService.cancelDownloadGroup())
        .thenAnswer((_) async {});
    when(
      () => notificationService.localize(
        any(),
        args: any(named: 'args'),
        fallback: any(named: 'fallback'),
      ),
    ).thenAnswer(
      (invocation) => invocation.positionalArguments.single as String,
    );
    when(
      () => notificationService.showTaskProgress(
        id: any(named: 'id'),
        title: any(named: 'title'),
        speech: any(named: 'speech'),
        meta: any(named: 'meta'),
        progress: any(named: 'progress'),
        max: any(named: 'max'),
        indeterminate: any(named: 'indeterminate'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => notificationService.showTaskCompleted(
        id: any(named: 'id'),
        title: any(named: 'title'),
        speech: any(named: 'speech'),
        meta: any(named: 'meta'),
        autoCancelAfter: any(named: 'autoCancelAfter'),
      ),
    ).thenAnswer((_) async {
      callOrder.add('completed');
      if (!terminalNotificationCalled.isCompleted) {
        terminalNotificationCalled.complete();
      }
    });
    when(
      () => notificationService.showTaskError(
        id: any(named: 'id'),
        title: any(named: 'title'),
        speech: any(named: 'speech'),
        meta: any(named: 'meta'),
        autoCancelAfter: any(named: 'autoCancelAfter'),
      ),
    ).thenAnswer((_) async {
      callOrder.add('error');
      if (!terminalNotificationCalled.isCompleted) {
        terminalNotificationCalled.complete();
      }
    });

    await getIt.reset();
    getIt.registerSingleton<RemoteConfigService>(remoteConfigService);
    getIt.registerSingleton<ContentSourceRegistry>(ContentSourceRegistry());

    bloc = DownloadBloc(
      downloadContentUseCase: downloadContentUseCase,
      getContentDetailUseCase: getContentDetailUseCase,
      getChapterImagesUseCase: getChapterImagesUseCase,
      userDataRepository: userDataRepository,
      offlineContentManager: _MockOfflineContentManager(),
      logger: _MockLogger(),
      connectivity: _MockConnectivity(),
      networkCubit: _MockNetworkCubit(),
      notificationService: notificationService,
      pdfConversionService: _MockPdfConversionService(),
      remoteConfigService: remoteConfigService,
      downloadManager: downloadManager,
      pdfConversionQueueManager: _MockPdfConversionQueueManager(),
    );
  });

  tearDown(() async {
    await bloc.close();
    await progressController.close();
    await getIt.reset();
  });

  Future<void> initialize(List<DownloadStatus> downloads) async {
    storedDownloads = List<DownloadStatus>.from(downloads);
    final loaded = bloc.stream.firstWhere((state) => state is DownloadLoaded);
    bloc.add(const DownloadInitializeEvent());
    await loaded;
  }

  Future<void> waitForTerminalNotification() async {
    await Future.any([
      terminalNotificationCalled.future,
      Future<void>.delayed(const Duration(milliseconds: 100)),
    ]);
  }

  test('single delete reports progress before completion', () async {
    await initialize([items.first]);
    when(
      () => downloadContentUseCase.deleteCall(
        items.first.contentId,
        dirPath: any(named: 'dirPath'),
      ),
    ).thenAnswer((_) async {
      callOrder.add('delete');
    });
    when(
      () => notificationService.showTaskProgress(
        id: 777772,
        title: any(named: 'title'),
        speech: any(named: 'speech'),
        meta: any(named: 'meta'),
        progress: any(named: 'progress'),
        max: any(named: 'max'),
        indeterminate: true,
      ),
    ).thenAnswer((_) async {
      callOrder.add('progress');
    });

    bloc.add(const DownloadRemoveEvent('delete-1'));
    await waitForTerminalNotification();

    expect(callOrder, ['progress', 'delete', 'completed']);
    verify(
      () => notificationService.showTaskProgress(
        id: 777772,
        title: 'notifDeleteTitle',
        speech: 'notifDeleteSingleSpeech',
        meta: 'Chapter One',
        indeterminate: true,
      ),
    ).called(1);
    verify(
      () => notificationService.showTaskCompleted(
        id: 777772,
        title: 'notifDeleteCompletedTitle',
        speech: 'notifDeleteCompletedSingle',
        meta: 'Chapter One',
        autoCancelAfter: const Duration(seconds: 4),
      ),
    ).called(1);
  });

  test('single delete reports an error when deletion fails', () async {
    await initialize([items.first]);
    when(
      () => notificationService.showTaskProgress(
        id: 777772,
        title: any(named: 'title'),
        speech: any(named: 'speech'),
        meta: any(named: 'meta'),
        progress: any(named: 'progress'),
        max: any(named: 'max'),
        indeterminate: true,
      ),
    ).thenAnswer((_) async {
      callOrder.add('progress');
    });
    when(
      () => downloadContentUseCase.deleteCall(
        items.first.contentId,
        dirPath: any(named: 'dirPath'),
      ),
    ).thenAnswer((_) async {
      callOrder.add('delete');
      throw StateError('storage failure');
    });

    bloc.add(const DownloadRemoveEvent('delete-1'));
    await waitForTerminalNotification();

    expect(callOrder, ['progress', 'delete', 'error']);
    verify(
      () => notificationService.showTaskProgress(
        id: 777772,
        title: 'notifDeleteTitle',
        speech: 'notifDeleteSingleSpeech',
        meta: 'Chapter One',
        indeterminate: true,
      ),
    ).called(1);
    verify(
      () => notificationService.showTaskError(
        id: 777772,
        title: 'notifDeleteFailedTitle',
        speech: 'notifDeleteFailedTitle',
        meta: 'Chapter One',
        autoCancelAfter: const Duration(seconds: 6),
      ),
    ).called(1);
  });

  test('bulk delete reports per-item progress and completion count', () async {
    await initialize(items);
    when(
      () => downloadContentUseCase.deleteCall(
        any(),
        dirPath: any(named: 'dirPath'),
      ),
    ).thenAnswer((invocation) async {
      callOrder.add('delete:${invocation.positionalArguments.single}');
    });
    when(
      () => notificationService.showTaskProgress(
        id: 777772,
        title: any(named: 'title'),
        speech: any(named: 'speech'),
        meta: any(named: 'meta'),
        progress: any(named: 'progress'),
        max: any(named: 'max'),
        indeterminate: false,
      ),
    ).thenAnswer((invocation) async {
      callOrder.add(
        'progress:${invocation.namedArguments[#progress]}/'
        '${invocation.namedArguments[#max]}:'
        '${invocation.namedArguments[#indeterminate]}',
      );
    });

    bloc.add(
      const DownloadBulkDeleteEvent(['delete-1', 'delete-2', 'delete-3']),
    );
    await waitForTerminalNotification();

    expect(callOrder, [
      'delete:delete-1',
      'progress:1/3:false',
      'delete:delete-2',
      'progress:2/3:false',
      'delete:delete-3',
      'progress:3/3:false',
      'completed',
    ]);
    verify(
      () => notificationService.showTaskCompleted(
        id: 777772,
        title: 'notifDeleteCompletedTitle',
        speech: 'notifDeleteCompletedBulk',
        meta: '3',
        autoCancelAfter: const Duration(seconds: 4),
      ),
    ).called(1);
  });

  test('bulk delete reports an error if an item cannot be deleted', () async {
    await initialize(items);
    when(
      () => downloadContentUseCase.deleteCall(
        any(),
        dirPath: any(named: 'dirPath'),
      ),
    ).thenAnswer((invocation) async {
      final contentId = invocation.positionalArguments.single as String;
      callOrder.add('delete:$contentId');
      if (contentId == 'delete-2') throw StateError('storage failure');
    });

    bloc.add(
      const DownloadBulkDeleteEvent(['delete-1', 'delete-2', 'delete-3']),
    );
    await waitForTerminalNotification();

    verify(
      () => notificationService.showTaskError(
        id: 777772,
        title: 'notifDeleteFailedTitle',
        speech: 'notifDeleteFailedTitle',
        meta: any(named: 'meta'),
        autoCancelAfter: const Duration(seconds: 6),
      ),
    ).called(1);
    verifyNever(
      () => notificationService.showTaskCompleted(
        id: any(named: 'id'),
        title: any(named: 'title'),
        speech: any(named: 'speech'),
        meta: any(named: 'meta'),
        autoCancelAfter: any(named: 'autoCancelAfter'),
      ),
    );
  });

  test('bulk delete forwards each item downloadPath to deleteCall', () async {
    final itemsWithPaths = [
      DownloadStatus(
        contentId: 'path-1',
        sourceId: 'mangadistrict',
        title: 'Path One',
        state: DownloadState.completed,
        downloadedPages: 10,
        totalPages: 10,
        downloadPath:
            '/storage/emulated/0/Download/nhasix/mangadistrict/path-1',
      ),
      DownloadStatus(
        contentId: 'path-2',
        sourceId: 'nhentai',
        title: 'Path Two',
        state: DownloadState.completed,
        downloadedPages: 5,
        totalPages: 5,
        downloadPath: '/storage/emulated/0/Download/nhasix/nhentai/path-2',
      ),
    ];
    await initialize(itemsWithPaths);
    when(
      () => downloadContentUseCase.deleteCall(
        any(),
        dirPath: any(named: 'dirPath'),
      ),
    ).thenAnswer((_) async {});

    bloc.add(const DownloadBulkDeleteEvent(['path-1', 'path-2']));
    await waitForTerminalNotification();

    verify(
      () => downloadContentUseCase.deleteCall(
        'path-1',
        dirPath: '/storage/emulated/0/Download/nhasix/mangadistrict/path-1',
      ),
    ).called(1);
    verify(
      () => downloadContentUseCase.deleteCall(
        'path-2',
        dirPath: '/storage/emulated/0/Download/nhasix/nhentai/path-2',
      ),
    ).called(1);
  });
}
