import 'package:dio/dio.dart';

/// Candidate image CDN hosts extracted from a `ChapterPagesResponse`
/// (`alt`, `alt2`, and `alt_node`).
class ComixAltHostMetadata {
  const ComixAltHostMetadata({
    this.altHosts = const [],
    this.alt2,
    this.altNode,
  });

  final List<String> altHosts;
  final String? alt2;
  final String? altNode;

  /// Returns deduplicated candidate hostnames in fallback order.
  List<String> candidateHosts() {
    final seen = <String>{};
    final out = <String>[];
    void addHost(String? raw) {
      if (raw == null) return;
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      final uri = Uri.tryParse(
        trimmed.contains('://') ? trimmed : 'https://$trimmed',
      );
      final host = uri?.host ?? '';
      if (host.isNotEmpty && seen.add(host)) {
        out.add(host);
      }
    }

    for (final h in altHosts) {
      addHost(h);
    }
    addHost(alt2);
    if (altNode != null && altNode!.trim().contains('.')) {
      addHost(altNode);
    }
    return out;
  }
}

/// Swaps failing image request hosts across `extra['comix_alt_hosts']`
/// monotonically (`?r=1`, `?r=2`, ...), stripping `Referer` on each attempt.
class ComixAltHostFallbackInterceptor extends Interceptor {
  ComixAltHostFallbackInterceptor(this._dio);

  final Dio _dio;

  static const String altHostsExtraKey = 'comix_alt_hosts';
  static const String altHostIndexExtraKey = 'comix_alt_host_idx';
  static const String altHostExhaustedExtraKey = 'comix_alt_host_exhausted';
  static const String _altHostSnapshotExtraKey = 'comix_alt_hosts_snapshot';
  static const int maxCachedBaseHosts = 64;
  static const Duration altHostCacheTtl = Duration(minutes: 15);

  final Map<String, ({List<String> hosts, DateTime cachedAt})> _hostAltCache =
      {};

  /// Records alt-host fallback metadata for [baseHost] from a
  /// `ChapterPagesResponse` so subsequent image requests automatically
  /// inherit fallback hosts without cross-package request plumbing.
  /// Entries expire after [altHostCacheTtl] and cap at [maxCachedBaseHosts].
  void recordAltHosts(String baseHost, ComixAltHostMetadata metadata) {
    final normalizedBase = _extractHost(baseHost).toLowerCase();
    if (normalizedBase.isEmpty) return;
    final candidates = metadata.candidateHosts();
    if (candidates.isEmpty) return;
    if (_hostAltCache.length >= maxCachedBaseHosts &&
        !_hostAltCache.containsKey(normalizedBase)) {
      _hostAltCache.remove(_hostAltCache.keys.first);
    }
    _hostAltCache[normalizedBase] = (
      hosts: List<String>.unmodifiable(candidates),
      cachedAt: DateTime.now(),
    );
  }

  List<String>? _cachedHostsFor(String host) {
    final key = host.toLowerCase();
    final entry = _hostAltCache[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.cachedAt) >= altHostCacheTtl) {
      _hostAltCache.remove(key);
      return null;
    }
    return entry.hosts;
  }

  static String _extractHost(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(
      trimmed.contains('://') ? trimmed : 'https://$trimmed',
    );
    return uri?.host ?? '';
  }

  static bool _shouldAttemptFallback(DioException err) {
    if (err.type == DioExceptionType.cancel) return false;
    final status = err.response?.statusCode;
    if (status == null) {
      return err.type == DioExceptionType.connectionError ||
          err.type == DioExceptionType.connectionTimeout ||
          err.type == DioExceptionType.receiveTimeout;
    }
    return status == 404 || status == 502 || status == 503 || status == 504;
  }

  static List<String> _uniqueHosts(Object? raw, String currentHost) {
    if (raw is! List) return const [];
    final seen = <String>{currentHost.toLowerCase()};
    final out = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      final trimmed = item.trim();
      if (trimmed.isEmpty) continue;
      final uri = Uri.tryParse(
        trimmed.contains('://') ? trimmed : 'https://$trimmed',
      );
      final host = uri?.host ?? '';
      if (host.isNotEmpty && seen.add(host.toLowerCase())) {
        out.add(host);
      }
    }
    return out;
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;
    if (options.cancelToken?.isCancelled == true ||
        options.extra[altHostExhaustedExtraKey] == true ||
        !_shouldAttemptFallback(err)) {
      handler.next(err);
      return;
    }

    final originHost =
        (options.extra['comix_origin_host'] as String?) ?? options.uri.host;
    final snapshot = options.extra[_altHostSnapshotExtraKey];
    final List<String> candidates;
    if (snapshot is List<String>) {
      candidates = snapshot;
    } else {
      final rawHosts =
          options.extra[altHostsExtraKey] ?? _cachedHostsFor(originHost);
      if (rawHosts is! List || rawHosts.isEmpty) {
        handler.next(err);
        return;
      }
      candidates = _uniqueHosts(rawHosts, originHost);
    }

    final currentIdx = (options.extra[altHostIndexExtraKey] as int?) ?? 0;
    if (currentIdx >= candidates.length) {
      options.extra[altHostExhaustedExtraKey] = true;
      handler.next(err);
      return;
    }

    final nextHost = candidates[currentIdx];
    final nextAttempt = currentIdx + 1;
    final nextUri = options.uri.replace(
      host: nextHost,
      queryParameters: {...options.uri.queryParameters, 'r': '$nextAttempt'},
    );
    final nextHeaders = Map<String, dynamic>.from(options.headers)
      ..remove('Referer')
      ..remove('referer')
      ..remove('Cookie')
      ..remove('cookie');

    try {
      final response = await _dio.fetch(
        options.copyWith(
          path: nextUri.toString(),
          headers: nextHeaders,
          extra: {
            ...options.extra,
            'comix_origin_host': originHost,
            _altHostSnapshotExtraKey: candidates,
            altHostIndexExtraKey: nextAttempt,
          },
        ),
      );
      if (response.statusCode != null && response.statusCode! < 400) {
        handler.resolve(response);
        return;
      }
    } catch (_) {
      // Mark origin exhausted so legacy retry interceptor won't restart alt hosts.
      options.extra[altHostExhaustedExtraKey] = true;
      handler.next(err);
      return;
    }
    options.extra[altHostExhaustedExtraKey] = true;
    handler.next(err);
  }
}
