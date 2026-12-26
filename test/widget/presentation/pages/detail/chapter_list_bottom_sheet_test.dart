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
    String? initialLanguageKey,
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
          initialLanguageKey: initialLanguageKey,
        ),
      ),
    ),
  );

  testWidgets('defaults to unified All languages grouped view when null', (
    tester,
  ) async {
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

    expect(find.text('All languages • 4 loaded'), findsOneWidget);
    expect(find.text('3 variants'), findsOneWidget);
    expect(find.text('RAW'), findsOneWidget);
    expect(find.text('ScanTeamA'), findsOneWidget);
    expect(find.text('IndoScans'), findsOneWidget);
    expect(find.text('Chapter'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsNothing);
  });

  testWidgets('single-language quick filter shows Load more and All hides it', (
    tester,
  ) async {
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

    // All mode hides single-language load more.
    expect(find.text('Load more English'), findsNothing);

    await tester.tap(find.text('English  1'));
    await tester.pumpAndSettle();

    expect(find.text('English • 1 loaded'), findsOneWidget);
    expect(find.text('Load more English'), findsOneWidget);

    await tester.tap(find.text('All  2'));
    await tester.pumpAndSettle();

    expect(find.text('All languages • 2 loaded'), findsOneWidget);
    expect(find.text('Load more English'), findsNothing);
  });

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
        initialLanguageKey: 'en',
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Load more English'));
    await tester.pumpAndSettle();
    expect(find.text('Retry load more'), findsOneWidget);

    await tester.tap(find.text('Indonesian  1'));
    await tester.pumpAndSettle();
    expect(find.text('Retry load more'), findsNothing);
    expect(find.text('Load more Indonesian'), findsOneWidget);

    await tester.tap(find.text('English  1'));
    await tester.pumpAndSettle();
    expect(find.text('Retry load more'), findsOneWidget);
  });
}
