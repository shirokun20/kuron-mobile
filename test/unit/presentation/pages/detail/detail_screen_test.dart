import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart' as core;
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/blocs/download/download_bloc.dart';
import 'package:nhasixapp/presentation/cubits/detail/detail_cubit.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/pages/detail/detail_screen.dart';

class _MockDetailCubit extends MockCubit<DetailState> implements DetailCubit {}

class _MockSourceCubit extends MockCubit<SourceState> implements SourceCubit {}

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

class _MockSettingsCubit extends MockCubit<SettingsState>
    implements SettingsCubit {}

class _MockContentSource extends Mock implements core.ContentSource {}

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

        verify(() => mockDetailCubit.loadContentDetail('123', sourceId: 'A'))
            .called(1);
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
  });
}
