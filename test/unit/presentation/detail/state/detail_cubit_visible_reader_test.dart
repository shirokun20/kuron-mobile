// MangaGo-style visible reading: chapters served by a config-declared
// webviewDom source ([WebViewDomReaderSource]) open the exact chapter page
// in the ordinary visible WebView and return silently — never a fetch job,
// never a native reader route, never a snackbar. Only a genuine launch
// failure surfaces. Plain-source fetches keep their behavior, except a
// Back cancel / superseded fetch now also stays silent.
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_special/kuron_special.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/models/image_metadata.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/value_objects/value_objects.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/favorites/favorites_usecases.dart';
import 'package:nhasixapp/domain/usecases/history/watch_progress_usecases.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';

class _MockGetContentDetailUseCase extends Mock
    implements GetContentDetailUseCase {}

class _MockGetRelatedContentUseCase extends Mock
    implements GetRelatedContentUseCase {}

class _MockGetContentChaptersUseCase extends Mock
    implements GetContentChaptersUseCase {}

class _MockAddToFavoritesUseCase extends Mock
    implements AddToFavoritesUseCase {}

class _MockRemoveFromFavoritesUseCase extends Mock
    implements RemoveFromFavoritesUseCase {}

class _MockUserDataRepository extends Mock implements UserDataRepository {}

class _MockImageMetadataService extends Mock implements ImageMetadataService {}

class _MockOfflineContentManager extends Mock
    implements OfflineContentManager {}

class _MockContentSource extends Mock implements ContentSource {}

class _MockGetWatchEpisodesUseCase extends Mock
    implements GetWatchEpisodesUseCase {}

class _MockWebViewDomReader extends Mock implements WebViewDomReaderSource {}

void main() {
  setUpAll(() {
    registerFallbackValue(
      GetContentDetailParams.fromString('fallback', sourceId: 'fallback'),
    );
    registerFallbackValue(
      GetContentChaptersParams(
        contentId: ContentId.fromString('fallback'),
        sourceId: 'fallback',
      ),
    );
    registerFallbackValue(
      GetRelatedContentParams(
        contentId: ContentId.fromString('fallback'),
        sourceId: 'fallback',
      ),
    );
    registerFallbackValue(
      const GetWatchEpisodesParams(sourceId: 'fallback', contentId: 'fallback'),
    );
  });

  const baseUrl = 'https://www.mangago.me';
  // Split chapter id: exact string preserved end to end, never parsed.
  const chapterId = '/read-manga/solo-leveling/ch-25.5';

  Content series({required String sourceId}) {
    return Content(
      id: 'series',
      sourceId: sourceId,
      title: 'Series',
      coverUrl: '',
      tags: const [],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: 'en',
      pageCount: 0,
      imageUrls: const [],
      uploadDate: DateTime(2026),
    );
  }

  const chapter = Chapter(id: chapterId, title: 'Ch.25.5', url: chapterId);

  late _MockGetContentDetailUseCase getContentDetailUseCase;
  late _MockGetRelatedContentUseCase getRelatedContentUseCase;
  late _MockGetContentChaptersUseCase getContentChaptersUseCase;
  late _MockImageMetadataService imageMetadataService;
  late _MockGetWatchEpisodesUseCase getWatchEpisodesUseCase;
  late _MockOfflineContentManager offlineContentManager;
  late _MockUserDataRepository userDataRepository;
  late ContentSourceRegistry registry;
  late _MockContentSource inner;
  late Map<String, dynamic>? launcherResult;
  late Object? launcherError;
  late Map<String, dynamic>? launcherArgs;
  late int innerFetchCalls;

  DetailCubit buildCubit() {
    return DetailCubit(
      getContentDetailUseCase: getContentDetailUseCase,
      getRelatedContentUseCase: getRelatedContentUseCase,
      getContentChaptersUseCase: getContentChaptersUseCase,
      addToFavoritesUseCase: _MockAddToFavoritesUseCase(),
      removeFromFavoritesUseCase: _MockRemoveFromFavoritesUseCase(),
      userDataRepository: userDataRepository,
      imageMetadataService: imageMetadataService,
      contentSourceRegistry: registry,
      offlineContentManager: offlineContentManager,
      getWatchEpisodesUseCase: getWatchEpisodesUseCase,
      logger: Logger(level: Level.off),
      visibleReaderLauncher:
          ({
            required String url,
            required bool readerSession,
            List<String>? hideSelectors,
          }) async {
            launcherArgs = {
              'url': url,
              'readerSession': readerSession,
              'hideSelectors': hideSelectors,
            };
            if (launcherError != null) throw launcherError!;
            return launcherResult;
          },
    );
  }

  setUp(() {
    getContentDetailUseCase = _MockGetContentDetailUseCase();
    getRelatedContentUseCase = _MockGetRelatedContentUseCase();
    getContentChaptersUseCase = _MockGetContentChaptersUseCase();
    imageMetadataService = _MockImageMetadataService();
    getWatchEpisodesUseCase = _MockGetWatchEpisodesUseCase();
    offlineContentManager = _MockOfflineContentManager();
    userDataRepository = _MockUserDataRepository();
    registry = ContentSourceRegistry();
    launcherResult = const {'success': false, 'cancelled': true};
    launcherError = null;
    launcherArgs = null;
    innerFetchCalls = 0;

    inner = _MockContentSource();
    when(() => inner.id).thenReturn('mangago');
    when(() => inner.displayName).thenReturn('MangaGo');
    when(() => inner.getChapterImages(any())).thenAnswer((_) async {
      innerFetchCalls++;
      return const ChapterData(images: ['https://cdn.example/1.jpg']);
    });

    when(
      () => userDataRepository.isFavorite(
        any(),
        sourceId: any(named: 'sourceId'),
      ),
    ).thenAnswer((_) async => false);
    when(() => userDataRepository.getAllChapterHistory(any()))
        .thenAnswer((_) async => const <History>[]);
    when(() => offlineContentManager.isContentAvailableOffline(any()))
        .thenAnswer((_) async => false);
    when(
      () => imageMetadataService.generateMetadataBatch(
        contentId: any(named: 'contentId'),
        imageUrls: any(named: 'imageUrls'),
      ),
    ).thenAnswer((_) async => const <ImageMetadata>[]);
    when(() => getContentChaptersUseCase(any()))
        .thenAnswer((_) async => const <Chapter>[]);
    when(() => getRelatedContentUseCase(any()))
        .thenAnswer((_) async => const <Content>[]);
    when(() => getWatchEpisodesUseCase(any()))
        .thenAnswer((_) async => const <WatchProgress>[]);
  });

  Future<DetailCubit> openDetail({
    required ContentSource source,
    required String sourceId,
  }) async {
    registry.register(source);
    final cubit = buildCubit();
    when(() => getContentDetailUseCase(any()))
        .thenAnswer((_) async => series(sourceId: sourceId));
    // Re-wire with the stubbed detail usecase (buildCubit uses a fresh
    // mock): drive load through a cubit that shares the same doubles.
    await cubit.loadContentDetail('series', sourceId: sourceId);
    return cubit;
  }

  test('Back close of the visible reader returns silently with the exact split-id URL', () async {
    final decorated = WebViewDomReaderSource(
      inner: inner,
      extractor: WebViewChapterExtractor(),
      baseUrl: baseUrl,
      visibleOnly: true,
      imageSelectors: const ["img[id^='page']"],
      imageAttributes: const ['src'],
      logger: Logger(level: Level.off),
    );
    final cubit = await openDetail(source: decorated, sourceId: 'mangago');
    expect(cubit.state, isA<DetailLoaded>());

    final states = <DetailState>[];
    final sub = cubit.stream.listen(states.add);
    await cubit.openChapter(chapter);
    // Settle the broadcast stream so an absence claim cannot pass on a
    // delayed delivery; bounded single delay, test-only.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await sub.cancel();

    expect(launcherArgs?['url'], '$baseUrl$chapterId');
    expect(launcherArgs?['readerSession'], isTrue);
    expect(innerFetchCalls, 0, reason: 'no fetch job for visible reading');
    expect(
      states.any((s) => s is DetailReaderReady),
      isFalse,
      reason: 'no native reader route',
    );
    expect(
      states.any((s) => s is DetailActionFailure),
      isFalse,
      reason: 'Back close is silent',
    );
    expect(cubit.state, isA<DetailLoaded>());
    await cubit.close();
  });

  test('success close is also a silent no-op', () async {
    launcherResult = const {
      'success': true,
      'currentUrl': '$baseUrl$chapterId',
    };
    final decorated = WebViewDomReaderSource(
      inner: inner,
      extractor: WebViewChapterExtractor(),
      baseUrl: baseUrl,
      visibleOnly: true,
      imageSelectors: const ["img[id^='page']"],
      imageAttributes: const ['src'],
      logger: Logger(level: Level.off),
    );
    final cubit = await openDetail(source: decorated, sourceId: 'mangago');

    final states = <DetailState>[];
    final sub = cubit.stream.listen(states.add);
    await cubit.openChapter(chapter);
    // Settle the broadcast stream so an absence claim cannot pass on a
    // delayed delivery; bounded single delay, test-only.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await sub.cancel();

    expect(states.any((s) => s is DetailReaderReady), isFalse);
    expect(states.any((s) => s is DetailActionFailure), isFalse);
    expect(cubit.state, isA<DetailLoaded>());
    await cubit.close();
  });

  test('launcher failure surfaces distinctly', () async {
    launcherError = Exception('no native bridge');
    final decorated = WebViewDomReaderSource(
      inner: inner,
      extractor: WebViewChapterExtractor(),
      baseUrl: baseUrl,
      visibleOnly: true,
      imageSelectors: const ["img[id^='page']"],
      imageAttributes: const ['src'],
      logger: Logger(level: Level.off),
    );
    final cubit = await openDetail(source: decorated, sourceId: 'mangago');

    final expectFailure = expectLater(
      cubit.stream,
      emitsThrough(isA<DetailActionFailure>()),
    );
    await cubit.openChapter(chapter);
    await expectFailure;

    expect(
      cubit.state,
      isA<DetailLoaded>(),
      reason: 'clean state restored for the next tap',
    );
    await cubit.close();
  });

  test('fetch cancel stays silent for ordinary sources', () async {
    final plain = _MockContentSource();
    when(() => plain.id).thenReturn('plain');
    when(() => plain.displayName).thenReturn('Plain');
    when(() => plain.getChapterImages(any())).thenThrow(
      DioException.requestCancelled(
        requestOptions: RequestOptions(path: 'https://x/y'),
        reason: 'superseded',
      ),
    );
    final cubit = await openDetail(source: plain, sourceId: 'plain');

    final states = <DetailState>[];
    final sub = cubit.stream.listen(states.add);
    await cubit.openChapter(chapter);
    // Settle the broadcast stream so an absence claim cannot pass on a
    // delayed delivery; bounded single delay, test-only.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await sub.cancel();

    expect(states.any((s) => s is DetailActionFailure), isFalse);
    expect(cubit.state, isA<DetailLoaded>());
    await cubit.close();
  });

  test('fetch error still surfaces for ordinary sources', () async {
    final plain = _MockContentSource();
    when(() => plain.id).thenReturn('plain');
    when(() => plain.displayName).thenReturn('Plain');
    when(() => plain.getChapterImages(any())).thenThrow(Exception('boom'));
    final cubit = await openDetail(source: plain, sourceId: 'plain');

    final expectFailure = expectLater(
      cubit.stream,
      emitsThrough(isA<DetailActionFailure>()),
    );
    await cubit.openChapter(chapter);
    await expectFailure;
    await cubit.close();
  });

  test(
    'legacy webviewDom without opt-in keeps the original fetch path',
    () async {
      // Komikcast-shaped legacy config: webviewDom mode but no
      // `visibleOnly` flag. Identical source type, no opt-in → the
      // chapter is fetched and opened in the native reader as before.
      final legacy = _MockWebViewDomReader();
      when(() => legacy.id).thenReturn('komikcast');
      when(() => legacy.displayName).thenReturn('Komikcast');
      when(() => legacy.visibleOnly).thenReturn(false);
      when(() => legacy.getChapterImages(any())).thenAnswer((_) async {
        innerFetchCalls++;
        return const ChapterData(images: ['https://cdn.example/k/12/1.jpg']);
      });
      const legacyChapter = Chapter(
        id: '/komik/one-piece/chapter-12',
        title: 'Chapter 12',
        url: '/komik/one-piece/chapter-12',
      );
      final cubit = await openDetail(source: legacy, sourceId: 'komikcast');

      final expectReady = expectLater(
        cubit.stream,
        emitsThrough(isA<DetailReaderReady>()),
      );
      await cubit.openChapter(legacyChapter);
      await expectReady;

      expect(launcherArgs, isNull, reason: 'no WebView launched');
      expect(innerFetchCalls, 1, reason: 'original fetch job runs');
      expect(cubit.state, isA<DetailReaderReady>());
      await cubit.close();
    },
  );

  test('opt-in forwards validated hide selectors to the launcher', () async {
    final decorated = WebViewDomReaderSource(
      inner: inner,
      extractor: WebViewChapterExtractor(),
      baseUrl: baseUrl,
      visibleOnly: true,
      contentFilter: ReaderContentFilter.parse(const {
        'hideSelectors': ['.chapter_top_adv', 'ins.pubadx-slot'],
      }),
      imageSelectors: const ["img[id^='page']"],
      imageAttributes: const ['src'],
      logger: Logger(level: Level.off),
    );
    final cubit = await openDetail(source: decorated, sourceId: 'mangago');

    final states = <DetailState>[];
    final sub = cubit.stream.listen(states.add);
    await cubit.openChapter(chapter);
    // Settle the broadcast stream so an absence claim cannot pass on a
    // delayed delivery; bounded single delay, test-only.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await sub.cancel();

    expect(launcherArgs?['hideSelectors'], [
      '.chapter_top_adv',
      'ins.pubadx-slot',
    ]);
    expect(states.any((s) => s is DetailActionFailure), isFalse);
    expect(states.any((s) => s is DetailReaderReady), isFalse);
    expect(cubit.state, isA<DetailLoaded>());
    await cubit.close();
  });

  test('offline copy keeps the native route', () async {
    when(() => offlineContentManager.isContentAvailableOffline(any()))
        .thenAnswer((_) async => true);
    when(() => offlineContentManager.getOfflineImageUrls(any()))
        .thenAnswer((_) async => ['https://cdn.example/1.jpg']);
    final decorated = WebViewDomReaderSource(
      inner: inner,
      extractor: WebViewChapterExtractor(),
      baseUrl: baseUrl,
      visibleOnly: true,
      imageSelectors: const ["img[id^='page']"],
      imageAttributes: const ['src'],
      logger: Logger(level: Level.off),
    );
    final cubit = await openDetail(source: decorated, sourceId: 'mangago');

    final expectReady = expectLater(
      cubit.stream,
      emitsThrough(isA<DetailReaderReady>()),
    );
    await cubit.openChapter(chapter);
    await expectReady;

    expect(launcherArgs, isNull, reason: 'no WebView launched offline');
    await cubit.close();
  });

  test(
    'no-chapter visibleOnly direct content opens the chapter-pattern read page',
    () async {
      when(() => inner.id).thenReturn('hentaikun');
      final decorated = WebViewDomReaderSource(
        inner: inner,
        extractor: WebViewChapterExtractor(),
        baseUrl: 'https://hentaikun.com/manga',
        visibleOnly: true,
        chapterUrlPattern: '/{id}/read/',
        imageSelectors: const ['.image-show img'],
        imageAttributes: const ['src'],
        logger: Logger(level: Level.off),
      );
      final cubit = await openDetail(source: decorated, sourceId: 'hentaikun');
      final direct = series(sourceId: 'hentaikun').copyWith(
        id: 'my-slug-18117',
        imageUrls: const ['https://cdn.example.com/thumb.jpg'],
      );

      final handled = await cubit.tryOpenVisibleReaderForDirectContent(direct);

      expect(handled, isTrue);
      expect(
        launcherArgs?['url'],
        'https://hentaikun.com/manga/my-slug-18117/read/',
      );
      expect(launcherArgs?['readerSession'], isTrue);
      expect(innerFetchCalls, 0, reason: 'no fetch job for visible reading');
      expect(cubit.state, isNot(isA<DetailReaderReady>()));
      await cubit.close();
    },
  );

  test(
    'no-chapter visibleOnly keeps native route for downloaded local files',
    () async {
      when(() => inner.id).thenReturn('hentaikun');
      when(() => offlineContentManager.isContentAvailableOffline(any()))
          .thenAnswer((_) async => true);
      when(() => offlineContentManager.getOfflineImageUrls(any()))
          .thenAnswer((_) async => ['/data/local/1.jpg']);
      final decorated = WebViewDomReaderSource(
        inner: inner,
        extractor: WebViewChapterExtractor(),
        baseUrl: 'https://hentaikun.com/manga',
        visibleOnly: true,
        chapterUrlPattern: '/{id}/read/',
        imageSelectors: const ['.image-show img'],
        imageAttributes: const ['src'],
        logger: Logger(level: Level.off),
      );
      final cubit = await openDetail(source: decorated, sourceId: 'hentaikun');
      final direct = series(sourceId: 'hentaikun')
          .copyWith(id: 'my-slug-18117');

      final handled = await cubit.tryOpenVisibleReaderForDirectContent(direct);

      expect(handled, isFalse, reason: 'caller falls through to native');
      expect(launcherArgs, isNull, reason: 'no WebView launched offline');
      await cubit.close();
    },
  );

  test(
    'no-chapter plain source is not handled by the visible helper',
    () async {
      final plain = _MockContentSource();
      when(() => plain.id).thenReturn('plain');
      when(() => plain.displayName).thenReturn('Plain');
      final cubit = await openDetail(source: plain, sourceId: 'plain');

      final handled = await cubit.tryOpenVisibleReaderForDirectContent(
        series(sourceId: 'plain'),
      );

      expect(handled, isFalse);
      expect(launcherArgs, isNull);
      await cubit.close();
    },
  );

  test('visibleOnly wins over fresh reusable chapter images', () async {
    final decorated = WebViewDomReaderSource(
      inner: inner,
      extractor: WebViewChapterExtractor(),
      baseUrl: baseUrl,
      visibleOnly: true,
      imageSelectors: const ["img[id^='page']"],
      imageAttributes: const ['src'],
      logger: Logger(level: Level.off),
    );
    final cubit = await openDetail(source: decorated, sourceId: 'mangago');

    final states = <DetailState>[];
    final sub = cubit.stream.listen(states.add);
    await cubit.openChapter(
      chapter,
      resolvedData: const ChapterData(
        images: ['https://cdn.example/stale.jpg'],
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await sub.cancel();

    expect(launcherArgs?['url'], '$baseUrl$chapterId');
    expect(innerFetchCalls, 0);
    expect(
      states.any((s) => s is DetailReaderReady),
      isFalse,
      reason: 'visible route, never the native reader',
    );
    await cubit.close();
  });
}
