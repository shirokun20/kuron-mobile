import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/src/source_engine_channel.dart';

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

  SourceEngineChannel newChannel() => SourceEngineChannel();

  Map<String, Object?> okHomeReply(String requestId) => <String, Object?>{
    'version': 1,
    'requestId': requestId,
    'status': 'ok',
    'data': <String, Object?>{
      'items': <Object?>[
        <String, Object?>{
          'id': 'src1::c1',
          'title': 'Card One',
          'sourceId': 'src1',
        },
      ],
      'pagination': <String, Object?>{'hasNext': true},
    },
  };

  group('execute', () {
    test('decodes ok fixture with items and pagination', () async {
      stub = (_) async => okHomeReply('r-1');
      final reply = await newChannel().execute(
        requestId: 'r-1',
        sourceId: 'src1',
        configRevision: 'rev-7',
        operation: 'home',
      );
      expect(reply.status, SourceEngineStatus.ok);
      expect(reply.requestId, 'r-1');
      final data = reply.data!;
      final items = data['items']! as List;
      expect(items, hasLength(1));
      expect((items.single as Map)['id'], 'src1::c1');
      expect((data['pagination'] as Map)['hasNext'], isTrue);
      final dispatched = calls.singleWhere((c) => c.method == 'execute');
      final args = dispatched.arguments as Map;
      expect(args['version'], 1);
      expect(args['requestId'], 'r-1');
      expect(args['sourceId'], 'src1');
      expect(args['configRevision'], 'rev-7');
      expect(args['operation'], 'home');
    });

    test('decodes partial when data and reason are present', () async {
      stub = (_) async => <String, Object?>{
        'version': 1,
        'requestId': 'r-2',
        'status': 'partial',
        'data': <String, Object?>{'items': <Object?>[]},
        'error': <String, Object?>{
          'code': 'parseFailure',
          'retryable': false,
          'diagnostics': <String, Object?>{'stage': 'extract'},
        },
      };
      final reply = await newChannel().execute(
        requestId: 'r-2',
        sourceId: 'src1',
        configRevision: 'rev-7',
        operation: 'home',
      );
      expect(reply.status, SourceEngineStatus.partial);
      expect(reply.error!.code, 'parseFailure');
      expect(reply.error!.retryable, isFalse);
      expect(reply.error!.diagnostics!['stage'], 'extract');
    });

    test('throws SourceEngineException on error status', () async {
      stub = (_) async => <String, Object?>{
        'version': 1,
        'requestId': 'r-3',
        'status': 'error',
        'error': <String, Object?>{'code': 'authRequired', 'retryable': false},
      };
      expect(
        () => newChannel().execute(
          requestId: 'r-3',
          sourceId: 'src1',
          configRevision: 'rev-7',
          operation: 'detail',
        ),
        throwsA(
          isA<SourceEngineException>()
              .having((e) => e.code, 'code', 'authRequired')
              .having((e) => e.retryable, 'retryable', isFalse)
              .having((e) => e.requestId, 'requestId', 'r-3'),
        ),
      );
    });

    test('sanitizes raw payload and session keys from diagnostics', () async {
      stub = (_) async => <String, Object?>{
        'version': 1,
        'requestId': 'r-4',
        'status': 'error',
        'error': <String, Object?>{
          'code': 'network',
          'retryable': true,
          'diagnostics': <String, Object?>{
            'stage': 'fetch',
            'body': '<html>secret</html>',
            'rawResponse': 'bytes',
            'cookie': 'sess=abc',
            'searchText': 'private query',
          },
        },
      };
      Object? err;
      try {
        await newChannel().execute(
          requestId: 'r-4',
          sourceId: 'src1',
          configRevision: 'rev-7',
          operation: 'home',
        );
      } catch (e) {
        err = e;
      }
      expect(err, isA<SourceEngineException>());
      final diag = (err as SourceEngineException).diagnostics!;
      expect(diag['stage'], 'fetch');
      expect(diag.keys, isNot(contains('body')));
      expect(diag.keys, isNot(contains('rawResponse')));
      expect(diag.keys, isNot(contains('cookie')));
      expect(diag.keys, isNot(contains('searchText')));
      expect(diag.values.join(' '), isNot(contains('secret')));
    });

    test('rejects protocol version mismatch', () async {
      stub = (_) async => <String, Object?>{
        'version': 2,
        'requestId': 'r-5',
        'status': 'ok',
        'data': <String, Object?>{},
      };
      expect(
        () => newChannel().execute(
          requestId: 'r-5',
          sourceId: 'src1',
          configRevision: 'rev-7',
          operation: 'home',
        ),
        throwsA(isA<SourceEngineProtocolException>()),
      );
    });

    test('rejects requestId mismatch', () async {
      stub = (_) async => okHomeReply('other-id');
      expect(
        () => newChannel().execute(
          requestId: 'r-6',
          sourceId: 'src1',
          configRevision: 'rev-7',
          operation: 'home',
        ),
        throwsA(isA<SourceEngineProtocolException>()),
      );
    });

    test('rejects unknown status and malformed shapes', () async {
      final badReplies = <Object?>[
        null,
        'not-a-map',
        <String, Object?>{'version': 1, 'status': 'ok'},
        <String, Object?>{'version': 1, 'requestId': 'r-x', 'status': 'bogus'},
        <String, Object?>{'version': 1, 'requestId': 'r-x', 'status': 'error'},
        <String, Object?>{
          'version': 1,
          'requestId': 'r-x',
          'status': 'error',
          'error': <String, Object?>{'retryable': true},
        },
        <String, Object?>{
          'version': 1,
          'requestId': 'r-x',
          'status': 'partial',
          'error': <String, Object?>{
            'code': 'parseFailure',
            'retryable': false,
          },
        },
        <String, Object?>{
          'version': 1,
          'requestId': 'r-x',
          'status': 'partial',
          'data': <String, Object?>{},
        },
      ];
      for (final bad in badReplies) {
        stub = (_) async => bad;
        await expectLater(
          newChannel().execute(
            requestId: 'r-x',
            sourceId: 'src1',
            configRevision: 'rev-7',
            operation: 'home',
          ),
          throwsA(isA<SourceEngineProtocolException>()),
          reason: 'reply: $bad',
        );
      }
    });

    test('validates request locally without dispatch', () async {
      expect(
        () => newChannel().execute(
          requestId: '',
          sourceId: 'src1',
          configRevision: 'rev-7',
          operation: 'home',
        ),
        throwsArgumentError,
      );
      expect(calls, isEmpty);
    });

    test('rejects non-wire params without dispatch', () async {
      expect(
        () => newChannel().execute(
          requestId: 'r-7',
          sourceId: 'src1',
          configRevision: 'rev-7',
          operation: 'home',
          params: <String, Object?>{'at': DateTime.now()},
        ),
        throwsArgumentError,
      );
      expect(calls, isEmpty);
    });
  });

  group('interop strictness', () {
    test('tolerates Kotlin string diagnostics', () async {
      stub = (_) async => <String, Object?>{
        'version': 1,
        'requestId': 'r-s',
        'status': 'error',
        'error': <String, Object?>{
          'code': 'cancelled',
          'retryable': false,
          'diagnostics': 'Request cancelled',
        },
      };
      Object? err;
      try {
        await newChannel().execute(
          requestId: 'r-s',
          sourceId: 'src1',
          configRevision: 'rev-7',
          operation: 'home',
        );
      } catch (e) {
        err = e;
      }
      expect(err, isA<SourceEngineException>());
      expect(
        (err as SourceEngineException).diagnostics!['detail'],
        'Request cancelled',
      );
    });

    test('rejects ok reply without data', () async {
      stub = (_) async => <String, Object?>{
        'version': 1,
        'requestId': 'r-d',
        'status': 'ok',
      };
      expect(
        () => newChannel().execute(
          requestId: 'r-d',
          sourceId: 'src1',
          configRevision: 'rev-7',
          operation: 'home',
        ),
        throwsA(isA<SourceEngineProtocolException>()),
      );
    });
  });

  group('configureSource', () {
    test('returns true on native ack', () async {
      stub = (_) async => true;
      final ok = await newChannel().configureSource(
        sourceId: 'src1',
        configRevision: 'rev-7',
        config: <String, Object?>{'baseUrl': 'https://x.test'},
      );
      expect(ok, isTrue);
      final dispatched = calls.singleWhere(
        (c) => c.method == 'configureSource',
      );
      final args = dispatched.arguments as Map;
      expect(args['version'], 1);
      expect(args['sourceId'], 'src1');
      expect(args['configRevision'], 'rev-7');
      expect((args['config'] as Map)['baseUrl'], 'https://x.test');
    });

    test('returns false when native declines', () async {
      stub = (_) async => false;
      expect(
        await newChannel().configureSource(
          sourceId: 'src1',
          configRevision: 'rev-7',
          config: const <String, Object?>{},
        ),
        isFalse,
      );
    });

    test('transport PlatformException propagates', () async {
      stub = (_) async {
        throw PlatformException(code: 'INVALID_CONFIG');
      };
      expect(
        () => newChannel().configureSource(
          sourceId: 'src1',
          configRevision: 'rev-7',
          config: const <String, Object?>{},
        ),
        throwsA(isA<PlatformException>()),
      );
    });
  });

  group('cancel', () {
    test('returns true when native cancelled', () async {
      stub = (_) async => true;
      expect(await newChannel().cancel(requestId: 'r-1'), isTrue);
      final dispatched = calls.singleWhere((c) => c.method == 'cancel');
      expect((dispatched.arguments as Map)['requestId'], 'r-1');
    });

    test('returns false when no active request', () async {
      stub = (_) async => false;
      expect(await newChannel().cancel(requestId: 'gone'), isFalse);
    });

    test('transport PlatformException propagates', () async {
      stub = (_) async {
        throw PlatformException(code: 'CANCEL_FAILED');
      };
      expect(
        () => newChannel().cancel(requestId: 'r-1'),
        throwsA(isA<PlatformException>()),
      );
    });
  });
}
