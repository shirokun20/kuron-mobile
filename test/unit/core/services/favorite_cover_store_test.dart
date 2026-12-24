import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/core/services/favorite_cover_store.dart';
import 'package:path/path.dart' as p;

class _FakeSource extends Fake implements ContentSource {
  @override
  String get id => 'src';

  @override
  Map<String, String> getImageDownloadHeaders({
    required String imageUrl,
    Map<String, String>? cookies,
  }) => <String, String>{
    'Cookie': 'session=secret',
    'Authorization': 'Bearer tok',
    'Proxy-Authorization': 'Basic p',
    'Referer': 'https://src.example/',
    'User-Agent': 'UA',
  };
}

class _FakeRawSecureSocket extends Fake implements RawSecureSocket {
  final StreamController<RawSocketEvent> events =
      StreamController<RawSocketEvent>();
  final List<String> calls = <String>[];
  final List<int> written = <int>[];
  bool acceptWrites = true;
  int writeChunkLimit = 1 << 30;
  Object? writeError;
  bool readEventsEnabledValue = true;
  bool closed = false;
  SocketDirection? shutdownDirection;

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return events.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Uint8List? read([int? length]) => null;

  @override
  int write(List<int> data, [int offset = 0, int? bytes]) {
    if (writeError != null) throw writeError!;
    calls.add('write');
    if (!acceptWrites) return 0;
    final requested = bytes ?? data.length - offset;
    final count = requested < writeChunkLimit ? requested : writeChunkLimit;
    written.addAll(data.skip(offset).take(count));
    return count;
  }

  @override
  bool get readEventsEnabled => readEventsEnabledValue;

  @override
  set readEventsEnabled(bool enabled) {
    readEventsEnabledValue = enabled;
    calls.add('readEvents=$enabled');
  }

  @override
  bool get writeEventsEnabled => true;

  @override
  set writeEventsEnabled(bool enabled) {
    calls.add('writeEvents=$enabled');
  }

  @override
  void shutdown(SocketDirection direction) {
    shutdownDirection = direction;
    calls.add('shutdown');
  }

  @override
  Future<RawSocket> close() {
    closed = true;
    calls.add('close');
    return Future<RawSocket>.value(this);
  }

  @override
  bool setOption(SocketOption option, bool enabled) => true;

  @override
  Uint8List getRawOption(RawSocketOption option) => Uint8List(0);

  @override
  void setRawOption(RawSocketOption option) {}

  @override
  InternetAddress get address => InternetAddress.loopbackIPv4;

  @override
  InternetAddress get remoteAddress => InternetAddress.loopbackIPv4;

  @override
  int get port => 443;

  @override
  int get remotePort => 443;
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  int fetchCount = 0;
  int active = 0;
  int maxActive = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    fetchCount++;
    active++;
    if (active > maxActive) maxActive = active;
    try {
      return await handler(options);
    } finally {
      active--;
    }
  }
}

List<int> _jpegBytes([int extra = 8]) => <int>[
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  ...List<int>.filled(extra, 0),
];

ResponseBody _ok(List<int> bytes) => ResponseBody.fromBytes(bytes, 200);

void main() {
  group('FavoriteCoverStore', () {
    late Directory root;
    late _FakeAdapter adapter;
    late FavoriteCoverStore store;

    FavoriteCoverStore makeStore({
      int? maxBytes,
      int? maxCacheEntries,
      int? maxFailedKeys,
      Duration? downloadDeadline,
      ContentSourceRegistry? registry,
      Future<List<InternetAddress>> Function(String host)? lookupHost,
    }) {
      final dio = Dio()..httpClientAdapter = adapter;
      return FavoriteCoverStore(
        dio: dio,
        registry: registry,
        rootDirectory: root,
        // Default: public resolution so fake-adapter downloads proceed.
        lookupHost:
            lookupHost ??
            (_) async => <InternetAddress>[InternetAddress('93.184.216.34')],
        maxBytes: maxBytes ?? FavoriteCoverStore.defaultMaxBytes,
        maxCacheEntries: maxCacheEntries ?? 1000,
        maxFailedKeys: maxFailedKeys ?? 500,
        downloadDeadline:
            downloadDeadline ?? FavoriteCoverStore.defaultDownloadDeadline,
      );
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('fav_covers_test_');
      adapter = _FakeAdapter((_) async => _ok(_jpegBytes()));
      store = makeStore();
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('5 MB cap is the configured default', () {
      expect(FavoriteCoverStore.defaultMaxBytes, 5 * 1024 * 1024);
    });

    test('filename is deterministic SHA-256 and traversal-safe', () {
      final name = FavoriteCoverStore.fileNameFor('../../etc', '../passwd');
      expect(name, matches(RegExp(r'^[0-9a-f]{64}\.img$')));
      expect(name, isNot(contains('/')));
      expect(name, isNot(contains(r'\')));
      expect(name, isNot(contains('..')));
      expect(
        FavoriteCoverStore.fileNameFor('src', '1'),
        FavoriteCoverStore.fileNameFor('src', '1'),
      );
      expect(
        FavoriteCoverStore.fileNameFor('src', '1'),
        isNot(FavoriteCoverStore.fileNameFor('src', '2')),
      );
      expect(
        FavoriteCoverStore.fileNameFor('src', '1'),
        isNot(FavoriteCoverStore.fileNameFor('other', '1')),
      );
    });

    test('magic-byte validator accepts images, rejects junk', () {
      expect(FavoriteCoverStore.hasValidImageMagicBytes(_jpegBytes()), isTrue);
      expect(
        FavoriteCoverStore.hasValidImageMagicBytes(<int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
        ]),
        isTrue,
      );
      expect(
        FavoriteCoverStore.hasValidImageMagicBytes('GIF89a'.codeUnits),
        isTrue,
      );
      expect(
        FavoriteCoverStore.hasValidImageMagicBytes(<int>[
          ...'RIFF'.codeUnits,
          0,
          0,
          0,
          0,
          ...'WEBP'.codeUnits,
        ]),
        isTrue,
      );
      expect(FavoriteCoverStore.hasValidImageMagicBytes(const []), isFalse);
      expect(
        FavoriteCoverStore.hasValidImageMagicBytes(
          '<html>cf challenge</html>'.codeUnits,
        ),
        isFalse,
      );
      expect(
        FavoriteCoverStore.hasValidImageMagicBytes(<int>[1, 2, 3, 4, 5]),
        isFalse,
      );
    });

    test('saveCover writes atomically (.tmp -> .img) and caches', () async {
      final saved = await store.saveCover(
        sourceId: 'src',
        contentId: '1',
        coverUrl: 'https://cdn.example/cover.jpg',
      );
      expect(saved, isTrue);

      final expected = File(
        p.join(root.path, FavoriteCoverStore.fileNameFor('src', '1')),
      );
      expect(await expected.exists(), isTrue);
      expect(await expected.readAsBytes(), _jpegBytes());
      expect(await File('${expected.path}.tmp').exists(), isFalse);

      final resolved = await store.resolveLocalFile('src', '1');
      expect(resolved?.path, expected.path);

      // Cache hit: stale path returned until invalidated; after
      // invalidate() the missing file resolves to null.
      await expected.delete();
      expect((await store.resolveLocalFile('src', '1'))?.path, expected.path);
      store.invalidate('src', '1');
      expect(await store.resolveLocalFile('src', '1'), isNull);
    });

    test('HTML payload is rejected without leaving files', () async {
      adapter = _FakeAdapter(
        (_) async => _ok('<html>Attention Required</html>'.codeUnits),
      );
      store = makeStore();
      final saved = await store.saveCover(
        sourceId: 'src',
        contentId: 'html',
        coverUrl: 'https://cdn.example/x.jpg',
      );
      expect(saved, isFalse);
      expect(await root.list().toList(), isEmpty);
    });

    test('oversized payload is rejected without .img/.tmp leftovers', () async {
      final oversized = Uint8List(FavoriteCoverStore.defaultMaxBytes + 1);
      oversized.setAll(0, _jpegBytes());
      adapter = _FakeAdapter((_) async => _ok(oversized));
      store = makeStore();
      final saved = await store.saveCover(
        sourceId: 'src',
        contentId: 'big',
        coverUrl: 'https://cdn.example/big.jpg',
      );
      expect(saved, isFalse);
      expect(await root.list().toList(), isEmpty);
      expect(await store.resolveLocalFile('src', 'big'), isNull);
    });

    test('fetchCoverBytes returns validated bytes without writing', () async {
      final bytes = await store.fetchCoverBytes(
        sourceId: 'src',
        coverUrl: 'https://cdn.example/cover.jpg',
      );
      expect(bytes, _jpegBytes());
      expect(adapter.fetchCount, 1);
      expect(await root.list().toList(), isEmpty);
    });

    test('fetchCoverBytes rejects HTML payload without disk writes', () async {
      adapter = _FakeAdapter(
        (_) async => _ok('<html>Attention Required</html>'.codeUnits),
      );
      store = makeStore();
      final bytes = await store.fetchCoverBytes(
        sourceId: 'src',
        coverUrl: 'https://cdn.example/x.jpg',
      );
      expect(bytes, isNull);
      expect(await root.list().toList(), isEmpty);
    });

    test('fetchCoverBytes rejects oversized payload', () async {
      adapter = _FakeAdapter((_) async => _ok(_jpegBytes(100)));
      store = makeStore(maxBytes: 16);
      final bytes = await store.fetchCoverBytes(
        sourceId: 'src',
        coverUrl: 'https://cdn.example/big.jpg',
      );
      expect(bytes, isNull);
      expect(adapter.fetchCount, lessThanOrEqualTo(1));
      expect(await root.list().toList(), isEmpty);
    });

    test(
      'fetchCoverBytes rejects private-host resolution without fetching',
      () async {
        store = makeStore(
          lookupHost: (_) async => <InternetAddress>[
            InternetAddress.loopbackIPv4,
          ],
        );
        final bytes = await store.fetchCoverBytes(
          sourceId: 'src',
          coverUrl: 'https://cdn.example/cover.jpg',
        );
        expect(bytes, isNull);
        expect(adapter.fetchCount, 0);
      },
    );

    test(
      'fetchCoverBytes rejects unsafe destination without fetching',
      () async {
        final bytes = await store.fetchCoverBytes(
          sourceId: 'src',
          coverUrl: 'http://127.0.0.1/cover.jpg',
        );
        expect(bytes, isNull);
        expect(adapter.fetchCount, 0);
      },
    );

    test('in-flight dedupe + concurrency cap of 2', () async {
      adapter = _FakeAdapter((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        return _ok(_jpegBytes());
      });
      store = makeStore();

      // Same key x3 concurrently -> single fetch.
      final dupes = await Future.wait<bool>(<Future<bool>>[
        store.saveCover(
          sourceId: 's',
          contentId: 'dup',
          coverUrl: 'https://x/dup.jpg',
        ),
        store.saveCover(
          sourceId: 's',
          contentId: 'dup',
          coverUrl: 'https://x/dup.jpg',
        ),
        store.saveCover(
          sourceId: 's',
          contentId: 'dup',
          coverUrl: 'https://x/dup.jpg',
        ),
      ]);
      expect(dupes, <bool>[true, true, true]);
      expect(adapter.fetchCount, 1);

      // Distinct keys fan out, but never more than 2 at once.
      adapter.fetchCount = 0;
      adapter.maxActive = 0;
      final results = await Future.wait<bool>(<Future<bool>>[
        for (var i = 0; i < 5; i++)
          store.saveCover(
            sourceId: 's',
            contentId: 'c$i',
            coverUrl: 'https://x/$i.jpg',
          ),
      ]);
      expect(results, everyElement(isTrue));
      expect(adapter.fetchCount, 5);
      expect(adapter.maxActive, lessThanOrEqualTo(2));
    });

    test('failed keys are suppressed until deleteCover clears them', () async {
      var fail = true;
      adapter = _FakeAdapter((_) async {
        if (fail) throw StateError('network down');
        return _ok(_jpegBytes());
      });
      store = makeStore();

      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'f1',
          coverUrl: 'https://x/f.jpg',
        ),
        isFalse,
      );
      expect(store.hasFailed('s', 'f1'), isTrue);
      // Retry loop suppressed: no second fetch.
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'f1',
          coverUrl: 'https://x/f.jpg',
        ),
        isFalse,
      );
      expect(adapter.fetchCount, 1);

      fail = false;
      await store.deleteCover('s', 'f1');
      expect(store.hasFailed('s', 'f1'), isFalse);
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'f1',
          coverUrl: 'https://x/f.jpg',
        ),
        isTrue,
      );
      expect(adapter.fetchCount, 2);
    });

    test('deleteCover is idempotent', () async {
      await store.saveCover(
        sourceId: 's',
        contentId: 'd1',
        coverUrl: 'https://x/d.jpg',
      );
      await store.deleteCover('s', 'd1');
      await store.deleteCover('s', 'd1');
      await store.deleteCover('never', 'saved');
      expect(await store.resolveLocalFile('s', 'd1'), isNull);
    });

    test('collision-free keys: ("a:b","c") != ("a","b:c")', () async {
      expect(
        FavoriteCoverStore.coverKey('a:b', 'c'),
        isNot(FavoriteCoverStore.coverKey('a', 'b:c')),
      );
      expect(
        FavoriteCoverStore.fileNameFor('a:b', 'c'),
        isNot(FavoriteCoverStore.fileNameFor('a', 'b:c')),
      );
      expect(
        await store.saveCover(
          sourceId: 'a:b',
          contentId: 'c',
          coverUrl: 'https://x/1.jpg',
        ),
        isTrue,
      );
      expect(
        await store.saveCover(
          sourceId: 'a',
          contentId: 'b:c',
          coverUrl: 'https://x/2.jpg',
        ),
        isTrue,
      );
      expect(await root.list().length, 2);
    });

    test('destination validation rejects unsafe literals/userinfo', () {
      bool safe(String url) =>
          FavoriteCoverStore.isSafeCoverDestination(Uri.parse(url));
      expect(safe('https://cdn.example/x.jpg'), isTrue);
      expect(safe('http://8.8.8.8/x.jpg'), isTrue);
      expect(safe('http://172.32.0.1/x.jpg'), isTrue); // outside 172.16/12
      for (final url in <String>[
        'ftp://cdn.example/x.jpg',
        'https://user:pass@cdn.example/x.jpg',
        'https://user@cdn.example/x.jpg',
        'http://127.0.0.1/x.jpg',
        'http://10.0.0.5/x.jpg',
        'http://172.16.0.1/x.jpg',
        'http://172.31.255.1/x.jpg',
        'http://192.168.1.1/x.jpg',
        'http://169.254.1.1/x.jpg',
        'http://0.0.0.0/x.jpg',
        'http://[::1]/x.jpg',
        'http://[::]/x.jpg',
        'http://[fd00::1]/x.jpg',
        'http://[fc00::1]/x.jpg',
        'http://[fe80::1]/x.jpg',
        'http://localhost/x.jpg',
        'http:///x.jpg',
        // Expanded / mapped IPv6 forms.
        'http://[0:0:0:0:0:0:0:1]/x.jpg',
        'http://[0:0:0:0:0:0:0:0]/x.jpg',
        'http://[fe80:0:0:0:0:0:0:1]/x.jpg',
        'http://[::ffff:127.0.0.1]/x.jpg',
        'http://[0:0:0:0:0:ffff:127.0.0.1]/x.jpg',
        'http://[0:0:0:0:0:ffff:7f00:1]/x.jpg',
        // Alternate numeric IPv4 encodings (inet_aton spellings).
        'http://2130706433/x.jpg', // 127.0.0.1 as single integer
        'http://0x7f000001/x.jpg', // hex
        'http://017700000001/x.jpg', // octal
        'http://127.1/x.jpg', // shorthand
        'http://127.0.1/x.jpg', // shorthand 3-part
        'http://0x7f.1/x.jpg', // mixed radix
        'http://2852039166/x.jpg', // 169.254.x as single integer
        'http://printer.local/x.jpg',
      ]) {
        expect(safe(url), isFalse, reason: url);
      }
      expect(safe('http://0x08080808/x.jpg'), isTrue); // 8.8.8.8 hex
      expect(safe('http://[::ffff:808:808]/x.jpg'), isTrue); // mapped 8.8.8.8
      expect(safe('http://123.example.com/x.jpg'), isTrue); // hostname
    });

    test('chunked stream over 5 MiB is aborted, no files left', () async {
      // Emit 3 x 2 MiB immediately (crosses the cap), then a 4th only
      // after 100 ms if nobody cancelled — a working abort must cancel
      // the subscription so the 4th chunk is never emitted.
      var emitted = 0;
      var cancelled = false;
      Uint8List chunk() => Uint8List(2 * 1024 * 1024);
      final first = chunk()..setAll(0, _jpegBytes());
      late final StreamController<Uint8List> controller;
      controller = StreamController<Uint8List>(
        onListen: () {
          emitted++;
          controller.add(first);
          emitted++;
          controller.add(chunk());
          emitted++;
          controller.add(chunk());
          Timer(const Duration(milliseconds: 100), () {
            if (!cancelled && !controller.isClosed) {
              emitted++;
              controller.add(chunk());
              unawaited(controller.close());
            }
          });
        },
        onCancel: () => cancelled = true,
      );

      adapter = _FakeAdapter((_) async => ResponseBody(controller.stream, 200));
      store = makeStore();
      final saved = await store.saveCover(
        sourceId: 'src',
        contentId: 'chunked',
        coverUrl: 'https://cdn.example/big.jpg',
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(saved, isFalse);
      expect(cancelled, isTrue);
      expect(emitted, 3); // 4th chunk never produced after abort
      expect(await root.list().toList(), isEmpty);
    });

    test('relative redirect to safe URL succeeds', () async {
      adapter = _FakeAdapter((options) async {
        if (options.path.contains('redir')) {
          return ResponseBody(
            Stream<Uint8List>.empty(),
            302,
            headers: <String, List<String>>{
              'location': <String>['/final.jpg'],
            },
          );
        }
        return _ok(_jpegBytes());
      });
      store = makeStore();
      expect(
        await store.saveCover(
          sourceId: 'src',
          contentId: 'redir1',
          coverUrl: 'https://cdn.example/redir.jpg',
        ),
        isTrue,
      );
      expect(adapter.fetchCount, 2);
      expect(await store.resolveLocalFile('src', 'redir1'), isNotNull);
    });

    test(
      'redirects to unsafe schemes/hosts and excess hops rejected',
      () async {
        Future<bool> save(String id, String url) =>
            store.saveCover(sourceId: 'src', contentId: id, coverUrl: url);

        // Redirect hop to private IP literal.
        adapter = _FakeAdapter(
          (_) async => ResponseBody(
            Stream<Uint8List>.empty(),
            302,
            headers: <String, List<String>>{
              'location': <String>['http://192.168.1.1/x.jpg'],
            },
          ),
        );
        store = makeStore();
        expect(await save('r-priv', 'https://cdn.example/a.jpg'), isFalse);
        expect(adapter.fetchCount, 1); // unsafe hop never fetched

        // Redirect hop to non-http scheme.
        adapter = _FakeAdapter(
          (_) async => ResponseBody(
            Stream<Uint8List>.empty(),
            302,
            headers: <String, List<String>>{
              'location': <String>['ftp://cdn.example/x.jpg'],
            },
          ),
        );
        store = makeStore();
        expect(await save('r-ftp', 'https://cdn.example/a.jpg'), isFalse);
        expect(adapter.fetchCount, 1);

        // Endless relative redirects: initial + 5 hops, then rejected.
        adapter = _FakeAdapter((options) async {
          final n = int.tryParse(options.path.split('/hop').last) ?? 0;
          return ResponseBody(
            Stream<Uint8List>.empty(),
            302,
            headers: <String, List<String>>{
              'location': <String>['/hop${n + 1}'],
            },
          );
        });
        store = makeStore();
        expect(await save('r-many', 'https://cdn.example/hop0'), isFalse);
        expect(adapter.fetchCount, 6);
        expect(await root.list().toList(), isEmpty);
      },
    );

    test('unsafe initial URL never reaches the adapter', () async {
      expect(
        await store.saveCover(
          sourceId: 'src',
          contentId: 'unsafe1',
          coverUrl: 'http://127.0.0.1/x.jpg',
        ),
        isFalse,
      );
      expect(
        await store.saveCover(
          sourceId: 'src',
          contentId: 'unsafe2',
          coverUrl: 'https://user:pass@cdn.example/x.jpg',
        ),
        isFalse,
      );
      expect(adapter.fetchCount, 0);
    });

    test('semaphore slots recover after adapter exceptions', () async {
      var fail = true;
      adapter = _FakeAdapter((_) async {
        if (fail) throw StateError('boom');
        return _ok(_jpegBytes());
      });
      store = makeStore();
      final failed = await Future.wait<bool>(<Future<bool>>[
        store.saveCover(
          sourceId: 's',
          contentId: 'f1',
          coverUrl: 'https://x/1.jpg',
        ),
        store.saveCover(
          sourceId: 's',
          contentId: 'f2',
          coverUrl: 'https://x/2.jpg',
        ),
      ]);
      expect(failed, <bool>[false, false]);

      fail = false;
      final recovered = await Future.wait<bool>(<Future<bool>>[
        store.saveCover(
          sourceId: 's',
          contentId: 'g1',
          coverUrl: 'https://x/3.jpg',
        ),
        store.saveCover(
          sourceId: 's',
          contentId: 'g2',
          coverUrl: 'https://x/4.jpg',
        ),
      ]);
      expect(recovered, <bool>[true, true]);
      expect(adapter.fetchCount, 4);
    });

    test('cache evicts oldest entries beyond the cap', () async {
      store = makeStore(maxCacheEntries: 3);
      for (var i = 0; i < 5; i++) {
        expect(
          await store.saveCover(
            sourceId: 's',
            contentId: 'k$i',
            coverUrl: 'https://x/$i.jpg',
          ),
          isTrue,
        );
      }
      File fileFor(String id) =>
          File(p.join(root.path, FavoriteCoverStore.fileNameFor('s', id)));
      // k0 evicted: external deletion is noticed on re-resolve.
      await fileFor('k0').delete();
      expect(await store.resolveLocalFile('s', 'k0'), isNull);
      // k4 still cached: stale path returned without disk check.
      await fileFor('k4').delete();
      expect(
        (await store.resolveLocalFile('s', 'k4'))?.path,
        fileFor('k4').path,
      );
    });

    test('failed-key set evicts oldest beyond the cap', () async {
      adapter = _FakeAdapter((_) async => throw StateError('down'));
      store = makeStore(maxFailedKeys: 2);
      for (var i = 0; i < 3; i++) {
        expect(
          await store.saveCover(
            sourceId: 's',
            contentId: 'f$i',
            coverUrl: 'https://x/$i.jpg',
          ),
          isFalse,
        );
      }
      expect(store.hasFailed('s', 'f0'), isFalse); // evicted
      expect(store.hasFailed('s', 'f2'), isTrue);

      adapter.fetchCount = 0;
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'f2',
          coverUrl: 'https://x/2.jpg',
        ),
        isFalse,
      );
      expect(adapter.fetchCount, 0); // still suppressed
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'f0',
          coverUrl: 'https://x/0.jpg',
        ),
        isFalse,
      );
      expect(adapter.fetchCount, 1); // evicted key retries
    });

    test('saveCover in flight during deleteCover does not resurrect', () async {
      final started = Completer<void>();
      final gate = Completer<ResponseBody>();
      var gated = true;
      adapter = _FakeAdapter((_) {
        if (gated) {
          gated = false;
          if (!started.isCompleted) started.complete();
          return gate.future;
        }
        return Future<ResponseBody>.value(_ok(_jpegBytes()));
      });
      store = makeStore();

      final saving = store.saveCover(
        sourceId: 's',
        contentId: 'race1',
        coverUrl: 'https://x/race.jpg',
      );
      await started.future;
      // Serialized: the delete runs after the gated save completes;
      // the save itself must discard its temp file (stale generation).
      final deleting = store.deleteCover('s', 'race1');
      gate.complete(_ok(_jpegBytes()));

      expect(await saving, isFalse);
      await deleting;
      expect(await root.list().toList(), isEmpty); // no .img, no .tmp
      expect(await store.resolveLocalFile('s', 'race1'), isNull);

      // A fresh save after the delete still works (new generation).
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'race1',
          coverUrl: 'https://x/race.jpg',
        ),
        isTrue,
      );
    });

    test('empty / non-http URLs are skipped', () async {
      expect(
        await store.saveCover(sourceId: 's', contentId: 'e1', coverUrl: ''),
        isFalse,
      );
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'e2',
          coverUrl: 'ftp://x/y.jpg',
        ),
        isFalse,
      );
      expect(adapter.fetchCount, 0);
    });

    test('discarded redirect response is canceled/closed', () async {
      var redirectCancelled = false;
      var redirectClosed = false;
      final redirectBody = StreamController<Uint8List>(
        onCancel: () => redirectCancelled = true,
      );
      adapter = _FakeAdapter((options) async {
        if (options.path.contains('redir')) {
          return ResponseBody(
            redirectBody.stream,
            302,
            onClose: () => redirectClosed = true,
            headers: <String, List<String>>{
              'location': <String>['/final.jpg'],
            },
          );
        }
        return _ok(_jpegBytes());
      });
      store = makeStore();
      expect(
        await store.saveCover(
          sourceId: 'src',
          contentId: 'rcancel',
          coverUrl: 'https://cdn.example/redir.jpg',
        ),
        isTrue,
      );
      // Dio may buffer the adapter stream, so subscription cancel
      // propagation is best-effort; adapter close (which frees the
      // real connection) must always happen on discard.
      expect(redirectClosed || redirectCancelled, isTrue);
      await redirectBody.close();
    });

    test('cross-origin redirect strips credential headers', () async {
      final registry = ContentSourceRegistry()..register(_FakeSource());
      final cookies = <Object?>[];
      final auths = <Object?>[];
      final referers = <Object?>[];
      adapter = _FakeAdapter((options) async {
        cookies.add(options.headers['cookie'] ?? options.headers['Cookie']);
        auths.add(
          options.headers['authorization'] ?? options.headers['Authorization'],
        );
        referers.add(options.headers['referer'] ?? options.headers['Referer']);
        if (options.path.contains('redir')) {
          return ResponseBody(
            Stream<Uint8List>.empty(),
            302,
            headers: <String, List<String>>{
              'location': <String>['https://other.example/final.jpg'],
            },
          );
        }
        return _ok(_jpegBytes());
      });
      store = makeStore(registry: registry);
      expect(
        await store.saveCover(
          sourceId: 'src',
          contentId: 'xorigin',
          coverUrl: 'https://cdn.example/redir.jpg',
        ),
        isTrue,
      );
      expect(cookies[0], contains('secret'));
      expect(auths[0], contains('tok'));
      expect(cookies[1], isNull); // stripped cross-origin
      expect(auths[1], isNull); // stripped cross-origin
      expect(referers[1], isNotNull); // non-sensitive forwarded

      // Same-origin redirect keeps credentials.
      cookies.clear();
      adapter = _FakeAdapter((options) async {
        cookies.add(options.headers['cookie'] ?? options.headers['Cookie']);
        if (options.path.contains('redir')) {
          return ResponseBody(
            Stream<Uint8List>.empty(),
            302,
            headers: <String, List<String>>{
              'location': <String>['/final.jpg'],
            },
          );
        }
        return _ok(_jpegBytes());
      });
      store = makeStore(registry: registry);
      expect(
        await store.saveCover(
          sourceId: 'src',
          contentId: 'sorigin',
          coverUrl: 'https://cdn.example/redir.jpg',
        ),
        isTrue,
      );
      expect(cookies, hasLength(2));
      expect(cookies[1], contains('secret'));
    });

    test(
      'sink failure (tmp path is a directory) fails clean, no litter',
      () async {
        final hashName = FavoriteCoverStore.fileNameFor('s', 'sink1');
        await Directory(p.join(root.path, '$hashName.tmp')).create();
        expect(
          await store.saveCover(
            sourceId: 's',
            contentId: 'sink1',
            coverUrl: 'https://x/s.jpg',
          ),
          isFalse,
        );
        expect(await File(p.join(root.path, hashName)).exists(), isFalse);
        expect(await root.list().toList(), isEmpty); // .tmp cleaned up too
      },
    );

    test('total deadline aborts a stalled body download', () async {
      final stalled = StreamController<Uint8List>();
      addTearDown(stalled.close);
      adapter = _FakeAdapter((_) async => ResponseBody(stalled.stream, 200));
      store = makeStore(downloadDeadline: const Duration(milliseconds: 300));
      final watch = Stopwatch()..start();
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'slow1',
          coverUrl: 'https://x/slow.jpg',
        ),
        isFalse,
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(await root.list().toList(), isEmpty);
    });

    test(
      'rapid delete -> re-add does not join or lose to stale save',
      () async {
        final started = Completer<void>();
        final gate = Completer<ResponseBody>();
        var gated = true;
        adapter = _FakeAdapter((_) {
          if (gated) {
            gated = false;
            if (!started.isCompleted) started.complete();
            return gate.future;
          }
          return Future<ResponseBody>.value(_ok(_jpegBytes()));
        });
        store = makeStore();

        final saving1 = store.saveCover(
          sourceId: 's',
          contentId: 'rapid1',
          coverUrl: 'https://x/r.jpg',
        );
        await started.future;
        final deleting = store.deleteCover('s', 'rapid1');
        final saving2 = store.saveCover(
          sourceId: 's',
          contentId: 'rapid1',
          coverUrl: 'https://x/r.jpg',
        );
        expect(identical(saving1, saving2), isFalse); // not joined to stale

        gate.complete(_ok(_jpegBytes()));
        expect(await saving1, isFalse); // stale save discards its temp
        await deleting;
        expect(await saving2, isTrue); // re-add queued behind delete wins
        expect(adapter.fetchCount, 2); // stale + fresh downloads
        final saved = await store.resolveLocalFile('s', 'rapid1');
        expect(saved, isNotNull);
        expect(await saved!.exists(), isTrue);
      },
    );

    test(
      'versioned delete spares newer replacement, deletes exact version',
      () async {
        var extra = 8;
        adapter = _FakeAdapter((_) async => _ok(_jpegBytes(extra)));
        store = makeStore();
        Future<bool> saveV() => store.saveCover(
          sourceId: 's',
          contentId: 'v1',
          coverUrl: 'https://x/v.jpg',
        );

        expect(await saveV(), isTrue);
        final file = File(
          p.join(root.path, FavoriteCoverStore.fileNameFor('s', 'v1')),
        );
        final entry1 = await store.resolveLocalFileEntry('s', 'v1');
        expect(entry1, isNotNull);
        final version1 = entry1!.version;

        // Newer replacement committed through the store (version bump).
        await file.delete();
        store.invalidate('s', 'v1');
        extra = 64;
        expect(await saveV(), isTrue);
        final entry2 = await store.resolveLocalFileEntry('s', 'v1');
        expect(entry2!.version, greaterThan(version1));
        final replacementBytes = await file.readAsBytes();
        expect(replacementBytes, _jpegBytes(64));

        // Stale version must not delete the newer replacement.
        expect(
          await store.deleteCoverIfVersionMatches('s', 'v1', version1),
          isFalse,
        );
        expect(await file.readAsBytes(), replacementBytes); // untouched

        expect(
          await store.deleteCoverIfVersionMatches('s', 'v1', entry2.version),
          isTrue,
        );
        expect(await file.exists(), isFalse);
        expect(await store.resolveLocalFile('s', 'v1'), isNull);
        // The same version cannot delete twice (version moved on).
        expect(
          await store.deleteCoverIfVersionMatches('s', 'v1', entry2.version),
          isFalse,
        );
      },
    );

    test('4xx/5xx responses cancel and discard the hop stream', () async {
      for (final status in <int>[404, 500]) {
        var cancelled = false;
        var closed = false;
        final body = StreamController<Uint8List>(
          onCancel: () => cancelled = true,
        );
        adapter = _FakeAdapter(
          (_) async =>
              ResponseBody(body.stream, status, onClose: () => closed = true),
        );
        store = makeStore();
        expect(
          await store.saveCover(
            sourceId: 's',
            contentId: 'err$status',
            coverUrl: 'https://x/e.jpg',
          ),
          isFalse,
          reason: 'status $status',
        );
        expect(adapter.fetchCount, 1);
        expect(closed || cancelled, isTrue, reason: 'status $status');
        await body.close();
      }
      expect(await root.list().toList(), isEmpty);
    });

    test(
      'hostname resolving to private address is rejected pre-fetch',
      () async {
        Future<List<InternetAddress>> Function(String) lookupFor(String ip) =>
            (_) async => <InternetAddress>[InternetAddress(ip)];

        store = makeStore(lookupHost: lookupFor('127.0.0.1'));
        expect(
          await store.saveCover(
            sourceId: 's',
            contentId: 'dns1',
            coverUrl: 'https://cdn.example/x.jpg',
          ),
          isFalse,
        );
        expect(adapter.fetchCount, 0);

        store = makeStore(
          lookupHost: (_) async => <InternetAddress>[
            InternetAddress('93.184.216.34'),
            InternetAddress('10.0.0.9'),
          ],
        );
        expect(
          await store.saveCover(
            sourceId: 's',
            contentId: 'dns2',
            coverUrl: 'https://cdn.example/x.jpg',
          ),
          isFalse,
        );
        expect(adapter.fetchCount, 0);

        store = makeStore(lookupHost: lookupFor('::1'));
        expect(
          await store.saveCover(
            sourceId: 's',
            contentId: 'dns3',
            coverUrl: 'https://cdn.example/x.jpg',
          ),
          isFalse,
        );
        expect(adapter.fetchCount, 0);

        store = makeStore(
          lookupHost: (_) async => throw StateError('dns down'),
        );
        expect(
          await store.saveCover(
            sourceId: 's',
            contentId: 'dns4',
            coverUrl: 'https://cdn.example/x.jpg',
          ),
          isFalse,
        );
        expect(adapter.fetchCount, 0);
        expect(await root.list().toList(), isEmpty);
      },
    );

    test(
      'https pinned factory upgrades to TLS, cleans up on failure',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close());
        final sawClientHello = Completer<void>();
        server.listen((socket) {
          socket.listen((_) {
            if (!sawClientHello.isCompleted) sawClientHello.complete();
            socket.destroy(); // plain socket: TLS handshake must fail
          }, onError: (_) {});
        });

        final pinnedStore = makeStore();
        pinnedStore.pinHostForTesting('cdn.example', <InternetAddress>[
          InternetAddress.loopbackIPv4,
        ]);
        final task = await pinnedStore.pinnedConnectionFactory(
          Uri.parse('https://cdn.example:${server.port}/x.jpg'),
          null,
          null,
        );
        await expectLater(
          task.socket,
          throwsA(anyOf(isA<TlsException>(), isA<HandshakeException>())),
        );
        // Client attempted TLS (ClientHello) then closed on failure.
        await sawClientHello.future.timeout(const Duration(seconds: 2));
      },
    );

    test(
      'cancel during stalled TLS handshake destroys socket promptly',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close());
        final sawClientHello = Completer<void>();
        final peerClosed = Completer<void>();
        server.listen((socket) {
          socket.listen(
            (_) {
              if (!sawClientHello.isCompleted) sawClientHello.complete();
              // Stay open and silent: no handshake progress, no close.
            },
            onDone: () {
              if (!peerClosed.isCompleted) peerClosed.complete();
            },
            onError: (_) {
              if (!peerClosed.isCompleted) peerClosed.complete();
            },
          );
        });

        final pinnedStore = makeStore();
        pinnedStore.pinHostForTesting('cdn.example', <InternetAddress>[
          InternetAddress.loopbackIPv4,
        ]);
        final task = await pinnedStore.pinnedConnectionFactory(
          Uri.parse('https://cdn.example:${server.port}/x.jpg'),
          null,
          null,
        );
        await sawClientHello.future.timeout(const Duration(seconds: 2));

        task.cancel();

        Object? error;
        try {
          await task.socket.timeout(const Duration(seconds: 2));
        } catch (e) {
          error = e;
        }
        expect(error, isNotNull);
        expect(error, isNot(isA<TimeoutException>()));
        // The peer observes EOF/close because the raw socket was
        // destroyed even though SecureSocket had detached it.
        await peerClosed.future.timeout(const Duration(seconds: 2));
      },
    );

    test('cancel during pending TCP connect fails promptly', () async {
      final pinnedStore = makeStore();
      pinnedStore.pinHostForTesting('cdn.example', <InternetAddress>[
        InternetAddress('192.0.2.1'), // TEST-NET-1: connect stays pending
      ]);
      final task = await pinnedStore.pinnedConnectionFactory(
        Uri.parse('https://cdn.example/x.jpg'),
        null,
        null,
      );
      final watch = Stopwatch()..start();
      task.cancel();
      Object? error;
      try {
        await task.socket.timeout(const Duration(seconds: 3));
      } catch (e) {
        error = e;
      }
      expect(error, isNotNull);
      expect(error, isNot(isA<TimeoutException>()));
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('adapter drains writes before flush() and shutdown(send)', () async {
      final fake = _FakeRawSecureSocket()..acceptWrites = false;
      addTearDown(() => fake.events.close());
      final socket = FavoriteCoverStore.secureSocketForTest(fake);
      final sub = socket.listen((_) {}, onError: (_, _) {});
      addTearDown(() async {
        socket.destroy();
        await sub.cancel();
      });

      socket.add(<int>[1, 2, 3]);
      var flushed = false;
      final flushFuture = socket.flush().then((_) => flushed = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(flushed, isFalse);

      final closeFuture = socket.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.shutdownDirection, isNull); // waits for drain

      fake.acceptWrites = true;
      fake.events.add(RawSocketEvent.write);
      await flushFuture.timeout(const Duration(seconds: 2));
      expect(flushed, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(fake.shutdownDirection, SocketDirection.send);
      expect(fake.written, <int>[1, 2, 3]);
      expect(
        fake.calls.indexOf('write') < fake.calls.indexOf('shutdown'),
        isTrue,
      );

      fake.events.add(RawSocketEvent.readClosed);
      await closeFuture.timeout(const Duration(seconds: 2));
    });

    test('adapter forwards pause/resume and cancel to raw socket', () async {
      final fake = _FakeRawSecureSocket();
      addTearDown(() => fake.events.close());
      final socket = FavoriteCoverStore.secureSocketForTest(fake);
      final sub = socket.listen((_) {});

      sub.pause();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.readEventsEnabledValue, isFalse);

      sub.resume();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.readEventsEnabledValue, isTrue);

      await sub.cancel();
      expect(fake.closed, isTrue);
    });

    test('adapter surfaces write errors to flush() and done', () async {
      final fake = _FakeRawSecureSocket()
        ..writeError = StateError('write boom');
      addTearDown(() => fake.events.close());
      final socket = FavoriteCoverStore.secureSocketForTest(fake);
      final sub = socket.listen((_) {}, onError: (_, _) {});
      addTearDown(sub.cancel);

      socket.add(<int>[9]);
      await expectLater(socket.flush(), throwsA(isA<StateError>()));
      await expectLater(socket.done, throwsA(isA<StateError>()));
      expect(fake.closed, isTrue);
    });

    test('close() completes on send-side shutdown without peer EOF', () async {
      final fake = _FakeRawSecureSocket();
      addTearDown(() => fake.events.close());
      final socket = FavoriteCoverStore.secureSocketForTest(fake);
      final sub = socket.listen((_) {});
      addTearDown(() async {
        socket.destroy();
        await sub.cancel();
      });

      socket.add(<int>[1, 2]);
      // No readClosed/EOF is ever emitted by the peer.
      await socket.close().timeout(const Duration(seconds: 2));
      expect(fake.shutdownDirection, SocketDirection.send);
      expect(fake.written, <int>[1, 2]);
      await socket.done.timeout(const Duration(seconds: 2));
    });

    test('readClosed with queued writes fails flush() and close()', () async {
      final fake = _FakeRawSecureSocket()..acceptWrites = false;
      addTearDown(() => fake.events.close());
      final socket = FavoriteCoverStore.secureSocketForTest(fake);
      final sub = socket.listen((_) {}, onError: (_, _) {});
      addTearDown(() async {
        socket.destroy();
        await sub.cancel();
      });

      socket.add(<int>[1, 2, 3]);
      final flushFuture = socket.flush();
      final closeFuture = socket.close();
      // Observe both futures immediately so terminal errors are
      // never unhandled; expectLater below still sees them.
      flushFuture.then((_) {}, onError: (Object _, StackTrace _) {});
      closeFuture.then((_) {}, onError: (Object _, StackTrace _) {});
      // Attach error expectations before the terminal event.
      final flushExpectation = expectLater(
        flushFuture,
        throwsA(isA<SocketException>()),
      );
      final closeExpectation = expectLater(
        closeFuture,
        throwsA(isA<SocketException>()),
      );

      fake.events.add(RawSocketEvent.readClosed);
      await flushExpectation.timeout(const Duration(seconds: 2));
      await closeExpectation.timeout(const Duration(seconds: 2));
      await expectLater(socket.done, throwsA(isA<SocketException>()));
      expect(fake.closed, isTrue);
    });

    test('addStream cancels input and surfaces terminal write error', () async {
      final fake = _FakeRawSecureSocket()
        ..writeError = StateError('write boom');
      addTearDown(() => fake.events.close());
      final socket = FavoriteCoverStore.secureSocketForTest(fake);
      final sub = socket.listen((_) {}, onError: (_, _) {});
      addTearDown(sub.cancel);

      var inputCancelled = false;
      final input = StreamController<List<int>>(
        onCancel: () => inputCancelled = true,
      );
      addTearDown(input.close);
      final addStreamFuture = socket.addStream(input.stream);

      input.add(<int>[1]);
      await expectLater(addStreamFuture, throwsA(isA<StateError>()));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(inputCancelled, isTrue);
    });

    test(
      'later close() rethrows stored terminal error (empty queue)',
      () async {
        final fake = _FakeRawSecureSocket()
          ..writeError = StateError('write boom');
        addTearDown(() => fake.events.close());
        final socket = FavoriteCoverStore.secureSocketForTest(fake);
        final sub = socket.listen((_) {}, onError: (_, _) {});
        addTearDown(sub.cancel);

        socket.add(<int>[1]); // write fails -> terminal error, queue cleared
        expect(fake.closed, isTrue);

        // Queue is empty now, but close() must not report success.
        await expectLater(socket.close(), throwsA(isA<StateError>()));
        await expectLater(socket.done, throwsA(isA<StateError>()));
      },
    );

    test('addStream waits for drain after EOF, surfaces late error', () async {
      final fake = _FakeRawSecureSocket()..acceptWrites = false;
      addTearDown(() => fake.events.close());
      final socket = FavoriteCoverStore.secureSocketForTest(fake);
      final sub = socket.listen((_) {}, onError: (_, _) {});
      addTearDown(sub.cancel);

      final input = StreamController<List<int>>();
      addTearDown(input.close);
      var completed = false;
      Object? streamError;
      final addStreamFuture = socket.addStream(input.stream);
      unawaited(() async {
        try {
          await addStreamFuture;
          completed = true;
        } catch (e) {
          streamError = e;
        }
      }());

      input.add(<int>[1, 2, 3]);
      await input.close(); // EOF while writes are still queued
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(completed, isFalse); // still draining, not completed
      expect(streamError, isNull);

      fake.acceptWrites = true;
      fake.writeError = StateError('late boom');
      fake.events.add(RawSocketEvent.write);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(completed, isFalse);
      expect(streamError, isA<StateError>());
      await expectLater(addStreamFuture, throwsA(isA<StateError>()));
    });

    test('partial drain below low watermark resumes paused input', () async {
      final fake = _FakeRawSecureSocket()..acceptWrites = false;
      addTearDown(() => fake.events.close());
      final socket = FavoriteCoverStore.secureSocketForTest(fake);
      final sinkSub = socket.listen((_) {});
      addTearDown(() async {
        socket.destroy();
        await sinkSub.cancel();
      });

      var inputPaused = false;
      var inputResumed = false;
      final input = StreamController<List<int>>(
        onPause: () => inputPaused = true,
        onResume: () => inputResumed = true,
      );
      addTearDown(input.close);
      final addStreamFuture = socket.addStream(input.stream);
      addStreamFuture.then((_) {}, onError: (Object _, StackTrace _) {});

      final big = Uint8List(300 * 1024);
      input.add(big);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(inputPaused, isTrue); // > 256KiB watermark

      // Partial drain: accept 200KiB of 300KiB (still queued, but
      // below the 128KiB low watermark) -> input must resume now.
      fake.acceptWrites = true;
      fake.writeChunkLimit = 200 * 1024;
      fake.events.add(RawSocketEvent.write);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.written.length, 200 * 1024);
      expect(inputResumed, isTrue);

      fake.writeChunkLimit = 1 << 30;
      fake.events.add(RawSocketEvent.write);
      await input.close();
      await addStreamFuture.timeout(const Duration(seconds: 2));
      expect(fake.written.length, 300 * 1024);
    });

    test('hanging DNS lookup is bounded by the total deadline', () async {
      final never = Completer<List<InternetAddress>>();
      addTearDown(() {
        if (!never.isCompleted) never.complete(const <InternetAddress>[]);
      });
      store = makeStore(
        downloadDeadline: const Duration(milliseconds: 300),
        lookupHost: (_) => never.future,
      );
      final watch = Stopwatch()..start();
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'dnsstall',
          coverUrl: 'https://cdn.example/x.jpg',
        ),
        isFalse,
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(adapter.fetchCount, 0);
    });

    test('pre-delete DNS failure does not suppress queued re-add', () async {
      final dnsStarted = Completer<void>();
      final dnsGate = Completer<void>();
      var lookupCalls = 0;
      store = makeStore(
        lookupHost: (host) async {
          lookupCalls++;
          if (lookupCalls == 1) {
            if (!dnsStarted.isCompleted) dnsStarted.complete();
            await dnsGate.future;
            throw StateError('dns boom');
          }
          return <InternetAddress>[InternetAddress('93.184.216.34')];
        },
      );

      final saving1 = store.saveCover(
        sourceId: 's',
        contentId: 'dnsrace',
        coverUrl: 'https://cdn.example/x.jpg',
      );
      await dnsStarted.future;
      // Delete queued behind the doomed save; re-add queued behind it.
      final deleting = store.deleteCover('s', 'dnsrace');
      final saving2 = store.saveCover(
        sourceId: 's',
        contentId: 'dnsrace',
        coverUrl: 'https://cdn.example/x.jpg',
      );
      expect(identical(saving1, saving2), isFalse);

      dnsGate.complete();
      expect(await saving1, isFalse); // DNS failed, generation stale
      await deleting;
      // Stale failure must not have poisoned suppression: the queued
      // re-add resolves, downloads, and commits.
      expect(await saving2, isTrue);
      expect(adapter.fetchCount, 1);
    });

    test('pinned connection factory connects to validated address', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      String? seenHost;
      server.listen((request) async {
        seenHost =
            request.headers.value(HttpHeaders.hostHeader) ??
            request.requestedUri.host;
        request.response.add(_jpegBytes());
        await request.response.close();
      });

      final pinnedStore = makeStore();
      pinnedStore.pinHostForTesting('cdn.example', <InternetAddress>[
        InternetAddress.loopbackIPv4,
      ]);
      final client = HttpClient()
        ..connectionFactory = pinnedStore.pinnedConnectionFactory
        ..findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));

      final request = await client.getUrl(
        Uri.parse('http://cdn.example:${server.port}/x.jpg'),
      );
      final response = await request.close();
      final chunks = await response.toList();
      expect(response.statusCode, 200);
      expect(chunks.expand((c) => c).toList(), _jpegBytes());
      // Original host preserved (Host header/SNI authority), while the
      // socket went to the pinned loopback address.
      expect(seenHost, contains('cdn.example'));
    });

    test('stale resolve during queued delete does not poison re-add', () async {
      final started = Completer<void>();
      final gate = Completer<ResponseBody>();
      var gated = true;
      adapter = _FakeAdapter((_) {
        if (gated) {
          gated = false;
          if (!started.isCompleted) started.complete();
          return gate.future;
        }
        return Future<ResponseBody>.value(_ok(_jpegBytes()));
      });
      store = makeStore();
      final targetPath = p.join(
        root.path,
        FavoriteCoverStore.fileNameFor('s', 'stale1'),
      );

      final saving1 = store.saveCover(
        sourceId: 's',
        contentId: 'stale1',
        coverUrl: 'https://x/s.jpg',
      );
      await started.future;

      // A file appears at the target path while save1 downloads.
      await File(targetPath).writeAsBytes(_jpegBytes(), flush: true);
      // Queued delete behind save1 (sync bump + cache clear).
      final deleting = store.deleteCover('s', 'stale1');
      // Probe during the queued delete: sees the file, but must not
      // cache it (mutation active / generation captured).
      final during = await store.resolveLocalFile('s', 'stale1');
      expect(during, isNotNull);

      gate.complete(_ok(_jpegBytes()));
      expect(await saving1, isFalse); // stale generation discards
      await deleting; // queued delete removes the appeared file

      // Cache was not poisoned by the probe: miss, not phantom hit.
      expect(await store.resolveLocalFile('s', 'stale1'), isNull);
      expect(adapter.fetchCount, 1);

      // Re-add actually downloads instead of skipping on stale cache.
      expect(
        await store.saveCover(
          sourceId: 's',
          contentId: 'stale1',
          coverUrl: 'https://x/s.jpg',
        ),
        isTrue,
      );
      expect(adapter.fetchCount, 2);
      expect(await File(targetPath).exists(), isTrue);
    });
  });
}
