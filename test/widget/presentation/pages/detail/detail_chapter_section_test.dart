import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/detail/widgets/detail_info_sections.dart';

class MockRemoteConfigService extends Mock implements RemoteConfigService {}

void main() {
  setUp(() async {
    await getIt.reset();
    final mockConfig = MockRemoteConfigService();
    when(() => mockConfig.getRawConfig(any())).thenReturn({});
    getIt.registerSingleton<RemoteConfigService>(mockConfig);
  });

  Chapter chapter(String id, String title, String language) =>
      Chapter(id: id, title: title, url: '/$id', language: language);

  Content content(List<Chapter> chapters) => Content(
    id: 'series',
    sourceId: 'mangadex',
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

  String label(String key) => switch (key) {
    'en' => 'English',
    'id' => 'Indonesian',
    'es' => 'Spanish',
    'es-la' => 'Spanish',
    'pt' => 'Portuguese',
    'pt-br' => 'Portuguese',
    _ => 'Language',
  };

  Widget wrap(Widget child) => MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  Widget section(Content content) => wrap(
    DetailChapterSection(
      content: content,
      chapterHistory: const {},
      onChapterTap: (_) {},
      onViewAll: (_) {},
      formatDate: (_) => 'today',
      formatLanguageLabel: label,
      canDownload: false,
    ),
  );

  Widget loadingSection(Content content) => wrap(
    DetailChapterSection(
      content: content,
      chapterHistory: const {},
      onChapterTap: (_) {},
      onViewAll: (_) {},
      formatDate: (_) => 'today',
      formatLanguageLabel: label,
      canDownload: false,
      availableLanguageKeys: const ['en', 'es'],
      selectedLanguageKey: 'es',
      isLoadingSelectedLanguage: true,
    ),
  );

  Widget relatedSection(List<Content> items) => wrap(
    DetailRelatedSection(
      title: 'More Like This',
      items: items,
      onTap: (_) {},
      shouldBlurCover: (_) => false,
      resolveHeaders: (_) => null,
    ),
  );

  testWidgets('shows language chips and switches preview lane', (tester) async {
    await tester.pumpWidget(
      section(
        content([
          chapter('en-1', 'English 1', 'english'),
          chapter('en-2', 'English 2', 'en-US'),
          chapter('id-1', 'Indonesian 1', 'id'),
        ]),
      ),
    );

    expect(find.text('English  2'), findsOneWidget);
    expect(find.text('Indonesian  1'), findsOneWidget);
    expect(find.text('English 1'), findsOneWidget);
    expect(find.text('Indonesian 1'), findsNothing);

    await tester.tap(find.text('Indonesian  1'));
    await tester.pumpAndSettle();

    expect(find.text('English 1'), findsNothing);
    expect(find.text('Indonesian 1'), findsOneWidget);
  });

  testWidgets('keeps single-language section non-tabbed', (tester) async {
    await tester.pumpWidget(
      section(
        content([
          chapter('en-1', 'English 1', 'en'),
          chapter('en-2', 'English 2', 'english'),
        ]),
      ),
    );

    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('English 1'), findsOneWidget);
    expect(find.text('English 2'), findsOneWidget);
  });

  testWidgets('shows lazy language chips and loading state for unloaded lane', (
    tester,
  ) async {
    await tester.pumpWidget(
      loadingSection(
        content([
          chapter('en-1', 'English 1', 'en'),
          chapter('en-2', 'English 2', 'english'),
        ]),
      ),
    );

    expect(find.text('English  2'), findsOneWidget);
    expect(find.text('Language'), findsNothing);
    expect(find.text('Loading... Spanish'), findsOneWidget);
    expect(find.text('English 1'), findsNothing);
  });

  testWidgets('renders coverless related items as a simple list', (
    tester,
  ) async {
    await tester.pumpWidget(
      relatedSection([
        Content(
          id: 'one',
          sourceId: 'mangafire',
          title: 'One Piece: Naoshi Komi Covers Vivi\'s Adventure',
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
        Content(
          id: 'two',
          sourceId: 'mangafire',
          title: 'ONE PIECE x Toriko',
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
      ]),
    );

    expect(find.byIcon(Icons.broken_image), findsNothing);
    expect(find.byIcon(Icons.menu_book_rounded), findsNWidgets(2));
    expect(find.text('ONE PIECE x Toriko'), findsOneWidget);
  });

  testWidgets('keeps regional language lanes separate', (tester) async {
    await tester.pumpWidget(
      section(
        content([
          chapter('pt-1', 'Portuguese 1', 'pt'),
          chapter('ptbr-1', 'Portuguese BR 1', 'pt-BR'),
          chapter('es-1', 'Spanish 1', 'es'),
          chapter('esla-1', 'Spanish LA 1', 'es-LA'),
        ]),
      ),
    );

    expect(find.text('Portuguese  1'), findsNWidgets(2));
    expect(find.text('Spanish  1'), findsNWidgets(2));
  });

  testWidgets('highlights the search-requested language chip', (tester) async {
    await tester.pumpWidget(
      wrap(
        DetailChapterSection(
          content: content([
            chapter('en-1', 'English 1', 'en'),
            chapter('id-1', 'Indonesian 1', 'id'),
          ]),
          chapterHistory: const {},
          onChapterTap: (_) {},
          onViewAll: (_) {},
          formatDate: (_) => 'today',
          formatLanguageLabel: label,
          canDownload: false,
          availableLanguageKeys: const ['en', 'id'],
          selectedLanguageKey: 'id',
        ),
      ),
    );

    final chips = tester
        .widgetList<ChoiceChip>(find.byType(ChoiceChip))
        .toList();
    ChoiceChip chipFor(String text) =>
        chips.firstWhere((chip) => (chip.label as Text).data == text);
    expect(chipFor('Indonesian  1').selected, isTrue);
    expect(chipFor('English  1').selected, isFalse);

    // Preview follows the requested lane.
    expect(find.text('Indonesian 1'), findsOneWidget);
    expect(find.text('English 1'), findsNothing);
  });

  testWidgets('falls back to English when the requested language is missing', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        DetailChapterSection(
          content: content([
            chapter('en-1', 'English 1', 'en'),
            chapter('id-1', 'Indonesian 1', 'id'),
          ]),
          chapterHistory: const {},
          onChapterTap: (_) {},
          onViewAll: (_) {},
          formatDate: (_) => 'today',
          formatLanguageLabel: label,
          canDownload: false,
          availableLanguageKeys: const ['en', 'id'],
          selectedLanguageKey: 'fr',
        ),
      ),
    );

    final chips = tester
        .widgetList<ChoiceChip>(find.byType(ChoiceChip))
        .toList();
    ChoiceChip chipFor(String text) =>
        chips.firstWhere((chip) => (chip.label as Text).data == text);
    expect(chipFor('English  1').selected, isTrue);
    expect(chipFor('Indonesian  1').selected, isFalse);

    expect(find.text('English 1'), findsOneWidget);
    expect(find.text('Indonesian 1'), findsNothing);
  });

  testWidgets('header count matches selected language lane', (tester) async {
    Finder headerBadge(String count) => find.byWidgetPredicate(
      (widget) =>
          widget is Text &&
          widget.data == count &&
          widget.style?.fontWeight == FontWeight.w800,
    );

    await tester.pumpWidget(
      section(
        content([
          chapter('en-1', 'English 1', 'en'),
          chapter('en-2', 'English 2', 'en'),
          chapter('id-1', 'Indonesian 1', 'id'),
        ]),
      ),
    );

    expect(find.text('English • 2 loaded'), findsOneWidget);
    expect(headerBadge('2'), findsOneWidget);
    expect(headerBadge('3'), findsNothing);

    await tester.tap(find.text('Indonesian  1'));
    await tester.pumpAndSettle();

    expect(find.text('Indonesian • 1 loaded'), findsOneWidget);
    expect(headerBadge('1'), findsOneWidget);
    expect(headerBadge('3'), findsNothing);
  });

  testWidgets('shows Volume copy and empty state on empty volume lane', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        DetailChapterSection(
          content: content([chapter('en-1', 'Volume 1', 'en')]),
          chapterHistory: const {},
          onChapterTap: (_) {},
          onViewAll: (_) {},
          formatDate: (_) => 'today',
          formatLanguageLabel: label,
          canDownload: false,
          availableLanguageKeys: const ['en', 'ja'],
          selectedLanguageKey: 'ja',
          isVolumeMode: true,
        ),
      ),
    );

    expect(find.text('Volumes'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('No volumes found.'), findsOneWidget);
  });

  testWidgets(
    'All chip shows unified grouped variants and skips fake uploader',
    (tester) async {
      Chapter? tapped;
      await tester.pumpWidget(
        wrap(
          DetailChapterSection(
            content: content([
              Chapter(
                id: 'en-raw',
                title: 'Chapter 62 (RAW)',
                url: '/en-raw',
                language: 'en',
                scanGroup: 'Chapter',
              ),
              Chapter(
                id: 'en-tl',
                title: 'Chapter 62: The Duel',
                url: '/en-tl',
                language: 'en',
                scanGroup: 'CoolScans',
              ),
              Chapter(
                id: 'id-1',
                title: 'Chapter 62',
                url: '/id-1',
                language: 'id',
                scanGroup: 'IndoTeam',
              ),
              Chapter(
                id: 'en-61',
                title: 'Chapter 61',
                url: '/en-61',
                language: 'en',
                scanGroup: 'Chapter',
              ),
            ]),
            chapterHistory: const {},
            onChapterTap: (c) => tapped = c,
            onViewAll: (_) {},
            formatDate: (_) => 'today',
            formatLanguageLabel: label,
            canDownload: false,
          ),
        ),
      );

      await tester.tap(find.text('All  4'));
      await tester.pumpAndSettle();

      expect(find.text('All languages • 4 loaded'), findsOneWidget);
      expect(find.text('3 variants'), findsOneWidget);
      expect(find.text('RAW'), findsOneWidget);
      expect(find.text('CoolScans'), findsOneWidget);
      expect(find.text('IndoTeam'), findsOneWidget);
      expect(find.text('Chapter'), findsNothing);
      expect(find.text('EN'), findsWidgets);
      expect(find.text('ID'), findsWidgets);

      await tester.tap(find.text('Chapter 62: The Duel'));
      await tester.pumpAndSettle();
      expect(tapped?.id, 'en-tl');
    },
  );

  testWidgets('multi-variant group collapses and expands on header tap', (
    tester,
  ) async {
    await tester.pumpWidget(
      section(
        content([
          chapter('en-1', 'Chapter 62 Alpha', 'en'),
          chapter('en-2', 'Chapter 62 Beta', 'en'),
        ]),
      ),
    );

    expect(find.text('2 variants'), findsOneWidget);
    expect(find.text('Chapter 62 Alpha'), findsOneWidget);
    expect(find.text('Chapter 62 Beta'), findsOneWidget);

    await tester.tap(find.text('Chapter 62'));
    await tester.pumpAndSettle();

    expect(find.text('Chapter 62 Alpha'), findsNothing);
    expect(find.text('Chapter 62 Beta'), findsNothing);

    await tester.tap(find.text('Chapter 62'));
    await tester.pumpAndSettle();

    expect(find.text('Chapter 62 Alpha'), findsOneWidget);
    expect(find.text('Chapter 62 Beta'), findsOneWidget);
  });

  testWidgets('renders safely at 320dp width and 2.0 text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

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
          child: Scaffold(
            body: SingleChildScrollView(
              child: DetailChapterSection(
                content: content([
                  Chapter(
                    id: 'en-raw',
                    title: 'Chapter 62 (RAW) Very Long Chapter Title For Test',
                    url: '/en-raw',
                    language: 'en',
                    scanGroup: 'Very Long Scanlation Group Name',
                  ),
                  Chapter(
                    id: 'id-1',
                    title: 'Chapter 62',
                    url: '/id-1',
                    language: 'id',
                    scanGroup: 'IndoTeam',
                  ),
                ]),
                chapterHistory: const {},
                onChapterTap: (_) {},
                onViewAll: (_) {},
                formatDate: (_) => 'today',
                formatLanguageLabel: label,
                canDownload: false,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('All  2'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
