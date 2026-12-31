import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart' as core;
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';
import 'package:nhasixapp/presentation/cubits/comments/comments_cubit.dart';
import 'package:nhasixapp/presentation/cubits/comments/comments_state.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/cubits/watch_playback/watch_playback_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_playback/watch_playback_state.dart';
import 'package:nhasixapp/presentation/detail/detail_screen.dart';
import 'package:nhasixapp/presentation/detail/widgets/detail_content_view.dart';
import 'package:nhasixapp/presentation/detail/widgets/detail_info_sections.dart';
import 'package:nhasixapp/presentation/detail/widgets/video_detail_view.dart';

class _MockDetailCubit extends MockCubit<DetailState> implements DetailCubit {}

class _MockSourceCubit extends MockCubit<SourceState> implements SourceCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockSettingsCubit extends MockCubit<SettingsState>
    implements SettingsCubit {}

class _MockContentSource extends Mock implements core.ContentSource {}

class _MockWatchPlaybackCubit extends MockCubit<WatchPlaybackState>
    implements WatchPlaybackCubit {}

class _MockCommentsCubit extends MockCubit<CommentsState>
    implements CommentsCubit {}

void main() {
  group('DetailScreen.resolveDetailHeaderImageUrlForTesting', () {
    test('prefers cover url for hentainexus detail header', () {
      final content = Content(
        id: '21723',
        sourceId: 'hentainexus',
        title: 'Test',
        coverUrl: 'https://cdn.example.com/cover.jpg',
        tags: const <Tag>[],
        artists: const <String>[],
        characters: const <String>[],
        parodies: const <String>[],
        groups: const <String>[],
        language: 'en',
        pageCount: 1,
        imageUrls: const <String>[
          'https://images.hentainexus.com/v2/foo/001.webp',
        ],
        uploadDate: DateTime(2026),
      );

      expect(
        DetailScreen.resolveDetailHeaderImageUrlForTesting(content),
        'https://cdn.example.com/cover.jpg',
      );
    });

    test('keeps first image for non-hentainexus source', () {
      final content = Content(
        id: '1',
        sourceId: 'other',
        title: 'Test',
        coverUrl: 'https://cdn.example.com/cover.jpg',
        tags: const <Tag>[],
        artists: const <String>[],
        characters: const <String>[],
        parodies: const <String>[],
        groups: const <String>[],
        language: 'en',
        pageCount: 1,
        imageUrls: const <String>['https://cdn.example.com/page-1.webp'],
        uploadDate: DateTime(2026),
      );

      expect(
        DetailScreen.resolveDetailHeaderImageUrlForTesting(content),
        'https://cdn.example.com/page-1.webp',
      );
    });

    test('derives hentainexus thumb jpg when cover url is empty', () {
      final content = Content(
        id: '21723',
        sourceId: 'hentainexus',
        title: 'Test',
        coverUrl: '',
        tags: const <Tag>[],
        artists: const <String>[],
        characters: const <String>[],
        parodies: const <String>[],
        groups: const <String>[],
        language: 'en',
        pageCount: 1,
        imageUrls: const <String>[
          'https://images.hentainexus.com/v2/foo/001.webp',
        ],
        uploadDate: DateTime(2026),
      );

      expect(
        DetailScreen.resolveDetailHeaderImageUrlForTesting(content),
        'https://images.hentainexus.com/v2/foo/001.png.thumb.jpg',
      );
    });
  });
  group('DetailScreen creator split (artist/author)', () {
    Content content({
      List<Tag> tags = const [],
      List<String> artists = const [],
      String? subTitle,
    }) {
      return Content(
        id: '1',
        sourceId: 'nhentai',
        title: 'Test',
        coverUrl: 'https://cdn.example.com/cover.jpg',
        tags: tags,
        artists: artists,
        characters: const <String>[],
        parodies: const <String>[],
        groups: const <String>[],
        language: 'en',
        pageCount: 1,
        imageUrls: const <String>[],
        uploadDate: DateTime(2026),
        subTitle: subTitle,
      );
    }

    test('3.1 tags hide artist/author, keep the rest', () {
      final visible = DetailScreen.visibleDetailTagsForTesting([
        const Tag(id: 9063, name: 'koari', type: 'artist', count: 53),
        const Tag(id: 7, name: 'somebody', type: 'Author', count: 1),
        const Tag(id: 1, name: 'sole female', type: 'tag', count: 5),
        const Tag(id: 2, name: 'japanese', type: 'language', count: 9),
      ]);

      expect(visible.map((t) => t.name), ['sole female', 'japanese']);
    });

    test('studio tags stay visible by default, dropped for video', () {
      const tags = [
        Tag(id: 1, name: 'Studio A', type: 'studio', count: 1),
        Tag(id: 2, name: 'action', type: 'tag', count: 1),
      ];
      expect(
        DetailScreen.visibleDetailTagsForTesting(tags).map((t) => t.name),
        ['Studio A', 'action'],
      );
      expect(
        DetailScreen.visibleDetailTagsForTesting(
          tags,
          excludeStudio: true,
        ).map((t) => t.name),
        ['action'],
      );
    });

    test('visible tags drop uploader (incl. casing variant)', () {
      final visible = DetailScreen.visibleDetailTagsForTesting([
        const Tag(id: 1, name: 'alice', type: 'uploader', count: 1),
        const Tag(id: 2, name: 'bob', type: 'Uploader', count: 1),
        const Tag(id: 3, name: 'action', type: 'tag', count: 1),
      ]);
      expect(visible.map((t) => t.name), ['action']);
    });

    test('uploader creator names dedupe case-insensitively', () {
      final c = content(
        tags: const [
          Tag(id: 1, name: 'Alice', type: 'uploader', count: 1),
          Tag(id: 2, name: 'alice', type: 'Uploader', count: 1),
          Tag(id: 3, name: 'bob', type: 'artist', count: 1),
        ],
      );
      expect(DetailScreen.creatorNamesForTesting(c, 'uploader'), ['Alice']);
    });

    test('3.2 creator names resolve from tags, artists supplement legacy', () {
      final c = content(
        tags: const [Tag(id: 9063, name: 'koari', type: 'artist', count: 53)],
        artists: const ['koari', 'legacy-artist'],
      );

      expect(DetailScreen.creatorNamesForTesting(c, 'artist'), [
        'koari',
        'legacy-artist',
      ]);
      expect(DetailScreen.creatorNamesForTesting(c, 'author'), isEmpty);
    });

    test('3.2 creator tag resolves numeric id for search', () {
      const tag = Tag(
        id: 9063,
        name: 'koari',
        type: 'artist',
        count: 53,
        slug: 'koari',
        url: '/artist/koari/',
      );
      final c = content(tags: const [tag]);

      final resolved = DetailScreen.resolveCreatorTagForTesting(
        c,
        'Koari',
        'artist',
      );
      expect(resolved?.id, 9063);
      expect(
        DetailScreen.resolveCreatorTagForTesting(c, 'unknown', 'artist'),
        isNull,
      );
    });

    test('3.3 synopsis empty for nhentai, text otherwise', () {
      expect(DetailScreen.synopsisForTesting(content()), isEmpty);
      expect(
        DetailScreen.synopsisForTesting(content(subTitle: '  hello  ')),
        'hello',
      );
    });
  });

  group('DetailScreen initial detail load source identity', () {
    late _MockDetailCubit mockDetailCubit;
    late _MockSourceCubit mockSourceCubit;
    late _MockDownloadBloc mockDownloadBloc;
    late _MockSettingsCubit mockSettingsCubit;
    late _MockContentSource sourceB;

    setUpAll(() {
      registerFallbackValue(
        const core.Chapter(id: 'fb', title: 'fb', url: '/fb'),
      );
      registerFallbackValue(
        Content(
          id: 'fb',
          sourceId: 'fb',
          title: 'fb',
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
        ),
      );
      if (!getIt.isRegistered<Logger>()) {
        getIt.registerSingleton<Logger>(Logger(level: Level.off));
      }
    });

    tearDownAll(() {
      getIt.reset();
    });

    setUp(() {
      mockDetailCubit = _MockDetailCubit();
      mockSourceCubit = _MockSourceCubit();
      mockDownloadBloc = _MockDownloadBloc();
      mockSettingsCubit = _MockSettingsCubit();
      sourceB = _MockContentSource();

      when(() => sourceB.id).thenReturn('B');
      when(() => sourceB.displayName).thenReturn('Source B');

      when(() => mockDetailCubit.state).thenReturn(const DetailLoading());
      when(
        () => mockDetailCubit.loadContentDetail(
          any(),
          sourceId: any(named: 'sourceId'),
          preloadedContent: any(named: 'preloadedContent'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => mockDetailCubit.getImageDownloadHeaders(
          any(),
          imageUrl: any(named: 'imageUrl'),
        ),
      ).thenReturn(null);
      when(() => mockDetailCubit.isFeatureEnabled(any(), any()))
          .thenReturn(false);
      when(() => mockDetailCubit.resolveVideoLayout(any()))
          .thenReturn(SourceVideoLayout.none);
      when(() => mockDetailCubit.getRawConfig(any())).thenReturn(null);
      when(() => mockDetailCubit.resolveDisplayLanguage(any()))
          .thenReturn('English');
      when(() => mockDetailCubit.notificationService).thenReturn(null);
      when(() => mockDetailCubit.loadRelatedContent()).thenAnswer((_) async {});
      when(() => mockDetailCubit.refreshWatchProgress())
          .thenAnswer((_) async {});

      when(() => mockSourceCubit.state).thenReturn(
        SourceState(availableSources: [sourceB], activeSource: sourceB),
      );
      when(() => mockSourceCubit.switchSource(any())).thenReturn(null);

      when(() => mockDownloadBloc.state).thenReturn(const DownloadInitial());
      when(() => mockSettingsCubit.state).thenReturn(const SettingsInitial());
    });

    Widget buildScreen({
      required String contentId,
      String? sourceId,
      Content? preloadedContent,
    }) {
      return MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MultiBlocProvider(
          providers: [
            BlocProvider<SourceCubit>.value(value: mockSourceCubit),
            BlocProvider<DownloadBloc>.value(value: mockDownloadBloc),
            BlocProvider<SettingsCubit>.value(value: mockSettingsCubit),
          ],
          child: DetailScreen(
            contentId: contentId,
            sourceId: sourceId,
            preloadedContent: preloadedContent,
            detailCubit: mockDetailCubit,
          ),
        ),
      );
    }

    testWidgets('initial detail load forwards the route source', (
      tester,
    ) async {
      await tester.pumpWidget(buildScreen(contentId: '123', sourceId: 'A'));
      await tester.pump();

      verify(() => mockDetailCubit.loadContentDetail('123', sourceId: 'A'))
          .called(1);
    });

    testWidgets(
      'initial detail load uses matching preloaded card source when route source is absent',
      (tester) async {
        final preloaded = Content(
          id: '123',
          sourceId: 'A',
          title: 'Card A',
          coverUrl: 'https://cdn.example.com/a.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 10,
          imageUrls: const [],
          uploadDate: DateTime(2026),
        );

        await tester.pumpWidget(
          buildScreen(contentId: '123', preloadedContent: preloaded),
        );
        await tester.pump();

        verify(
          () => mockDetailCubit.loadContentDetail(
            '123',
            sourceId: 'A',
            preloadedContent: preloaded,
          ),
        ).called(1);
      },
    );

    testWidgets(
      'initial detail load falls back to active source snapshot when route and preloaded sources are absent',
      (tester) async {
        await tester.pumpWidget(buildScreen(contentId: '123'));
        await tester.pump();

        verify(() => mockDetailCubit.loadContentDetail('123', sourceId: 'B'))
            .called(1);
      },
    );

    testWidgets(
      'video loading shell uses VideoDetailLoadingView with matching Hero tag',
      (tester) async {
        when(() => mockDetailCubit.resolveVideoLayout('otakudesu'))
            .thenReturn(SourceVideoLayout.poster);

        await tester.pumpWidget(
          buildScreen(contentId: 'vid-1', sourceId: 'otakudesu'),
        );
        await tester.pump();

        expect(find.byType(VideoDetailLoadingView), findsOneWidget);
        final hero = tester.widget<Hero>(find.byType(Hero).first);
        expect(hero.tag, 'content-cover-vid-1');
      },
    );

    testWidgets(
      'video detail renders smart Resume CTA, episode list, server picker (>1), download gate, and related ratio',
      (tester) async {
        // Tall surface: the metadata section now renders above the CTA
        // row, pushing it past the default 800x600 cache extent.
        tester.view.physicalSize = const Size(800, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final mockWatchPlaybackCubit = _MockWatchPlaybackCubit();
        when(() => mockWatchPlaybackCubit.state)
            .thenReturn(const WatchPlaybackState());
        when(
          () => mockWatchPlaybackCubit.play(
            sourceId: any(named: 'sourceId'),
            contentId: any(named: 'contentId'),
            chapterId: any(named: 'chapterId'),
            chapterData: any(named: 'chapterData'),
            chapterTitle: any(named: 'chapterTitle'),
            title: any(named: 'title'),
            coverUrl: any(named: 'coverUrl'),
            selectedIndex: any(named: 'selectedIndex'),
            startOver: any(named: 'startOver'),
          ),
        ).thenAnswer((_) async {});

        const episodes = [
          core.Chapter(id: 'ep-1', title: 'Episode 1', url: '/ep-1'),
          core.Chapter(id: 'ep-2', title: 'Episode 2', url: '/ep-2'),
        ];
        final videoContent = Content(
          id: 'vid-1',
          sourceId: 'otakudesu',
          title: 'Anime Series',
          coverUrl: 'https://cdn.example.com/poster.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const ['Studio X'],
          language: 'id',
          pageCount: 0,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 8),
          chapters: episodes,
        );
        final relatedItem = Content(
          id: 'rel-1',
          sourceId: 'otakudesu',
          title: 'Related Anime',
          coverUrl: 'https://cdn.example.com/rel.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'id',
          pageCount: 0,
          imageUrls: const [],
          uploadDate: DateTime(2026, 12, 8),
        );
        const chapterData = core.ChapterData(
          images: [],
          videoSources: [
            core.VideoStreamSource(
              id: 'srv-1',
              url: 'https://cdn.example.com/ep1.mp4',
              kind: core.VideoStreamKind.progressive,
              label: '720p MP4',
            ),
            core.VideoStreamSource(
              id: 'srv-2',
              url: 'https://cdn.example.com/ep1.m3u8',
              kind: core.VideoStreamKind.hls,
              label: '1080p HLS',
            ),
          ],
        );

        when(() => mockDetailCubit.resolveVideoLayout('otakudesu'))
            .thenReturn(SourceVideoLayout.poster);
        when(() => mockDetailCubit.isFeatureEnabled('otakudesu', any()))
            .thenReturn(true);
        when(() => mockDetailCubit.getFeatureMaintenance('otakudesu', any()))
            .thenReturn(null);
        final mockCommentsCubit = _MockCommentsCubit();
        when(() => mockCommentsCubit.state).thenReturn(CommentsInitial());
        when(() => mockCommentsCubit.supportsCommentSubmission(any()))
            .thenReturn(false);
        when(() => mockDetailCubit.createCommentsCubit())
            .thenReturn(mockCommentsCubit);
        when(() => mockDetailCubit.resolveChapterDataForPlay(any()))
            .thenAnswer((_) async => chapterData);
        when(() => mockDetailCubit.state).thenReturn(
          DetailLoaded(
            content: videoContent,
            isFavorited: false,
            lastUpdated: DateTime(2026, 12, 8),
            relatedContent: [relatedItem],
            videoState: DetailVideoState(
              videoLayout: SourceVideoLayout.poster,
              selectedEpisodeId: 'ep-1',
              selectedChapterData: chapterData,
              watchEpisodes: [
                WatchProgress(
                  sourceId: 'otakudesu',
                  contentId: 'vid-1',
                  chapterId: 'ep-1',
                  chapterTitle: 'Episode 1',
                  positionMs: 125000,
                  durationMs: 1440000,
                  lastViewed: DateTime(2026, 12, 8),
                ),
              ],
            ),
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MultiBlocProvider(
              providers: [
                BlocProvider<SourceCubit>.value(value: mockSourceCubit),
                BlocProvider<DownloadBloc>.value(value: mockDownloadBloc),
                BlocProvider<SettingsCubit>.value(value: mockSettingsCubit),
                BlocProvider<WatchPlaybackCubit>.value(
                  value: mockWatchPlaybackCubit,
                ),
              ],
              child: DetailScreen(
                contentId: 'vid-1',
                sourceId: 'otakudesu',
                detailCubit: mockDetailCubit,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(VideoDetailView), findsOneWidget);
        // Varian B: video detail has no manga metadata card; the group
        // name survives only as the preserved tag-section group chip.
        expect(find.byType(DetailMetadataSection), findsNothing);
        expect(find.text('Studio X'), findsOneWidget);
        expect(find.byType(DetailContentView), findsNothing);
        expect(find.text('Resume Episode 1 · 2:05'), findsOneWidget);
        expect(find.text('720p MP4'), findsOneWidget);
        expect(find.text('1080p HLS'), findsOneWidget);
        expect(find.text('24:00'), findsOneWidget);
        expect(find.byIcon(Icons.download_rounded), findsOneWidget);

        await tester.tap(find.text('Resume Episode 1 · 2:05'));
        await tester.pump();

        verify(
          () => mockWatchPlaybackCubit.play(
            sourceId: 'otakudesu',
            contentId: 'vid-1',
            chapterId: 'ep-1',
            chapterData: chapterData,
            chapterTitle: 'Episode 1',
            title: 'Anime Series',
            coverUrl: 'https://cdn.example.com/poster.jpg',
            selectedIndex: 0,
            startOver: false,
          ),
        ).called(1);

        await tester.scrollUntilVisible(
          find.byType(DetailRelatedSection),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        final relatedSection = tester.widget<DetailRelatedSection>(
          find.byType(DetailRelatedSection),
        );
        expect(relatedSection.cardAspectRatio, closeTo(2 / 3, 0.001));
      },
    );

    testWidgets(
      'comic detail keeps DetailContentView and default portrait DetailRelatedSection',
      (tester) async {
        final comicContent = Content(
          id: 'comic-1',
          sourceId: 'nhentai',
          title: 'Comic Title',
          coverUrl: 'https://cdn.example.com/comic.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: 'en',
          pageCount: 24,
          imageUrls: const ['https://cdn.example.com/1.jpg'],
          uploadDate: DateTime(2026, 12, 8),
        );
        when(() => mockDetailCubit.resolveVideoLayout('nhentai'))
            .thenReturn(SourceVideoLayout.none);
        when(() => mockDetailCubit.isFeatureEnabled('nhentai', any()))
            .thenReturn(false);
        when(() => mockDetailCubit.state).thenReturn(
          DetailLoaded(
            content: comicContent,
            isFavorited: false,
            lastUpdated: DateTime(2026, 12, 8),
            videoState: const DetailVideoState(
              videoLayout: SourceVideoLayout.none,
            ),
          ),
        );

        await tester.pumpWidget(
          buildScreen(contentId: 'comic-1', sourceId: 'nhentai'),
        );
        await tester.pump();

        expect(find.byType(DetailContentView), findsOneWidget);
        expect(find.byType(VideoDetailView), findsNothing);
      },
    );
  });

  group('DetailScreen.resolveActionFailureMessageForTesting', () {
    Content sampleContent() => Content(
      id: 'sample-1',
      sourceId: 'enthunderscanscom',
      title: 'Sample',
      coverUrl: 'https://example.invalid/c.jpg',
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

    testWidgets(
      'distinguishes empty chapter, browser launch failure, and network error',
      (tester) async {
        late AppLocalizations l10n;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) {
                l10n = AppLocalizations.of(context)!;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        final emptyFailure = DetailActionFailure(
          message: 'Failed to load chapter images',
          content: sampleContent(),
          isFavorited: false,
          lastUpdated: DateTime(2026),
        );
        expect(
          DetailScreen.resolveActionFailureMessageForTesting(
            emptyFailure,
            l10n,
          ),
          l10n.failedLoadChapterImages,
        );

        final browserFailure = DetailActionFailure(
          message: 'failedOpenBrowser',
          content: sampleContent(),
          isFavorited: false,
          lastUpdated: DateTime(2026),
          error: MissingPluginException('No native bridge'),
        );
        expect(
          DetailScreen.resolveActionFailureMessageForTesting(
            browserFailure,
            l10n,
          ),
          l10n.failedToOpenBrowser,
        );

        final networkFailure = DetailActionFailure(
          message: 'failedOpenChapter',
          content: sampleContent(),
          isFavorited: false,
          lastUpdated: DateTime(2026),
          error: const SocketException('offline'),
        );
        expect(
          DetailScreen.resolveActionFailureMessageForTesting(
            networkFailure,
            l10n,
          ),
          l10n.errorNetwork,
        );
      },
    );
  });
}
