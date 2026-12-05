// Regression tests for OpenSpec `native-source-engine` task 1.4.
//
// Mock-driven verification of [NativeSourceHomeClient] against the
// `kuron_native/source_engine` channel: configure caching, home execute,
// cancellation binding, and no post-dispatch Dart fallback.
//
// Run: `fvm flutter test test/data/datasources/remote/native_source_client_test.dart`
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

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

  NativeSourceHomeClient newClient() => NativeSourceHomeClient();

  Map<String, Object?> okHomeReply(String requestId) => <String, Object?>{
    'version': 1,
    'requestId': requestId,
    'status': 'ok',
    'data': <String, Object?>{
      'items': <Object?>[
        <String, Object?>{
          'id': 'https://nicomanga.com/manga6770/395a262c.html',
          'title': 'CARD ONE',
          'coverUrl': 'https://img.test/c1.jpg',
        },
      ],
      'pagination': <String, Object?>{'hasNext': true, 'totalPages': 274},
    },
  };

  Map<String, dynamic> config() => <String, dynamic>{
    'baseUrl': 'https://nicomanga.com',
  };

  test('fetchHome configures then executes home with numeric page', () async {
    late String seenRequestId;
    stub = (call) async {
      if (call.method == 'configureSource') return true;
      if (call.method == 'execute') {
        final args = call.arguments as Map;
        seenRequestId = args['requestId'] as String;
        return okHomeReply(seenRequestId);
      }
      return null;
    };

    final result = await newClient().fetchHome(
      sourceId: 'nicomanga',
      configRevision: '1.3.5',
      config: config(),
      page: 1,
    );

    final configure = calls.singleWhere((c) => c.method == 'configureSource');
    final configureArgs = configure.arguments as Map;
    expect(configureArgs['version'], 1);
    expect(configureArgs['sourceId'], 'nicomanga');
    expect(configureArgs['configRevision'], '1.3.5');

    final execute = calls.singleWhere((c) => c.method == 'execute');
    final executeArgs = execute.arguments as Map;
    expect(executeArgs['version'], 1);
    expect(executeArgs['operation'], 'home');
    expect(executeArgs['sourceId'], 'nicomanga');
    expect(executeArgs['configRevision'], '1.3.5');
    expect((executeArgs['params'] as Map)['page'], 1);

    expect(result.items, hasLength(1));
    expect(
      result.items.single.id,
      'https://nicomanga.com/manga6770/395a262c.html',
    );
    expect(result.items.single.sourceId, 'nicomanga');
    expect(result.hasNextPage, isTrue);
    expect(result.totalPages, 274);
  });

  test('same revision reuses config; revision change reconfigures', () async {
    stub = (call) async {
      if (call.method == 'configureSource') return true;
      if (call.method == 'execute') {
        final args = call.arguments as Map;
        return okHomeReply(args['requestId'] as String);
      }
      return null;
    };

    final client = newClient();
    await client.fetchHome(
      sourceId: 'nicomanga',
      configRevision: '1.3.5',
      config: config(),
      page: 1,
    );
    await client.fetchHome(
      sourceId: 'nicomanga',
      configRevision: '1.3.5',
      config: config(),
      page: 2,
    );
    expect(calls.where((c) => c.method == 'configureSource'), hasLength(1));
    expect(calls.where((c) => c.method == 'execute'), hasLength(2));

    await client.fetchHome(
      sourceId: 'nicomanga',
      configRevision: '1.3.6',
      config: config(),
      page: 1,
    );
    expect(calls.where((c) => c.method == 'configureSource'), hasLength(2));
  });

  test('engine error throws with no post-dispatch fallback', () async {
    stub = (call) async {
      if (call.method == 'configureSource') return true;
      if (call.method == 'execute') {
        final args = call.arguments as Map;
        return <String, Object?>{
          'version': 1,
          'requestId': args['requestId'],
          'status': 'error',
          'error': <String, Object?>{
            'code': 'authRequired',
            'retryable': false,
          },
        };
      }
      return null;
    };

    await expectLater(
      newClient().fetchHome(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: config(),
        page: 1,
      ),
      throwsA(
        isA<SourceEngineException>().having(
          (e) => e.code,
          'code',
          'authRequired',
        ),
      ),
    );
    expect(calls.where((c) => c.method == 'execute'), hasLength(1));
  });

  test(
    'string diagnostics from Kotlin decode without protocol error',
    () async {
      stub = (call) async {
        if (call.method == 'configureSource') return true;
        if (call.method == 'execute') {
          final args = call.arguments as Map;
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
        return null;
      };

      final err = await newClient()
          .fetchHome(
            sourceId: 'nicomanga',
            configRevision: '1.3.5',
            config: config(),
            page: 1,
          )
          .then<SourceEngineException?>(
            (_) => fail('expected throw'),
            onError: (Object e) => e as SourceEngineException,
          );
      expect(err!.code, 'cancelled');
      expect(err.diagnostics!['detail'], 'Request cancelled');
    },
  );

  test('onCancel abort cancels the dispatched request id', () async {
    void Function()? abort;
    stub = (call) async {
      if (call.method == 'configureSource') return true;
      if (call.method == 'execute') {
        final args = call.arguments as Map;
        return okHomeReply(args['requestId'] as String);
      }
      if (call.method == 'cancel') return true;
      return null;
    };

    await newClient().fetchHome(
      sourceId: 'nicomanga',
      configRevision: '1.3.5',
      config: config(),
      page: 1,
      onCancel: (a) => abort = a,
    );

    final executeArgs =
        calls.singleWhere((c) => c.method == 'execute').arguments as Map;
    abort!();
    // Let the fire-and-forget cancel reach the mock.
    await Future<void>.delayed(Duration.zero);
    final cancel = calls.singleWhere((c) => c.method == 'cancel');
    expect((cancel.arguments as Map)['requestId'], executeArgs['requestId']);
  });

  test('request ids are unique per call', () async {
    stub = (call) async {
      if (call.method == 'configureSource') return true;
      if (call.method == 'execute') {
        final args = call.arguments as Map;
        return okHomeReply(args['requestId'] as String);
      }
      return null;
    };

    final client = newClient();
    await client.fetchHome(
      sourceId: 'nicomanga',
      configRevision: '1.3.5',
      config: config(),
      page: 1,
    );
    await client.fetchHome(
      sourceId: 'nicomanga',
      configRevision: '1.3.5',
      config: config(),
      page: 2,
    );

    final ids = calls
        .where((c) => c.method == 'execute')
        .map((c) => (c.arguments as Map)['requestId'] as String)
        .toList();
    expect(ids, hasLength(2));
    expect(ids.toSet(), hasLength(2));
  });

  test('configure decline throws before dispatch', () async {
    stub = (call) async {
      if (call.method == 'configureSource') return false;
      return null;
    };

    await expectLater(
      newClient().fetchHome(
        sourceId: 'nicomanga',
        configRevision: '1.3.5',
        config: config(),
        page: 1,
      ),
      throwsStateError,
    );
    expect(calls.where((c) => c.method == 'execute'), isEmpty);
  });
}
