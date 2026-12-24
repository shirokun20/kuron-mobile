import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:nhasixapp/core/services/favorite_cover_store.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/pages/favorites/widgets/favorite_ambient_cards.dart';
import 'package:nhasixapp/presentation/pages/favorites/widgets/favorite_cover_stage.dart';

class MockFavoriteCoverStore extends Mock implements FavoriteCoverStore {}

class MockContentSource extends Mock implements ContentSource {}

class MockContentSourceRegistry extends Mock implements ContentSourceRegistry {}

class _PrimedErrorCompleter extends ImageStreamCompleter {}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);
  final Future<ResponseBody> Function(RequestOptions options) handler;
  int fetchCount = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetchCount++;
    return handler(options);
  }
}

List<int> _jpegBytes() => <int>[0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0, 0, 0];

FavoriteCoverStore _realStore(Directory root, _FakeAdapter adapter) {
  return FavoriteCoverStore(
    dio: Dio()..httpClientAdapter = adapter,
    rootDirectory: root,
    lookupHost: (_) async => <InternetAddress>[
      InternetAddress('93.184.216.34'),
    ],
  );
}

void main() {
  setUpAll(() {
    registerFallbackValue(
      Content(
        id: 'fallback',
        sourceId: 'hitomi',
        title: 'Fallback',
        coverUrl: '',
        tags: const [],
        artists: const [],
        characters: const [],
        parodies: const [],
        groups: const [],
        language: '',
        pageCount: 0,
        imageUrls: const [],
        uploadDate: DateTime(2024),
      ),
    );
  });

  late MockFavoriteCoverStore store;

  setUp(() {
    store = MockFavoriteCoverStore();
    when(() => store.hasFailed(any(), any())).thenReturn(false);
    when(
      () => store.saveCover(
        sourceId: any(named: 'sourceId'),
        contentId: any(named: 'contentId'),
        coverUrl: any(named: 'coverUrl'),
      ),
    ).thenAnswer((_) async => true);
    when(() => store.deleteCoverIfVersionMatches(any(), any(), any()))
        .thenAnswer((_) async => false);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  List<Image> imageWidgets() =>
      find.byType(Image).evaluate().map((e) => e.widget as Image).toList();

  Image imageWithResize(int width) {
    return imageWidgets().firstWhere((image) {
      final provider = image.image;
      return provider is ResizeImage &&
          provider.width == width &&
          provider.height == null;
    });
  }

  bool hasFileImagePath(Image image, String path) {
    final provider = image.image;
    final inner = provider is ResizeImage ? provider.imageProvider : provider;
    return inner is FileImage && inner.file.path == path;
  }

  Future<void> pumpStage(
    WidgetTester tester, {
    required String contentId,
    String sourceId = 'src',
    String coverUrl = '',
    bool blurThumbnails = false,
    bool withBuilder = false,
    FavoriteCoverStore? storeOverride,
    ContentSourceRegistry? registry,
    bool persistLocalCover = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        home: Scaffold(
          body: FavoriteCoverStage(
            contentId: contentId,
            sourceId: sourceId,
            coverUrl: coverUrl,
            blurThumbnails: blurThumbnails,
            coverStore: storeOverride ?? store,
            registry: registry,
            persistLocalCover: persistLocalCover,
            foregroundFit: BoxFit.contain,
            builder: withBuilder
                ? (context, ambient, foreground) => SizedBox(
                    width: 200,
                    height: 200,
                    child: Stack(children: [ambient, foreground]),
                  )
                : null,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  group('FavoriteCoverStage', () {
    testWidgets('renders ambient 48x64 FilterQuality.low and foreground '
        'BoxFit.contain from one local FileImage', (tester) async {
      when(
        () => store.resolveLocalFileEntry('src', 'b1'),
      ).thenAnswer((_) async => LocalCoverEntry(File('/tmp/b1-cover.img'), 7));

      await pumpStage(tester, contentId: 'b1', withBuilder: true);

      final foregroundImage = tester.widget<Image>(
        find.byKey(const ValueKey<String>('["src","b1"]:7')),
      );
      expect(foregroundImage.fit, BoxFit.contain);
      final foregroundProvider = foregroundImage.image;
      expect(foregroundProvider, isA<ResizeImage>());
      final fg = foregroundProvider as ResizeImage;
      expect(fg.width, FavoriteCoverStage.foregroundCacheWidth);
      // Width-only resize: aspect-safe, never exact-distorted.
      expect(fg.height, isNull);
      expect(foregroundImage.gaplessPlayback, isFalse);
      expect(hasFileImagePath(foregroundImage, '/tmp/b1-cover.img'), isTrue);

      final ambientImage = imageWithResize(48);
      expect(ambientImage.fit, BoxFit.cover);
      expect(ambientImage.filterQuality, FilterQuality.low);
      expect(ambientImage.gaplessPlayback, isFalse);
      expect(
        ambientImage.key,
        const ValueKey<String>('ambient:["src","b1"]:7'),
      );
      expect(hasFileImagePath(ambientImage, '/tmp/b1-cover.img'), isTrue);
    });

    testWidgets('evicts both 400x600 and 48x64 ResizeImage keys on version '
        'change', (tester) async {
      final file = File('/tmp/b1-cover.img');
      Future<Object> prime(int w) async {
        final provider = ResizeImage(FileImage(file), width: w);
        final completer = _PrimedErrorCompleter();
        final key = await provider.obtainKey(ImageConfiguration.empty);
        PaintingBinding.instance.imageCache.putIfAbsent(key, () => completer);
        completer.addListener(
          ImageStreamListener(
            (_, _) {},
            onError: (_, _) {},
            reportErrors: false,
          ),
        );
        completer.reportError(
          exception: StateError('corrupt'),
          stack: StackTrace.empty,
        );
        return key;
      }

      final foregroundKey = await prime(400);
      final ambientKey = await prime(48);
      expect(
        PaintingBinding.instance.imageCache.containsKey(foregroundKey),
        isTrue,
      );
      expect(
        PaintingBinding.instance.imageCache.containsKey(ambientKey),
        isTrue,
      );

      when(() => store.resolveLocalFileEntry('src', 'b1'))
          .thenAnswer((_) async => LocalCoverEntry(file, 7));
      await pumpStage(tester, contentId: 'b1', withBuilder: true);

      // Primed errors deliver to both layers; the foreground
      // errorBuilder's post-frame cleanup resets the local cover,
      // evicting BOTH ResizeImage keys. Settle before asserting so
      // no live layer re-creates a cache entry under either key.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();

      expect(
        PaintingBinding.instance.imageCache.containsKey(foregroundKey),
        isFalse,
      );
      expect(
        PaintingBinding.instance.imageCache.containsKey(ambientKey),
        isFalse,
      );
      // Ambient + foreground both errored for v7, but corrupt-file
      // cleanup dedupes to exactly one versioned delete.
      verify(() => store.deleteCoverIfVersionMatches('src', 'b1', 7)).called(1);

      // A same-path replacement at a new version renders under the
      // new versioned key.
      when(() => store.resolveLocalFileEntry('src', 'b1'))
          .thenAnswer((_) async => LocalCoverEntry(file, 8));
      await pumpStage(tester, contentId: 'b1', coverUrl: 'https://x/y.jpg');
      expect(
        find.byKey(const ValueKey<String>('["src","b1"]:8')),
        findsOneWidget,
      );
    });

    testWidgets(
      'corrupt local cover triggers bounded single-shot store recovery '
      'and never loops when the replacement also fails',
      (tester) async {
        final file = File('/tmp/b1-cover.img');
        Future<void> prime(int w) async {
          final provider = ResizeImage(FileImage(file), width: w);
          final completer = _PrimedErrorCompleter();
          final key = await provider.obtainKey(ImageConfiguration.empty);
          PaintingBinding.instance.imageCache.putIfAbsent(key, () => completer);
          completer.addListener(
            ImageStreamListener(
              (_, _) {},
              onError: (_, _) {},
              reportErrors: false,
            ),
          );
          completer.reportError(
            exception: StateError('corrupt'),
            stack: StackTrace.empty,
          );
        }

        await prime(400);
        await prime(48);

        var resolveCalls = 0;
        when(() => store.resolveLocalFileEntry('src', 'b1'))
            .thenAnswer((_) async {
              resolveCalls++;
              // First resolve: corrupt v7. Recovery resolve: v8.
              return LocalCoverEntry(file, resolveCalls == 1 ? 7 : 8);
            });
        var saveCalls = 0;
        when(
          () => store.saveCover(
            sourceId: any(named: 'sourceId'),
            contentId: any(named: 'contentId'),
            coverUrl: any(named: 'coverUrl'),
          ),
        ).thenAnswer((_) async {
          saveCalls++;
          return true;
        });

        await pumpStage(
          tester,
          contentId: 'b1',
          coverUrl: 'https://x/y.jpg',
          withBuilder: true,
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
        }

        // Corrupt v7 deleted once, then exactly one store-only
        // recovery (saveCover -> resolve) renders replacement v8
        // instead of leaving the card on the placeholder.
        verify(() => store.deleteCoverIfVersionMatches('src', 'b1', 7))
            .called(1);
        expect(saveCalls, 1);
        verify(
          () => store.saveCover(
            sourceId: 'src',
            contentId: 'b1',
            coverUrl: 'https://x/y.jpg',
          ),
        ).called(1);
        expect(
          find.byKey(const ValueKey<String>('["src","b1"]:8')),
          findsOneWidget,
        );

        // Replacement also fails: fire the v8 foreground
        // errorBuilder directly. Cleanup deletes v8, but the
        // single-shot recovery flag blocks any second saveCover,
        // so recovery can never retry-loop.
        final v8Key = const ValueKey<String>('["src","b1"]:8');
        final v8Image = tester.widget<Image>(find.byKey(v8Key));
        v8Image.errorBuilder!(
          tester.element(find.byKey(v8Key)),
          StateError('corrupt v8'),
          StackTrace.empty,
        );
        // The handler registers a post-frame callback outside a
        // frame here, and post-frame callbacks alone do not
        // schedule a frame in tests — force one so it runs.
        tester.binding.scheduleFrame();
        await tester.pump();
        await tester.pump();

        verify(() => store.deleteCoverIfVersionMatches('src', 'b1', 8))
            .called(1);
        expect(saveCalls, 1);
        expect(find.byKey(v8Key), findsNothing);
      },
    );

    testWidgets('real store: corrupt file errorBuilder awaits delete before '
        'recovery saveCover renders replacement version', (tester) async {
      final root = Directory.systemTemp.createTempSync('fav_stage_rc_');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final adapter = _FakeAdapter(
        (_) async => ResponseBody.fromBytes(_jpegBytes(), 200),
      );
      final realStore = _realStore(root, adapter);

      // Pre-seed a corrupt cover at the store's canonical path
      // (store version 0) and prime decode errors for both layers.
      final corruptFile = File(
        p.join(root.path, FavoriteCoverStore.fileNameFor('src', 'rc1')),
      );
      corruptFile.writeAsBytesSync(<int>[0, 1, 2, 3, 4, 5]);
      Future<void> prime(int w) async {
        final provider = ResizeImage(FileImage(corruptFile), width: w);
        final completer = _PrimedErrorCompleter();
        final key = await provider.obtainKey(ImageConfiguration.empty);
        PaintingBinding.instance.imageCache.putIfAbsent(key, () => completer);
        completer.addListener(
          ImageStreamListener(
            (_, _) {},
            onError: (_, _) {},
            reportErrors: false,
          ),
        );
        completer.reportError(
          exception: StateError('corrupt'),
          stack: StackTrace.empty,
        );
      }

      await prime(400);
      await prime(48);

      await pumpStage(
        tester,
        contentId: 'rc1',
        coverUrl: 'https://cdn.example/rc1.jpg',
        withBuilder: true,
        storeOverride: realStore,
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pump(const Duration(seconds: 1));
      }

      // With the REAL store, saveCover queued before the awaited
      // delete completes is discarded as stale (returns false);
      // awaited-delete-first ordering lets recovery actually
      // fetch once, persist, and render the replacement version
      // (v0 corrupt -> delete bump -> save bump).
      expect(adapter.fetchCount, 1);
      expect(corruptFile.existsSync(), isTrue);
      expect(corruptFile.readAsBytesSync(), _jpegBytes());
      expect(
        find.byKey(const ValueKey<String>('["src","rc1"]:2')),
        findsOneWidget,
      );
      final localImages = imageWidgets()
          .where((image) => hasFileImagePath(image, corruptFile.path))
          .toList();
      expect(localImages, hasLength(2));
    });

    testWidgets('real store: refreshed Hitomi URL after prior failure fetches '
        'new URL and persists it', (tester) async {
      final root = Directory.systemTemp.createTempSync('fav_stage_hit_');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final requestedPaths = <String>[];
      final adapter = _FakeAdapter((options) async {
        requestedPaths.add(options.uri.path);
        if (options.uri.path.contains('old')) {
          return ResponseBody.fromBytes(_jpegBytes(), 500);
        }
        return ResponseBody.fromBytes(_jpegBytes(), 200);
      });
      final realStore = _realStore(root, adapter);

      final mockSource = MockContentSource();
      final mockRegistry = MockContentSourceRegistry();
      final detailCompleter = Completer<Content>();
      when(() => mockSource.getDetail(any(), onCancel: any(named: 'onCancel')))
          .thenAnswer((_) => detailCompleter.future);
      when(() => mockRegistry.getSource('hitomi')).thenReturn(mockSource);

      await pumpStage(
        tester,
        contentId: 'hitomi1',
        sourceId: 'hitomi',
        coverUrl: 'https://cdn.example/old.jpg',
        withBuilder: true,
        storeOverride: realStore,
        registry: mockRegistry,
      );

      // Let the initial backfill with the OLD url fail against
      // the real store (failure marker recorded), while the
      // Hitomi detail refresh is still pending.
      // Interleave runAsync (real IO) with pumps: IO continuations
      // queued in the fake zone only advance on pump.
      var failed = false;
      for (var i = 0; i < 25 && !failed; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump(const Duration(seconds: 1));
        failed = realStore.hasFailed('hitomi', 'hitomi1');
      }
      expect(failed, isTrue, reason: 'setup: old-URL save must fail');
      await tester.pump();

      // Now the refreshed URL arrives. Coordination must clear
      // the failure marker (awaited deleteCover generation bump)
      // BEFORE saveCover(newUrl), or the real store rejects the
      // refreshed save outright / joins the stale attempt.
      detailCompleter.complete(
        Content(
          id: 'hitomi1',
          sourceId: 'hitomi',
          title: 'Hitomi One',
          coverUrl: 'https://cdn.example/new.jpg',
          tags: const [],
          artists: const [],
          characters: const [],
          parodies: const [],
          groups: const [],
          language: '',
          pageCount: 0,
          imageUrls: const [],
          uploadDate: DateTime(2024),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pump(const Duration(seconds: 1));
      }

      expect(
        requestedPaths.where((path) => path.contains('new')),
        isNotEmpty,
        reason: 'refreshed URL must actually be fetched: $requestedPaths',
      );
      final persisted = File(
        p.join(root.path, FavoriteCoverStore.fileNameFor('hitomi', 'hitomi1')),
      );
      expect(persisted.existsSync(), isTrue);
      expect(persisted.readAsBytesSync(), _jpegBytes());
      final localImages = imageWidgets()
          .where((image) => hasFileImagePath(image, persisted.path))
          .toList();
      expect(localImages, hasLength(2));
    });

    testWidgets(
      'offline card fetches once via real store and renders saved file',
      (tester) async {
        final root = Directory.systemTemp.createTempSync('fav_stage_off_');
        addTearDown(() {
          if (root.existsSync()) root.deleteSync(recursive: true);
        });
        final adapter = _FakeAdapter(
          (_) async => ResponseBody.fromBytes(_jpegBytes(), 200),
        );

        await pumpStage(
          tester,
          contentId: 'o1',
          coverUrl: 'https://cdn.example/o1.jpg',
          withBuilder: true,
          storeOverride: _realStore(root, adapter),
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          });
          await tester.pump(const Duration(seconds: 1));
        }

        expect(adapter.fetchCount, 1);
        final files = root.listSync().whereType<File>().toList();
        expect(files, hasLength(1));
        expect(
          p.basename(files.single.path),
          FavoriteCoverStore.fileNameFor('src', 'o1'),
        );
        final localImages = imageWidgets()
            .where((image) => hasFileImagePath(image, files.single.path))
            .toList();
        expect(localImages, hasLength(2));
      },
    );

    testWidgets(
      'online card single-fetches via real store and writes nothing',
      (tester) async {
        final root = Directory.systemTemp.createTempSync('fav_stage_on_');
        addTearDown(() {
          if (root.existsSync()) root.deleteSync(recursive: true);
        });
        final adapter = _FakeAdapter(
          (_) async => ResponseBody.fromBytes(_jpegBytes(), 200),
        );

        await pumpStage(
          tester,
          contentId: 'n1',
          coverUrl: 'https://cdn.example/n1.jpg',
          withBuilder: true,
          persistLocalCover: false,
          storeOverride: _realStore(root, adapter),
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          });
          await tester.pump(const Duration(seconds: 1));
        }

        expect(adapter.fetchCount, 1);
        expect(root.listSync(), isEmpty);
        final memoryImages = imageWidgets().where((image) {
          final provider = image.image;
          return provider is ResizeImage &&
              provider.imageProvider is MemoryImage;
        }).toList();
        expect(memoryImages, hasLength(2));
        final byteSources = memoryImages
            .map(
              (image) =>
                  ((image.image as ResizeImage).imageProvider as MemoryImage)
                      .bytes,
            )
            .toList();
        expect(identical(byteSources[0], byteSources[1]), isTrue);
      },
    );

    testWidgets(
      'stale corrupt error for old identity never deletes the cover',
      (tester) async {
        final file = File('/tmp/b1-cover.img');
        final completer = _PrimedErrorCompleter();
        final provider = ResizeImage(FileImage(file), width: 400);
        final key = await provider.obtainKey(ImageConfiguration.empty);
        PaintingBinding.instance.imageCache.putIfAbsent(key, () => completer);
        completer.addListener(
          ImageStreamListener(
            (_, _) {},
            onError: (_, _) {},
            reportErrors: false,
          ),
        );
        // Deliberately do not report the error yet.
        when(() => store.resolveLocalFileEntry('src', 'b1'))
            .thenAnswer((_) async => LocalCoverEntry(file, 7));
        when(() => store.resolveLocalFileEntry('src', 'c1'))
            .thenAnswer((_) async => null);

        await pumpStage(tester, contentId: 'b1', withBuilder: true);

        // Identity changes before the v7 decode error is delivered:
        // the stale callback must be dropped by the guard, not delete.
        await pumpStage(tester, contentId: 'c1');
        completer.reportError(
          exception: StateError('corrupt'),
          stack: StackTrace.empty,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        verifyNever(
          () => store.deleteCoverIfVersionMatches(any(), any(), any()),
        );
      },
    );

    testWidgets('empty coverUrl renders placeholder without network provider '
        'and blurThumbnails gates ImageFiltered', (tester) async {
      when(() => store.resolveLocalFileEntry(any(), any()))
          .thenAnswer((_) async => null);

      await pumpStage(tester, contentId: 'e1', withBuilder: true);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ImageFiltered), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w.runtimeType.toString().contains('ExtendedNetworkImageProvider'),
        ),
        findsNothing,
      );
      expect(find.byType(BackdropFilter), findsNothing);

      await pumpStage(
        tester,
        contentId: 'e1',
        blurThumbnails: true,
        withBuilder: true,
      );
      expect(find.byType(ImageFiltered), findsWidgets);
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });

  Widget cardHarness({
    required Brightness brightness,
    required Widget child,
    double width = 360,
    double textScale = 1.5,
  }) {
    return MaterialApp(
      theme: ThemeData(brightness: brightness),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 800),
            textScaler: TextScaler.linear(textScale),
          ),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: child),
          ),
        ),
      ),
    );
  }

  FavoriteAmbientGridCard gridCard({
    String title = 'Alpha Title',
    bool isSelected = false,
    bool isSelectionMode = false,
  }) {
    return FavoriteAmbientGridCard(
      contentId: '1',
      sourceId: 'src',
      title: title,
      coverUrl: '',
      searchQuery: '',
      blurThumbnails: false,
      isSelected: isSelected,
      isSelectionMode: isSelectionMode,
      sourceColor: Colors.blue,
      onTap: () {},
      onLongPress: () {},
      onFolderTap: () {},
      onRemoveTap: () {},
      coverStore: store,
    );
  }

  FavoriteAmbientListCard listCard({
    String title = 'Alpha Title',
    bool isSelected = false,
    bool isSelectionMode = false,
  }) {
    return FavoriteAmbientListCard(
      contentId: '1',
      sourceId: 'src',
      title: title,
      subtitle: 'Collection · 1d ago',
      coverUrl: '',
      searchQuery: '',
      blurThumbnails: false,
      isSelected: isSelected,
      isSelectionMode: isSelectionMode,
      sourceColor: Colors.blue,
      onTap: () {},
      onLongPress: () {},
      onFolderTap: () {},
      onRemoveTap: () {},
      coverStore: store,
    );
  }

  void stubNoLocal() {
    when(() => store.resolveLocalFileEntry(any(), any()))
        .thenAnswer((_) async => null);
  }

  group('FavoriteAmbientCards (V1 Grid + L1 List)', () {
    testWidgets(
      'V1 Grid card renders zero-crop cover, dark bottom scrim, source '
      'pill, 2-line title, and >=48dp IconButtons with tooltips',
      (tester) async {
        stubNoLocal();
        await tester.pumpWidget(
          cardHarness(
            brightness: Brightness.dark,
            width: 170,
            textScale: 1.0,
            child: AspectRatio(aspectRatio: 3 / 4, child: gridCard()),
          ),
        );
        await tester.pump();

        // Zero crop: local foreground/contain path is covered by the
        // stage test; here the empty-url placeholder foreground keeps
        // BoxFit.contain via the stage, and the card must not crop.
        expect(find.byType(FavoriteAmbientGridCard), findsOneWidget);
        expect(find.text('Alpha Title'), findsOneWidget);
        expect(find.text('SRC'), findsOneWidget);
        expect(find.byTooltip('Collections'), findsOneWidget);
        expect(find.byTooltip('Remove Favorite'), findsOneWidget);
        for (final finder in [
          find.byTooltip('Collections'),
          find.byTooltip('Remove Favorite'),
        ]) {
          final size = tester.getSize(finder);
          expect(size.width, greaterThanOrEqualTo(48));
          expect(size.height, greaterThanOrEqualTo(48));
        }
        expect(find.byIcon(Icons.folder_special_outlined), findsOneWidget);
        expect(find.byIcon(Icons.favorite), findsOneWidget);

        final title = tester.widget<Text>(find.text('Alpha Title'));
        expect(title.maxLines, 2);
        expect(title.overflow, TextOverflow.ellipsis);
        expect(title.style?.color, Colors.white);

        // Dark bottom scrim gradient over Colors.black.
        final gradients = find
            .byWidgetPredicate((w) => w is DecoratedBox)
            .evaluate()
            .map((e) => (e.widget as DecoratedBox).decoration)
            .whereType<BoxDecoration>()
            .map((d) => d.gradient)
            .whereType<LinearGradient>()
            .toList();
        expect(
          gradients.any(
            (g) =>
                g.colors.any((c) => c == Colors.black.withValues(alpha: 0.97)),
          ),
          isTrue,
        );
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('L1 List card renders horizontal ambient stage, 2-line title, '
        'subtitle, source pill, and >=48dp IconButtons', (tester) async {
      stubNoLocal();
      await tester.pumpWidget(
        cardHarness(
          brightness: Brightness.dark,
          width: 328,
          textScale: 1.0,
          child: listCard(),
        ),
      );
      await tester.pump();

      expect(find.text('Alpha Title'), findsOneWidget);
      expect(find.text('Collection · 1d ago'), findsOneWidget);
      expect(find.text('SRC'), findsOneWidget);
      expect(find.byTooltip('Collections'), findsOneWidget);
      expect(find.byTooltip('Remove Favorite'), findsOneWidget);
      for (final finder in [
        find.byTooltip('Collections'),
        find.byTooltip('Remove Favorite'),
      ]) {
        final size = tester.getSize(finder);
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      }
      final gradients = find
          .byWidgetPredicate((w) => w is DecoratedBox)
          .evaluate()
          .map((e) => (e.widget as DecoratedBox).decoration)
          .whereType<BoxDecoration>()
          .map((d) => d.gradient)
          .whereType<LinearGradient>()
          .toList();
      expect(
        gradients.any(
          (g) =>
              g.begin == Alignment.centerLeft &&
              g.end == Alignment.centerRight &&
              g.colors.any((c) => c == Colors.black.withValues(alpha: 0.98)),
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'both cards stay high-contrast and free of overflow under Light '
      'theme, Dark theme, 360dp width, and 1.5x textScale',
      (tester) async {
        stubNoLocal();
        final longTitle = '${'LongTitle' * 6} ${'中文标题' * 8}';
        for (final brightness in [Brightness.light, Brightness.dark]) {
          await tester.pumpWidget(
            cardHarness(
              brightness: brightness,
              width: 170,
              child: AspectRatio(
                aspectRatio: 3 / 4,
                child: gridCard(title: longTitle),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          final gridTitle = tester.widget<Text>(find.text(longTitle));
          expect(gridTitle.style?.color, Colors.white);
          expect(gridTitle.maxLines, 2);
          expect(gridTitle.overflow, TextOverflow.ellipsis);

          await tester.pumpWidget(
            cardHarness(
              brightness: brightness,
              width: 328,
              child: listCard(title: longTitle),
            ),
          );
          await tester.pump();
          final listTitle = tester.widget<Text>(find.text(longTitle));
          expect(listTitle.style?.color, Colors.white);
          expect(listTitle.maxLines, 2);
          expect(listTitle.overflow, TextOverflow.ellipsis);
        }
      },
    );

    testWidgets(
      'V1 foreground stage never overlaps footer at 360dp and 1.5x scale',
      (tester) async {
        stubNoLocal();
        final longTitle = '${'LongTitle' * 6} ${'中文标题' * 8}';
        await tester.pumpWidget(
          cardHarness(
            brightness: Brightness.dark,
            width: 170,
            child: AspectRatio(
              aspectRatio: 3 / 4,
              child: gridCard(title: longTitle),
            ),
          ),
        );
        await tester.pump();

        final stageRect = tester.getRect(
          find.byKey(const Key('favoriteGridForegroundStage')),
        );
        final footerRect = tester.getRect(
          find.byKey(const Key('favoriteGridFooter')),
        );
        expect(tester.takeException(), isNull);
        expect(stageRect.bottom, lessThanOrEqualTo(footerRect.top + 0.1));
      },
    );

    testWidgets(
      'L1 scrim and source pill stay AA-legible over bright artwork',
      (tester) async {
        stubNoLocal();
        await tester.pumpWidget(
          cardHarness(
            brightness: Brightness.light,
            width: 360,
            textScale: 1.0,
            child: FavoriteAmbientListCard(
              contentId: '1',
              sourceId: 'src',
              title: 'Alpha Title',
              subtitle: 'Collection · 1d ago',
              coverUrl: '',
              searchQuery: '',
              blurThumbnails: false,
              isSelected: false,
              isSelectionMode: false,
              // Worst case: Note Dark white source color.
              sourceColor: Colors.white,
              onTap: () {},
              onLongPress: () {},
              onFolderTap: () {},
              onRemoveTap: () {},
              coverStore: store,
            ),
          ),
        );
        await tester.pump();

        // Darkest scrim stop nearly opaque.
        final gradients = find
            .byWidgetPredicate((w) => w is DecoratedBox)
            .evaluate()
            .map((e) => (e.widget as DecoratedBox).decoration)
            .whereType<BoxDecoration>()
            .map((d) => d.gradient)
            .whereType<LinearGradient>()
            .toList();
        final darkestAlpha = gradients
            .expand((g) => g.colors)
            .map((c) => c.a)
            .reduce((a, b) => a > b ? a : b);
        expect(darkestAlpha, greaterThanOrEqualTo(0.95));

        // Pill background (darkened source color) vs white label: AA.
        final pillColor = find
            .byWidgetPredicate((w) {
              if (w is! DecoratedBox) return false;
              final decoration = w.decoration;
              return decoration is BoxDecoration &&
                  decoration.color != null &&
                  decoration.gradient == null;
            })
            .evaluate()
            .map(
              (e) => ((e.widget as DecoratedBox).decoration as BoxDecoration)
                  .color!,
            )
            .first;
        final luminance = pillColor.computeLuminance();
        final contrastVsWhite = (1.0 + 0.05) / (luminance + 0.05);
        expect(contrastVsWhite, greaterThanOrEqualTo(4.5));

        // Subtitle contrast over pure-white artwork, measured at the
        // subtitle's actual x position inside the horizontal scrim.
        final horizontal = gradients.firstWhere(
          (g) => g.begin == Alignment.centerLeft,
        );
        double alphaAt(double t) {
          final stops =
              horizontal.stops ??
              List<double>.generate(
                horizontal.colors.length,
                (i) => i / (horizontal.colors.length - 1),
              );
          for (var i = 0; i < stops.length - 1; i++) {
            if (t <= stops[i + 1]) {
              final local = (t - stops[i]) / (stops[i + 1] - stops[i]);
              return horizontal.colors[i].a +
                  (horizontal.colors[i + 1].a - horizontal.colors[i].a) * local;
            }
          }
          return horizontal.colors.last.a;
        }

        final subtitleWidget = tester.widget<Text>(
          find.text('Collection · 1d ago'),
        );
        final subtitleColor = subtitleWidget.style!.color!;
        expect(subtitleColor.a, greaterThanOrEqualTo(0.88));
        final cardRect = tester.getRect(find.byType(FavoriteAmbientListCard));
        final subtitleRect = tester.getRect(find.text('Collection · 1d ago'));
        final fraction =
            (subtitleRect.center.dx - cardRect.left) / cardRect.width;
        final bgChannel = 255 * (1 - alphaAt(fraction.clamp(0.0, 1.0)));
        final bg = Color.fromRGBO(
          bgChannel.round(),
          bgChannel.round(),
          bgChannel.round(),
          1,
        );
        final textChannel =
            255 * subtitleColor.a + bgChannel * (1 - subtitleColor.a);
        final textColor = Color.fromRGBO(
          textChannel.round(),
          textChannel.round(),
          textChannel.round(),
          1,
        );
        final subtitleContrast =
            (textColor.computeLuminance() + 0.05) /
            (bg.computeLuminance() + 0.05);
        expect(subtitleContrast, greaterThanOrEqualTo(4.5));
      },
    );

    testWidgets('selection mode shows check badge, primary border, and hides '
        'folder/heart buttons', (tester) async {
      stubNoLocal();
      await tester.pumpWidget(
        cardHarness(
          brightness: Brightness.dark,
          width: 170,
          textScale: 1.0,
          child: AspectRatio(
            aspectRatio: 3 / 4,
            child: gridCard(isSelected: true, isSelectionMode: true),
          ),
        ),
      );
      await tester.pump();
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.folder_special_outlined), findsNothing);
      expect(find.byIcon(Icons.favorite), findsNothing);

      await tester.pumpWidget(
        cardHarness(
          brightness: Brightness.dark,
          width: 328,
          textScale: 1.0,
          child: listCard(isSelected: true, isSelectionMode: true),
        ),
      );
      await tester.pump();
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.folder_special_outlined), findsNothing);
      expect(find.byIcon(Icons.favorite), findsNothing);
    });
  });
}
