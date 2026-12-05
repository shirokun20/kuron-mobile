import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/models/image_metadata.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/value_objects/value_objects.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/favorites/favorites_usecases.dart';
import 'package:nhasixapp/presentation/cubits/detail/detail_cubit.dart';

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
  });
}
