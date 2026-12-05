import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/data/datasources/remote/native_source_client.dart';

class _InMemorySecureStore implements SecureValueStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _FakeClearanceDriver implements ClearanceDriver {
  _FakeClearanceDriver(this.onSolve);

  final Future<ClearanceSolution?> Function(String domainUrl) onSolve;
  final List<String> solvedDomains = <String>[];

  @override
  Future<ClearanceSolution?> solve(String domainUrl) {
    solvedDomains.add(domainUrl);
    return onSolve(domainUrl);
  }
}

class _RecordingSchaleChannel extends SourceEngineChannel {
  final List<Map<String, Object?>> configureConfigs = <Map<String, Object?>>[];
  final List<Map<String, Object?>> executedParams = <Map<String, Object?>>[];
  final List<String> executedSources = <String>[];
  final List<String> cancelledRequestIds = <String>[];

  bool throwAuthRequiredNext = false;

  @override
  Future<bool> configureSource({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> config,
  }) async {
    configureConfigs.add(Map<String, Object?>.from(config));
    return true;
  }

  @override
  Future<bool> cancel({required String requestId}) async {
    cancelledRequestIds.add(requestId);
    return true;
  }

  @override
  Future<SourceEngineReply> execute({
    required String requestId,
    required String sourceId,
    required String configRevision,
    required String operation,
    Map<String, Object?> params = const <String, Object?>{},
  }) async {
    executedSources.add(sourceId);
    executedParams.add(Map<String, Object?>.from(params));
    if (throwAuthRequiredNext) {
      throwAuthRequiredNext = false;
      throw const SourceEngineException(
        code: 'authRequired',
        retryable: false,
        diagnostics: <String, String>{'detail': 'HTTP 403 clearance required'},
      );
    }
    final session = params['sessionContext'] as Map<String, Object?>?;
    final sessionUa = session?['userAgent'] as String?;
    return SourceEngineReply(
      version: 1,
      requestId: requestId,
      status: SourceEngineStatus.ok,
      data: <String, Object?>{
        'chapterId': params['chapterId'],
        'referer': sourceId == 'hdoujin'
            ? 'https://hdoujin.org/'
            : 'https://niyaniya.moe/',
        'globalHeaders': <String, Object?>{
          'User-Agent': sessionUa ?? 'Mozilla/5.0',
          'Referer': sourceId == 'hdoujin'
              ? 'https://hdoujin.org/'
              : 'https://niyaniya.moe/',
        },
        'pages': const <Object?>[
          <String, Object?>{
            'pageNumber': 1,
            'url': 'https://cdn1.erocdn.net/g/1/001.jpg|https://cdn2.erocdn.net/g/1/001.jpg',
            'kind': 'directImage',
          },
        ],
      },
    );
  }
}

class _ThrowingHttpAdapter implements HttpClientAdapter {
  int requests = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    throw StateError('Legacy Dio adapter must not be called for ${options.uri}');
  }
}

Map<String, dynamic> _schaleConfig(String sourceId, String baseUrl) =>
    <String, dynamic>{
      'source': sourceId,
      'version': '1.0.2',
      'baseUrl': baseUrl,
      'network': <String, dynamic>{
        'headers': <String, dynamic>{
          'User-Agent': 'Mozilla/5.0',
          'Referer': sourceId == 'hdoujin'
              ? 'https://hdoujin.org/'
              : 'https://niyaniya.moe/',
        },
      },
      'api': <String, dynamic>{
        'enabled': true,
        'url': baseUrl,
        'images': <String, dynamic>{
          'mode': 'schaleData',
          'quality': '0',
          'dataSelector': r'$.data.0',
        },
      },
    };

void main() {
  test(
    'enrolled Dev SchaleData Reader passes ephemeral crt/UA without persisting in config or leaking cookies',
    () async {
      final store = _InMemorySecureStore();
      final driver = _FakeClearanceDriver(
        (_) async => const ClearanceSolution(
          token: 'crt_ephemeral_1',
          userAgent: 'TurnstileUA/1.0',
          cookies: 'cf_clearance=should_stay_in_cookie_manager',
        ),
      );
      final clearance = ClearanceService(
        store: store,
        driver: driver,
        logger: Logger(),
        sourceId: 'schale-network',
        domainUrl: 'https://niyaniya.moe/',
      );
      final channel = _RecordingSchaleChannel();
      final client = NativeSourceHomeClient(channel: channel);
      final dio = Dio()..httpClientAdapter = _ThrowingHttpAdapter();

      final source = GenericHttpSource(
        rawConfig: _schaleConfig('schale-network', 'https://api.schale.network'),
        dio: dio,
        logger: Logger(),
        clearanceService: clearance,
        nativeReaderExecutor: client,
        nativeReaderPolicy: const NativeReaderRoutePolicy(
          verificationEnabled: true,
          enrolledReaderKeys: <String>{
            'schale-network@1.0.2:reader',
            'hdoujin@1.0.2:reader',
          },
        ),
      );

      final chapter = await source.getChapterImages('12345/abcdef0123');
      expect(chapter, isNotNull);
      expect(chapter!.images, [
        'https://cdn1.erocdn.net/g/1/001.jpg|https://cdn2.erocdn.net/g/1/001.jpg',
      ]);

      expect(driver.solvedDomains, ['https://niyaniya.moe/']);
      expect(channel.configureConfigs, hasLength(1));
      expect(channel.configureConfigs.first.containsKey('sessionContext'), isFalse);

      final params = channel.executedParams.single;
      final session = params['sessionContext'] as Map<String, Object?>;
      expect(session['clearanceToken'], 'crt_ephemeral_1');
      expect(session['userAgent'], 'TurnstileUA/1.0');
      expect(session.containsKey('cookies'), isFalse);

      final globalHeaders = chapter.resolvedPages?.globalHeaders ?? const {};
      expect(globalHeaders['User-Agent'], 'TurnstileUA/1.0');
      expect(globalHeaders.containsKey('Authorization'), isFalse);
      expect(globalHeaders.containsKey('Cookie'), isFalse);

      final displayHeaders = source.getImageDownloadHeaders(
        imageUrl: 'https://cdn1.erocdn.net/g/1/001.jpg',
      );
      expect(displayHeaders['User-Agent'], 'TurnstileUA/1.0');
      expect(displayHeaders['Referer'], 'https://niyaniya.moe/');
      expect(displayHeaders.containsKey('Authorization'), isFalse);
      expect(displayHeaders.containsKey('Cookie'), isFalse);
    },
  );

  test(
    'authRequired clears stale clearance for next explicit request and does not silently retry in Dart',
    () async {
      final store = _InMemorySecureStore()
        ..values['schale-network_clearance_token'] = 'stale_crt'
        ..values['schale-network_user_agent'] = 'StaleUA/1.0'
        ..values['schale-network_cookies'] = 'stale_cookie=1';
      var solveCount = 0;
      final driver = _FakeClearanceDriver((_) async {
        solveCount++;
        return ClearanceSolution(
          token: 'fresh_crt_$solveCount',
          userAgent: 'FreshUA/$solveCount',
        );
      });
      final clearance = ClearanceService(
        store: store,
        driver: driver,
        logger: Logger(),
        sourceId: 'schale-network',
        domainUrl: 'https://niyaniya.moe/',
      );
      final channel = _RecordingSchaleChannel()..throwAuthRequiredNext = true;
      final client = NativeSourceHomeClient(channel: channel);
      final legacyAdapter = _ThrowingHttpAdapter();
      final dio = Dio()..httpClientAdapter = legacyAdapter;

      final source = GenericHttpSource(
        rawConfig: _schaleConfig('schale-network', 'https://api.schale.network'),
        dio: dio,
        logger: Logger(),
        clearanceService: clearance,
        nativeReaderExecutor: client,
        nativeReaderPolicy: const NativeReaderRoutePolicy(
          verificationEnabled: true,
          enrolledReaderKeys: <String>{'schale-network@1.0.2:reader'},
        ),
      );

      await expectLater(
        source.getChapterImages('12345/abcdef0123'),
        throwsA(
          isA<SourceEngineException>().having(
            (e) => e.code,
            'code',
            'authRequired',
          ),
        ),
      );

      expect(legacyAdapter.requests, 0);
      expect(store.values['schale-network_clearance_token'], isNull);
      expect(store.values['schale-network_user_agent'], isNull);
      expect(store.values['schale-network_cookies'], isNull);
      expect(clearance.cached, isNull);

      final nextChapter = await source.getChapterImages('12345/abcdef0123');
      expect(nextChapter, isNotNull);
      expect(solveCount, 1);
      final secondSession =
          channel.executedParams[1]['sessionContext'] as Map<String, Object?>;
      expect(secondSession['clearanceToken'], 'fresh_crt_1');
      expect(secondSession['userAgent'], 'FreshUA/1');
    },
  );

  test(
    'cancellation during clearance.acquire aborts before native channel dispatch',
    () async {
      final store = _InMemorySecureStore();
      final solveCompleter = Completer<ClearanceSolution?>();
      final driver = _FakeClearanceDriver((_) => solveCompleter.future);
      final clearance = ClearanceService(
        store: store,
        driver: driver,
        logger: Logger(),
        sourceId: 'hdoujin',
        domainUrl: 'https://hdoujin.org/',
      );
      final channel = _RecordingSchaleChannel();
      final client = NativeSourceHomeClient(channel: channel);

      final source = GenericHttpSource(
        rawConfig: _schaleConfig('hdoujin', 'https://api.hdoujin.org'),
        dio: Dio(),
        logger: Logger(),
        clearanceService: clearance,
        nativeReaderExecutor: client,
        nativeReaderPolicy: const NativeReaderRoutePolicy(
          verificationEnabled: true,
          enrolledReaderKeys: <String>{'hdoujin@1.0.2:reader'},
        ),
      );

      void Function()? cancelHook;
      final future = source.getChapterImages(
        '67890/fedcba9876',
        onCancel: (hook) => cancelHook = hook,
      );
      await Future<void>.delayed(Duration.zero);
      cancelHook?.call();
      solveCompleter.complete(const ClearanceSolution(token: 'late_tok'));

      await expectLater(
        future,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(channel.configureConfigs, isEmpty);
      expect(channel.executedParams, isEmpty);
    },
  );

  test(
    'schale-network and hdoujin keep isolated clearance tokens and sessionContext',
    () async {
      final store = _InMemorySecureStore()
        ..values['schale-network_clearance_token'] = 'schale_tok'
        ..values['hdoujin_clearance_token'] = 'hdoujin_tok';
      final driver = _FakeClearanceDriver((_) async => null);
      final channel = _RecordingSchaleChannel();
      final client = NativeSourceHomeClient(channel: channel);
      const policy = NativeReaderRoutePolicy(
        verificationEnabled: true,
        enrolledReaderKeys: <String>{
          'schale-network@1.0.2:reader',
          'hdoujin@1.0.2:reader',
        },
      );

      final schaleSource = GenericHttpSource(
        rawConfig: _schaleConfig('schale-network', 'https://api.schale.network'),
        dio: Dio(),
        logger: Logger(),
        clearanceService: ClearanceService(
          store: store,
          driver: driver,
          logger: Logger(),
          sourceId: 'schale-network',
          domainUrl: 'https://niyaniya.moe/',
        ),
        nativeReaderExecutor: client,
        nativeReaderPolicy: policy,
      );
      final hdoujinSource = GenericHttpSource(
        rawConfig: _schaleConfig('hdoujin', 'https://api.hdoujin.org'),
        dio: Dio(),
        logger: Logger(),
        clearanceService: ClearanceService(
          store: store,
          driver: driver,
          logger: Logger(),
          sourceId: 'hdoujin',
          domainUrl: 'https://hdoujin.org/',
        ),
        nativeReaderExecutor: client,
        nativeReaderPolicy: policy,
      );

      await schaleSource.getChapterImages('1/a');
      await hdoujinSource.getChapterImages('2/b');

      expect(channel.executedSources, ['schale-network', 'hdoujin']);
      expect(
        (channel.executedParams[0]['sessionContext'] as Map)['clearanceToken'],
        'schale_tok',
      );
      expect(
        (channel.executedParams[1]['sessionContext'] as Map)['clearanceToken'],
        'hdoujin_tok',
      );
    },
  );

  test(
    'verificationEnabled=false keeps pre-dispatch legacy routing intact',
    () async {
      final store = _InMemorySecureStore();
      final driver = _FakeClearanceDriver((_) async => null);
      final channel = _RecordingSchaleChannel();
      final client = NativeSourceHomeClient(channel: channel);
      final legacyAdapter = _ThrowingHttpAdapter();
      final dio = Dio()..httpClientAdapter = legacyAdapter;

      final source = GenericHttpSource(
        rawConfig: _schaleConfig('schale-network', 'https://api.schale.network'),
        dio: dio,
        logger: Logger(),
        clearanceService: ClearanceService(
          store: store,
          driver: driver,
          logger: Logger(),
          sourceId: 'schale-network',
          domainUrl: 'https://niyaniya.moe/',
        ),
        nativeReaderExecutor: client,
        nativeReaderPolicy: const NativeReaderRoutePolicy(
          verificationEnabled: false,
          enrolledReaderKeys: <String>{'schale-network@1.0.2:reader'},
        ),
      );

      final result = await source.getChapterImages('12345/abcdef0123');
      expect(result, isNull);
      expect(channel.configureConfigs, isEmpty);
      expect(channel.executedParams, isEmpty);
      expect(legacyAdapter.requests, 1);
    },
  );
}
