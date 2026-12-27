import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';
import 'package:nhasixapp/presentation/detail/widgets/chapter_list_bottom_sheet.dart';
import 'package:nhasixapp/presentation/widgets/download_button_widget.dart';

class MockDetailCubit extends Mock implements DetailCubit {}

class MockDownloadBloc extends Mock implements DownloadBloc {}

class MockRemoteConfigService extends Mock implements RemoteConfigService {}

void main() {
  late MockDetailCubit mockDetailCubit;

  setUpAll(() {
    registerFallbackValue(
      const Chapter(id: 'fallback', title: 'Fallback', url: '/fallback'),
    );
  });

  setUp(() {
    mockDetailCubit = MockDetailCubit();
    when(() => mockDetailCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => mockDetailCubit.state).thenReturn(DetailInitial());
    when(() => mockDetailCubit.isFeatureEnabled(any(), any()))
        .thenReturn(false);
    when(
      () => mockDetailCubit.isChapterLaneFullyLoaded(
        sourceId: any(named: 'sourceId'),
        languageKey: any(named: 'languageKey'),
        scanGroup: any(named: 'scanGroup'),
      ),
    ).thenReturn(false);
    when(() => mockDetailCubit.openChapter(any())).thenAnswer((_) async {});
    when(
      () => mockDetailCubit.resolveLanguageLabel(
        any(),
        defaultLabel: any(named: 'defaultLabel'),
      ),
    ).thenAnswer((invocation) {
      final code = invocation.positionalArguments.first as String;
      return switch (code) {
        'en' => 'English',
        'id' => 'Indonesian',
        'es-la' => 'Spanish LA',
        _ => invocation.namedArguments[#defaultLabel] as String,
      };
    });
  });

  Content makeContent(List<Chapter> chapters, {String sourceId = 'mangadex'}) =>
      Content(
        id: 'series-1',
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
        chapters: chapters,
      );

  Widget wrapSheet({
    required Content content,
    List<String>? availableLanguageKeys,
    String? initialScanGroup,
    double width = 400,
  }) => MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: MediaQuery(
      data: MediaQueryData(size: Size(width, 800)),
      child: Scaffold(
        body: ChapterListBottomSheet(
          content: content,
          detailCubit: mockDetailCubit,
          initialScanGroup: initialScanGroup,
          availableLanguageKeys: availableLanguageKeys,
        ),
      ),
    ),
  );

  testWidgets(
    'defaults to unified All languages grouped view with no mini language chips',
    (tester) async {
      final chapters = [
        const Chapter(
          id: 'en-raw',
          title: 'Chapter 62 (RAW)',
          url: '/en-raw',
          language: 'en',
          scanGroup: 'Chapter',
        ),
        const Chapter(
          id: 'en-tl',
          title: 'Chapter 62: Fight',
          url: '/en-tl',
          language: 'en',
          scanGroup: 'ScanTeamA',
        ),
        const Chapter(
          id: 'id-1',
          title: 'Chapter 62',
          url: '/id-1',
          language: 'id',
          scanGroup: 'IndoScans',
        ),
        const Chapter(
          id: 'en-61',
          title: 'Chapter 61',
          url: '/en-61',
          language: 'en',
          scanGroup: 'Chapter',
        ),
      ];

      await tester.pumpWidget(wrapSheet(content: makeContent(chapters)));
      await tester.pumpAndSettle();

      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('All languages • 4 loaded'), findsOneWidget);
      expect(find.text('EN • ID'), findsOneWidget);
      expect(find.text('3 variants'), findsOneWidget);
      expect(find.text('English (EN) · 2'), findsOneWidget);
      expect(find.text('Indonesian (ID) · 1'), findsOneWidget);
      expect(find.text('RAW'), findsOneWidget);
      expect(find.text('ScanTeamA'), findsOneWidget);
      expect(find.text('IndoScans'), findsOneWidget);
      expect(find.text('Chapter'), findsNothing);
      // Variant rows inside ChapterGroupedCard do not repeat EN/ID badges.
      expect(find.text('EN'), findsNothing);
      expect(find.text('ID'), findsNothing);

      // Scroll to the single-variant Chapter 61 row which shows EN inline in subtitle.
      await tester.scrollUntilVisible(
        find.text('Chapter 61'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('EN'), findsOneWidget);
      expect(find.text('ID'), findsNothing);
    },
  );

  testWidgets(
    'unified All mode shows ONE unified Load more button with count and partial language subtitle',
    (tester) async {
      final chapters = [
        const Chapter(
          id: 'en-1',
          title: 'Chapter 1',
          url: '/en-1',
          language: 'en',
        ),
        const Chapter(
          id: 'id-1',
          title: 'Chapter 1',
          url: '/id-1',
          language: 'id',
        ),
      ];

      await tester.pumpWidget(
        wrapSheet(
          content: makeContent(chapters, sourceId: 'mangafire'),
          availableLanguageKeys: const ['en', 'id', 'es-la'],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('2/3 languages • 2 loaded'), findsOneWidget);
      expect(find.text('Load more (3 languages)'), findsOneWidget);
      expect(find.text('Load more English'), findsNothing);
      expect(find.text('Load more Indonesian'), findsNothing);
      expect(find.text('Load more Spanish LA'), findsNothing);
    },
  );

  testWidgets(
    'single loaded lane with unloaded advertised languages does not look EN-only',
    (tester) async {
      final chapters = [
        const Chapter(
          id: 'en-1',
          title: 'Vol 1',
          url: '/en-1',
          language: 'en',
          scanGroup: 'Volume',
        ),
      ];

      await tester.pumpWidget(
        wrapSheet(
          content: makeContent(chapters, sourceId: 'mangafire'),
          initialScanGroup: 'Volume',
          availableLanguageKeys: const ['en', 'es-la', 'ja'],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('English loaded • 2 more available'), findsOneWidget);
      expect(find.text('English • 1 loaded'), findsNothing);
    },
  );

  testWidgets(
    'hides Load more button when all eligible lanes are already fully loaded',
    (tester) async {
      when(
        () => mockDetailCubit.isChapterLaneFullyLoaded(
          sourceId: 'mangafire',
          languageKey: any(named: 'languageKey'),
          scanGroup: any(named: 'scanGroup'),
        ),
      ).thenReturn(true);

      final chapters = [
        const Chapter(id: 'en-1', title: 'Vol 1', url: '/en-1', language: 'en'),
      ];

      await tester.pumpWidget(
        wrapSheet(
          content: makeContent(chapters, sourceId: 'mangafire'),
          availableLanguageKeys: const ['en'],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(FilledButton), findsNothing);
    },
  );

  testWidgets('groups >5 variants start collapsed and render safely at 320dp', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final chapters = [
      for (var i = 1; i <= 7; i++)
        Chapter(
          id: 'v-$i',
          title: 'Chapter 62 Variant $i',
          url: '/v-$i',
          language: i.isEven ? 'id' : 'en',
          scanGroup: 'Group $i',
        ),
    ];

    await tester.pumpWidget(
      wrapSheet(content: makeContent(chapters), width: 320),
    );
    await tester.pumpAndSettle();

    expect(find.text('7 variants'), findsOneWidget);
    expect(find.text('Chapter 62 Variant 1'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Chapter 62'));
    await tester.pumpAndSettle();

    expect(find.text('English (EN) · 4'), findsOneWidget);
    expect(find.text('Indonesian (ID) · 3'), findsOneWidget);
    expect(find.text('Chapter 62 Variant 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'download-enabled sheet hides download on external variant and fits 320dp @ 2x',
    (tester) async {
      await getIt.reset();
      final mockConfig = MockRemoteConfigService();
      when(() => mockConfig.getRawConfig(any())).thenReturn({});
      getIt.registerSingleton<RemoteConfigService>(mockConfig);

      final mockDownloadBloc = MockDownloadBloc();
      when(() => mockDownloadBloc.stream)
          .thenAnswer((_) => const Stream.empty());
      when(() => mockDownloadBloc.state).thenReturn(const DownloadInitial());
      when(() => mockDetailCubit.isFeatureEnabled(any(), any()))
          .thenReturn(true);

      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final chapters = [
        const Chapter(
          id: 'readable-1',
          title: 'Chapter 62 Readable Long Title',
          url: '/readable-1',
          language: 'en',
          scanGroup: 'ScanTeam',
        ),
        const Chapter(
          id: 'external-1',
          title: 'Chapter 62 External Official',
          url: '/external-1',
          language: 'en',
          externalUrl: 'https://example.com/ch62',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 900),
              textScaler: TextScaler.linear(2.0),
            ),
            child: BlocProvider<DownloadBloc>.value(
              value: mockDownloadBloc,
              child: Scaffold(
                body: ChapterListBottomSheet(
                  content: makeContent(chapters),
                  detailCubit: mockDetailCubit,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(DownloadButtonWidget), findsOneWidget);
      final dlSize = tester.getSize(find.byType(DownloadButtonWidget));
      expect(dlSize.width, greaterThanOrEqualTo(48));
      expect(dlSize.height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('load more retry error stays scoped to its language lane', (
    tester,
  ) async {
    when(
      () => mockDetailCubit.loadMoreChaptersForBottomSheet(
        contentId: any(named: 'contentId'),
        sourceId: any(named: 'sourceId'),
        languageKey: 'en',
        currentChapters: any(named: 'currentChapters'),
        scanGroup: any(named: 'scanGroup'),
        page: any(named: 'page'),
      ),
    ).thenThrow(Exception('boom'));
    when(
      () => mockDetailCubit.loadMoreChaptersForBottomSheet(
        contentId: any(named: 'contentId'),
        sourceId: any(named: 'sourceId'),
        languageKey: 'id',
        currentChapters: any(named: 'currentChapters'),
        scanGroup: any(named: 'scanGroup'),
        page: any(named: 'page'),
      ),
    ).thenAnswer(
      (_) async =>
          (newChapters: const <Chapter>[], isFullyLoaded: true, nextPage: 2),
    );

    final chapters = [
      const Chapter(
        id: 'en-1',
        title: 'Chapter 1',
        url: '/en-1',
        language: 'en',
      ),
      const Chapter(
        id: 'id-1',
        title: 'Chapter 1',
        url: '/id-1',
        language: 'id',
      ),
    ];

    await tester.pumpWidget(
      wrapSheet(content: makeContent(chapters, sourceId: 'mangafire')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ChoiceChip), findsNothing);
    await tester.tap(find.text('Load more (2 languages)'));
    await tester.pumpAndSettle();
    expect(find.text('Retry English'), findsOneWidget);
    expect(find.text('Failed: English'), findsOneWidget);
  });
}
