import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/models/content_group.dart';
import 'package:nhasixapp/presentation/widgets/ambient_cover_stage.dart';
import 'package:nhasixapp/presentation/widgets/content_group_card_widget.dart';

Content _videoContent({String coverUrl = 'https://example.invalid/v.jpg'}) {
  return Content(
    id: 'vid-1',
    sourceId: 'testsrc',
    title: 'Some Video',
    coverUrl: coverUrl,
    tags: const [],
    artists: const [],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: 'en',
    pageCount: 1,
    imageUrls: const [],
    uploadDate: DateTime(2026, 1, 1),
  );
}

ContentGroup _group(String coverUrl, {double readProgress = 0}) => ContentGroup(
  baseTitle: 'Some Video',
  items: [_videoContent(coverUrl: coverUrl)],
  totalSize: 1048576,
  readProgress: readProgress,
);

Future<void> _pump(
  WidgetTester tester,
  ContentGroupCardWidget card, {
  double width = 170,
  double? height,
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            // Grid cells are tight 0.7-ratio boxes in the real grid;
            // list cells are tight 132dp-high. Pump both tight.
            child: SizedBox(
              width: width,
              height: height ?? width / 0.7,
              child: card,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  setUp(() {
    // ProgressiveImageWidget (non-video path) resolves Logger via getIt.
    if (!GetIt.instance.isRegistered<Logger>()) {
      GetIt.instance.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });
  tearDown(() async {
    await GetIt.instance.reset();
  });

  // Real-device defect: offline video cards showed a misleading
  // "1 Ch" chapter badge and a cover-cropped thumbnail.
  testWidgets('grid video: no "1 Ch", Video badge, ambient stage', (
    tester,
  ) async {
    await _pump(
      tester,
      ContentGroupCardWidget(contentGroup: _group(''), isVideo: true),
    );
    expect(find.textContaining(' Ch'), findsNothing);
    expect(find.text('Video'), findsOneWidget);
    expect(find.byType(AmbientCoverStage), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('grid video: local thumb path feeds localFile', (tester) async {
    await _pump(
      tester,
      ContentGroupCardWidget(
        contentGroup: _group('/data/local/thumb.jpg'),
        isVideo: true,
      ),
    );
    final stage = tester.widget<AmbientCoverStage>(
      find.byType(AmbientCoverStage),
    );
    expect(stage.localFile?.path, '/data/local/thumb.jpg');
    expect(stage.coverUrl, '');
    expect(find.textContaining(' Ch'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('list video: no "1 Ch", Video badge, ambient stage', (
    tester,
  ) async {
    await _pump(
      tester,
      ContentGroupCardWidget(
        contentGroup: _group('https://example.invalid/v.jpg'),
        isVideo: true,
        isListMode: true,
      ),
      width: 328,
      height: 132,
    );
    expect(find.textContaining(' Ch'), findsNothing);
    expect(find.text('Video'), findsOneWidget);
    expect(find.byType(AmbientCoverStage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Reviewer pin: tight 288x132 list cell at 320dp viewport + 1.5x
  // text scale with read progress must not overflow vertically.
  testWidgets('list video at 288x132 + 1.5x + progress: no overflow', (
    tester,
  ) async {
    await _pump(
      tester,
      ContentGroupCardWidget(
        contentGroup: _group('', readProgress: 0.5),
        isVideo: true,
        isListMode: true,
      ),
      width: 288,
      height: 132,
      textScale: 1.5,
    );
    expect(find.byType(AmbientCoverStage), findsOneWidget);
    expect(find.textContaining(' Ch'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-video grid keeps chapter badge', (tester) async {
    await _pump(
      tester,
      ContentGroupCardWidget(contentGroup: _group(''), isVideo: false),
    );
    expect(find.text('1 Ch'), findsOneWidget);
    expect(find.text('Video'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
