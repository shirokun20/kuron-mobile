import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/models/image_metadata.dart';
import 'package:nhasixapp/core/services/image_metadata_service.dart';
import 'package:nhasixapp/core/utils/offline_content_manager.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/domain/repositories/repositories.dart';
import 'package:nhasixapp/domain/usecases/content/content_usecases.dart';
import 'package:nhasixapp/domain/usecases/favorites/favorites_usecases.dart';
import 'package:nhasixapp/domain/usecases/history/watch_progress_usecases.dart';
import 'package:nhasixapp/domain/value_objects/value_objects.dart';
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

class _MockRemoteConfigService extends Mock implements RemoteConfigService {}

class _FakeHistory extends Fake implements History {}

void main() {
  setUpAll(() {
    registerFallbackValue(_FakeHistory());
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

  const baseUrl = 'https://reader.example.com';
  const novelChapter = Chapter(
    id: 'novel-ch-1',
    title: 'Chapter 1',
    url: '/novel-ch-1/',
  );
  const comicChapter = Chapter(
    id: 'comic-ch-1',
    title: 'Chapter 1',
    url: '/comic-ch-1/',
  );

  Content series() => Content(
    id: 'mixed-series',
    sourceId: 'enthunderscanscom',
    title: 'Mixed Series [Novel]',
    coverUrl: '',
    tags: const [],
    artists: const [],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: 'english',
    pageCount: 0,
    imageUrls: const [],
    uploadDate: DateTime(2026),
    chapters: const [comicChapter, novelChapter],
  );

  late _MockGetContentDetailUseCase getContentDetailUseCase;
  late _MockGetRelatedContentUseCase getRelatedContentUseCase;
  late _MockGetContentChaptersUseCase getContentChaptersUseCase;
  late _MockImageMetadataService imageMetadataService;
  late _MockGetWatchEpisodesUseCase getWatchEpisodesUseCase;
  late _MockOfflineContentManager offlineContentManager;
  late _MockUserDataRepository userDataRepository;
  late _MockRemoteConfigService remoteConfigService;
  late ContentSourceRegistry registry;
  late _MockContentSource source;
  late Map<String, dynamic>? launcherResult;
  late Object? launcherError;
  late Map<String, dynamic>? launcherArgs;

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
      remoteConfigService: remoteConfigService,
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
    remoteConfigService = _MockRemoteConfigService();
    registry = ContentSourceRegistry();
    launcherResult = const {'success': false, 'cancelled': true};
    launcherError = null;
    launcherArgs = null;

    source = _MockContentSource();
    when(() => source.id).thenReturn('enthunderscanscom');
    when(() => source.displayName).thenReturn('Enthunderscans');
    when(() => source.baseUrl).thenReturn(baseUrl);
    registry.register(source);

    when(() => remoteConfigService.isFeatureEnabled(any(), any()))
        .thenReturn(true);
    when(() => remoteConfigService.getRawConfig('enthunderscanscom'))
        .thenReturn({
          'baseUrl': baseUrl,
          'scraper': {
            'selectors': {
              'reader': {
                'textChapter': {
                  'selector': '#readerarea.novel-reader',
                  'tsReaderFlag': 'is_novel',
                },
                'contentFilter': {
                  'hideSelectors': ['.chapter_top_adv'],
                },
              },
            },
          },
        });

    when(() => getContentDetailUseCase.call(any()))
        .thenAnswer((_) async => series());
    when(() => getRelatedContentUseCase.call(any()))
        .thenAnswer((_) async => const []);
    when(() => getContentChaptersUseCase.call(any()))
        .thenAnswer((_) async => const []);
    when(
      () => userDataRepository.isFavorite(
        any(),
        sourceId: any(named: 'sourceId'),
      ),
    ).thenAnswer((_) async => false);
    when(() => userDataRepository.getAllChapterHistory(any()))
        .thenAnswer((_) async => const <History>[]);
    when(() => getWatchEpisodesUseCase.call(any()))
        .thenAnswer((_) async => const <WatchProgress>[]);
    when(() => offlineContentManager.isContentAvailableOffline(any()))
        .thenAnswer((_) async => false);
    when(
      () => imageMetadataService.generateMetadataBatch(
        contentId: any(named: 'contentId'),
        imageUrls: any(named: 'imageUrls'),
      ),
    ).thenAnswer((_) async => const <ImageMetadata>[]);
  });

  Future<DetailCubit> loadReadyDetail() async {
    final cubit = buildCubit();
    await cubit.loadContentDetail(
      'mixed-series',
      sourceId: 'enthunderscanscom',
    );
    expect(cubit.state, isA<DetailLoaded>());
    return cubit;
  }

  group('DetailCubit text-only chapter visible WebView route', () {
    test('text chapter opens exact visible URL with readerSession and hideSelectors, Back closes quietly with zero fabricated history', () async {
      when(() => source.getChapterImages('novel-ch-1')).thenAnswer(
        (_) async => const ChapterData(
          images: [],
          textPageUrl: '$baseUrl/novel-ch-1/',
          prevChapterId: 'comic-ch-1',
          nextChapterId: 'novel-ch-2',
        ),
      );
      final cubit = await loadReadyDetail();
      final states = <DetailState>[];
      final sub = cubit.stream.listen(states.add);

      await cubit.openChapter(novelChapter);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await sub.cancel();

      expect(launcherArgs, {
        'url': '$baseUrl/novel-ch-1/',
        'readerSession': true,
        'hideSelectors': ['.chapter_top_adv'],
      });
      expect(states.any((s) => s is DetailReaderReady), isFalse);
      expect(states.any((s) => s is DetailActionFailure), isFalse);
      expect(cubit.state, isA<DetailLoaded>());
      verifyNever(() => userDataRepository.saveHistory(any()));
      await cubit.close();
    });

    test(
      'mixed series keeps comic chapter on native DetailReaderReady',
      () async {
        when(() => source.getChapterImages('comic-ch-1')).thenAnswer(
          (_) async =>
              const ChapterData(images: ['https://cdn.example.com/1.jpg']),
        );
        final cubit = await loadReadyDetail();
        final states = <DetailState>[];
        final sub = cubit.stream.listen(states.add);

        await cubit.openChapter(comicChapter);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await sub.cancel();

        expect(launcherArgs, isNull);
        expect(states.whereType<DetailReaderReady>(), hasLength(1));
        await cubit.close();
      },
    );

    test('empty unmarked chapter fails with error == null without launching WebView', () async {
      when(() => source.getChapterImages('comic-ch-1'))
          .thenAnswer((_) async => const ChapterData(images: []));
      final cubit = await loadReadyDetail();
      final states = <DetailState>[];
      final sub = cubit.stream.listen(states.add);

      await cubit.openChapter(comicChapter);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await sub.cancel();

      expect(launcherArgs, isNull);
      final failure = states.whereType<DetailActionFailure>().single;
      expect(failure.message, 'Failed to load chapter images');
      expect(failure.error, isNull);
      expect(cubit.state, isA<DetailLoaded>());
      await cubit.close();
    });

    test(
      'true load exception preserves error object on DetailActionFailure',
      () async {
        when(() => source.getChapterImages('novel-ch-1'))
            .thenThrow(const SocketException('network down'));
        final cubit = await loadReadyDetail();
        final states = <DetailState>[];
        final sub = cubit.stream.listen(states.add);

        await cubit.openChapter(novelChapter);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await sub.cancel();

        expect(launcherArgs, isNull);
        final failure = states.whereType<DetailActionFailure>().single;
        expect(failure.message, 'failedOpenChapter');
        expect(failure.error, isA<SocketException>());
        await cubit.close();
      },
    );

    test(
      'platform launcher failure surfaces failedOpenBrowser cleanly',
      () async {
        launcherError = MissingPluginException('No WebView on desktop');
        when(() => source.getChapterImages('novel-ch-1')).thenAnswer(
          (_) async => const ChapterData(
            images: [],
            textPageUrl: '$baseUrl/novel-ch-1/',
          ),
        );
        final cubit = await loadReadyDetail();
        final states = <DetailState>[];
        final sub = cubit.stream.listen(states.add);

        await cubit.openChapter(novelChapter);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await sub.cancel();

        final failure = states.whereType<DetailActionFailure>().single;
        expect(failure.message, 'failedOpenBrowser');
        expect(failure.error, isA<MissingPluginException>());
        expect(cubit.state, isA<DetailLoaded>());
        await cubit.close();
      },
    );

    test('rejects off-origin or unsafe textPageUrl fail-closed', () async {
      when(() => source.getChapterImages('novel-ch-1')).thenAnswer(
        (_) async => const ChapterData(
          images: [],
          textPageUrl: 'https://evil.invalid/phish',
        ),
      );
      final cubit = await loadReadyDetail();
      final states = <DetailState>[];
      final sub = cubit.stream.listen(states.add);

      await cubit.openChapter(novelChapter);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await sub.cancel();

      expect(launcherArgs, isNull);
      expect(states.whereType<DetailActionFailure>(), hasLength(1));
      expect(states.any((s) => s is DetailReaderReady), isFalse);
      await cubit.close();
    });
  });
}
