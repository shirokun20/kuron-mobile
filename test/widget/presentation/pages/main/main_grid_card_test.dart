import 'package:bloc_test/bloc_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/core/services/language_service.dart';
import 'package:nhasixapp/domain/value_objects/source_video_layout.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/pages/main/widgets/main_grid_card.dart';

class _MockDownloadBloc extends MockBloc<DownloadEvent, DownloadBlocState>
    implements DownloadBloc {}

Content _content({String? coverUrl, List<String> imageUrls = const []}) {
  return Content(
    id: 'grid-1',
    sourceId: 'test',
    title: '🎬 A Very Long Grid Title That Wraps',
    coverUrl: coverUrl ?? 'https://example.invalid/cover.jpg',
    tags: const [],
    artists: const [],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: 'en',
    pageCount: 12,
    imageUrls: imageUrls,
    uploadDate: DateTime(2026, 1, 1),
  );
}

void main() {
  final getIt = GetIt.instance;
  late _MockDownloadBloc bloc;

  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<ContentSourceRegistry>(ContentSourceRegistry());
    getIt.registerSingleton<LanguageService>(
      LanguageService(logger: Logger(level: Level.off)),
    );
    bloc = _MockDownloadBloc();
    when(() => bloc.state).thenReturn(const DownloadInitial());
  });

  tearDown(() async {
    await bloc.close();
    await getIt.reset();
  });

  Future<void> pumpCard(
    WidgetTester tester, {
    Content? content,
    bool blurThumbnails = false,
    bool isBlacklisted = false,
    SourceVideoLayout videoLayout = SourceVideoLayout.none,
    double textScale = 1.0,
    double width = 168,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      BlocProvider<DownloadBloc>.value(
        value: bloc,
        child: MaterialApp(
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
              body: Center(
                child: SizedBox(
                  width: width,
                  child: MainGridCard(
                    content: content ?? _content(),
                    onTap: () {},
                    blurThumbnails: blurThumbnails,
                    isBlacklisted: isBlacklisted,
                    videoLayout: videoLayout,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('V1 zero overlap at 360dp + 1.5x text scale', (tester) async {
    await pumpCard(tester, textScale: 1.5);
    final stage = find.byKey(const Key('mainGridForegroundStage'));
    final footer = find.byKey(const Key('mainGridFooter'));
    expect(stage, findsOneWidget);
    expect(footer, findsOneWidget);
    expect(
      tester.getRect(stage).bottom,
      lessThanOrEqualTo(tester.getRect(footer).top),
    );
    expect(find.textContaining('A Very Long Grid Title'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('blur gate: blacklisted blurs sigma10, clean does not', (
    tester,
  ) async {
    await pumpCard(tester);
    expect(find.byType(ImageFiltered), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);

    await pumpCard(tester, isBlacklisted: true);
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.text('BLACKLISTED'), findsWidgets);
  });

  testWidgets('foreground is contained; title emoji-stripped', (tester) async {
    await pumpCard(tester);
    final fg = find.byWidgetPredicate(
      (w) =>
          w is Image &&
          w.image is ResizeImage &&
          (w.image as ResizeImage).width == 400,
    );
    expect(fg, findsWidgets);
    expect(tester.widget<Image>(fg.first).fit, BoxFit.contain);
    expect(find.text('A Very Long Grid Title That Wraps'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty coverUrl falls back to first imageUrl', (tester) async {
    await pumpCard(
      tester,
      content: _content(
        coverUrl: '',
        imageUrls: const ['https://fb.invalid/a.jpg'],
      ),
    );
    final urlFinder = find.byWidgetPredicate((w) {
      if (w is! Image || w.image is! ResizeImage) return false;
      final inner = (w.image as ResizeImage).imageProvider;
      return inner.toString().contains('https://fb.invalid/a.jpg');
    });
    expect(urlFinder, findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tube layout at 1.5x has zero overlap', (tester) async {
    await pumpCard(tester, videoLayout: SourceVideoLayout.tube, textScale: 1.5);
    final stage = find.byKey(const Key('mainGridForegroundStage'));
    final footer = find.byKey(const Key('mainGridFooter'));
    expect(
      tester.getRect(stage).bottom,
      lessThanOrEqualTo(tester.getRect(footer).top),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('tube layout keeps 8/7 cell (16:9 stage + footer)', (
    tester,
  ) async {
    await pumpCard(tester, videoLayout: SourceVideoLayout.tube);
    expect(tester.takeException(), isNull);
    final size = tester.getSize(find.byType(MainGridCard));
    expect(size.width, closeTo(168, 1));
    // 8/7 overall cell: true 16:9 stage band + footer row below it.
    expect(size.height, closeTo(168 * 7 / 8, 2));
  });

  // Reviewer pin: long language name at minimum grid width + 1.5x
  // must not overflow the tube footer row/stage.
  testWidgets('tube footer: long language at 120dp + 1.5x no overflow', (
    tester,
  ) async {
    await pumpCard(
      tester,
      videoLayout: SourceVideoLayout.tube,
      textScale: 1.5,
      width: 120,
      content: _content().copyWith(language: 'indonesian'),
    );
    expect(find.byKey(const Key('mainGridFooter')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Postage-stamp regression pin (real-device defect): the tube
  // foreground stage must be a generous 16:9 band, never the ~3.5:1
  // sliver left by a 16/9-overall cell minus its footer.
  for (final scale in [1.0, 1.5]) {
    testWidgets('tube stage height >= 50% width at ${scale}x', (tester) async {
      await pumpCard(
        tester,
        videoLayout: SourceVideoLayout.tube,
        textScale: scale,
      );
      final stage = tester.getRect(
        find.byKey(const Key('mainGridForegroundStage')),
      );
      final footer = tester.getRect(find.byKey(const Key('mainGridFooter')));
      expect(stage.height, greaterThanOrEqualTo(stage.width * 0.50));
      expect(stage.bottom, lessThanOrEqualTo(footer.top));
      expect(tester.takeException(), isNull);
    });
  }
}
