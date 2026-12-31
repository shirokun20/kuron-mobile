// Widget tests for the Varian B video detail layout: compact meta
// chips (Source / Status / Duration / Episodes), Watch Now above the
// fold, hairline creator rows (Author / Artist / Studio / Uploader)
// with routed tappable pills vs unrouted dashed info pills, and no
// manga metadata card ("Content Information" / "Chapters" /
// "Favorites").
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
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
}) {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  return MaterialApp(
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

void main() {
  setUpAll(() {
    if (!getIt.isRegistered<Logger>()) {
      getIt.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  testWidgets('Varian B: chips + Watch Now + creator rows, no manga card', (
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
            type: 'studio',
            label: 'Studio',
            entries: [VideoCreatorEntry(type: 'studio', name: 'Studio A')],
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
    expect(find.text('Author'), findsOneWidget);
    expect(find.text('Studio'), findsOneWidget);
    expect(find.text('A synopsis.'), findsOneWidget);
    // Order: chips/CTA above creator rows above synopsis.
    final watchY = tester.getTopLeft(find.text('Watch Now')).dy;
    final studioY = tester.getTopLeft(find.text('Studio A')).dy;
    final synopsisY = tester.getTopLeft(find.text('A synopsis.')).dy;
    expect(watchY, lessThan(studioY));
    expect(studioY, lessThan(synopsisY));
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
    // Routed: InkWell tap surface present.
    expect(
      find.descendant(
        of: find.byKey(routedKey),
        matching: find.byType(InkWell),
      ),
      findsOneWidget,
    );
    // Unrouted: no InkWell anywhere in the pill, dashed painter instead.
    expect(
      find.descendant(
        of: find.byKey(unroutedKey),
        matching: find.byType(InkWell),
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
    expect(find.text('Studio'), findsNothing);
    expect(find.text('Uploader'), findsNothing);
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
    // Watch Now sits above the fold on a compact first viewport.
    expect(tester.getTopLeft(find.text('Watch Now')).dy, lessThan(640));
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
