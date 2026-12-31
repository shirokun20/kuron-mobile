import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/config/source_video_profile_resolver.dart';
import 'package:nhasixapp/core/models/image_metadata.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/domain/value_objects/value_objects.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/content/get_chapter_images_usecase.dart';
import 'package:nhasixapp/domain/usecases/favorites/favorites_usecases.dart';
import 'package:nhasixapp/domain/usecases/history/watch_progress_usecases.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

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

class _MockSourceVideoProfileResolver extends Mock
    implements SourceVideoProfileResolver {}

class _MockGetWatchEpisodesUseCase extends Mock
    implements GetWatchEpisodesUseCase {}

class _MockGetChapterImagesUseCase extends Mock
    implements GetChapterImagesUseCase {}

void main() {
  Content content({
    required String sourceId,
    List<Content> relatedContent = const [],
  }) {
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
      relatedContent: relatedContent,
    );
  }

  test('reuses embedded related for mangafire even when list is empty', () {
    expect(shouldReuseEmbeddedRelated(content(sourceId: 'mangafire')), isTrue);
  });

  test('reuses embedded related for other sources only when populated', () {
    expect(shouldReuseEmbeddedRelated(content(sourceId: 'nhentai')), isFalse);
    expect(
      shouldReuseEmbeddedRelated(
        content(
          sourceId: 'nhentai',
          relatedContent: [
            Content(
              id: 'related',
              sourceId: 'nhentai',
              title: 'Related',
              coverUrl: '',
              tags: [],
              artists: [],
              characters: [],
              parodies: [],
              groups: [],
              language: 'en',
              pageCount: 0,
              imageUrls: [],
              uploadDate: DateTime(2026),
            ),
          ],
        ),
      ),
      isTrue,
    );
  });

  group('applyPreloadedContentFallback', () {
    Content detailWith({required String title, required String coverUrl}) =>
        content(sourceId: 'A')
            .copyWith(id: 'series', title: title, coverUrl: coverUrl);

    Content preloadedWith({required String title, required String coverUrl}) =>
        content(sourceId: 'A')
            .copyWith(id: 'series', title: title, coverUrl: coverUrl);

    test('Unknown title and empty cover fall back to the tapped card', () {
      final detail = detailWith(title: 'Unknown', coverUrl: '');
      final preloaded = preloadedWith(
        title: 'Card Title',
        coverUrl: 'https://img.example/card.jpg',
      );

      final merged = applyPreloadedContentFallback(
        detail,
        preloaded: preloaded,
      );

      expect(merged.title, 'Card Title');
      expect(merged.coverUrl, 'https://img.example/card.jpg');
    });

    test('empty and padded/lowercase Unknown titles also fall back', () {
      final preloaded = preloadedWith(
        title: 'Card Title',
        coverUrl: 'https://img.example/card.jpg',
      );

      for (final fetchedTitle in ['', '   ', ' unknown ', 'UNKNOWN']) {
        final merged = applyPreloadedContentFallback(
          detailWith(
            title: fetchedTitle,
            coverUrl: 'https://img.example/d.jpg',
          ),
          preloaded: preloaded,
        );
        expect(
          merged.title,
          'Card Title',
          reason: 'fetched title "$fetchedTitle" must yield to the card',
        );
        expect(merged.coverUrl, 'https://img.example/d.jpg');
      }
    });

    test('real fetched title/cover always win over the card', () {
      final detail = detailWith(
        title: 'Fetched Title',
        coverUrl: 'https://img.example/fetched.jpg',
      );
      final preloaded = preloadedWith(
        title: 'Card Title',
        coverUrl: 'https://img.example/card.jpg',
      );

      final merged = applyPreloadedContentFallback(
        detail,
        preloaded: preloaded,
      );

      expect(identical(merged, detail), isTrue);
      expect(merged.title, 'Fetched Title');
      expect(merged.coverUrl, 'https://img.example/fetched.jpg');
    });

    test('placeholder preloaded title never replaces a fetched title', () {
      final preloaded = preloadedWith(
        title: 'Unknown',
        coverUrl: 'https://img.example/card.jpg',
      );

      final merged = applyPreloadedContentFallback(
        detailWith(title: '', coverUrl: ''),
        preloaded: preloaded,
      );

      expect(merged.title, '');
      expect(merged.coverUrl, 'https://img.example/card.jpg');
    });

    test('same id from a different source leaves detail untouched', () {
      final detail = detailWith(title: 'Unknown', coverUrl: '');
      final otherSource = preloadedWith(
        title: 'Card Title',
        coverUrl: 'https://img.example/card.jpg',
      ).copyWith(sourceId: 'B');

      final merged = applyPreloadedContentFallback(
        detail,
        preloaded: otherSource,
      );

      expect(merged, same(detail));
      expect(merged.title, 'Unknown');
      expect(merged.coverUrl, '');
    });

    test('null preloaded and id mismatch leave detail untouched', () {
      final detail = detailWith(title: 'Unknown', coverUrl: '');

      expect(applyPreloadedContentFallback(detail), same(detail));
      expect(
        applyPreloadedContentFallback(
          detail,
          preloaded: preloadedWith(
            title: 'Other Card',
            coverUrl: 'https://img.example/other.jpg',
          ).copyWith(id: 'other-series'),
        ),
        same(detail),
      );
    });
  });

  test('mergeChaptersById appends only missing chapter ids', () {
    final merged = mergeChaptersById(
      const [
        Chapter(id: 'en-1', title: 'English 1', url: '/en-1', language: 'en'),
      ],
      const [
        Chapter(id: 'en-1', title: 'English 1', url: '/en-1', language: 'en'),
        Chapter(id: 'es-1', title: 'Spanish 1', url: '/es-1', language: 'es'),
      ],
    );

    expect(merged.map((chapter) => chapter.id).toList(), const [
      'en-1',
      'es-1',
    ]);
  });

  // Issue #68: a video chapter resolves to 0 images + N streams. Gating on
  // `images.isEmpty` alone refused to open the reader at all.
  test('stream-only chapter is readable, empty chapter is not', () {
    expect(
      isChapterReadable(images: const [], streamCount: 1),
      isTrue,
      reason: 'video/HLS chapter has no pages but is playable',
    );
    expect(isChapterReadable(images: const [], streamCount: 0), isFalse);
    expect(
      isChapterReadable(
        images: const ['https://cdn.example/1.jpg'],
        streamCount: 0,
      ),
      isTrue,
    );
    expect(
      isChapterReadable(
        images: const ['https://cdn.example/1.jpg'],
        streamCount: 3,
      ),
      isTrue,
      reason: 'mixed chapter keeps both',
    );
  });

  test('mangafire page limit uses 20 for chapters and 30 for volumes', () {
    expect(DetailCubit.resolveMangaFirePageLimitForTesting('Chapter'), 20);
    expect(DetailCubit.resolveMangaFirePageLimitForTesting('Volume'), 30);
  });

  group('DetailCubit source identity and concurrency', () {
    late _MockGetContentDetailUseCase getContentDetailUseCase;
    late _MockGetRelatedContentUseCase getRelatedContentUseCase;
    late _MockGetContentChaptersUseCase getContentChaptersUseCase;
    late _MockAddToFavoritesUseCase addToFavoritesUseCase;
    late _MockRemoveFromFavoritesUseCase removeFromFavoritesUseCase;
    late _MockUserDataRepository userDataRepository;
    late _MockImageMetadataService imageMetadataService;
    late _MockOfflineContentManager offlineContentManager;
    late ContentSourceRegistry registry;
    late _MockContentSource sourceA;
    late _MockContentSource sourceB;
    late DetailCubit cubit;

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
    });

    setUp(() {
      getContentDetailUseCase = _MockGetContentDetailUseCase();
      getRelatedContentUseCase = _MockGetRelatedContentUseCase();
      getContentChaptersUseCase = _MockGetContentChaptersUseCase();
      addToFavoritesUseCase = _MockAddToFavoritesUseCase();
      removeFromFavoritesUseCase = _MockRemoveFromFavoritesUseCase();
      userDataRepository = _MockUserDataRepository();
      imageMetadataService = _MockImageMetadataService();
      offlineContentManager = _MockOfflineContentManager();
      registry = ContentSourceRegistry();
      sourceA = _MockContentSource();
      sourceB = _MockContentSource();

      when(() => sourceA.id).thenReturn('A');
      when(() => sourceA.displayName).thenReturn('Source A');
      when(() => sourceA.getRelated(any())).thenAnswer((_) async => const []);
      when(() => sourceA.getComments(any())).thenAnswer((_) async => const []);

      when(() => sourceB.id).thenReturn('B');
      when(() => sourceB.displayName).thenReturn('Source B');
      when(() => sourceB.getRelated(any())).thenAnswer((_) async => const []);
      when(() => sourceB.getComments(any())).thenAnswer((_) async => const []);

      registry.register(sourceA);
      registry.register(sourceB);
      registry.switchSource('B');

      when(
        () => userDataRepository.isFavorite(
          any(),
          sourceId: any(named: 'sourceId'),
        ),
      ).thenAnswer((_) async => false);
      when(() => userDataRepository.getAllChapterHistory(any()))
          .thenAnswer((_) async => const <History>[]);
      when(
        () => imageMetadataService.generateMetadataBatch(
          contentId: any(named: 'contentId'),
          imageUrls: any(named: 'imageUrls'),
        ),
      ).thenAnswer((_) async => const <ImageMetadata>[]);
      when(() => getContentChaptersUseCase(any()))
          .thenAnswer((_) async => const <Chapter>[]);

      cubit = DetailCubit(
        getContentDetailUseCase: getContentDetailUseCase,
        getRelatedContentUseCase: getRelatedContentUseCase,
        getContentChaptersUseCase: getContentChaptersUseCase,
        addToFavoritesUseCase: addToFavoritesUseCase,
        removeFromFavoritesUseCase: removeFromFavoritesUseCase,
        userDataRepository: userDataRepository,
        imageMetadataService: imageMetadataService,
        contentSourceRegistry: registry,
        offlineContentManager: offlineContentManager,
        logger: Logger(level: Level.off),
      );
    });

    tearDown(() async {
      await cubit.close();
    });

    test('retry and refresh use the original detail source', () async {
      final loadedA = content(sourceId: 'A').copyWith(
        id: '123',
        title: 'Title A',
        chapters: const [Chapter(id: 'ch-1', title: 'Chapter 1', url: '/ch-1')],
      );
      var callCount = 0;
      final capturedParams = <GetContentDetailParams>[];
      when(() => getContentDetailUseCase(any())).thenAnswer((invocation) async {
        final params =
            invocation.positionalArguments.first as GetContentDetailParams;
        capturedParams.add(params);
        callCount++;
        if (callCount == 1) {
          throw Exception('network temporary failure');
        }
        return loadedA;
      });

      await cubit.loadContentDetail('123', sourceId: 'A');
      expect(cubit.state, isA<DetailError>());
      expect((cubit.state as DetailError).canRetry, isTrue);

      registry.switchSource('B');
      await cubit.retryLoading();
      expect(cubit.state, isA<DetailLoaded>());

      await cubit.refreshContent();
      expect(cubit.state, isA<DetailLoaded>());

      expect(capturedParams, hasLength(3));
      for (final params in capturedParams) {
        expect(params.contentId.value, '123');
        expect(params.sourceId, 'A');
      }
    });

    test(
      'concurrent loadContentDetail does not overwrite newer Detail state',
      () async {
        final slowCompleter = Completer<Content>();
        final newerContent = content(sourceId: 'B').copyWith(
          id: '123',
          title: 'Newer B Title',
          chapters: const [
            Chapter(id: 'b-1', title: 'B Chapter 1', url: '/b-1'),
          ],
        );
        final staleContent = content(sourceId: 'A').copyWith(
          id: '123',
          title: 'Stale A Title',
          chapters: const [
            Chapter(id: 'a-1', title: 'A Chapter 1', url: '/a-1'),
          ],
        );

        when(() => getContentDetailUseCase(any())).thenAnswer((invocation) {
          final params =
              invocation.positionalArguments.first as GetContentDetailParams;
          if (params.sourceId == 'A') {
            return slowCompleter.future;
          }
          return Future.value(newerContent);
        });

        final staleFuture = cubit.loadContentDetail('123', sourceId: 'A');
        await Future<void>.delayed(Duration.zero);
        await cubit.loadContentDetail('123', sourceId: 'B');

        expect(cubit.state, isA<DetailLoaded>());
        expect((cubit.state as DetailLoaded).content.sourceId, 'B');

        slowCompleter.complete(staleContent);
        await staleFuture;

        expect(cubit.state, isA<DetailLoaded>());
        final state = cubit.state as DetailLoaded;
        expect(state.content.sourceId, 'B');
        expect(state.content.title, 'Newer B Title');
      },
    );
    test('initial chapter load applies requested search languages', () async {
      final detailContent = content(sourceId: 'mangadex')
          .copyWith(id: '123', chapters: const []);
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => detailContent);
      final captured = <GetContentChaptersParams>[];
      when(() => getContentChaptersUseCase(any()))
          .thenAnswer((invocation) async {
            captured.add(
              invocation.positionalArguments.first as GetContentChaptersParams,
            );
            return const [
              Chapter(id: 'id-1', title: 'ID 1', url: '/id-1', language: 'id'),
            ];
          });

      await cubit.loadContentDetail(
        '123',
        sourceId: 'mangadex',
        requestedLanguages: const [' ID ', 'all', 'id', 'en'],
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(cubit.state, isA<DetailLoaded>());
      expect(captured, hasLength(1));
      expect(captured.single.language, 'id');
      expect(captured.single.languages, const ['id', 'en']);
      // Normalizes case/whitespace, drops `all` and duplicates.
      expect(cubit.requestedChapterLanguagesForTesting, const ['id', 'en']);
      expect(
        (cubit.state as DetailLoaded).content.chapters!.map((c) => c.id),
        const ['id-1'],
      );
    });

    test('rapid chapter lane taps keep only the latest result', () async {
      final detailContent = content(sourceId: 'mangadex').copyWith(
        id: '123',
        chapters: const [
          Chapter(id: 'en-0', title: 'EN 0', url: '/en-0', language: 'en'),
        ],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => detailContent);
      final enGate = Completer<List<Chapter>>();
      when(() => getContentChaptersUseCase(any())).thenAnswer((invocation) {
        final params =
            invocation.positionalArguments.first as GetContentChaptersParams;
        if (params.language == 'en') return enGate.future;
        return Future.value(const [
          Chapter(id: 'id-1', title: 'ID 1', url: '/id-1', language: 'id'),
        ]);
      });

      await cubit.loadContentDetail('123', sourceId: 'mangadex');
      expect(cubit.state, isA<DetailLoaded>());

      final stale = cubit.loadChapterLane(language: 'en', scanGroup: 'Chapter');
      final latest = cubit.loadChapterLane(
        language: 'id',
        scanGroup: 'Chapter',
      );
      await latest;
      enGate.complete(const [
        Chapter(id: 'en-1', title: 'EN 1', url: '/en-1', language: 'en'),
      ]);
      await stale;

      final chapters = (cubit.state as DetailLoaded).content.chapters!;
      expect(chapters.map((c) => c.id), const ['en-0', 'id-1']);
    });

    test('loadContentDetail falls back to preloaded title/cover', () async {
      final fetched = content(sourceId: 'A').copyWith(
        id: '123',
        title: 'Unknown',
        coverUrl: '',
        chapters: const [Chapter(id: 'ch-1', title: 'Chapter 1', url: '/ch-1')],
      );
      final preloaded = content(sourceId: 'A').copyWith(
        id: '123',
        title: 'Card Title',
        coverUrl: 'https://img.example/card.jpg',
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => fetched);

      await cubit.loadContentDetail(
        '123',
        sourceId: 'A',
        preloadedContent: preloaded,
      );

      expect(cubit.state, isA<DetailLoaded>());
      final loaded = (cubit.state as DetailLoaded).content;
      expect(loaded.title, 'Card Title');
      expect(loaded.coverUrl, 'https://img.example/card.jpg');
      expect(loaded.chapters!.single.id, 'ch-1');
    });

    test('superseding load cancels the previous detail fetch', () async {
      final firstCompleter = Completer<Content>();
      var aborted = false;
      when(() => getContentDetailUseCase(any())).thenAnswer((invocation) {
        final params =
            invocation.positionalArguments.first as GetContentDetailParams;
        params.onCancel?.call(() => aborted = true);
        return firstCompleter.future;
      });

      final firstLoad = cubit.loadContentDetail('123', sourceId: 'A');
      await Future<void>.delayed(Duration.zero);

      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => content(sourceId: 'A').copyWith(id: '456'));
      await cubit.loadContentDetail('456', sourceId: 'A');

      expect(aborted, isTrue);
      expect(cubit.state, isA<DetailLoaded>());
      expect((cubit.state as DetailLoaded).content.id, '456');

      firstCompleter.complete(
        content(sourceId: 'A').copyWith(id: '123', title: 'Stale'),
      );
      await firstLoad;
      expect((cubit.state as DetailLoaded).content.id, '456');
    });

    test(
      'unavailable requested language keeps state without crashing',
      () async {
        final detailContent = content(sourceId: 'mangadex')
            .copyWith(id: '123', chapters: const []);
        when(() => getContentDetailUseCase(any()))
            .thenAnswer((_) async => detailContent);
        when(() => getContentChaptersUseCase(any()))
            .thenAnswer((_) async => const <Chapter>[]);

        await cubit.loadContentDetail(
          '123',
          sourceId: 'mangadex',
          requestedLanguages: const ['fr'],
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(cubit.state, isA<DetailLoaded>());
        expect(cubit.requestedChapterLanguagesForTesting, const ['fr']);
        expect(
          (cubit.state as DetailLoaded).content.chapters,
          isEmpty,
          reason: 'no chapters is a valid empty lane, not an error',
        );
      },
    );
  });

  group('DetailCubit video detail state and CTA resolution', () {
    late _MockGetContentDetailUseCase getContentDetailUseCase;
    late _MockGetRelatedContentUseCase getRelatedContentUseCase;
    late _MockGetContentChaptersUseCase getContentChaptersUseCase;
    late _MockAddToFavoritesUseCase addToFavoritesUseCase;
    late _MockRemoveFromFavoritesUseCase removeFromFavoritesUseCase;
    late _MockUserDataRepository userDataRepository;
    late _MockImageMetadataService imageMetadataService;
    late _MockOfflineContentManager offlineContentManager;
    late _MockSourceVideoProfileResolver profileResolver;
    late _MockGetWatchEpisodesUseCase getWatchEpisodesUseCase;
    late _MockGetChapterImagesUseCase getChapterImagesUseCase;
    late ContentSourceRegistry registry;
    late _MockContentSource videoSource;
    late _MockContentSource comicSource;
    late DetailCubit cubit;

    setUpAll(() {
      registerFallbackValue(
        const GetWatchEpisodesParams(
          sourceId: 'fallback',
          contentId: 'fallback',
        ),
      );
      registerFallbackValue(
        GetChapterImagesParams.fromString('fallback', sourceId: 'fallback'),
      );
    });

    setUp(() {
      getContentDetailUseCase = _MockGetContentDetailUseCase();
      getRelatedContentUseCase = _MockGetRelatedContentUseCase();
      getContentChaptersUseCase = _MockGetContentChaptersUseCase();
      addToFavoritesUseCase = _MockAddToFavoritesUseCase();
      removeFromFavoritesUseCase = _MockRemoveFromFavoritesUseCase();
      userDataRepository = _MockUserDataRepository();
      imageMetadataService = _MockImageMetadataService();
      offlineContentManager = _MockOfflineContentManager();
      profileResolver = _MockSourceVideoProfileResolver();
      getWatchEpisodesUseCase = _MockGetWatchEpisodesUseCase();
      getChapterImagesUseCase = _MockGetChapterImagesUseCase();
      registry = ContentSourceRegistry();
      videoSource = _MockContentSource();
      comicSource = _MockContentSource();

      when(() => videoSource.id).thenReturn('otakudesu');
      when(() => videoSource.displayName).thenReturn('Otakudesu');
      when(() => videoSource.getRelated(any()))
          .thenAnswer((_) async => const []);
      when(() => videoSource.getComments(any()))
          .thenAnswer((_) async => const []);

      when(() => comicSource.id).thenReturn('nhentai');
      when(() => comicSource.displayName).thenReturn('nhentai');
      when(() => comicSource.getRelated(any()))
          .thenAnswer((_) async => const []);
      when(() => comicSource.getComments(any()))
          .thenAnswer((_) async => const []);

      registry.register(videoSource);
      registry.register(comicSource);
      registry.switchSource('nhentai');

      when(() => profileResolver.layoutFor('otakudesu'))
          .thenReturn(SourceVideoLayout.poster);
      when(() => profileResolver.layoutFor('nhentai'))
          .thenReturn(SourceVideoLayout.none);
      when(() => profileResolver.layoutFor(any()))
          .thenReturn(SourceVideoLayout.none);
      when(() => profileResolver.layoutFor('otakudesu'))
          .thenReturn(SourceVideoLayout.poster);

      when(
        () => userDataRepository.isFavorite(
          any(),
          sourceId: any(named: 'sourceId'),
        ),
      ).thenAnswer((_) async => false);
      when(() => userDataRepository.getAllChapterHistory(any()))
          .thenAnswer((_) async => const <History>[]);
      when(
        () => imageMetadataService.generateMetadataBatch(
          contentId: any(named: 'contentId'),
          imageUrls: any(named: 'imageUrls'),
        ),
      ).thenAnswer((_) async => const <ImageMetadata>[]);
      when(() => getContentChaptersUseCase(any()))
          .thenAnswer((_) async => const <Chapter>[]);
      when(() => getWatchEpisodesUseCase(any()))
          .thenAnswer((_) async => const <WatchProgress>[]);

      cubit = DetailCubit(
        getContentDetailUseCase: getContentDetailUseCase,
        getRelatedContentUseCase: getRelatedContentUseCase,
        getContentChaptersUseCase: getContentChaptersUseCase,
        addToFavoritesUseCase: addToFavoritesUseCase,
        removeFromFavoritesUseCase: removeFromFavoritesUseCase,
        userDataRepository: userDataRepository,
        imageMetadataService: imageMetadataService,
        contentSourceRegistry: registry,
        offlineContentManager: offlineContentManager,
        sourceVideoProfileResolver: profileResolver,
        getWatchEpisodesUseCase: getWatchEpisodesUseCase,
        getChapterImagesUseCase: getChapterImagesUseCase,
        logger: Logger(level: Level.off),
      );
    });

    tearDown(() async {
      await cubit.close();
    });

    test('video item opened from different active source resolves layout and watch progress for content source', () async {
      final videoContent = content(sourceId: 'otakudesu').copyWith(
        id: 'ep-series-1',
        title: 'Anime Title',
        chapters: const [
          Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1'),
          Chapter(id: 'ep-2', title: 'Episode 2', url: '/ep-2'),
        ],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => videoContent);
      when(() => getWatchEpisodesUseCase(any())).thenAnswer(
        (_) async => [
          WatchProgress(
            sourceId: 'otakudesu',
            contentId: 'ep-series-1',
            chapterId: 'ep-1',
            chapterTitle: 'Episode 1',
            positionMs: 125000,
            durationMs: 1440000,
            lastViewed: DateTime(2026, 12, 8),
          ),
        ],
      );

      await cubit.loadContentDetail('ep-series-1', sourceId: 'otakudesu');

      expect(cubit.state, isA<DetailLoaded>());
      final loaded = cubit.state as DetailLoaded;
      expect(loaded.videoState.videoLayout, SourceVideoLayout.poster);
      expect(loaded.videoState.watchEpisodes, hasLength(1));
      expect(loaded.videoState.episodesAscending, isTrue);

      final cta = resolveVideoPrimaryCta(
        chapters: loaded.content.chapters ?? const [],
        watchEpisodes: loaded.videoState.watchEpisodes,
      );
      expect(cta, isNotNull);
      expect(cta!.mode, VideoCtaMode.resume);
      expect(cta.chapter.id, 'ep-1');
      expect(cta.positionMs, 125000);
      expect(cta.startOver, isFalse);
    });

    test('CTA offers Next Episode when latest is completed and Play Again at 0 ms for last episode', () {
      const chapters = [
        Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1'),
        Chapter(id: 'ep-2', title: 'Episode 2', url: '/ep-2'),
      ];

      final nextCta = resolveVideoPrimaryCta(
        chapters: chapters,
        watchEpisodes: [
          WatchProgress(
            sourceId: 'otakudesu',
            contentId: 's1',
            chapterId: 'ep-1',
            positionMs: 1440000,
            durationMs: 1440000,
            lastViewed: DateTime(2026, 12, 8, 10),
            isCompleted: true,
          ),
        ],
      );
      expect(nextCta!.mode, VideoCtaMode.nextEpisode);
      expect(nextCta.chapter.id, 'ep-2');
      expect(nextCta.positionMs, 0);
      expect(nextCta.startOver, isFalse);

      final playAgainCta = resolveVideoPrimaryCta(
        chapters: chapters,
        watchEpisodes: [
          WatchProgress(
            sourceId: 'otakudesu',
            contentId: 's1',
            chapterId: 'ep-2',
            positionMs: 1440000,
            durationMs: 1440000,
            lastViewed: DateTime(2026, 12, 8, 11),
            isCompleted: true,
          ),
        ],
      );
      expect(playAgainCta!.mode, VideoCtaMode.playAgain);
      expect(playAgainCta.chapter.id, 'ep-2');
      expect(playAgainCta.positionMs, 0);
      expect(playAgainCta.startOver, isTrue);
    });

    test('CTA detects missing history episode and falls back to first available episode', () {
      const chapters = [
        Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1'),
        Chapter(id: 'ep-2', title: 'Episode 2', url: '/ep-2'),
      ];
      final cta = resolveVideoPrimaryCta(
        chapters: chapters,
        watchEpisodes: [
          WatchProgress(
            sourceId: 'otakudesu',
            contentId: 's1',
            chapterId: 'ep-99-removed',
            chapterTitle: 'Episode 99',
            positionMs: 60000,
            lastViewed: DateTime(2026, 12, 8),
          ),
        ],
      );
      expect(cta, isNotNull);
      expect(cta!.missingHistoryEpisode, isTrue);
      expect(cta.mode, VideoCtaMode.watchNow);
      expect(cta.chapter.id, 'ep-1');
    });

    test('toggleEpisodeSortOrder flips display order without changing default CTA choice', () async {
      final videoContent = content(sourceId: 'otakudesu').copyWith(
        id: 's1',
        chapters: const [
          Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1'),
          Chapter(id: 'ep-2', title: 'Episode 2', url: '/ep-2'),
        ],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => videoContent);
      await cubit.loadContentDetail('s1', sourceId: 'otakudesu');

      cubit.toggleEpisodeSortOrder();
      final loaded = cubit.state as DetailLoaded;
      expect(loaded.videoState.episodesAscending, isFalse);
      final displayed = sortVideoEpisodes(
        loaded.content.chapters ?? const [],
        ascending: loaded.videoState.episodesAscending,
      );
      expect(displayed.map((c) => c.id), ['ep-2', 'ep-1']);

      final cta = resolveVideoPrimaryCta(
        chapters: loaded.content.chapters ?? const [],
        watchEpisodes: loaded.videoState.watchEpisodes,
      );
      expect(cta!.chapter.id, 'ep-1');
    });

    test('selectEpisode resolves streams with explicit sourceId and handles no-stream error', () async {
      final videoContent = content(sourceId: 'otakudesu').copyWith(
        id: 's1',
        chapters: const [Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1')],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => videoContent);
      when(() => getChapterImagesUseCase(any())).thenAnswer(
        (_) async => const ChapterData(
          images: [],
          videoSources: [
            VideoStreamSource(
              id: 'srv-1',
              url: 'https://cdn.example/1.mp4',
              kind: VideoStreamKind.progressive,
              label: '720p',
            ),
            VideoStreamSource(
              id: 'srv-2',
              url: 'https://cdn.example/2.m3u8',
              kind: VideoStreamKind.hls,
              label: '1080p HLS',
            ),
          ],
        ),
      );

      await cubit.loadContentDetail('s1', sourceId: 'otakudesu');
      await cubit.selectEpisode(videoContent.chapters!.first);

      final loaded = cubit.state as DetailLoaded;
      expect(loaded.videoState.selectedEpisodeId, 'ep-1');
      expect(loaded.videoState.selectedChapterData?.videoSources, hasLength(2));
      expect(loaded.videoState.episodeResolveError, isNull);

      when(() => getChapterImagesUseCase(any()))
          .thenAnswer((_) async => const ChapterData(images: []));
      await cubit.selectEpisode(videoContent.chapters!.first);
      final noStreamState = cubit.state as DetailLoaded;
      expect(noStreamState.videoState.episodeResolveError, isNotNull);
    });

    test(
      'single-video tube detail auto-resolves streams before Play',
      () async {
        when(() => profileResolver.layoutFor('iwara'))
            .thenReturn(SourceVideoLayout.tube);
        final videoContent = content(sourceId: 'iwara')
            .copyWith(id: 'v1', chapters: const []);
        when(() => getContentDetailUseCase(any()))
            .thenAnswer((_) async => videoContent);
        when(() => getChapterImagesUseCase(any())).thenAnswer(
          (_) async => const ChapterData(
            images: [],
            videoSources: [
              VideoStreamSource(
                id: 'v1_540',
                url: 'https://cdn.example/v_540.mp4',
                kind: VideoStreamKind.progressive,
                label: '540',
                qualityHeight: 540,
              ),
              VideoStreamSource(
                id: 'v1_Source',
                url: 'https://cdn.example/v_source.mp4',
                kind: VideoStreamKind.progressive,
                label: 'Source',
              ),
            ],
          ),
        );

        await cubit.loadContentDetail('v1', sourceId: 'iwara');

        final loaded =
            await cubit.stream
                    .firstWhere(
                      (s) =>
                          s is DetailLoaded &&
                          s.videoState.selectedChapterData != null,
                    )
                    .timeout(const Duration(seconds: 5))
                as DetailLoaded;
        expect(
          loaded.videoState.selectedChapterData?.effectiveVideoSources,
          hasLength(2),
        );
        expect(loaded.videoState.isResolvingEpisode, isFalse);
        expect(loaded.videoState.episodeResolveError, isNull);
      },
    );

    test('openChapter reuses passed resolvedData without refetching', () async {
      final videoContent = content(sourceId: 'otakudesu').copyWith(
        id: 's1',
        chapters: const [Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1')],
      );
      const resolved = ChapterData(
        images: ['https://cdn.example/1.jpg'],
        videoSources: [
          VideoStreamSource(
            id: 'srv-1',
            url: 'https://cdn.example/1.mp4',
            kind: VideoStreamKind.progressive,
            label: '720p',
          ),
        ],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => videoContent);
      when(() => offlineContentManager.isContentAvailableOffline(any()))
          .thenAnswer((_) async => false);
      when(() => videoSource.getChapterImages(any()))
          .thenThrow(StateError('must not fetch'));

      await cubit.loadContentDetail('s1', sourceId: 'otakudesu');
      await cubit.openChapter(
        videoContent.chapters!.first,
        resolvedData: resolved,
      );

      expect(cubit.state, isA<DetailReaderReady>());
      verifyNever(() => videoSource.getChapterImages(any()));
      verifyNever(() => getChapterImagesUseCase(any()));
    });

    test(
      'openChapter reuses stream-only ChapterData without refetching',
      () async {
        final videoContent = content(sourceId: 'otakudesu').copyWith(
          id: 's1',
          chapters: const [
            Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1'),
          ],
        );
        final resolved = ChapterData(
          images: const [],
          videoSources: [
            VideoStreamSource(
              id: 'srv-1',
              url: 'https://cdn.example/1.mp4',
              kind: VideoStreamKind.progressive,
              label: '720p',
              expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
            ),
          ],
        );
        when(() => getContentDetailUseCase(any()))
            .thenAnswer((_) async => videoContent);
        when(() => offlineContentManager.isContentAvailableOffline(any()))
            .thenAnswer((_) async => false);
        when(() => videoSource.getChapterImages(any()))
            .thenThrow(StateError('must not fetch'));

        await cubit.loadContentDetail('s1', sourceId: 'otakudesu');
        await cubit.openChapter(
          videoContent.chapters!.first,
          resolvedData: resolved,
        );

        expect(cubit.state, isA<DetailReaderReady>());
        verifyNever(() => videoSource.getChapterImages(any()));
        verifyNever(() => getChapterImagesUseCase(any()));
      },
    );

    test('openChapter refetches when cached ChapterData is expired', () async {
      final videoContent = content(sourceId: 'otakudesu').copyWith(
        id: 's1',
        chapters: const [Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1')],
      );
      final stale = ChapterData(
        images: const [],
        videoSources: [
          VideoStreamSource(
            id: 'srv-1',
            url: 'https://cdn.example/stale.mp4?expires=1',
            kind: VideoStreamKind.progressive,
            label: '720p',
            expiresAt: DateTime.now().toUtc().subtract(
              const Duration(minutes: 5),
            ),
          ),
        ],
      );
      const fresh = ChapterData(images: ['https://cdn.example/1.jpg']);
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => videoContent);
      when(() => offlineContentManager.isContentAvailableOffline(any()))
          .thenAnswer((_) async => false);
      when(() => videoSource.getChapterImages(any()))
          .thenAnswer((_) async => fresh);

      await cubit.loadContentDetail('s1', sourceId: 'otakudesu');
      await cubit.openChapter(
        videoContent.chapters!.first,
        resolvedData: stale,
      );

      verify(() => videoSource.getChapterImages('ep-1')).called(1);
      final state = cubit.state;
      expect(state, isA<DetailReaderReady>());
      expect((state as DetailReaderReady).chapterData?.images, hasLength(1));
    });

    test(
      'resolveChapterDataForPlay returns fresh cache without refetching',
      () async {
        final videoContent = content(sourceId: 'otakudesu').copyWith(
          id: 's1',
          chapters: const [
            Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1'),
          ],
        );
        when(() => getContentDetailUseCase(any()))
            .thenAnswer((_) async => videoContent);
        when(() => getChapterImagesUseCase(any())).thenAnswer(
          (_) async => ChapterData(
            images: const [],
            videoSources: [
              VideoStreamSource(
                id: 'srv-1',
                url: 'https://cdn.example/1.mp4',
                kind: VideoStreamKind.progressive,
                label: '720p',
                expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
              ),
            ],
          ),
        );

        await cubit.loadContentDetail('s1', sourceId: 'otakudesu');
        final first = await cubit.resolveChapterDataForPlay(
          videoContent.chapters!.first,
        );
        expect(first, isNotNull);
        final second = await cubit.resolveChapterDataForPlay(
          videoContent.chapters!.first,
        );
        expect(identical(second, first), isTrue);
        verify(() => getChapterImagesUseCase(any())).called(1);
      },
    );

    test('resolveChapterDataForPlay refetches stale cache', () async {
      final videoContent = content(sourceId: 'otakudesu').copyWith(
        id: 's1',
        chapters: const [Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1')],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => videoContent);
      when(() => getChapterImagesUseCase(any())).thenAnswer(
        (_) async => ChapterData(
          images: const [],
          videoSources: [
            VideoStreamSource(
              id: 'srv-1',
              url: 'https://cdn.example/stale.mp4?expires=1',
              kind: VideoStreamKind.progressive,
              label: '720p',
              expiresAt: DateTime.now().toUtc().subtract(
                const Duration(minutes: 5),
              ),
            ),
          ],
        ),
      );

      await cubit.loadContentDetail('s1', sourceId: 'otakudesu');
      await cubit.selectEpisode(videoContent.chapters!.first);
      await cubit.resolveChapterDataForPlay(videoContent.chapters!.first);

      verify(() => getChapterImagesUseCase(any())).called(2);
    });

    test(
      'openChapter falls back to network fetch when cache is missing',
      () async {
        final videoContent = content(sourceId: 'otakudesu').copyWith(
          id: 's1',
          chapters: const [
            Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1'),
          ],
        );
        when(() => getContentDetailUseCase(any()))
            .thenAnswer((_) async => videoContent);
        when(() => offlineContentManager.isContentAvailableOffline(any()))
            .thenAnswer((_) async => false);
        when(() => videoSource.getChapterImages(any())).thenAnswer(
          (_) async => const ChapterData(images: ['https://cdn.example/1.jpg']),
        );

        await cubit.loadContentDetail('s1', sourceId: 'otakudesu');
        await cubit.openChapter(videoContent.chapters!.first);

        verify(() => videoSource.getChapterImages('ep-1')).called(1);
        expect(cubit.state, isA<DetailReaderReady>());
      },
    );

    test('disabled source keeps cached detail readable and skips inline and follow-up related/comments', () async {
      final disabledCubit = DetailCubit(
        getContentDetailUseCase: getContentDetailUseCase,
        getRelatedContentUseCase: getRelatedContentUseCase,
        getContentChaptersUseCase: getContentChaptersUseCase,
        addToFavoritesUseCase: addToFavoritesUseCase,
        removeFromFavoritesUseCase: removeFromFavoritesUseCase,
        userDataRepository: userDataRepository,
        imageMetadataService: imageMetadataService,
        contentSourceRegistry: registry,
        offlineContentManager: offlineContentManager,
        sourceVideoProfileResolver: profileResolver,
        getWatchEpisodesUseCase: getWatchEpisodesUseCase,
        getChapterImagesUseCase: getChapterImagesUseCase,
        isSourceDisabled: (id) => id == 'otakudesu',
        logger: Logger(level: Level.off),
      );
      addTearDown(disabledCubit.close);

      final cached = content(sourceId: 'otakudesu')
          .copyWith(id: 'cached-1', relatedContent: const []);
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => cached);
      when(() => videoSource.supportsRelated).thenReturn(true);

      await disabledCubit.loadContentDetail('cached-1', sourceId: 'otakudesu');
      await disabledCubit.loadRelatedContent();

      expect(disabledCubit.state, isA<DetailLoaded>());
      verifyNever(() => videoSource.getRelated(any()));
      verifyNever(() => videoSource.getComments(any()));
      verifyZeroInteractions(getRelatedContentUseCase);
    });

    test('loadMoreChaptersForBottomSheet refetches partial page 1 instead of skipping remainder', () async {
      final existing = List.generate(
        13,
        (i) => Chapter(
          id: 'en-${i + 1}',
          title: 'Chapter ${40 - i}',
          url: '/en-${i + 1}',
          language: 'en',
          scanGroup: 'Chapter',
        ),
      );
      final fullPage1 = List.generate(
        20,
        (i) => Chapter(
          id: 'en-${i + 1}',
          title: 'Chapter ${40 - i}',
          url: '/en-${i + 1}',
          language: 'en',
          scanGroup: 'Chapter',
        ),
      );
      when(() => getContentChaptersUseCase(any()))
          .thenAnswer((_) async => fullPage1);

      final result = await cubit.loadMoreChaptersForBottomSheet(
        contentId: 'w1q37',
        sourceId: 'mangafire',
        languageKey: 'en',
        currentChapters: existing,
        scanGroup: 'Chapter',
      );

      final captured =
          verify(() => getContentChaptersUseCase(captureAny())).captured.single
              as GetContentChaptersParams;
      expect(captured.page, 1);
      expect(result.newChapters.length, 7);
      expect(result.isFullyLoaded, isFalse);
    });

    test('loadMoreChaptersForBottomSheet keeps paginating after short page and stops on empty', () async {
      final existing = List.generate(
        13,
        (i) => Chapter(
          id: 'en-${i + 1}',
          title: 'Chapter ${13 - i}',
          url: '/en-${i + 1}',
          language: 'en',
          scanGroup: 'Chapter',
        ),
      );
      when(() => getContentChaptersUseCase(any()))
          .thenAnswer((_) async => existing);

      final shortResult = await cubit.loadMoreChaptersForBottomSheet(
        contentId: 'w1q37',
        sourceId: 'mangafire',
        languageKey: 'en',
        currentChapters: existing,
        scanGroup: 'Chapter',
      );

      expect(shortResult.newChapters, isEmpty);
      expect(shortResult.isFullyLoaded, isFalse);
      expect(shortResult.nextPage, 2);

      when(() => getContentChaptersUseCase(any()))
          .thenAnswer((_) async => const []);

      final emptyResult = await cubit.loadMoreChaptersForBottomSheet(
        contentId: 'w1q37',
        sourceId: 'mangafire',
        languageKey: 'en',
        currentChapters: existing,
        scanGroup: 'Chapter',
        page: shortResult.nextPage,
      );

      expect(emptyResult.newChapters, isEmpty);
      expect(emptyResult.isFullyLoaded, isTrue);
    });

    test('loadMoreChaptersForBottomSheet does not terminate on full page with duplicate ids', () async {
      final existing = List.generate(
        20,
        (i) => Chapter(
          id: 'en-${i + 1}',
          title: 'Chapter ${40 - i}',
          url: '/en-${i + 1}',
          language: 'en',
          scanGroup: 'Chapter',
        ),
      );
      when(() => getContentChaptersUseCase(any()))
          .thenAnswer((_) async => existing);

      final result = await cubit.loadMoreChaptersForBottomSheet(
        contentId: 'w1q37',
        sourceId: 'mangafire',
        languageKey: 'en',
        currentChapters: existing,
        scanGroup: 'Chapter',
      );

      final captured =
          verify(() => getContentChaptersUseCase(captureAny())).captured.single
              as GetContentChaptersParams;
      expect(captured.page, 2);
      expect(result.newChapters, isEmpty);
      expect(result.isFullyLoaded, isFalse);
      expect(result.nextPage, 3);
    });

    test('loadMoreChaptersForBottomSheet does not mark v2 partial page 1 complete on duplicate refetch', () async {
      final remoteConfig = _MockRemoteConfigService();
      when(() => remoteConfig.getRawConfig('mangafire')).thenReturn({
        'api': {
          'endpoints': {'detail': '/api/v2/titles/{id}'},
        },
      });
      final v2Cubit = DetailCubit(
        getContentDetailUseCase: getContentDetailUseCase,
        getRelatedContentUseCase: getRelatedContentUseCase,
        getContentChaptersUseCase: getContentChaptersUseCase,
        addToFavoritesUseCase: addToFavoritesUseCase,
        removeFromFavoritesUseCase: removeFromFavoritesUseCase,
        userDataRepository: userDataRepository,
        imageMetadataService: imageMetadataService,
        contentSourceRegistry: registry,
        offlineContentManager: offlineContentManager,
        remoteConfigService: remoteConfig,
        logger: Logger(level: Level.off),
      );
      addTearDown(v2Cubit.close);

      final existingJa = List.generate(
        17,
        (i) => Chapter(
          id: 'ja-${i + 1}',
          title: 'Chapter ${68 - i}',
          url: '/ja-${i + 1}',
          language: 'ja',
          scanGroup: 'Chapter',
        ),
      );
      when(() => getContentChaptersUseCase(any()))
          .thenAnswer((_) async => existingJa);

      final page1Result = await v2Cubit.loadMoreChaptersForBottomSheet(
        contentId: 'w1q37',
        sourceId: 'mangafire',
        languageKey: 'ja',
        currentChapters: existingJa,
        scanGroup: 'Chapter',
      );
      expect(page1Result.newChapters, isEmpty);
      expect(page1Result.isFullyLoaded, isFalse);
      expect(page1Result.nextPage, 2);

      final page2Result = await v2Cubit.loadMoreChaptersForBottomSheet(
        contentId: 'w1q37',
        sourceId: 'mangafire',
        languageKey: 'ja',
        currentChapters: existingJa,
        scanGroup: 'Chapter',
        page: page1Result.nextPage,
      );
      expect(page2Result.newChapters, isEmpty);
      expect(page2Result.isFullyLoaded, isTrue);
    });

    test('bounded multi-language initial fetch loads EN and ID separately on mangadex', () async {
      final detailContent = content(sourceId: 'mangadex').copyWith(
        id: 'md-1',
        chapters: const [],
        tags: const [
          Tag(id: 1, name: 'id', type: 'available_language', count: 0),
          Tag(id: 2, name: 'en', type: 'available_language', count: 0),
        ],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => detailContent);
      when(() => getContentChaptersUseCase(any())).thenAnswer((inv) async {
        final params =
            inv.positionalArguments.first as GetContentChaptersParams;
        if (params.language == 'en') {
          return const [
            Chapter(
              id: 'en-1',
              title: 'Chapter 1 EN',
              url: '/en-1',
              language: 'en',
            ),
          ];
        }
        return const [
          Chapter(
            id: 'id-1',
            title: 'Chapter 1 ID',
            url: '/id-1',
            language: 'id',
          ),
        ];
      });

      await cubit.loadContentDetail('md-1', sourceId: 'mangadex');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final loaded = cubit.state as DetailLoaded;
      final ids = loaded.content.chapters!.map((c) => c.id).toSet();
      expect(ids, containsAll(['en-1', 'id-1']));
    });

    test('stale initial chapter load does not overwrite newer loadChapterLane result', () async {
      final initialCompleter = Completer<List<Chapter>>();
      final detailContent = content(sourceId: 'mangafire').copyWith(
        id: 'mf-1',
        chapters: const [],
        tags: const [
          Tag(
            id: 1,
            name: 'en',
            type: '__mangafire_chapter_language',
            count: 0,
          ),
        ],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => detailContent);
      when(() => getContentChaptersUseCase(any())).thenAnswer((inv) {
        final params =
            inv.positionalArguments.first as GetContentChaptersParams;
        if (params.scanGroup == 'Volume') {
          return Future.value(const [
            Chapter(
              id: 'vol-1',
              title: 'Volume 1',
              url: '/vol-1',
              language: 'en',
              scanGroup: 'Volume',
            ),
          ]);
        }
        return initialCompleter.future;
      });

      await cubit.loadContentDetail('mf-1', sourceId: 'mangafire');
      await Future<void>.delayed(Duration.zero);

      final volumeFuture = cubit.loadChapterLane(
        language: 'en',
        scanGroup: 'Volume',
      );
      // Late initial response must be dropped by _chapterLaneGeneration guard,
      // and Volume waits for the active MangaFire fetch to finish first.
      initialCompleter.complete(const [
        Chapter(
          id: 'ch-old',
          title: 'Old Chapter',
          url: '/ch-old',
          language: 'en',
          scanGroup: 'Chapter',
        ),
      ]);
      await volumeFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final loaded = cubit.state as DetailLoaded;
      expect(loaded.content.chapters!.map((c) => c.id), ['vol-1']);
    });

    test('mangafire multi-lang initial fetch runs sequentially and emits first lane immediately', () async {
      final enGate = Completer<List<Chapter>>();
      final jaGate = Completer<List<Chapter>>();
      var activeCalls = 0;
      var maxConcurrentCalls = 0;
      final callOrder = <String?>[];
      final detailContent = content(sourceId: 'mangafire').copyWith(
        id: 'mf-seq',
        chapters: const [],
        tags: const [
          Tag(
            id: 1,
            name: 'ja',
            type: '__mangafire_chapter_language',
            count: 0,
          ),
          Tag(
            id: 2,
            name: 'en',
            type: '__mangafire_chapter_language',
            count: 0,
          ),
        ],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => detailContent);
      when(() => getContentChaptersUseCase(any())).thenAnswer((inv) async {
        final params =
            inv.positionalArguments.first as GetContentChaptersParams;
        callOrder.add(params.language);
        activeCalls++;
        if (activeCalls > maxConcurrentCalls) {
          maxConcurrentCalls = activeCalls;
        }
        try {
          if (params.language == 'en') return await enGate.future;
          return await jaGate.future;
        } finally {
          activeCalls--;
        }
      });

      await cubit.loadContentDetail('mf-seq', sourceId: 'mangafire');
      await Future<void>.delayed(Duration.zero);

      expect(callOrder, ['en']);
      expect(maxConcurrentCalls, 1);

      enGate.complete(const [
        Chapter(
          id: 'en-1',
          title: 'Chapter 1 EN',
          url: '/en-1',
          language: 'en',
          scanGroup: 'Chapter',
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final afterFirstLane = cubit.state as DetailLoaded;
      expect(afterFirstLane.isChaptersLoading, isFalse);
      expect(afterFirstLane.content.chapters!.map((c) => c.id), ['en-1']);
      expect(callOrder, ['en', 'ja']);
      expect(maxConcurrentCalls, 1);

      jaGate.complete(const [
        Chapter(
          id: 'ja-1',
          title: 'Chapter 1 JA',
          url: '/ja-1',
          language: 'ja',
          scanGroup: 'Chapter',
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final afterSecondLane = cubit.state as DetailLoaded;
      expect(afterSecondLane.isChaptersLoading, isFalse);
      expect(afterSecondLane.content.chapters!.map((c) => c.id).toSet(), {
        'en-1',
        'ja-1',
      });
      expect(maxConcurrentCalls, 1);
    });

    test('mangafire tab switch after progressive first lane serializes handoff and drops later initial lane', () async {
      final enGate = Completer<List<Chapter>>();
      final jaGate = Completer<List<Chapter>>();
      var activeCalls = 0;
      var maxConcurrentCalls = 0;
      final callOrder = <String>[];
      final detailContent = content(sourceId: 'mangafire').copyWith(
        id: 'mf-switch',
        chapters: const [],
        tags: const [
          Tag(
            id: 1,
            name: 'ja',
            type: '__mangafire_chapter_language',
            count: 0,
          ),
          Tag(
            id: 2,
            name: 'en',
            type: '__mangafire_chapter_language',
            count: 0,
          ),
        ],
      );
      when(() => getContentDetailUseCase(any()))
          .thenAnswer((_) async => detailContent);
      when(() => getContentChaptersUseCase(any())).thenAnswer((inv) async {
        final params =
            inv.positionalArguments.first as GetContentChaptersParams;
        callOrder.add('${params.scanGroup}:${params.language}');
        activeCalls++;
        if (activeCalls > maxConcurrentCalls) {
          maxConcurrentCalls = activeCalls;
        }
        try {
          if (params.scanGroup == 'Volume') {
            return const [
              Chapter(
                id: 'vol-en-1',
                title: 'Volume 1',
                url: '/vol-1',
                language: 'en',
                scanGroup: 'Volume',
              ),
            ];
          }
          if (params.language == 'en') return await enGate.future;
          return await jaGate.future;
        } finally {
          activeCalls--;
        }
      });

      await cubit.loadContentDetail('mf-switch', sourceId: 'mangafire');
      await Future<void>.delayed(Duration.zero);

      enGate.complete(const [
        Chapter(
          id: 'ch-en-1',
          title: 'Chapter 1 EN',
          url: '/en-1',
          language: 'en',
          scanGroup: 'Chapter',
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(callOrder, ['Chapter:en', 'Chapter:ja']);

      // Switch to Volumes while Chapter:ja is still active.
      final volumeFuture = cubit.loadChapterLane(
        language: 'en',
        scanGroup: 'Volume',
      );
      await Future<void>.delayed(Duration.zero);
      // Volume must wait for Chapter:ja to finish instead of overlapping.
      expect(callOrder, ['Chapter:en', 'Chapter:ja']);
      expect(maxConcurrentCalls, 1);

      jaGate.complete(const [
        Chapter(
          id: 'ch-ja-late',
          title: 'Late Chapter JA',
          url: '/ja-late',
          language: 'ja',
          scanGroup: 'Chapter',
        ),
      ]);
      await volumeFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final loaded = cubit.state as DetailLoaded;
      expect(loaded.isChaptersLoading, isFalse);
      expect(callOrder, ['Chapter:en', 'Chapter:ja', 'Volume:en']);
      expect(maxConcurrentCalls, 1);
      expect(
        loaded.content.chapters!.map((c) => c.id),
        isNot(contains('ch-ja-late')),
      );
      expect(loaded.content.chapters!.map((c) => c.id), contains('vol-en-1'));
    });

    test(
      'mangafire bottom-sheet load more waits for pending second initial lane',
      () async {
        final enGate = Completer<List<Chapter>>();
        final jaGate = Completer<List<Chapter>>();
        var activeCalls = 0;
        var maxConcurrentCalls = 0;
        final callOrder = <String>[];
        final detailContent = content(sourceId: 'mangafire').copyWith(
          id: 'mf-sheet',
          chapters: const [],
          tags: const [
            Tag(
              id: 1,
              name: 'ja',
              type: '__mangafire_chapter_language',
              count: 0,
            ),
            Tag(
              id: 2,
              name: 'en',
              type: '__mangafire_chapter_language',
              count: 0,
            ),
          ],
        );
        when(() => getContentDetailUseCase(any()))
            .thenAnswer((_) async => detailContent);
        when(() => getContentChaptersUseCase(any())).thenAnswer((inv) async {
          final params =
              inv.positionalArguments.first as GetContentChaptersParams;
          callOrder.add(
            '${params.scanGroup}:${params.language}:p${params.page ?? 1}',
          );
          activeCalls++;
          if (activeCalls > maxConcurrentCalls) {
            maxConcurrentCalls = activeCalls;
          }
          try {
            if (params.page == 2) {
              return const [
                Chapter(
                  id: 'en-p2',
                  title: 'Chapter 2 EN',
                  url: '/en-2',
                  language: 'en',
                  scanGroup: 'Chapter',
                ),
              ];
            }
            if (params.language == 'en') return await enGate.future;
            return await jaGate.future;
          } finally {
            activeCalls--;
          }
        });

        await cubit.loadContentDetail('mf-sheet', sourceId: 'mangafire');
        await Future<void>.delayed(Duration.zero);

        enGate.complete(const [
          Chapter(
            id: 'en-p1',
            title: 'Chapter 1 EN',
            url: '/en-1',
            language: 'en',
            scanGroup: 'Chapter',
          ),
        ]);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(callOrder, ['Chapter:en:p1', 'Chapter:ja:p1']);

        // Trigger bottom-sheet Load More while Chapter:ja:p1 is still active.
        final loadMoreFuture = cubit.loadMoreChaptersForBottomSheet(
          contentId: 'mf-sheet',
          sourceId: 'mangafire',
          languageKey: 'en',
          currentChapters: const [
            Chapter(
              id: 'en-p1',
              title: 'Chapter 1 EN',
              url: '/en-1',
              language: 'en',
              scanGroup: 'Chapter',
            ),
          ],
          scanGroup: 'Chapter',
          page: 2,
        );
        await Future<void>.delayed(Duration.zero);
        expect(callOrder, ['Chapter:en:p1', 'Chapter:ja:p1']);
        expect(maxConcurrentCalls, 1);

        jaGate.complete(const [
          Chapter(
            id: 'ja-p1',
            title: 'Chapter 1 JA',
            url: '/ja-1',
            language: 'ja',
            scanGroup: 'Chapter',
          ),
        ]);
        final result = await loadMoreFuture;
        expect(callOrder, ['Chapter:en:p1', 'Chapter:ja:p1', 'Chapter:en:p2']);
        expect(maxConcurrentCalls, 1);
        expect(result.newChapters.map((c) => c.id), ['en-p2']);
      },
    );
  });
}
