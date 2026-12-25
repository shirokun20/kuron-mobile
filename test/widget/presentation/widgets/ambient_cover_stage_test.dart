import 'dart:convert';
import 'dart:io';

import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/presentation/widgets/ambient_cover_stage.dart';
import 'package:nhasixapp/presentation/widgets/progressive_image_widget.dart';

void main() {
  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });
  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  Future<void> pumpStage(
    WidgetTester tester, {
    String coverUrl = 'https://example.invalid/cover.jpg',
    Map<String, String>? headers,
    File? localFile,
    bool blur = false,
    String? heroTag,
    bool withBuilder = true,
    Widget? placeholder,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            height: 200,
            child: AmbientCoverStage(
              coverUrl: coverUrl,
              httpHeaders: headers,
              localFile: localFile,
              blurThumbnails: blur,
              heroTag: heroTag,
              placeholder: placeholder,
              builder: withBuilder
                  ? (context, ambient, foreground) =>
                        Stack(children: [ambient, foreground])
                  : null,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  List<Image> images(WidgetTester tester) =>
      find.byType(Image).evaluate().map((e) => e.widget as Image).toList();

  Image imageWithWidth(WidgetTester tester, int width) => images(tester)
      .firstWhere(
        (i) =>
            i.image is ResizeImage && (i.image as ResizeImage).width == width,
      );

  testWidgets('width-only 48/400 layers: ambient cover+low, fg contain', (
    tester,
  ) async {
    await pumpStage(tester);
    final ambient = imageWithWidth(tester, 48);
    final fg = imageWithWidth(tester, 400);
    expect(ambient.fit, BoxFit.cover);
    expect(ambient.filterQuality, FilterQuality.low);
    expect(fg.fit, BoxFit.contain);
    expect((fg.image as ResizeImage).height, isNull);
    expect(fg.gaplessPlayback, isFalse);
  });

  testWidgets('headers forwarded; cacheKey shared 14d cache', (tester) async {
    const url = 'https://example.invalid/cover.jpg';
    const headers = {'Referer': 'https://x/'};
    await pumpStage(tester, coverUrl: url, headers: headers);
    final fg = imageWithWidth(tester, 400);
    final inner = (fg.image as ResizeImage).imageProvider;
    expect(inner.toString(), contains('ExtendedNetworkImageProvider'));
    final provider = inner as dynamic;
    expect(provider.headers, headers);
    expect(
      provider.cacheKey,
      ProgressiveImageWidget.buildSafeDiskCacheKey(url, headers: headers),
    );
    expect(provider.cache, isTrue);
    expect(provider.cacheMaxAge, const Duration(days: 14));
    expect(provider.url, url);
  });

  testWidgets('blur only behind flag, foreground only, zero BackdropFilter', (
    tester,
  ) async {
    await pumpStage(tester, blur: false);
    expect(find.byType(ImageFiltered), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);

    await pumpStage(tester, blur: true);
    final filtered = find.byType(ImageFiltered);
    expect(filtered, findsOneWidget);
    final w = tester.widget<ImageFiltered>(filtered);
    expect(w.imageFilter.toString(), contains('10.0'));
    // Ambient (48) must not be inside the filtered subtree.
    final ambientFinder = find.ancestor(
      of: find.byWidgetPredicate(
        (wid) =>
            wid is Image &&
            wid.image is ResizeImage &&
            (wid.image as ResizeImage).width == 48,
      ),
      matching: find.byType(ImageFiltered),
    );
    expect(ambientFinder, findsNothing);
  });

  testWidgets('localFile wins; empty cover shows placeholder, no provider', (
    tester,
  ) async {
    final file = File('/tmp/ambient-cover-test.img');
    await pumpStage(tester, localFile: file, coverUrl: '');
    final fg = imageWithWidth(tester, 400);
    final inner = (fg.image as ResizeImage).imageProvider;
    expect(inner, isA<FileImage>());
    expect((inner as FileImage).file.path, file.path);

    await pumpStage(tester, coverUrl: '', placeholder: const Text('no-cover'));
    expect(find.text('no-cover'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('identity change replaces layer keys', (tester) async {
    await pumpStage(tester, coverUrl: 'https://a.invalid/1.jpg');
    expect(
      find.byKey(const ValueKey<String>('ambient:https://a.invalid/1.jpg:0')),
      findsOneWidget,
    );
    await pumpStage(tester, coverUrl: 'https://b.invalid/2.jpg');
    expect(
      find.byKey(const ValueKey<String>('ambient:https://a.invalid/1.jpg:0')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('ambient:https://b.invalid/2.jpg:1')),
      findsOneWidget,
    );
  });

  testWidgets('builder null returns foreground directly; no Hero when unset', (
    tester,
  ) async {
    await pumpStage(tester, withBuilder: false);
    expect(
      find.descendant(
        of: find.byType(AmbientCoverStage),
        matching: find.byType(Stack),
      ),
      findsNothing,
    );
    expect(find.byType(Hero), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('identity change evicts BOTH old ResizeImage entries', (
    tester,
  ) async {
    Future<Object> prime(String url, int width) async {
      final provider = ResizeImage(
        ExtendedNetworkImageProvider(
          url,
          headers: const {'Referer': 'https://x/'},
          cache: true,
          cacheKey: ProgressiveImageWidget.buildSafeDiskCacheKey(
            url,
            headers: const {'Referer': 'https://x/'},
          ),
          cacheMaxAge: const Duration(days: 14),
        ),
        width: width,
      );
      final key = await provider.obtainKey(ImageConfiguration.empty);
      PaintingBinding.instance.imageCache.putIfAbsent(
        key,
        () => _PrimedCompleter(),
      );
      return key;
    }

    final fgKey = await prime('https://a.invalid/1.jpg', 400);
    final ambKey = await prime('https://a.invalid/1.jpg', 48);
    expect(PaintingBinding.instance.imageCache.containsKey(fgKey), isTrue);
    expect(PaintingBinding.instance.imageCache.containsKey(ambKey), isTrue);

    await pumpStage(
      tester,
      coverUrl: 'https://a.invalid/1.jpg',
      headers: const {'Referer': 'https://x/'},
    );
    await tester.pump();
    await pumpStage(
      tester,
      coverUrl: 'https://b.invalid/2.jpg',
      headers: const {'Referer': 'https://x/'},
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(PaintingBinding.instance.imageCache.containsKey(fgKey), isFalse);
    expect(PaintingBinding.instance.imageCache.containsKey(ambKey), isFalse);
  });

  testWidgets('same-path local replacement rekeys layers after stat', (
    tester,
  ) async {
    // Sync IO: real async IO never completes inside the fake-async
    // testWidgets zone before the first pump.
    final dir = Directory.systemTemp.createTempSync('ambient_stage');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/cover.img');
    file.writeAsBytesSync(const [1, 2, 3]);

    await pumpStage(tester, localFile: file, coverUrl: '');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final before = find.byWidgetPredicate(
      (w) =>
          w is Image &&
          w.image is ResizeImage &&
          (w.image as ResizeImage).width == 400,
    );
    expect(before, findsWidgets);
    final keyBefore = tester.widget<Image>(before.first).key;

    file.writeAsBytesSync(const [1, 2, 3, 4, 5, 6, 7]);
    await pumpStage(tester, localFile: File(file.path), coverUrl: '');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final after = tester.widget<Image>(
      find
          .byWidgetPredicate(
            (w) =>
                w is Image &&
                w.image is ResizeImage &&
                (w.image as ResizeImage).width == 400,
          )
          .first,
    );
    expect(after.key, isNot(keyBefore));
  });

  testWidgets('heroTag wraps foreground only after first frame', (
    tester,
  ) async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
    );
    final dir = Directory.systemTemp.createTempSync('ambient_hero');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/cover.png');
    file.writeAsBytesSync(png);

    await pumpStage(tester, localFile: file, coverUrl: '', heroTag: 'h1');
    // Interleave real-IO runAsync with pumps: decode continuations
    // queued in the fake zone only advance on pump (favorites
    // ambient test precedent).
    var heroFound = false;
    for (var i = 0; i < 25 && !heroFound; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump(const Duration(seconds: 1));
      heroFound = find.byType(Hero).evaluate().isNotEmpty;
    }
    expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
    expect(find.byType(Hero), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is Hero && w.tag == 'h1'),
      findsOneWidget,
    );
  });
}

class _PrimedCompleter extends ImageStreamCompleter {
  _PrimedCompleter() {
    addListener(
      ImageStreamListener((_, _) {}, onError: (_, _) {}, reportErrors: false),
    );
    reportError(exception: StateError('primed'), stack: StackTrace.empty);
  }
}
