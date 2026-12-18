// WebView interactive Back-cancel: the typed Dio cancel raised by the
// webviewDom fallback (native `cancelled`, reason webview_dom_user_cancelled)
// returns quietly — no error status, no generic toast — and an already
// loaded chapter is preserved.
import 'dart:async';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/reader_settings_entity.dart';
import 'package:nhasixapp/domain/entities/reader_position.dart';
import 'package:nhasixapp/domain/repositories/reader_repository.dart';
import 'package:nhasixapp/domain/repositories/reader_settings_repository.dart';
import 'package:nhasixapp/domain/usecases/reader/get_reader_settings_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_reader_settings_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_reader_position_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/clear_all_reader_positions_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/get_reader_position_usecase.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/content/get_content_detail_usecase.dart';
import 'package:nhasixapp/domain/usecases/base_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/add_to_history_usecase.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/reader/state/reader_cubit.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';

class _MockGetContentDetailUseCase extends Mock
    implements GetContentDetailUseCase {}

class _MockGetChapterImagesUseCase extends Mock
    implements GetChapterImagesUseCase {}

class _MockAddToHistoryUseCase extends Mock implements AddToHistoryUseCase {}

class _MockGetReaderSettingsUseCase extends Mock
    implements GetReaderSettingsUseCase {}

class _MockSaveReaderSettingsUseCase extends Mock
    implements SaveReaderSettingsUseCase {}

class _MockSaveReaderPositionUseCase extends Mock
    implements SaveReaderPositionUseCase {}

class _MockClearAllReaderPositionsUseCase extends Mock
    implements ClearAllReaderPositionsUseCase {}

class _MockGetReaderPositionUseCase extends Mock
    implements GetReaderPositionUseCase {}

class _MockReaderSettingsEntityRepository extends Mock
    implements ReaderSettingsEntityRepository {}

class _MockReaderRepository extends Mock implements ReaderRepository {}

class _MockOfflineContentManager extends Mock
    implements OfflineContentManager {}

class _MockNetworkCubit extends Mock implements NetworkCubit {}

class _MockImageMetadataService extends Mock implements ImageMetadataService {}

class _MockContentSourceRegistry extends Mock
    implements ContentSourceRegistry {}

class _MockPersistCookieJar extends Mock implements PersistCookieJar {}

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _FakeGetContentDetailParams extends Fake
    implements GetContentDetailParams {}

class _FakeGetChapterImagesParams extends Fake
    implements GetChapterImagesParams {}

class _FakeAddToHistoryParams extends Fake implements AddToHistoryParams {}

class _FakeReaderPosition extends Fake implements ReaderPosition {}

class _FakeWakelockPlatform extends WakelockPlusPlatformInterface {
  @override
  Future<bool> get enabled async => true;

  @override
  Future<void> toggle({required bool enable}) async {}
}

// What the Cubit actually receives in prod: the repository converts the
// decorator's typed Dio cancel into an [OperationCancelledException] that
// preserves the reason.
OperationCancelledException _userCancel() =>
    OperationCancelledException('webview_dom_user_cancelled');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    WakelockPlusPlatformInterface.instance = _FakeWakelockPlatform();
    registerFallbackValue(_FakeGetContentDetailParams());
    registerFallbackValue(_FakeGetChapterImagesParams());
    registerFallbackValue(_FakeAddToHistoryParams());
    registerFallbackValue(_FakeReaderPosition());
  });

  Content buildShell({required String id}) {
    return Content(
      id: id,
      sourceId: 'mangago',
      title: 'Sample',
      coverUrl: 'https://cover.example/$id.webp',
      tags: const [],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: 'english',
      pageCount: 0,
      imageUrls: const [],
      uploadDate: DateTime.parse('2026-06-28T00:00:00Z'),
    );
  }

  ReaderCubit buildCubit({
    required GetChapterImagesUseCase getChapterImagesUseCase,
  }) {
    final networkCubit = _MockNetworkCubit();
    final offlineContentManager = _MockOfflineContentManager();
    final readerSettingsEntityRepository =
        _MockReaderSettingsEntityRepository();
    final readerRepository = _MockReaderRepository();
    final addToHistoryUseCase = _MockAddToHistoryUseCase();

    when(() => networkCubit.isConnected).thenReturn(true);
    when(() => offlineContentManager.isContentAvailableOffline(any()))
        .thenAnswer((_) async => false);
    when(() => readerSettingsEntityRepository.getReaderSettingsEntity())
        .thenAnswer((_) async => const ReaderSettingsEntity());
    when(() => readerRepository.getReaderPosition(any()))
        .thenAnswer((_) async => null);
    when(() => readerRepository.saveReaderPosition(any()))
        .thenAnswer((_) async {});
    when(() => addToHistoryUseCase(any())).thenAnswer((_) async {});

    return ReaderCubit(
      getContentDetailUseCase: _MockGetContentDetailUseCase(),
      getChapterImagesUseCase: getChapterImagesUseCase,
      addToHistoryUseCase: addToHistoryUseCase,
      getReaderSettingsUseCase: _MockGetReaderSettingsUseCase(),
      saveReaderSettingsUseCase: _MockSaveReaderSettingsUseCase(),
      saveReaderPositionUseCase: _MockSaveReaderPositionUseCase(),
      clearAllReaderPositionsUseCase: _MockClearAllReaderPositionsUseCase(),
      getReaderPositionUseCase: _MockGetReaderPositionUseCase(),
      readerSettingsEntityRepository: readerSettingsEntityRepository,
      readerRepository: readerRepository,
      offlineContentManager: offlineContentManager,
      networkCubit: networkCubit,
      imageMetadataService: _MockImageMetadataService(),
      httpClient: Dio(),
      contentSourceRegistry: _MockContentSourceRegistry(),
      ehentaiCookieJar: _MockPersistCookieJar(),
      remoteConfigService: _MockRemoteConfigService(),
      logger: Logger(level: Level.off),
    );
  }

  test(
    'superseded fetch without the webview reason keeps the error path',
    () async {
      final getChapterImagesUseCase = _MockGetChapterImagesUseCase();
      when(() => getChapterImagesUseCase(any()))
          .thenThrow(const OperationCancelledException());
      final cubit = buildCubit(
        getChapterImagesUseCase: getChapterImagesUseCase,
      );

      await cubit.loadContent('c1', preloadedContent: buildShell(id: 'c1'));

      expect(cubit.state.status, ReaderStatus.error);
      expect(cubit.state.message, 'failedLoadContentError');
      await cubit.close();
    },
  );

  test('cancel with no loaded chapter lands on initial, never error', () async {
    final getChapterImagesUseCase = _MockGetChapterImagesUseCase();
    when(() => getChapterImagesUseCase(any())).thenThrow(_userCancel());
    final cubit = buildCubit(getChapterImagesUseCase: getChapterImagesUseCase);

    await cubit.loadContent('c1', preloadedContent: buildShell(id: 'c1'));

    expect(cubit.state.status, ReaderStatus.initial);
    expect(cubit.state.message, 'webview_dom_user_cancelled');
    await cubit.close();
  });

  test('late cancel after a newer load keeps the newer chapter', () async {
    final getChapterImagesUseCase = _MockGetChapterImagesUseCase();
    var calls = 0;
    final firstGate = Completer<ChapterData>();
    when(() => getChapterImagesUseCase(any())).thenAnswer((_) async {
      calls++;
      if (calls == 1) return firstGate.future;
      return const ChapterData(images: ['https://cdn.example/b/001.jpg']);
    });
    final cubit = buildCubit(getChapterImagesUseCase: getChapterImagesUseCase);

    final first = cubit.loadContent(
      'c1',
      preloadedContent: buildShell(id: 'c1'),
    );
    // Bounded wait until the first load parks on its chapter fetch; the
    // newer request must start while the older one is still in flight.
    for (var i = 0; i < 200 && calls == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(calls, 1);

    await cubit.loadContent('c2', preloadedContent: buildShell(id: 'c2'));
    expect(cubit.state.status, ReaderStatus.loaded);
    expect(cubit.state.content?.id, 'c2');

    // The stale first fetch settles (user Back) after the newer chapter
    // already won: it must be dropped, never clobber or pop the reader.
    firstGate.completeError(_userCancel());
    await first;

    expect(cubit.state.status, ReaderStatus.loaded);
    expect(cubit.state.content?.id, 'c2');
    expect(cubit.state.message, isNot('webview_dom_user_cancelled'));
    await cubit.close();
  });

  test('cancel after a loaded chapter restores that chapter', () async {
    final getChapterImagesUseCase = _MockGetChapterImagesUseCase();
    var calls = 0;
    when(() => getChapterImagesUseCase(any())).thenAnswer((_) async {
      calls++;
      if (calls > 1) throw _userCancel();
      return const ChapterData(images: ['https://cdn.example/a/001.jpg']);
    });
    final cubit = buildCubit(getChapterImagesUseCase: getChapterImagesUseCase);

    await cubit.loadContent('c1', preloadedContent: buildShell(id: 'c1'));
    expect(cubit.state.status, ReaderStatus.loaded);
    expect(cubit.state.content?.id, 'c1');

    await cubit.loadContent('c2', preloadedContent: buildShell(id: 'c2'));

    expect(cubit.state.status, ReaderStatus.loaded);
    expect(cubit.state.content?.id, 'c1');
    expect(cubit.state.content?.imageUrls, ['https://cdn.example/a/001.jpg']);
    expect(cubit.state.message, isNot('failedLoadContentError'));
    await cubit.close();
  });
}
