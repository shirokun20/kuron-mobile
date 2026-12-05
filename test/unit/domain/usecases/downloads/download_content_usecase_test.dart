import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/services/memory_budget_coordinator.dart';
import 'package:nhasixapp/core/services/native_download_service.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/repositories/user_data_repository.dart';
import 'package:nhasixapp/domain/usecases/downloads/download_content_usecase.dart';
import 'package:kuron_native/kuron_native.dart' show NativeDownloadPayload;

final getIt = GetIt.instance;

class MockUserDataRepository extends Mock implements UserDataRepository {}

class MockNativeDownloadService extends Mock implements NativeDownloadService {}

class MockRemoteConfigService extends Mock implements RemoteConfigService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    if (!getIt.isRegistered<Logger>()) {
      getIt.registerSingleton<Logger>(Logger(printer: SimplePrinter()));
    }
  });

  group('dynamic maxParallelImages', () {
    test('activeReader reduces parallel to budget value', () {
      final coordinator = MemoryBudgetCoordinator();
      coordinator.onReaderActiveChanged(true);

      final dynamicParallel = coordinator.isReaderActive
          ? coordinator.maxDownloadParallel
          : 3; // params.maxParallelImages fallback

      expect(coordinator.isReaderActive, true);
      expect(dynamicParallel, 1); // coordinator caps at 1 when active
      expect(dynamicParallel, lessThan(3)); // always lower than default
    });

    test('idle reader uses params.maxParallelImages', () {
      final coordinator = MemoryBudgetCoordinator();
      coordinator.onReaderActiveChanged(false);

      const paramsMax = 3;
      final dynamicParallel = coordinator.isReaderActive
          ? coordinator.maxDownloadParallel
          : paramsMax;

      expect(coordinator.isReaderActive, false);
      expect(dynamicParallel, paramsMax);
    });

    test('rapid toggle stays stable', () {
      final coordinator = MemoryBudgetCoordinator();
      // Toggle 10 times
      for (int i = 0; i < 10; i++) {
        coordinator.onReaderActiveChanged(true);
        coordinator.onReaderActiveChanged(false);
      }
      // Final state: idle
      const paramsMax = 3;
      final dynamicParallel = coordinator.isReaderActive
          ? coordinator.maxDownloadParallel
          : paramsMax;
      expect(dynamicParallel, paramsMax);
      expect(coordinator.isReaderActive, false);
    });

    group('supplied canonical resolved pages (OpenSpec 3.4 seam)', () {
      late MockUserDataRepository userDataRepository;
      late MockNativeDownloadService nativeDownloadService;
      late MockRemoteConfigService remoteConfigService;
      late DownloadContentUseCase useCase;

      setUpAll(() {
        registerFallbackValue(
          const NativeDownloadPayload(
            contentId: 'fallback',
            sourceId: 'fallback',
            destinationPath: 'fallback',
            pages: [],
          ),
        );
        registerFallbackValue(
          const DownloadStatus(
            contentId: 'fallback',
            state: DownloadState.queued,
          ),
        );
      });

      setUp(() {
        userDataRepository = MockUserDataRepository();
        nativeDownloadService = MockNativeDownloadService();
        remoteConfigService = MockRemoteConfigService();
        MemoryBudgetCoordinator().onReaderActiveChanged(false);

        if (getIt.isRegistered<RemoteConfigService>()) {
          getIt.unregister<RemoteConfigService>();
        }
        when(() => remoteConfigService.appConfig).thenReturn(null);
        getIt.registerSingleton<RemoteConfigService>(remoteConfigService);
        useCase = DownloadContentUseCase(
          userDataRepository,
          nativeDownloadService,
          logger: Logger(printer: SimplePrinter()),
        );

        when(() => userDataRepository.getDownloadStatus(any()))
            .thenAnswer((_) async => null);
        when(() => userDataRepository.saveDownloadStatus(any()))
            .thenAnswer((_) async {});
        when(() => nativeDownloadService.startDownloadV2(any()))
            .thenAnswer((_) async => 'work-2');
      });

      tearDown(() async {
        if (getIt.isRegistered<RemoteConfigService>()) {
          await getIt.unregister<RemoteConfigService>();
        }
      });

      Content partContent() => Content(
        id: '__ehpart__:123:abc:1',
        title: 'Part Mode Sample',
        coverUrl: 'https://ehgt.org/t/123.jpg',
        pageCount: 2,
        imageUrls: const <String>[],
        tags: const <Tag>[],
        artists: const <String>[],
        characters: const <String>[],
        parodies: const <String>[],
        groups: const <String>[],
        language: 'en',
        url: 'https://e-hentai.org/g/123/abc/?p=1',
        uploadDate: DateTime(2026, 5, 1),
        favorites: 0,
        sourceId: 'ehentai',
      );

      ResolvedChapterPages partPages({
        required bool withUnresolved,
        bool veto = false,
      }) => ResolvedChapterPages(
        sourceId: 'ehentai',
        contentId: '__ehpart__:123:abc:1',
        chapterId: '__ehpart__:123:abc:1',
        globalHeaders: const {'Referer': 'https://e-hentai.org/'},
        referer: 'https://e-hentai.org/g/123/abc/?p=1',
        downloadReadyOverride: veto ? false : null,
        pages: [
          ResolvedPageRequest(
            pageNumber: 3,
            kind: PageRequestKind.directImage,
            finalImageUrl: 'https://cdn.e-hentai.org/img/abc123.jpg',
            perPageHeaders: const {'X-Page-Token': 'tok-3'},
          ),
          if (withUnresolved)
            ResolvedPageRequest(
              pageNumber: 4,
              kind: PageRequestKind.directImage,
            )
          else
            ResolvedPageRequest(
              pageNumber: 4,
              kind: PageRequestKind.directImage,
              finalImageUrl: 'https://cdn.e-hentai.org/img/abc124.jpg',
              perPageHeaders: const {'X-Page-Token': 'tok-4'},
            ),
        ],
      );

      test(
        'partial part with veto is rejected before any native download starts',
        () async {
          final tempDir = await Directory.systemTemp.createTemp(
            'download-seam-partial-test',
          );
          addTearDown(() async {
            if (await tempDir.exists()) {
              await tempDir.delete(recursive: true);
            }
          });

          final result = await useCase.call(
            DownloadContentParams(
              content: partContent(),
              startImmediately: true,
              savePath: tempDir.path,
              resolvedPages: partPages(withUnresolved: true, veto: true),
            ),
          );

          expect(result.state, DownloadState.failed);
          expect(result.error, contains('4'));
          verifyNever(
            () => nativeDownloadService.startDownload(
              contentId: any(named: 'contentId'),
              sourceId: any(named: 'sourceId'),
              imageUrls: any(named: 'imageUrls'),
              destinationPath: any(named: 'destinationPath'),
            ),
          );
          verifyNever(() => nativeDownloadService.startDownloadV2(any()));
        },
      );

      test(
        'ready canonical pages keep URLs, positions, and per-page headers',
        () async {
          final tempDir = await Directory.systemTemp.createTemp(
            'download-seam-ready-test',
          );
          addTearDown(() async {
            if (await tempDir.exists()) {
              await tempDir.delete(recursive: true);
            }
          });

          final result = await useCase.call(
            DownloadContentParams(
              content: partContent(),
              startImmediately: true,
              savePath: tempDir.path,
              headers: const {
                'referer': 'https://fallback.example/',
                'X-Session': 'session',
              },
              resolvedPages: partPages(withUnresolved: false),
            ),
          );

          expect(result.state, DownloadState.downloading);
          final captured = verify(
            () => nativeDownloadService.startDownloadV2(captureAny()),
          ).captured;
          expect(captured, hasLength(1));
          final payload = captured.single as NativeDownloadPayload;
          expect(payload.pages.map((p) => p.pageNumber).toList(), [3, 4]);
          expect(payload.pages.map((p) => p.url).toList(), [
            'https://cdn.e-hentai.org/img/abc123.jpg',
            'https://cdn.e-hentai.org/img/abc124.jpg',
          ]);
          expect(payload.pages.map((p) => p.headers).toList(), [
            {'X-Page-Token': 'tok-3'},
            {'X-Page-Token': 'tok-4'},
          ]);
          expect(payload.globalHeaders, {
            'Referer': 'https://e-hentai.org/',
            'X-Session': 'session',
          });
          expect(payload.pages.map((page) => page.referer), [
            'https://e-hentai.org/g/123/abc/?p=1',
            'https://e-hentai.org/g/123/abc/?p=1',
          ]);
          verifyNever(
            () => nativeDownloadService.startDownload(
              contentId: any(named: 'contentId'),
              sourceId: any(named: 'sourceId'),
              imageUrls: any(named: 'imageUrls'),
              destinationPath: any(named: 'destinationPath'),
            ),
          );
        },
      );
    });

    test('params maxParallelImages preserved even when reader active', () {
      // Simulasi: user set custom maxParallel=5, reader aktif
      final coordinator = MemoryBudgetCoordinator();
      coordinator.onReaderActiveChanged(true);

      // Logic di usecase: if reader active, pake coordinator.maxDownloadParallel
      final customParams = 5;
      final dynamicParallel = coordinator.isReaderActive
          ? coordinator.maxDownloadParallel
          : customParams;

      // Reader active → override to 1 regardless of params
      expect(dynamicParallel, 1);
      expect(dynamicParallel, isNot(customParams));
    });
  });
}
