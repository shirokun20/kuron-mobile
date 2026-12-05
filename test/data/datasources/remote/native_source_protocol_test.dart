// Protocol test for OpenSpec `native-source-engine` task 1.4 recheck.
//
// Pins the Dart wiring against the ACTUAL Kotlin engine contract
// (`SourceEngine{,Codec,ChannelHandler}`, `HtmlHomeExtractor`,
// `SourceContinuation`) using the real installed Nicomanga config shape
// (revision 1.3.5). Plain mocks hide key/shape drift; every assertion here
// names the engine requirement it guards.
//
// Run: `fvm flutter test test/data/datasources/remote/native_source_protocol_test.dart`
library;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

/// Installed Nicomanga config shape (revision 1.3.5): mirrors the Kotlin
/// `DefaultSourceEngineHomeTest` snapshot and the 1.1 effective-config
/// contract. The engine requires `baseUrl`, `network.headers`,
/// `scraper.urlPatterns.home.url` (with `{page}`), and
/// `home.list.{container, fields, pagination}`.
Map<String, dynamic> nicomangaInstalledConfig() => <String, dynamic>{
  'source': 'nicomanga',
  'version': '1.3.5',
  'baseUrl': 'https://nicomanga.com',
  'network': <String, dynamic>{
    'headers': <String, dynamic>{
      'Referer': 'https://nicomanga.com/',
      'User-Agent': 'Mozilla/5.0',
    },
  },
  'scraper': <String, dynamic>{
    'urlPatterns': <String, dynamic>{
      'home': <String, dynamic>{
        'url': '/manga-list.html?p={page}&v=grid',
        'list': <String, dynamic>{
          'container': '.manga-grid .manga-card',
          'fields': <String, dynamic>{
            'id': <String, dynamic>{
              'selector': 'a.manga-title',
              'attribute': 'href',
            },
            'title': <String, dynamic>{
              'selector': '.manga-title',
              'transform': 'cleanText',
            },
            'coverUrl': <String, dynamic>{
              'selector': 'a.manga-cover img',
              'attribute': 'src',
            },
          },
          'pagination': <String, dynamic>{
            'next': '.custom-pagination .page-link.next:not(.disabled)',
            'links': '.custom-pagination .page-link',
          },
        },
      },
    },
  },
};

/// Kotlin-exact Home reply: items always carry `sourceId`, pagination always
/// carries `hasNext` + `currentPage`, `nextToken` only when more pages exist.
Map<String, Object?> kotlinHomeReply(String requestId) => <String, Object?>{
  'version': 1,
  'requestId': requestId,
  'status': 'ok',
  'data': <String, Object?>{
    'items': <Object?>[
      <String, Object?>{
        'id': 'https://nicomanga.com/manga6770/395a262c.html',
        'title': 'CARD ONE',
        'coverUrl': 'https://img.test/c1.jpg',
        'sourceId': 'nicomanga',
      },
      <String, Object?>{
        'id': 'https://nicomanga.com/manga7008/9483f2aa.html',
        'title': 'CARD TWO',
        'sourceId': 'nicomanga',
      },
    ],
    'pagination': <String, Object?>{
      'hasNext': true,
      'nextToken': 'b3BhcXVlIHRva2Vu',
      'currentPage': 1,
      'totalPages': 274,
    },
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(SourceEngineChannel.channelName);

  late List<MethodCall> calls;
  late Future<dynamic> Function(MethodCall call)? stub;

  setUp(() {
    calls = <MethodCall>[];
    stub = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          final fn = stub;
          if (fn != null) return fn(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('configure snapshot carries the installed config', () {
    test('engine-critical keys arrive intact', () async {
      stub = (call) async {
        if (call.method == 'configureSource') return true;
        if (call.method == 'execute') {
          final args = call.arguments as Map;
          return kotlinHomeReply(args['requestId'] as String);
        }
        return null;
      };

      await NativeSourceHomeClient().fetchHome(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: nicomangaInstalledConfig(),
        page: 1,
      );

      final args =
          calls.singleWhere((c) => c.method == 'configureSource').arguments
              as Map;
      // Kotlin SourceEngineCodec requires exact-int version + non-blank ids.
      expect(args['version'], isA<int>());
      expect(args['version'], 1);
      final config = args['config'] as Map;
      // Engine reads baseUrl, network.headers, scraper.urlPatterns.home.
      expect(config['baseUrl'], 'https://nicomanga.com');
      final home =
          ((config['scraper'] as Map)['urlPatterns'] as Map)['home'] as Map;
      expect((home['url'] as String), contains('{page}'));
      final list = home['list'] as Map;
      expect((list['container'] as String), isNotEmpty);
      expect(((list['fields'] as Map).keys), containsAll(['id', 'title']));
      expect(((list['pagination'] as Map).keys), contains('next'));
      expect(
        (((config['network'] as Map)['headers'] as Map).keys),
        contains('Referer'),
      );
    });

    test('execute params carry numeric page for Kotlin resolvePage', () async {
      stub = (call) async {
        if (call.method == 'configureSource') return true;
        if (call.method == 'execute') {
          final args = call.arguments as Map;
          return kotlinHomeReply(args['requestId'] as String);
        }
        return null;
      };

      await NativeSourceHomeClient().fetchHome(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: nicomangaInstalledConfig(),
        page: 2,
      );

      final params =
          (calls.singleWhere((c) => c.method == 'execute').arguments
                  as Map)['params']
              as Map;
      expect(params['page'], isA<int>());
      expect(params['page'], 2);
    });
  });

  group('Kotlin-exact reply decodes without loss', () {
    test('order, identity and paging preserved; nextToken tolerated', () async {
      stub = (call) async {
        if (call.method == 'configureSource') return true;
        if (call.method == 'execute') {
          final args = call.arguments as Map;
          return kotlinHomeReply(args['requestId'] as String);
        }
        return null;
      };

      final result = await NativeSourceHomeClient().fetchHome(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: nicomangaInstalledConfig(),
        page: 1,
      );

      expect(result.items.map((e) => e.id).toList(), [
        'https://nicomanga.com/manga6770/395a262c.html',
        'https://nicomanga.com/manga7008/9483f2aa.html',
      ]);
      expect(result.items.map((e) => e.sourceId).toSet(), {'nicomanga'});
      expect(result.items.first.coverUrl, 'https://img.test/c1.jpg');
      expect(result.hasNextPage, isTrue);
      expect(result.totalPages, 274);
    });
  });

  group('route uses installed revision, stale cancel settles cancelled', () {
    test('GenericHttpSource resolves 1.3.5 from installed config', () async {
      String? seenRevision;
      Map<String, dynamic>? seenConfig;
      final executor = _CapturingExecutor(
        onFetch:
            ({
              required String sourceId,
              required String configRevision,
              required Map<String, dynamic> config,
              required int page,
              OnCancelRegister? onCancel,
            }) async {
              seenRevision = configRevision;
              seenConfig = config;
              return const AdapterSearchResult(items: [], hasNextPage: false);
            },
      );
      final source = GenericHttpSource(
        rawConfig: nicomangaInstalledConfig(),
        dio: Dio(),
        logger: Logger(),
        adapterOverride: _ThrowingAdapter(),
        nativeHomeExecutor: executor,
        nativeHomePolicy: const NativeHomeRoutePolicy(
          verificationEnabled: true,
          enrolledHomeKeys: {'nicomanga@1.3.5:home'},
        ),
      );

      final result = await source.getList(page: 1);

      expect(seenRevision, '1.3.5');
      // Full installed snapshot reaches the engine, not a subset.
      expect(seenConfig!['scraper'], isNotNull);
      expect(seenConfig!['network'], isNotNull);
      expect(result.currentPage, 1);
      expect(result.hasPrevious, isFalse);
    });

    test('abort mid-flight cancels and surfaces cancelled, once', () async {
      final cancelSeen = <String>[];
      var executeCalls = 0;
      stub = (call) async {
        if (call.method == 'configureSource') return true;
        if (call.method == 'execute') {
          executeCalls++;
          final args = call.arguments as Map;
          // In-flight until the abort lands, then the engine settles
          // the request with the cancelled error reply.
          await _until(() => cancelSeen.isNotEmpty);
          return <String, Object?>{
            'version': 1,
            'requestId': args['requestId'],
            'status': 'error',
            'error': <String, Object?>{
              'code': 'cancelled',
              'retryable': false,
              'diagnostics': 'Request cancelled',
            },
          };
        }
        if (call.method == 'cancel') {
          cancelSeen.add((call.arguments as Map)['requestId'] as String);
          return true;
        }
        return null;
      };

      void Function()? abort;
      final future = NativeSourceHomeClient().fetchHome(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: nicomangaInstalledConfig(),
        page: 1,
        onCancel: (a) => abort = a,
      );
      await _until(() => calls.any((c) => c.method == 'execute'));
      abort!();
      await expectLater(
        future,
        throwsA(
          isA<SourceEngineException>().having(
            (e) => e.code,
            'code',
            'cancelled',
          ),
        ),
      );
      expect(executeCalls, 1);
      final executeId =
          (calls.firstWhere((c) => c.method == 'execute').arguments
              as Map)['requestId'];
      expect(cancelSeen, [executeId]);
    });
  });
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  assert(done(), 'timed out waiting for channel traffic');
}

class _CapturingExecutor implements NativeHomeExecutor {
  _CapturingExecutor({required this.onFetch});

  final Future<AdapterSearchResult> Function({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required int page,
    OnCancelRegister? onCancel,
  })
  onFetch;

  @override
  Future<AdapterSearchResult> fetchHome({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required int page,
    OnCancelRegister? onCancel,
  }) => onFetch(
    sourceId: sourceId,
    configRevision: configRevision,
    config: config,
    page: page,
    onCancel: onCancel,
  );
}

class _ThrowingAdapter implements GenericAdapter {
  @override
  Duration get detailTimeout => const Duration(seconds: 30);

  @override
  Future<AdapterSearchResult> search(
    SearchFilter filter,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => throw StateError('Dart adapter must not run on the native route');

  @override
  Future<AdapterDetailResult> fetchDetail(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<List<Content>> fetchRelated(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<List<Comment>> fetchComments(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<ChapterData?> fetchChapterImages(
    String chapterId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<List<Chapter>> fetchChapters(
    String contentId,
    Map<String, dynamic> rawConfig, {
    String? language,
    String? scanGroup,
    int? page,
    int? offset,
    int? limit,
    CancelToken? cancelToken,
  }) => throw UnimplementedError();
}
