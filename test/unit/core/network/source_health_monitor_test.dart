import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

import 'package:nhasixapp/core/network/source_health_monitor.dart';

class _TrackingAdapter implements HttpClientAdapter {
  _TrackingAdapter({this.delay = const Duration(milliseconds: 30)});

  final Duration delay;
  int calls = 0;
  int inFlight = 0;
  int maxInFlight = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      await Future<void>.delayed(delay);
      return ResponseBody.fromString(
        '',
        200,
        headers: {
          Headers.contentTypeHeader: ['text/plain'],
        },
      );
    } finally {
      inFlight--;
    }
  }

  @override
  void close({bool force = false}) {}
}

/// HEAD answers 405 (forcing the GET fallback); GET hangs until its
/// cancel future completes, recording whether cancellation reached it.
class _FallbackTrackingAdapter implements HttpClientAdapter {
  int getCalls = 0;
  bool getCancelled = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.method == 'GET') {
      getCalls++;
      cancelFuture?.whenComplete(() => getCancelled = true);
      await Future<void>.delayed(const Duration(seconds: 2));
      return ResponseBody.fromString('', 200);
    }
    return ResponseBody.fromString('', 405);
  }

  @override
  void close({bool force = false}) {}
}

class _FakeSource implements ContentSource {
  _FakeSource(this._id);

  final String _id;

  @override
  String get id => _id;

  @override
  String get baseUrl => 'https://$_id.example.com';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _TrackingAdapter adapter;
  late Dio dio;
  late ContentSourceRegistry registry;
  late SourceHealthMonitor monitor;

  setUp(() {
    adapter = _TrackingAdapter();
    dio = Dio(BaseOptions(baseUrl: 'https://example.com'));
    dio.httpClientAdapter = adapter;
    registry = ContentSourceRegistry();
    for (var i = 0; i < 9; i++) {
      registry.register(_FakeSource('source$i'));
    }
    monitor = SourceHealthMonitor(
      registry: registry,
      dio: dio,
      logger: Logger(level: Level.off),
    );
  });

  tearDown(() => monitor.dispose());

  test('bounds concurrency instead of probing every source at once', () async {
    final statuses = await monitor.checkAll();

    expect(statuses.length, 9);
    expect(adapter.calls, 9);
    expect(
      adapter.maxInFlight,
      lessThanOrEqualTo(3),
      reason: 'health probes must run with bounded concurrency',
    );
    expect(statuses.values, everyElement(SourceHealthStatus.reachable));
  });

  test('coalesces overlapping checkAll calls into one probe run', () async {
    final first = monitor.checkAll();
    final second = monitor.checkAll();

    expect(identical(first, second), isTrue);

    await Future.wait([first, second]);
    expect(adapter.calls, 9);
  });

  test('a later checkAll after completion probes again', () async {
    await monitor.checkAll();
    await monitor.checkAll();

    expect(adapter.calls, 18);
  });

  test('stagger delay grows linearly, not quadratically', () async {
    final instantAdapter = _TrackingAdapter(delay: Duration.zero);
    final instantDio = Dio(BaseOptions(baseUrl: 'https://example.com'))
      ..httpClientAdapter = instantAdapter;
    final manyRegistry = ContentSourceRegistry();
    for (var i = 0; i < 21; i++) {
      manyRegistry.register(_FakeSource('many$i'));
    }
    final manyMonitor = SourceHealthMonitor(
      registry: manyRegistry,
      dio: instantDio,
      logger: Logger(level: Level.off),
    );
    addTearDown(manyMonitor.dispose);

    final stopwatch = Stopwatch()..start();
    final statuses = await manyMonitor.checkAll();
    stopwatch.stop();

    expect(statuses.length, 21);
    expect(instantAdapter.calls, 21);
    // Constant 100ms stagger per item after the first wave costs each
    // worker at most ~6 waits (~600ms). Wave-scaled delays would cost
    // 100+200+...+600 = 2100ms per worker (quadratic growth).
    expect(
      stopwatch.elapsed,
      lessThan(const Duration(milliseconds: 1200)),
      reason: 'stagger must stay linear in the number of sources',
    );
  });

  test('dispose cancels pending staggers and in-flight probes', () async {
    final slowAdapter = _TrackingAdapter(delay: const Duration(seconds: 2));
    final slowDio = Dio(BaseOptions(baseUrl: 'https://example.com'))
      ..httpClientAdapter = slowAdapter;
    final slowRegistry = ContentSourceRegistry();
    for (var i = 0; i < 6; i++) {
      slowRegistry.register(_FakeSource('slow$i'));
    }
    final slowMonitor = SourceHealthMonitor(
      registry: slowRegistry,
      dio: slowDio,
      logger: Logger(level: Level.off),
    );

    final pending = slowMonitor.checkAll();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    slowMonitor.dispose();
    addTearDown(slowMonitor.dispose);

    // Completes promptly despite 2s adapter delay + pending staggers:
    // dispose must cancel timers/tokens instead of letting them run out.
    await pending.timeout(const Duration(seconds: 1));
  });

  test('dispose cancels an in-flight GET fallback probe', () async {
    final fallbackAdapter = _FallbackTrackingAdapter();
    final fallbackDio = Dio(BaseOptions(baseUrl: 'https://example.com'))
      ..httpClientAdapter = fallbackAdapter;
    final fallbackRegistry = ContentSourceRegistry()
      ..register(_FakeSource('fallback-source'));
    final fallbackMonitor = SourceHealthMonitor(
      registry: fallbackRegistry,
      dio: fallbackDio,
      logger: Logger(level: Level.off),
    );

    final pending = fallbackMonitor.checkAll();
    // Let HEAD fail with 405 and the GET fallback get in flight.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(fallbackAdapter.getCalls, 1);

    fallbackMonitor.dispose();
    addTearDown(fallbackMonitor.dispose);
    await pending.timeout(const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);

    expect(
      fallbackAdapter.getCancelled,
      isTrue,
      reason: 'GET fallback token must stay registered until it settles',
    );
  });
}
