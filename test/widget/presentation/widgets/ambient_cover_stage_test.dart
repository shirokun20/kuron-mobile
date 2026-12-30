import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/services/image_cache_service.dart';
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
    Widget? errorWidget,
    ImageCacheService? imageCacheService,
  }) async {
    Widget stage = AmbientCoverStage(
      coverUrl: coverUrl,
      httpHeaders: headers,
      localFile: localFile,
      blurThumbnails: blur,
      heroTag: heroTag,
      placeholder: placeholder,
      errorWidget: errorWidget,
      builder: withBuilder
          ? (context, ambient, foreground) =>
                Stack(children: [ambient, foreground])
          : null,
    );
    if (imageCacheService != null) {
      stage = RepositoryProvider<ImageCacheService>.value(
        value: imageCacheService,
        child: stage,
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SizedBox(width: 200, height: 200, child: stage)),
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

  group('encrypted cover decryption', () {
    testWidgets(
      'non-encrypted URL keeps ExtendedNetworkImageProvider fast path',
      (tester) async {
        final fake = _FakeImageCacheService(encryptedUrls: const {});

        const url = 'https://plain.invalid/cover.jpg';
        const headers = {'Referer': 'https://plain.invalid/'};
        await pumpStage(
          tester,
          coverUrl: url,
          headers: headers,
          imageCacheService: fake,
        );

        expect(fake.requiresCalls, [url]);
        expect(fake.processCalls, isEmpty);
        final fg = imageWithWidth(tester, 400);
        final inner = (fg.image as ResizeImage).imageProvider;
        expect(inner, isA<ExtendedNetworkImageProvider>());
      },
    );

    testWidgets(
      'localFile overrides encrypted remote URL with zero service calls',
      (tester) async {
        const url = 'https://pic.bnghgs.cn/remote.img';
        final fake = _FakeImageCacheService(encryptedUrls: {url});
        final local = File('/tmp/local-override.jpg');

        await pumpStage(
          tester,
          coverUrl: url,
          localFile: local,
          imageCacheService: fake,
        );

        expect(fake.requiresCalls, isEmpty);
        expect(fake.processCalls, isEmpty);
        final fgInner =
            (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
        expect(fgInner, isA<FileImage>());
        expect((fgInner as FileImage).file.path, local.path);
      },
    );

    testWidgets(
      'encrypted URL decrypts via ImageCacheService and renders a frame',
      (tester) async {
        final png = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
        );
        final dir = Directory.systemTemp.createTempSync('ambient_decrypt');
        addTearDown(() => dir.deleteSync(recursive: true));
        final decryptedFile = File('${dir.path}/decrypted.png');
        decryptedFile.writeAsBytesSync(png);

        const url = 'https://pic.bnghgs.cn/encrypted.img';
        const headers = {'Referer': 'https://source.invalid/'};
        final completer = Completer<File?>();
        final fake = _FakeImageCacheService(
          encryptedUrls: {url},
          onProcess: (u, h) => completer.future,
        );

        await pumpStage(
          tester,
          coverUrl: url,
          headers: headers,
          heroTag: 'enc-hero',
          placeholder: const Text('decrypting'),
          imageCacheService: fake,
        );

        expect(fake.processCalls, [(url, headers)]);
        expect(find.text('decrypting'), findsOneWidget);
        expect(find.byType(Image), findsNothing);

        completer.complete(decryptedFile);
        var heroFound = false;
        for (var i = 0; i < 25 && !heroFound; i++) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          });
          await tester.pump(const Duration(milliseconds: 200));
          heroFound = find.byType(Hero).evaluate().isNotEmpty;
        }

        expect(find.text('decrypting'), findsNothing);
        expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
        expect(find.byType(Hero), findsOneWidget);
        final ambientInner =
            (imageWithWidth(tester, 48).image as ResizeImage).imageProvider;
        final fgInner =
            (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
        expect(ambientInner, isA<FileImage>());
        expect((ambientInner as FileImage).file.path, decryptedFile.path);
        expect(fgInner, isA<FileImage>());
        expect((fgInner as FileImage).file.path, decryptedFile.path);
      },
    );

    testWidgets(
      'encrypted URL shows errorWidget when decryption returns null',
      (tester) async {
        const url = 'https://pic.bnghgs.cn/broken.img';
        final fake = _FakeImageCacheService(
          encryptedUrls: {url},
          onProcess: (_, _) async => null,
        );

        await pumpStage(
          tester,
          coverUrl: url,
          errorWidget: const Text('decrypt-error'),
          imageCacheService: fake,
        );
        await tester.pump();

        expect(find.text('decrypt-error'), findsOneWidget);
        expect(find.byType(Image), findsNothing);
      },
    );

    // Item 328 RCA regression: a headerless first decrypt froze the
    // cover permanently. Identity-equal rebuilds retry, bounded.
    testWidgets('failed decrypt retries on rebuild then succeeds', (
      tester,
    ) async {
      const url = 'https://pic.bnghgs.cn/retry-then-ok.img';
      final recovered = File('/tmp/decrypted-retry.jpg');
      var calls = 0;
      final fake = _FakeImageCacheService(
        encryptedUrls: {url},
        onProcess: (_, _) async => ++calls == 1 ? null : recovered,
      );

      await pumpStage(
        tester,
        coverUrl: url,
        errorWidget: const Text('decrypt-error'),
        imageCacheService: fake,
      );
      await tester.pump();
      expect(find.text('decrypt-error'), findsOneWidget);
      expect(fake.processCalls, hasLength(1));

      await pumpStage(
        tester,
        coverUrl: url,
        errorWidget: const Text('decrypt-error'),
        imageCacheService: fake,
      );
      await tester.pump();

      expect(fake.processCalls, hasLength(2));
      final fgInner =
          (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
      expect(fgInner, isA<FileImage>());
      expect((fgInner as FileImage).file.path, recovered.path);
    });

    testWidgets('failed decrypt retries are bounded (max 3 attempts)', (
      tester,
    ) async {
      const url = 'https://pic.bnghgs.cn/always-broken.img';
      final fake = _FakeImageCacheService(
        encryptedUrls: {url},
        onProcess: (_, _) async => null,
      );

      for (var i = 0; i < 6; i++) {
        await pumpStage(
          tester,
          coverUrl: url,
          errorWidget: const Text('decrypt-error'),
          imageCacheService: fake,
        );
        await tester.pump();
      }

      expect(fake.processCalls, hasLength(3));
      expect(find.text('decrypt-error'), findsOneWidget);
    });

    testWidgets('header change resets decrypt attempt budget', (tester) async {
      const url = 'https://pic.bnghgs.cn/budget-reset.img';
      const headersA = {'Referer': 'https://a.invalid/'};
      const headersB = {'Referer': 'https://b.invalid/'};
      final recovered = File('/tmp/decrypted-budget.jpg');
      final fake = _FakeImageCacheService(
        encryptedUrls: {url},
        onProcess: (_, h) async =>
            h?['Referer'] == 'https://b.invalid/' ? recovered : null,
      );

      for (var i = 0; i < 4; i++) {
        await pumpStage(
          tester,
          coverUrl: url,
          headers: headersA,
          errorWidget: const Text('decrypt-error'),
          imageCacheService: fake,
        );
        await tester.pump();
      }
      expect(fake.processCalls, hasLength(3));

      await pumpStage(
        tester,
        coverUrl: url,
        headers: headersB,
        errorWidget: const Text('decrypt-error'),
        imageCacheService: fake,
      );
      await tester.pump();

      expect(fake.processCalls, hasLength(4));
      final fgInner =
          (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
      expect(fgInner, isA<FileImage>());
      expect((fgInner as FileImage).file.path, recovered.path);
    });

    // Reviewer F2: a decryption-config transition after the retry
    // budget is exhausted must reset the budget (reconciled before
    // the exhaustion gate), not stay frozen on the error widget.
    testWidgets('config fingerprint change after exhaustion restarts', (
      tester,
    ) async {
      const url = 'https://pic.bnghgs.cn/config-flip.img';
      final recovered = File('/tmp/decrypted-flip.jpg');
      var fingerprint = 'spec-1';
      var succeed = false;
      final fake = _FakeImageCacheService(
        encryptedUrls: {url},
        onFingerprint: (_) => fingerprint,
        onProcess: (_, _) async => succeed ? recovered : null,
      );

      for (var i = 0; i < 4; i++) {
        await pumpStage(
          tester,
          coverUrl: url,
          errorWidget: const Text('decrypt-error'),
          imageCacheService: fake,
        );
        await tester.pump();
      }
      expect(fake.processCalls, hasLength(3));
      expect(find.text('decrypt-error'), findsOneWidget);

      fingerprint = 'spec-2';
      succeed = true;
      await pumpStage(
        tester,
        coverUrl: url,
        errorWidget: const Text('decrypt-error'),
        imageCacheService: fake,
      );
      await tester.pump();

      expect(fake.processCalls, hasLength(4));
      final fgInner =
          (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
      expect(fgInner, isA<FileImage>());
      expect((fgInner as FileImage).file.path, recovered.path);
    });

    // Reviewer F2: same-identity transitions while plain (initially
    // ineligible) must start decryption once config makes it eligible.
    testWidgets('ineligible-to-eligible flip starts decryption', (
      tester,
    ) async {
      const url = 'https://pic.bnghgs.cn/flip-eligible.img';
      final recovered = File('/tmp/decrypted-flip-eligible.jpg');
      final encrypted = <String>{};
      final fake = _FakeImageCacheService(
        encryptedUrls: encrypted,
        onFingerprint: (_) => encrypted.contains(url) ? 'spec-on' : null,
        onProcess: (_, _) async => recovered,
      );

      await pumpStage(tester, coverUrl: url, imageCacheService: fake);
      await tester.pump();
      expect(fake.processCalls, isEmpty);

      encrypted.add(url);
      await pumpStage(tester, coverUrl: url, imageCacheService: fake);
      await tester.pump();

      expect(fake.processCalls, hasLength(1));
      final fgInner =
          (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
      expect(fgInner, isA<FileImage>());
      expect((fgInner as FileImage).file.path, recovered.path);
    });

    // Reviewer F2: fingerprint flip while an attempt is in flight
    // restarts with a fresh generation; the stale completion loses.
    testWidgets('config flip during in-flight decrypt restarts', (
      tester,
    ) async {
      const url = 'https://pic.bnghgs.cn/flip-inflight.img';
      final c1 = Completer<File?>();
      final c2 = Completer<File?>();
      var generation = 1;
      final fake = _FakeImageCacheService(
        encryptedUrls: {url},
        onFingerprint: (_) => 'spec-$generation',
        onProcess: (_, _) => generation == 1 ? c1.future : c2.future,
      );

      await pumpStage(tester, coverUrl: url, imageCacheService: fake);
      await tester.pump();
      expect(fake.processCalls, hasLength(1));

      generation = 2;
      await pumpStage(tester, coverUrl: url, imageCacheService: fake);
      await tester.pump();
      expect(fake.processCalls, hasLength(2));

      final file2 = File('/tmp/decrypted-flip2.jpg');
      final file1 = File('/tmp/decrypted-flip1.jpg');
      c2.complete(file2);
      await tester.pump();
      await tester.pump();
      c1.complete(file1);
      await tester.pump();
      await tester.pump();

      final fgInner =
          (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
      expect(fgInner, isA<FileImage>());
      expect((fgInner as FileImage).file.path, file2.path);
    });

    testWidgets('encrypted URL shows errorWidget when decryption throws', (
      tester,
    ) async {
      const url = 'https://pic.bnghgs.cn/throw.img';
      final fake = _FakeImageCacheService(
        encryptedUrls: {url},
        onProcess: (_, _) async => throw StateError('boom'),
      );

      await pumpStage(
        tester,
        coverUrl: url,
        errorWidget: const Text('decrypt-threw'),
        imageCacheService: fake,
      );
      await tester.pump();

      expect(find.text('decrypt-threw'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('URL change ignores stale in-flight decryption completion', (
      tester,
    ) async {
      const url1 = 'https://pic.bnghgs.cn/1.img';
      const url2 = 'https://pic.bnghgs.cn/2.img';
      final c1 = Completer<File?>();
      final c2 = Completer<File?>();
      final fake = _FakeImageCacheService(
        encryptedUrls: {url1, url2},
        onProcess: (u, _) => u == url1 ? c1.future : c2.future,
      );

      await pumpStage(tester, coverUrl: url1, imageCacheService: fake);
      await pumpStage(tester, coverUrl: url2, imageCacheService: fake);

      // Complete newer URL first, then stale older URL.
      final file2 = File('/tmp/decrypted-2.jpg');
      final file1 = File('/tmp/decrypted-1.jpg');
      c2.complete(file2);
      await tester.pump();
      await tester.pump();

      c1.complete(file1);
      await tester.pump();
      await tester.pump();

      final fgInner =
          (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
      expect(fgInner, isA<FileImage>());
      expect((fgInner as FileImage).file.path, file2.path);
    });

    testWidgets(
      'same-URL header change ignores stale in-flight decryption completion',
      (tester) async {
        const url = 'https://pic.bnghgs.cn/same.img';
        const headersA = {'Referer': 'https://a.invalid/'};
        const headersB = {'Referer': 'https://b.invalid/'};
        final cA = Completer<File?>();
        final cB = Completer<File?>();
        final fake = _FakeImageCacheService(
          encryptedUrls: {url},
          onProcess: (_, h) =>
              h?['Referer'] == 'https://a.invalid/' ? cA.future : cB.future,
        );

        await pumpStage(
          tester,
          coverUrl: url,
          headers: headersA,
          imageCacheService: fake,
        );
        await pumpStage(
          tester,
          coverUrl: url,
          headers: headersB,
          imageCacheService: fake,
        );

        final fileB = File('/tmp/decrypted-b.jpg');
        final fileA = File('/tmp/decrypted-a.jpg');
        cB.complete(fileB);
        await tester.pump();
        await tester.pump();

        cA.complete(fileA);
        await tester.pump();
        await tester.pump();

        final fgInner =
            (imageWithWidth(tester, 400).image as ResizeImage).imageProvider;
        expect(fgInner, isA<FileImage>());
        expect((fgInner as FileImage).file.path, fileB.path);
      },
    );

    testWidgets('unmount ignores in-flight decryption completion cleanly', (
      tester,
    ) async {
      const url = 'https://pic.bnghgs.cn/unmount.img';
      final completer = Completer<File?>();
      final fake = _FakeImageCacheService(
        encryptedUrls: {url},
        onProcess: (_, _) => completer.future,
      );

      await pumpStage(tester, coverUrl: url, imageCacheService: fake);
      await tester.pumpWidget(const SizedBox.shrink());

      completer.complete(File('/tmp/decrypted-unmounted.jpg'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('identity change evicts both widths of decrypted FileImage', (
      tester,
    ) async {
      const url1 = 'https://pic.bnghgs.cn/evict-1.img';
      const url2 = 'https://plain.invalid/evict-2.jpg';
      final decryptedFile = File('/tmp/decrypted-evict.jpg');
      final fake = _FakeImageCacheService(
        encryptedUrls: {url1},
        onProcess: (_, _) async => decryptedFile,
      );

      await pumpStage(tester, coverUrl: url1, imageCacheService: fake);
      await tester.pump();

      final fgKey = await ResizeImage(
        FileImage(decryptedFile),
        width: AmbientCoverStage.foregroundCacheWidth,
      ).obtainKey(ImageConfiguration.empty);
      final ambKey = await ResizeImage(
        FileImage(decryptedFile),
        width: AmbientCoverStage.ambientCacheWidth,
      ).obtainKey(ImageConfiguration.empty);
      PaintingBinding.instance.imageCache.putIfAbsent(
        fgKey,
        () => _PrimedCompleter(),
      );
      PaintingBinding.instance.imageCache.putIfAbsent(
        ambKey,
        () => _PrimedCompleter(),
      );
      expect(PaintingBinding.instance.imageCache.containsKey(fgKey), isTrue);
      expect(PaintingBinding.instance.imageCache.containsKey(ambKey), isTrue);

      await pumpStage(tester, coverUrl: url2, imageCacheService: fake);
      await tester.pump(const Duration(milliseconds: 100));

      expect(PaintingBinding.instance.imageCache.containsKey(fgKey), isFalse);
      expect(PaintingBinding.instance.imageCache.containsKey(ambKey), isFalse);
    });
  });
}

class _FakeImageCacheService extends Fake implements ImageCacheService {
  _FakeImageCacheService({
    required this.encryptedUrls,
    this.onProcess,
    this.onFingerprint,
  });

  final Set<String> encryptedUrls;
  final Future<File?> Function(String url, Map<String, String>? headers)?
  onProcess;
  final String? Function(String url)? onFingerprint;

  @override
  String? decryptionFingerprint(String url) {
    final handler = onFingerprint;
    if (handler != null) return handler(url);
    return encryptedUrls.contains(url) ? 'fake-spec' : null;
  }

  final List<String> requiresCalls = [];
  final List<(String, Map<String, String>?)> processCalls = [];

  @override
  bool requiresDecryption(String url) {
    requiresCalls.add(url);
    return encryptedUrls.contains(url);
  }

  @override
  Future<File?> getOrProcessStaticImage(
    String source, {
    Map<String, String>? headers,
    bool isLocalFile = false,
  }) {
    processCalls.add((source, headers));
    final handler = onProcess;
    if (handler != null) return handler(source, headers);
    return Future<File?>.value(null);
  }
}

class _PrimedCompleter extends ImageStreamCompleter {
  _PrimedCompleter() {
    addListener(
      ImageStreamListener((_, _) {}, onError: (_, _) {}, reportErrors: false),
    );
    reportError(exception: StateError('primed'), stack: StackTrace.empty);
  }
}
