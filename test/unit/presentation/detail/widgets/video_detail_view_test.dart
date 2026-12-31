// Widget tests for the Varian A video detail layout: compact meta
// chips (Source / Status / Duration / Episodes), inline creator pills
// (Author / Artist / Studio / Uploader) above Watch Now with routed
// tappable pills vs unrouted dashed info pills, and no manga metadata
// card ("Content Information" / "Chapters" / "Favorites").
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/constants/colors_const.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/detail/state/detail_video_state.dart';
import 'package:nhasixapp/presentation/detail/widgets/video_detail_view.dart';

Content _content({
  String? duration = '12:40',
  bool withEpisodes = true,
  int episodeCount = 3,
  String synopsis = 'A synopsis.',
}) {
  return Content(
    id: '123/some-dir',
    sourceId: 'somevideo',
    title: 'Some Video',
    coverUrl: 'https://cdn.example.com/cover.jpg',
    tags: const [
      Tag(id: 1, name: 'alice', type: 'uploader', count: 1),
      Tag(id: 2, name: 'Studio A', type: 'studio', count: 1),
      Tag(id: 3, name: 'Author A', type: 'author', count: 1),
      Tag(id: 4, name: 'Artist A', type: 'artist', count: 1),
    ],
    artists: const ['Artist A'],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: 'en',
    pageCount: 1,
    imageUrls: const [],
    uploadDate: DateTime(2026, 1, 2),
    subTitle: synopsis,
    duration: duration,
    chapters: withEpisodes
        ? [
            for (var i = 1; i <= episodeCount; i++)
              Chapter(id: 'e$i', title: 'Episode $i', url: 'https://x/$i'),
          ]
        : const [],
  );
}

Widget _pump({
  required Content content,
  List<VideoCreatorRowData> creatorRows = const [],
  double textScale = 1.0,
  ThemeData? theme,
}) {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  return MaterialApp(
    theme: theme,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(
      body: VideoDetailView(
        scrollController: controller,
        isOfflineMode: false,
        content: content,
        headerImageUrl: 'https://cdn.example.com/cover.jpg',
        videoState: const DetailVideoState(),
        onBack: () {},
        onGoOnline: () {},
        appBarActions: const [],
        onPlayCta: (_) {},
        onEpisodeTap: (_) {},
        onInspectEpisodeServers: (_) {},
        onToggleEpisodeSort: () {},
        onSelectServerIndex: (_) {},
        canDownload: false,
        creatorRows: creatorRows,
      ),
    ),
  );
}

Future<void> _pumpAt(
  WidgetTester tester,
  Widget widget, {
  required Size size,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(widget);
  await tester.pump();
}

double _contrast(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

List<VideoCreatorRowData> _allRoleRows({bool routed = true}) => [
  VideoCreatorRowData(
    type: 'author',
    label: 'Author',
    entries: [
      VideoCreatorEntry(
        type: 'author',
        name: 'Author A',
        onTap: routed ? () {} : null,
      ),
    ],
  ),
  VideoCreatorRowData(
    type: 'artist',
    label: 'Artist',
    entries: [
      VideoCreatorEntry(
        type: 'artist',
        name: 'Artist A',
        onTap: routed ? () {} : null,
      ),
    ],
  ),
  VideoCreatorRowData(
    type: 'studio',
    label: 'Studio',
    entries: [
      VideoCreatorEntry(
        type: 'studio',
        name: 'Studio A',
        onTap: routed ? () {} : null,
      ),
    ],
  ),
  VideoCreatorRowData(
    type: 'uploader',
    label: 'Uploader',
    entries: [
      VideoCreatorEntry(
        type: 'uploader',
        name: 'alice',
        onTap: routed ? () {} : null,
      ),
    ],
  ),
];

const _rolePairs = [
  ('AUTHOR', 'Author A'),
  ('ARTIST', 'Artist A'),
  ('STUDIO', 'Studio A'),
  ('UPLOADER', 'alice'),
];

void main() {
  setUpAll(() {
    if (!getIt.isRegistered<Logger>()) {
      getIt.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  testWidgets('Varian A: chips + creator pills + Watch Now, no manga card', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      _pump(
        content: _content(),
        creatorRows: [
          VideoCreatorRowData(
            type: 'author',
            label: 'Author',
            entries: [VideoCreatorEntry(type: 'author', name: 'Author A')],
          ),
          VideoCreatorRowData(
            type: 'artist',
            label: 'Artist',
            entries: [VideoCreatorEntry(type: 'artist', name: 'Artist A')],
          ),
          VideoCreatorRowData(
            type: 'studio',
            label: 'Studio',
            entries: [VideoCreatorEntry(type: 'studio', name: 'Studio A')],
          ),
          VideoCreatorRowData(
            type: 'uploader',
            label: 'Uploader',
            entries: const [VideoCreatorEntry(type: 'uploader', name: 'alice')],
          ),
        ],
      ),
      size: const Size(800, 2400),
    );

    // Compact meta chips: source, duration, episodes count, upload date.
    expect(find.text('somevideo'), findsOneWidget);
    expect(find.text('12:40'), findsOneWidget);
    expect(find.text('3 Episodes'), findsOneWidget);
    expect(find.text('2026-01-02'), findsOneWidget);
    // No manga metadata card vocabulary.
    expect(find.text('Content Information'), findsNothing);
    expect(find.textContaining('Chapters'), findsNothing);
    expect(find.text('Favorites'), findsNothing);
    expect(find.text('Watch Now'), findsOneWidget);
    // All four roles render as inline pills above Watch Now.
    expect(find.text('AUTHOR'), findsOneWidget);
    expect(find.text('ARTIST'), findsOneWidget);
    expect(find.text('STUDIO'), findsOneWidget);
    expect(find.text('UPLOADER'), findsOneWidget);
    expect(find.text('Author A'), findsOneWidget);
    expect(find.text('Artist A'), findsOneWidget);
    expect(find.text('Studio A'), findsOneWidget);
    expect(find.text('alice'), findsOneWidget);
    expect(find.text('A synopsis.'), findsOneWidget);
    // Order: chips above creator pills above Watch Now above synopsis.
    final chipsY = tester.getTopLeft(find.text('12:40')).dy;
    final studioY = tester.getTopLeft(find.text('Studio A')).dy;
    final watchY = tester.getTopLeft(find.text('Watch Now')).dy;
    final synopsisY = tester.getTopLeft(find.text('A synopsis.')).dy;
    expect(chipsY, lessThan(studioY));
    expect(studioY, lessThan(watchY));
    expect(watchY, lessThan(synopsisY));
    expect(tester.takeException(), isNull);
  });

  testWidgets('episode chip omitted when count unknown', (tester) async {
    await _pumpAt(
      tester,
      _pump(content: _content(withEpisodes: false, duration: null)),
      size: const Size(800, 2400),
    );
    expect(find.textContaining('Episodes'), findsNothing);
    expect(find.text('12:40'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('routed pill taps through; unrouted pill is dashed and inert', (
    tester,
  ) async {
    final tapped = <String>[];
    await _pumpAt(
      tester,
      _pump(
        content: _content(),
        creatorRows: [
          VideoCreatorRowData(
            type: 'studio',
            label: 'Studio',
            entries: [
              VideoCreatorEntry(
                type: 'studio',
                name: 'Studio A',
                onTap: () => tapped.add('studio'),
              ),
            ],
          ),
          VideoCreatorRowData(
            type: 'uploader',
            label: 'Uploader',
            entries: const [VideoCreatorEntry(type: 'uploader', name: 'alice')],
          ),
        ],
      ),
      size: const Size(800, 2400),
    );

    final routedKey = const ValueKey('video-creator-studio-Studio A');
    final unroutedKey = const ValueKey('video-creator-uploader-alice');
    expect(find.byKey(routedKey), findsOneWidget);
    expect(find.byKey(unroutedKey), findsOneWidget);
    // Routed: InkWell tap surface + trailing chevron present.
    expect(
      find.descendant(
        of: find.byKey(routedKey),
        matching: find.byType(InkWell),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(routedKey),
        matching: find.byIcon(Icons.chevron_right_rounded),
      ),
      findsOneWidget,
    );
    // Unrouted: no InkWell or chevron anywhere in the pill, dashed
    // painter instead.
    expect(
      find.descendant(
        of: find.byKey(unroutedKey),
        matching: find.byType(InkWell),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(unroutedKey),
        matching: find.byIcon(Icons.chevron_right_rounded),
      ),
      findsNothing,
    );
    expect(
      tester.widget<CustomPaint>(find.byKey(unroutedKey)).foregroundPainter,
      isNotNull,
    );

    await tester.tap(find.byKey(routedKey));
    await tester.pump();
    expect(tapped, ['studio']);

    await tester.tap(find.byKey(unroutedKey));
    await tester.pump();
    expect(tapped, ['studio']);
    expect(find.text('Error browsing tag'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no creator rows renders no creator block', (tester) async {
    await _pumpAt(
      tester,
      _pump(content: _content()),
      size: const Size(800, 2400),
    );
    expect(find.text('STUDIO'), findsNothing);
    expect(find.text('UPLOADER'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no overflow at 360dp width with 1.3x text scale', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      _pump(
        content: _content(),
        textScale: 1.3,
        creatorRows: [
          VideoCreatorRowData(
            type: 'author',
            label: 'Author',
            entries: [
              VideoCreatorEntry(
                type: 'author',
                name: 'A Very Long Author Name',
                onTap: () {},
              ),
            ],
          ),
          VideoCreatorRowData(
            type: 'artist',
            label: 'Artist',
            entries: [
              VideoCreatorEntry(
                type: 'artist',
                name: 'A Very Long Artist Name',
                onTap: () {},
              ),
            ],
          ),
          VideoCreatorRowData(
            type: 'studio',
            label: 'Studio',
            entries: [
              VideoCreatorEntry(
                type: 'studio',
                name: 'A Very Long Studio Name',
                onTap: () {},
              ),
            ],
          ),
          VideoCreatorRowData(
            type: 'uploader',
            label: 'Uploader',
            entries: const [
              VideoCreatorEntry(type: 'uploader', name: 'some-long-uploader'),
            ],
          ),
        ],
      ),
      size: const Size(360, 640),
    );
    expect(find.text('A Very Long Author Name'), findsOneWidget);
    expect(find.text('A Very Long Artist Name'), findsOneWidget);
    expect(find.text('A Very Long Studio Name'), findsOneWidget);
    expect(find.text('some-long-uploader'), findsOneWidget);
    // Creator pills sit above Watch Now on a compact first viewport.
    expect(
      tester.getTopLeft(find.text('A Very Long Artist Name')).dy,
      lessThan(tester.getTopLeft(find.text('Watch Now')).dy),
    );
    expect(tester.getTopLeft(find.text('Watch Now')).dy, lessThan(640));
    expect(tester.takeException(), isNull);
  });

  testWidgets('light theme role labels meet 4.5:1 on the pill fill', (
    tester,
  ) async {
    final theme = ThemeData(
      colorScheme: const ColorScheme.light(
        primary: AppColors.lightCoral,
        tertiary: AppColors.warmMuted,
        surface: AppColors.lightSurface,
        surfaceContainer: AppColors.lightCard,
        onSurface: AppColors.lightText,
        onSurfaceVariant: AppColors.lightTextSub,
      ),
      scaffoldBackgroundColor: AppColors.lightBg,
      extensions: const [KuronColors.light],
    );
    final pillFill = theme.colorScheme.surfaceContainer;
    final unroutedFill = Color.alphaBlend(
      pillFill.withValues(alpha: 0.55),
      AppColors.lightBg,
    );
    // Routed: role labels readable on the solid pill fill.
    await _pumpAt(
      tester,
      _pump(content: _content(), creatorRows: _allRoleRows(), theme: theme),
      size: const Size(800, 2400),
    );
    for (final (role, _) in _rolePairs) {
      final color = tester.widget<Text>(find.text(role)).style!.color!;
      expect(
        _contrast(color, pillFill),
        greaterThanOrEqualTo(4.5),
        reason: 'routed $role label $color on $pillFill',
      );
    }
    // Unrouted: role label AND creator name readable on the
    // alpha-blended dashed pill fill.
    await _pumpAt(
      tester,
      _pump(
        content: _content(),
        creatorRows: _allRoleRows(routed: false),
        theme: theme,
      ),
      size: const Size(800, 2400),
    );
    for (final (role, name) in _rolePairs) {
      for (final text in [role, name]) {
        final color = tester.widget<Text>(find.text(text)).style!.color!;
        expect(
          _contrast(color, unroutedFill),
          greaterThanOrEqualTo(4.5),
          reason: 'unrouted $text $color on $unroutedFill',
        );
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark theme role labels meet 4.5:1 routed and unrouted', (
    tester,
  ) async {
    final theme = ThemeData(
      colorScheme: const ColorScheme.dark(
        primary: AppColors.brandCoral,
        tertiary: AppColors.warmMuted,
        surface: AppColors.darkSurface,
        surfaceContainer: AppColors.darkCardAlt,
        onSurface: AppColors.darkText,
        onSurfaceVariant: AppColors.darkTextSub,
      ),
      scaffoldBackgroundColor: AppColors.darkBg,
      extensions: const [KuronColors.dark],
    );
    final pillFill = theme.colorScheme.surfaceContainer;
    final unroutedFill = Color.alphaBlend(
      pillFill.withValues(alpha: 0.55),
      AppColors.darkBg,
    );
    await _pumpAt(
      tester,
      _pump(content: _content(), creatorRows: _allRoleRows(), theme: theme),
      size: const Size(800, 2400),
    );
    for (final (role, _) in _rolePairs) {
      final color = tester.widget<Text>(find.text(role)).style!.color!;
      expect(
        _contrast(color, pillFill),
        greaterThanOrEqualTo(4.5),
        reason: 'routed $role label $color on $pillFill',
      );
    }
    await _pumpAt(
      tester,
      _pump(
        content: _content(),
        creatorRows: _allRoleRows(routed: false),
        theme: theme,
      ),
      size: const Size(800, 2400),
    );
    for (final (role, name) in _rolePairs) {
      for (final text in [role, name]) {
        final color = tester.widget<Text>(find.text(text)).style!.color!;
        expect(
          _contrast(color, unroutedFill),
          greaterThanOrEqualTo(4.5),
          reason: 'unrouted $text $color on $unroutedFill',
        );
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('note theme keeps creator accents monochrome', (tester) async {
    final theme = ThemeData(
      colorScheme: const ColorScheme.light(
        primary: AppColors.noteText,
        tertiary: AppColors.noteTextSub,
        surface: AppColors.noteSurface,
        surfaceContainer: AppColors.noteCard,
        onSurface: AppColors.noteText,
        onSurfaceVariant: AppColors.noteTextSub,
      ),
      scaffoldBackgroundColor: AppColors.noteBg,
      extensions: const [KuronColors.note],
    );
    final pillFill = theme.colorScheme.surfaceContainer;
    final unroutedFill = Color.alphaBlend(
      pillFill.withValues(alpha: 0.55),
      AppColors.noteBg,
    );
    await _pumpAt(
      tester,
      _pump(content: _content(), creatorRows: _allRoleRows(), theme: theme),
      size: const Size(800, 2400),
    );
    for (final (role, _) in _rolePairs) {
      final color = tester.widget<Text>(find.text(role)).style!.color!;
      expect(
        color.r == color.g && color.g == color.b,
        isTrue,
        reason: '$role label $color must be achromatic in Note theme',
      );
      expect(
        _contrast(color, pillFill),
        greaterThanOrEqualTo(4.5),
        reason: 'routed $role label $color on $pillFill',
      );
    }
    await _pumpAt(
      tester,
      _pump(
        content: _content(),
        creatorRows: _allRoleRows(routed: false),
        theme: theme,
      ),
      size: const Size(800, 2400),
    );
    for (final (role, name) in _rolePairs) {
      for (final text in [role, name]) {
        final color = tester.widget<Text>(find.text(text)).style!.color!;
        expect(
          color.r == color.g && color.g == color.b,
          isTrue,
          reason: 'unrouted $text $color must be achromatic in Note theme',
        );
        expect(
          _contrast(color, unroutedFill),
          greaterThanOrEqualTo(4.5),
          reason: 'unrouted $text $color on $unroutedFill',
        );
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('first episode above fold at 360x640 single-episode layout', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      _pump(
        content: _content(episodeCount: 1, synopsis: ''),
        creatorRows: [
          VideoCreatorRowData(
            type: 'author',
            label: 'Author',
            entries: [VideoCreatorEntry(type: 'author', name: 'Author A')],
          ),
        ],
      ),
      size: const Size(360, 640),
    );
    expect(find.text('Watch Now'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Episodes (1)')).dy, lessThan(640));
    expect(tester.takeException(), isNull);
  });
}
