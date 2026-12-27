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
    'ja' => 'Japanese',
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
      onViewAll: () {},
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
      onViewAll: () {},
      formatDate: (_) => 'today',
      formatLanguageLabel: label,
      canDownload: false,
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

  testWidgets('shows all languages unified with no mini language chips', (
    tester,
  ) async {
    await tester.pumpWidget(
      section(
        content([
          chapter('en-1', 'English 1', 'english'),
          chapter('en-2', 'English 2', 'en-US'),
          chapter('id-1', 'Indonesian 1', 'id'),
        ]),
      ),
    );

    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('All languages • 3 loaded'), findsOneWidget);
    expect(find.text('English 1'), findsOneWidget);
    expect(find.text('English 2'), findsOneWidget);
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

  testWidgets('shows loading state when chapters are empty', (tester) async {
    await tester.pumpWidget(loadingSection(content(const [])));

    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('Loading... chapters'), findsOneWidget);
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

  testWidgets('keeps regional language codes separate in unified view', (
    tester,
  ) async {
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

    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('PT'), findsOneWidget);
    expect(find.text('PT-BR'), findsOneWidget);
    expect(find.text('ES'), findsOneWidget);
    expect(find.text('ES-LA'), findsOneWidget);
  });

  testWidgets('header count reflects all loaded chapters in unified view', (
    tester,
  ) async {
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

    expect(find.text('All languages • 3 loaded'), findsOneWidget);
    expect(headerBadge('3'), findsOneWidget);
  });

  testWidgets('shows Volume copy and empty state when volume list is empty', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        DetailChapterSection(
          content: content(const []),
          chapterHistory: const {},
          onChapterTap: (_) {},
          onViewAll: () {},
          formatDate: (_) => 'today',
          formatLanguageLabel: label,
          canDownload: false,
          isVolumeMode: true,
        ),
      ),
    );

    expect(find.text('Volumes'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('No volumes found.'), findsOneWidget);
  });

  testWidgets(
    'unified view groups variants by language subheaders and skips fake uploader',
    (tester) async {
      Chapter? tapped;
      var viewAllTapped = false;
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
                id: 'ja-1',
                title: 'Chapter 62 JP',
                url: '/ja-1',
                language: 'ja',
                scanGroup: 'JPTeam',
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
            onViewAll: () => viewAllTapped = true,
            formatDate: (_) => 'today',
            formatLanguageLabel: label,
            canDownload: false,
          ),
        ),
      );

      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('All languages • 5 loaded'), findsOneWidget);
      expect(find.text('EN • ID • JA'), findsOneWidget);
      expect(find.text('4 variants'), findsOneWidget);
      expect(find.text('English (EN) · 2'), findsOneWidget);
      expect(find.text('Indonesian (ID) · 1'), findsOneWidget);
      expect(find.text('Japanese (JA) · 1'), findsOneWidget);
      expect(find.text('RAW'), findsOneWidget);
      expect(find.text('CoolScans'), findsOneWidget);
      expect(find.text('IndoTeam'), findsOneWidget);
      expect(find.text('JPTeam'), findsOneWidget);
      expect(find.text('Chapter'), findsNothing);
      // Variant rows inside ChapterGroupedCard must NOT repeat EN/ID/JA badges.
      // Only the single-variant Chapter 61 row shows its EN pill.
      expect(find.text('EN'), findsOneWidget);
      expect(find.text('ID'), findsNothing);
      expect(find.text('JA'), findsNothing);

      await tester.tap(find.text('Chapter 62: The Duel'));
      await tester.pumpAndSettle();
      expect(tapped?.id, 'en-tl');

      await tester.ensureVisible(find.text('View All Chapters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('View All Chapters'));
      await tester.pumpAndSettle();
      expect(viewAllTapped, isTrue);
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
    expect(find.text('English (EN) · 2'), findsOneWidget);
    expect(find.text('Chapter 62 Alpha'), findsOneWidget);
    expect(find.text('Chapter 62 Beta'), findsOneWidget);

    await tester.tap(find.text('Chapter 62'));
    await tester.pumpAndSettle();

    expect(find.text('English (EN) · 2'), findsNothing);
    expect(find.text('Chapter 62 Alpha'), findsNothing);
    expect(find.text('Chapter 62 Beta'), findsNothing);

    await tester.tap(find.text('Chapter 62'));
    await tester.pumpAndSettle();

    expect(find.text('English (EN) · 2'), findsOneWidget);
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
                onViewAll: () {},
                formatDate: (_) => 'today',
                formatLanguageLabel: label,
                canDownload: false,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('EN • ID'), findsOneWidget);
    expect(find.text('English (EN) · 1'), findsOneWidget);
    expect(find.text('Indonesian (ID) · 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('does not duplicate code when label already includes (CODE)', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        DetailChapterSection(
          content: content([
            chapter('en-1', 'Chapter 62 Alpha', 'en'),
            chapter('en-2', 'Chapter 62 Beta', 'en'),
          ]),
          chapterHistory: const {},
          onChapterTap: (_) {},
          onViewAll: () {},
          formatDate: (_) => 'today',
          formatLanguageLabel: (k) => 'English (${k.toUpperCase()})',
          canDownload: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('English (EN) · 2'), findsOneWidget);
    expect(find.text('English (EN) (EN) · 2'), findsNothing);
  });
}
