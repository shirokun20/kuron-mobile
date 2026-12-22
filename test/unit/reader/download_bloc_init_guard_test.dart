import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/services/download_manager.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/pdf_conversion_queue_manager.dart';
import 'package:nhasixapp/core/services/pdf_conversion_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/core/utils/storage_settings.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/content/get_content_detail_usecase.dart';
import 'package:nhasixapp/domain/usecases/downloads/downloads_usecases.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';

class _MockDownloadContentUseCase extends Mock
    implements DownloadContentUseCase {}

class _MockGetContentDetailUseCase extends Mock
    implements GetContentDetailUseCase {}

class _MockGetChapterImagesUseCase extends Mock
    implements GetChapterImagesUseCase {}

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockConnectivity extends Mock implements Connectivity {}

class _MockNotificationService extends Mock implements NotificationService {}

class _MockPdfConversionQueueManager extends Mock
    implements PdfConversionQueueManager {}

class _MockPdfConversionService extends Mock implements PdfConversionService {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _MockDownloadManager extends Mock implements DownloadManager {}

class _MockOfflineContentManager extends Mock
    implements OfflineContentManager {}

class _MockLogger extends Mock implements Logger {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(const UserPreferences());
  });

  test('init load does not overwrite a newer live settings update', () async {
    final mockManager = _MockDownloadManager();
    final progressController =
        StreamController<DownloadProgressUpdate>.broadcast();
    final mockRepo = _MockUserDataRepository();
    final prefsGate = Completer<void>();
    final persistGate = Completer<void>();
    var prefsCalls = 0;
    final saved = <UserPreferences>[];

    when(() => mockManager.progressStream)
        .thenAnswer((_) => progressController.stream);
    when(() => mockManager.unregisterTask(any())).thenReturn(null);
    when(
      () => mockRepo.getAllDownloads(
        state: any(named: 'state'),
        sourceId: any(named: 'sourceId'),
        limit: any(named: 'limit'),
        offset: any(named: 'offset'),
      ),
    ).thenAnswer((_) async => const <DownloadStatus>[]);
    // Init's prefs snapshot arrives late (call 1, prefsGate), carrying
    // unrelated persisted settings the live partial update must not
    // discard. The live handler's persistence read (call 2) stays gated
    // on persistGate: fields are recorded synchronously before it, so
    // the init merge must already honor them while persistence flies.
    when(() => mockRepo.getUserPreferences()).thenAnswer((_) async {
      prefsCalls++;
      await (prefsCalls == 1 ? prefsGate.future : persistGate.future);
      return const UserPreferences(
        wifiOnly: true,
        imageQuality: 'low',
        retryAttempts: 7,
      );
    });
    when(() => mockRepo.saveUserPreferences(any())).thenAnswer((inv) async {
      saved.add(inv.positionalArguments.first as UserPreferences);
    });
    final mockNotifications = _MockNotificationService();
    when(() => mockNotifications.initialize()).thenAnswer((_) async => {});
    when(
      () => mockNotifications.setCallbacks(
        onDownloadPause: any(named: 'onDownloadPause'),
        onDownloadResume: any(named: 'onDownloadResume'),
        onDownloadCancel: any(named: 'onDownloadCancel'),
        onDownloadRetry: any(named: 'onDownloadRetry'),
        onPdfRetry: any(named: 'onPdfRetry'),
        onOpenDownload: any(named: 'onOpenDownload'),
        onNavigateToDownloads: any(named: 'onNavigateToDownloads'),
      ),
    ).thenReturn(null);
    when(() => mockNotifications.cancelDownloadGroup())
        .thenAnswer((_) async => {});
    when(() => mockNotifications.drainPendingBulkActions())
        .thenAnswer((_) async => <Map<String, dynamic>>[]);
    when(
      () => mockNotifications.updateDownloadGroupProgress(
        activeCount: any(named: 'activeCount'),
        totalProgress: any(named: 'totalProgress'),
        speedText: any(named: 'speedText'),
      ),
    ).thenAnswer((_) async => {});
    final mockConnectivity = _MockConnectivity();
    when(() => mockConnectivity.checkConnectivity())
        .thenAnswer((_) async => [ConnectivityResult.mobile]);

    StorageSettings.setCustomRootForTesting(null);

    final bloc = DownloadBloc(
      downloadContentUseCase: _MockDownloadContentUseCase(),
      getContentDetailUseCase: _MockGetContentDetailUseCase(),
      getChapterImagesUseCase: _MockGetChapterImagesUseCase(),
      userDataRepository: mockRepo,
      offlineContentManager: _MockOfflineContentManager(),
      logger: _MockLogger(),
      connectivity: mockConnectivity,
      notificationService: mockNotifications,
      pdfConversionService: _MockPdfConversionService(),
      pdfConversionQueueManager: _MockPdfConversionQueueManager(),
      remoteConfigService: _MockRemoteConfigService(),
      downloadManager: mockManager,
      readerActiveNotifier: ValueNotifier<bool>(false),
      onlineReaderActiveNotifier: ValueNotifier<bool>(false),
    );
    addTearDown(() async {
      await bloc.close();
      await progressController.close();
    });

    // Let init reach the gated prefs read, then land a live update.
    bloc.add(const DownloadInitializeEvent());
    await Future<void>.delayed(const Duration(milliseconds: 50));
    bloc.add(const DownloadSettingsUpdateEvent(maxConcurrentDownloads: 9));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Stale init snapshot (defaults: max=3) now arrives.
    prefsGate.complete();

    DownloadLoaded? loaded;
    for (var i = 0; i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final s = bloc.state;
      if (s is DownloadLoaded) {
        loaded = s;
        break;
      }
    }

    expect(loaded, isNotNull);
    expect(
      loaded!.settings.maxConcurrentDownloads,
      9,
      reason: 'live-touched field wins over the stale init snapshot',
    );
    // Unrelated persisted settings survive the merge (not discarded).
    expect(loaded.settings.wifiOnly, isTrue);
    expect(loaded.settings.imageQuality, 'low');
    expect(loaded.settings.retryAttempts, 7);
    // Persistence was still in flight during the merge above; now let
    // the live handler finish and persist its merged values.
    persistGate.complete();
    for (var i = 0; i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (saved.any((p) => p.maxConcurrentDownloads == 9)) break;
    }
    expect(
      saved.any((p) => p.maxConcurrentDownloads == 9),
      isTrue,
      reason: 'the live update persists its own values',
    );
  });

  test(
    'init merges a live update that landed AND suspended before init',
    () async {
      final mockManager = _MockDownloadManager();
      final progressController =
          StreamController<DownloadProgressUpdate>.broadcast();
      final mockRepo = _MockUserDataRepository();
      final persistGate = Completer<void>();
      var prefsCalls = 0;
      final saved = <UserPreferences>[];

      when(() => mockManager.progressStream)
          .thenAnswer((_) => progressController.stream);
      when(() => mockManager.unregisterTask(any())).thenReturn(null);
      when(
        () => mockRepo.getAllDownloads(
          state: any(named: 'state'),
          sourceId: any(named: 'sourceId'),
          limit: any(named: 'limit'),
          offset: any(named: 'offset'),
        ),
      ).thenAnswer((_) async => const <DownloadStatus>[]);
      // Call 1 = the earlier live update's persistence read (gated);
      // call 2 = init's snapshot read (immediate, stale defaults).
      when(() => mockRepo.getUserPreferences()).thenAnswer((_) async {
        prefsCalls++;
        if (prefsCalls == 1) await persistGate.future;
        return const UserPreferences(
          wifiOnly: true,
          imageQuality: 'low',
          retryAttempts: 7,
        );
      });
      when(() => mockRepo.saveUserPreferences(any())).thenAnswer((inv) async {
        saved.add(inv.positionalArguments.first as UserPreferences);
      });
      final mockNotifications = _MockNotificationService();
      when(() => mockNotifications.initialize()).thenAnswer((_) async => {});
      when(
        () => mockNotifications.setCallbacks(
          onDownloadPause: any(named: 'onDownloadPause'),
          onDownloadResume: any(named: 'onDownloadResume'),
          onDownloadCancel: any(named: 'onDownloadCancel'),
          onDownloadRetry: any(named: 'onDownloadRetry'),
          onPdfRetry: any(named: 'onPdfRetry'),
          onOpenDownload: any(named: 'onOpenDownload'),
          onNavigateToDownloads: any(named: 'onNavigateToDownloads'),
        ),
      ).thenReturn(null);
      when(() => mockNotifications.cancelDownloadGroup())
          .thenAnswer((_) async => {});
      when(() => mockNotifications.drainPendingBulkActions())
          .thenAnswer((_) async => <Map<String, dynamic>>[]);
      when(
        () => mockNotifications.updateDownloadGroupProgress(
          activeCount: any(named: 'activeCount'),
          totalProgress: any(named: 'totalProgress'),
          speedText: any(named: 'speedText'),
        ),
      ).thenAnswer((_) async => {});
      final mockConnectivity = _MockConnectivity();
      when(() => mockConnectivity.checkConnectivity())
          .thenAnswer((_) async => [ConnectivityResult.mobile]);

      StorageSettings.setCustomRootForTesting(null);

      final bloc = DownloadBloc(
        downloadContentUseCase: _MockDownloadContentUseCase(),
        getContentDetailUseCase: _MockGetContentDetailUseCase(),
        getChapterImagesUseCase: _MockGetChapterImagesUseCase(),
        userDataRepository: mockRepo,
        offlineContentManager: _MockOfflineContentManager(),
        logger: _MockLogger(),
        connectivity: mockConnectivity,
        notificationService: mockNotifications,
        pdfConversionService: _MockPdfConversionService(),
        pdfConversionQueueManager: _MockPdfConversionQueueManager(),
        remoteConfigService: _MockRemoteConfigService(),
        downloadManager: mockManager,
        readerActiveNotifier: ValueNotifier<bool>(false),
        onlineReaderActiveNotifier: ValueNotifier<bool>(false),
      );
      addTearDown(() async {
        await bloc.close();
        await progressController.close();
      });

      // Live update lands FIRST and suspends on its gated persistence
      // read (already bumped the settings version + recorded fields).
      bloc.add(const DownloadSettingsUpdateEvent(maxConcurrentDownloads: 9));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Init starts AFTER that bump: a version-delta gate would miss the
      // live field and overwrite it with the stale snapshot (max=3).
      bloc.add(const DownloadInitializeEvent());

      DownloadLoaded? loaded;
      for (var i = 0; i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final s = bloc.state;
        if (s is DownloadLoaded) {
          loaded = s;
          break;
        }
      }

      expect(loaded, isNotNull);
      expect(
        loaded!.settings.maxConcurrentDownloads,
        9,
        reason: 'pre-init live field must merge despite equal versions',
      );
      expect(loaded.settings.wifiOnly, isTrue);
      expect(loaded.settings.imageQuality, 'low');
      expect(loaded.settings.retryAttempts, 7);

      persistGate.complete();
      for (var i = 0; i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (saved.any((p) => p.maxConcurrentDownloads == 9)) break;
      }
      expect(saved.any((p) => p.maxConcurrentDownloads == 9), isTrue);
    },
  );
}
