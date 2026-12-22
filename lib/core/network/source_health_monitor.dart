import 'dart:async';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

// Health status for a single content source.
enum SourceHealthStatus { unknown, reachable, unreachable }

// Lightweight HTTP health check for each registered content source.
///
// Pings each source's baseUrl with HEAD request (fallback GET on 405).
// Informational only — never disables or removes sources.
class SourceHealthMonitor {
  final ContentSourceRegistry _registry;
  final Dio _dio;
  final Logger _logger;

  SourceHealthMonitor({
    required this._registry,
    required this._dio,
    required this._logger,
  });

  final StreamController<Map<String, SourceHealthStatus>> _controller =
      StreamController<Map<String, SourceHealthStatus>>.broadcast();

  // Stream of health status maps keyed by source ID.
  Stream<Map<String, SourceHealthStatus>> get healthStream =>
      _controller.stream;

  Map<String, SourceHealthStatus> _statuses = {};

  /// Maximum simultaneous health probes. Opening the source manager with
  /// many installed sources must not fire every HEAD request at once.
  static const int maxConcurrentProbes = 3;

  /// Constant delay between successive probes of one worker (stagger).
  /// Must stay constant per item: scaling it by wave index makes total
  /// wait quadratic in the number of sources.
  static const Duration probeStagger = Duration(milliseconds: 100);

  int _generation = 0;
  Future<Map<String, SourceHealthStatus>>? _inFlight;
  bool _disposed = false;

  /// Pending stagger timers keyed by their completers, so dispose or a
  /// generation change can cancel them instead of letting them run out.
  final Map<Completer<void>, Timer> _pendingStaggers = {};

  /// In-flight probe cancel tokens, cancelled on dispose/generation change.
  final Set<CancelToken> _activeProbes = {};

  /// Completed to interrupt workers racing a probe (adapters may ignore
  /// cancel tokens), so disposal settles promptly.
  Completer<void> _workCancel = Completer<void>();

  void _cancelPendingWork() {
    for (final entry in _pendingStaggers.entries) {
      entry.value.cancel();
      if (!entry.key.isCompleted) entry.key.complete();
    }
    _pendingStaggers.clear();
    for (final token in _activeProbes) {
      if (!token.isCancelled) token.cancel('health check superseded');
    }
    _activeProbes.clear();
    if (!_workCancel.isCompleted) _workCancel.complete();
    _workCancel = Completer<void>();
  }

  Future<bool> _staggerDelay(int generation) async {
    if (probeStagger <= Duration.zero) return _isCurrent(generation);
    final completer = Completer<void>();
    final timer = Timer(probeStagger, () {
      if (!completer.isCompleted) completer.complete();
    });
    _pendingStaggers[completer] = timer;
    try {
      await completer.future;
    } finally {
      _pendingStaggers.remove(completer)?.cancel();
    }
    return _isCurrent(generation);
  }

  // Snapshot of last health check results.
  Map<String, SourceHealthStatus> get currentStatuses =>
      Map.unmodifiable(_statuses);

  bool _isCurrent(int generation) =>
      !_disposed && generation == _generation && !_controller.isClosed;

  // Check all registered sources with bounded concurrency.
  ///
  // Overlapping calls (e.g. resume + manual refresh) coalesce onto the
  // single in-flight run instead of probing twice. Returns the health
  // map; also emits on [healthStream] upon completion.
  Future<Map<String, SourceHealthStatus>> checkAll() {
    final existing = _inFlight;
    if (existing != null) return existing;

    // A new generation supersedes any leftover timers/tokens/probes.
    _cancelPendingWork();
    final generation = ++_generation;
    final future = _runCheckAll(generation);
    _inFlight = future;
    future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
    return future;
  }

  Future<Map<String, SourceHealthStatus>> _runCheckAll(int generation) async {
    final sources = _registry.allSources;
    if (sources.isEmpty) return const {};

    _statuses = {for (final s in sources) s.id: SourceHealthStatus.unknown};
    if (_isCurrent(generation)) {
      _controller.add(Map.from(_statuses));
    }

    var errorCount = 0;
    var nextIndex = 0;
    final cancelSignal = _workCancel.future;

    Future<void> worker() async {
      var firstForWorker = true;
      while (true) {
        final index = nextIndex++;
        if (index >= sources.length) return;
        if (firstForWorker) {
          firstForWorker = false;
        } else if (!await _staggerDelay(generation)) {
          return;
        }
        if (!_isCurrent(generation)) return;
        final source = sources[index];
        // Race the probe against cancellation: adapters that ignore
        // cancel tokens must not keep this worker (or dispose) waiting.
        final status = await Future.any<SourceHealthStatus?>([
          _checkSingleSource(source),
          cancelSignal.then((_) => null),
        ]);
        if (!_isCurrent(generation) || status == null) return;
        if (status == SourceHealthStatus.unreachable) errorCount++;
        _statuses[source.id] = status;
      }
    }

    final workerCount = sources.length < maxConcurrentProbes
        ? sources.length
        : maxConcurrentProbes;
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);

    if (!_isCurrent(generation)) return Map.from(_statuses);

    if (errorCount > 0) {
      _logger.i(
        'Health check: $errorCount/${sources.length} source(s) unreachable',
      );
    }

    _controller.add(Map.from(_statuses));
    return Map.from(_statuses);
  }

  Future<SourceHealthStatus> _checkSingleSource(ContentSource source) async {
    final token = CancelToken();
    _activeProbes.add(token);
    try {
      final response = await _dio.head(
        source.baseUrl,
        options: Options(
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          followRedirects: false,
        ),
        cancelToken: token,
      );
      return _statusFromResponse(response.statusCode);
    } on DioException catch (e) {
      if (e.response?.statusCode == 405 && !token.isCancelled) {
        // Await (not just return) so the finally below cannot unregister
        // the token before the GET fallback has settled.
        return await _fallbackGet(source, token);
      }
      _logger.t('Health check HEAD failed for ${source.id}: ${e.message}');
      return SourceHealthStatus.unreachable;
    } catch (e) {
      _logger.t('Health check error for ${source.id}: $e');
      return SourceHealthStatus.unreachable;
    } finally {
      _activeProbes.remove(token);
    }
  }

  Future<SourceHealthStatus> _fallbackGet(
    ContentSource source,
    CancelToken token,
  ) async {
    try {
      final response = await _dio.get(
        source.baseUrl,
        options: Options(
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          followRedirects: false,
        ),
        cancelToken: token,
      );
      return _statusFromResponse(response.statusCode);
    } catch (e) {
      _logger.t('Health check GET fallback failed for ${source.id}: $e');
      return SourceHealthStatus.unreachable;
    }
  }

  SourceHealthStatus _statusFromResponse(int? statusCode) {
    if (statusCode != null && statusCode >= 200 && statusCode < 400) {
      return SourceHealthStatus.reachable;
    }
    return SourceHealthStatus.unreachable;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    // Cancel stagger timers, probe tokens, and race signals so pending
    // workers settle immediately instead of running out their delays.
    _cancelPendingWork();
    _inFlight = null;
    _controller.close();
  }
}
