import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/reader_position.dart';
import 'package:nhasixapp/domain/entities/reader_settings_entity.dart';
import 'package:nhasixapp/domain/repositories/reader_repository.dart';
import 'package:nhasixapp/domain/repositories/reader_settings_repository.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/content/get_content_detail_usecase.dart';
import 'package:nhasixapp/domain/usecases/history/add_to_history_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/clear_all_reader_positions_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/get_reader_position_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/get_reader_settings_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_reader_position_usecase.dart';
import 'package:nhasixapp/domain/usecases/reader/save_reader_settings_usecase.dart';
import 'package:nhasixapp/presentation/cubits/network/network_cubit.dart';
import 'package:nhasixapp/presentation/cubits/reader/reader_cubit.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(_FakeGetContentDetailParams());
    registerFallbackValue(_FakeGetChapterImagesParams());
    registerFallbackValue(_FakeAddToHistoryParams());
    registerFallbackValue(_FakeReaderPosition());
  });

  test('ReaderCubit._appendEhentaiChunk preserves per-chunk headers/referer, duplicate URLs, diagnostics, and readiness veto', () async {
    final getContentDetailUseCase = _MockGetContentDetailUseCase();
    final getChapterImagesUseCase = _MockGetChapterImagesUseCase();
    final networkCubit = _MockNetworkCubit();
    final remoteConfigService = _MockRemoteConfigService();
    final readerSettingsEntityRepository =
        _MockReaderSettingsEntityRepository();
    final readerRepository = _MockReaderRepository();
    final offlineContentManager = _MockOfflineContentManager();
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
    when(() => remoteConfigService.getRawConfig('ehentai')).thenReturn(null);

    const galleryId = '123456/tokenabc';
    const chunk2Id = '__ehchunk__:123456:tokenabc:1';
    const sharedUrl = 'https://cdn.e-hentai.org/img/shared.jpg';

    final initialContent = Content(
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
      pageCount: 2,
      imageUrls: const [sharedUrl, 'https://cdn.e-hentai.org/img/p2.jpg'],
      uploadDate: DateTime.parse('2026-12-05T00:00:00Z'),
    );
    when(() => getContentDetailUseCase(any()))
        .thenAnswer((_) async => initialContent);

    final chunk1Data = ChapterData(
      images: const [sharedUrl, 'https://cdn.e-hentai.org/img/p2.jpg'],
      nextChapterId: chunk2Id,
      nextChapterTitle: 'Chunk 2',
      resolvedPages: ResolvedChapterPages(
        sourceId: 'ehentai',
        contentId: galleryId,
        chapterId: galleryId,
        globalHeaders: const {
          'Referer': 'https://e-hentai.org/',
          'X-Chunk0': 'c0',
        },
        referer: 'https://e-hentai.org/g/123456/tokenabc/?p=0',
        nextChapterId: chunk2Id,
        nextChapterTitle: 'Chunk 2',
        downloadReadyOverride: true,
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
    );

    final chunk2Data = ChapterData(
      images: const [sharedUrl, 'https://cdn.e-hentai.org/img/p4.jpg'],
      resolvedPages: ResolvedChapterPages(
        sourceId: 'ehentai',
        contentId: chunk2Id,
        chapterId: chunk2Id,
        globalHeaders: const {
          'Referer': 'https://chunk2.e-hentai.org/',
          'X-Chunk1': 'c1',
        },
        referer: 'https://e-hentai.org/g/123456/tokenabc/?p=1',
        downloadReadyOverride: false,
        diagnostics: const [
          ValidationDiagnostic(
            severity: DiagnosticSeverity.warning,
            feature: FeatureKind.reader,
            code: 'CHUNK2_PARTIAL',
            message: 'chunk 2 partial veto',
          ),
        ],
        pages: [
          ResolvedPageRequest(
            pageNumber: 3,
            kind: PageRequestKind.directImage,
            finalImageUrl: sharedUrl,
            perPageHeaders: const {'X-Page': '3'},
          ),
          ResolvedPageRequest(
            pageNumber: 4,
            kind: PageRequestKind.directImage,
            finalImageUrl: 'https://cdn.e-hentai.org/img/p4.jpg',
          ),
        ],
      ),
    );

    when(() => getChapterImagesUseCase(any())).thenAnswer((inv) async {
      final params = inv.positionalArguments.single as GetChapterImagesParams;
      if (params.chapterId.value == chunk2Id) {
        return chunk2Data;
      }
      return chunk1Data;
    });

    final cubit = ReaderCubit(
      getContentDetailUseCase: getContentDetailUseCase,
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
      remoteConfigService: remoteConfigService,
      logger: Logger(level: Level.warning),
    );

    await cubit.loadContent(
      galleryId,
      preloadedContent: initialContent,
      chapterData: chunk1Data,
    );
    expect(cubit.state.status, ReaderStatus.loaded);
    expect(cubit.state.chapterData?.nextChapterId, chunk2Id);

    await cubit.loadNextChapter();

    expect(cubit.state.content!.imageUrls, [
      sharedUrl,
      'https://cdn.e-hentai.org/img/p2.jpg',
      sharedUrl,
      'https://cdn.e-hentai.org/img/p4.jpg',
    ]);

    final resolved = cubit.state.chapterData!.resolvedPages!;
    expect(resolved.pages.map((p) => p.pageNumber).toList(), [1, 2, 3, 4]);
    expect(resolved.downloadReadyOverride, isFalse);
    expect(resolved.isDownloadReady, isFalse);
    expect(resolved.diagnostics.map((d) => d.code).toList(), [
      'CHUNK2_PARTIAL',
    ]);

    final page0 = resolved.mergedPage(0);
    expect(page0.perPageHeaders['Referer'], 'https://e-hentai.org/');
    expect(page0.perPageHeaders['X-Chunk0'], 'c0');
    expect(page0.referer, 'https://e-hentai.org/g/123456/tokenabc/?p=0');

    final page2 = resolved.mergedPage(2);
    expect(page2.perPageHeaders['Referer'], 'https://chunk2.e-hentai.org/');
    expect(page2.perPageHeaders['X-Chunk1'], 'c1');
    expect(page2.perPageHeaders['X-Page'], '3');
    expect(page2.referer, 'https://e-hentai.org/g/123456/tokenabc/?p=1');
  });
}
