// Best-effort episode runtime from the canonical hanime.tv episode page.
//
// The guest catalog carries no duration, so detail loads may enrich it
// from the page's JSON-LD `VideoObject` (`"duration":"PT29M50S"` on live
// pages). This is strictly fail-soft: network errors, Cloudflare/403
// walls, timeouts, and parse misses all yield null and never block or
// break the catalog detail. Fetches are single-flight per slug, the
// response body is streamed under a byte cap, and results (including
// negative ones, briefly) live in a bounded LRU cache with a TTL.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';

/// Injectable duration source: episode slug -> runtime seconds or null.
typedef HanimeDurationFetch = Future<int?> Function(
  String slug, {
  CancelToken? cancelToken,
});

/// Upper bound accepted by `formatContentDuration` (100h); longer values
/// are parse misses, not durations.
const int hanimeMaxDurationSeconds = 360000;

/// Extracts a runtime in seconds from episode-page HTML.
///
/// Priority matches the live page shape: the JSON-LD duration key first
/// (ISO-8601 `PT#H#M#S`, then colon `H:MM:SS`/`MM:SS`), then any bare
/// ISO duration, then a visible `NN MIN` badge (rounded on the site).
/// All patterns are flat character classes — no nested quantifiers —
/// and the scan input is capped, so hostile or huge pages stay linear.
/// Returns null for empty, zero, or absurd (>100h) values.
int? parseHanimeDurationSeconds(String html) {
  final scan = html.length > 1048576 ? html.substring(0, 1048576) : html;

  final isoKey = RegExp(r'"duration"\s*:\s*"(PT(?:\d+H)?(?:\d+M)?(?:\d+S)?)"')
      .firstMatch(scan);
  if (isoKey != null) {
    final seconds = _parseIsoDuration(isoKey.group(1)!);
    if (seconds != null) return seconds;
  }

  final colonKey = RegExp(r'"duration"\s*:\s*"(\d{1,3}):(\d{2})(?::(\d{2}))?"')
      .firstMatch(scan);
  if (colonKey != null) {
    final seconds = _parseColonDuration(
      colonKey.group(1)!,
      colonKey.group(2)!,
      colonKey.group(3),
    );
    if (seconds != null) return seconds;
  }

  // A bare `PT` with no components is not a duration; keep scanning so
  // a later valid ISO value still wins over the MIN-badge fallback.
  for (final match in RegExp(
    r'\bPT(?:\d+H)?(?:\d+M)?(?:\d+S)?',
  ).allMatches(scan)) {
    final seconds = _parseIsoDuration(match.group(0)!);
    if (seconds != null) return seconds;
  }

  final minutesBadge = RegExp(
    r'\b(\d{1,3})\s*MIN\b',
    caseSensitive: false,
  ).firstMatch(scan);
  if (minutesBadge != null) {
    final minutes = int.tryParse(minutesBadge.group(1)!);
    if (minutes != null) {
      return _boundedSeconds(minutes * 60);
    }
  }
  return null;
}

int? _parseIsoDuration(String value) {
  final match = RegExp(r'^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$')
      .firstMatch(value);
  if (match == null) return null;
  var total = 0;
  var components = 0;
  const multipliers = [3600, 60, 1];
  for (var i = 0; i < 3; i++) {
    final part = match.group(i + 1);
    if (part == null) continue;
    if (part.length > 6) return null;
    final parsed = int.tryParse(part);
    if (parsed == null) return null;
    components++;
    total += parsed * multipliers[i];
  }
  if (components == 0) return null;
  return _boundedSeconds(total);
}

int? _parseColonDuration(String first, String second, String? third) {
  final firstValue = int.tryParse(first);
  final secondValue = int.tryParse(second);
  final thirdValue = third == null ? 0 : int.tryParse(third);
  if (firstValue == null || secondValue == null || thirdValue == null) {
    return null;
  }
  if (third == null) {
    // MM:SS — minutes may exceed 59 on long episodes, seconds may not.
    if (secondValue >= 60) return null;
    return _boundedSeconds(firstValue * 60 + secondValue);
  }
  // H:MM:SS — trailing fields must be clock fields.
  if (secondValue >= 60 || thirdValue >= 60) return null;
  return _boundedSeconds(firstValue * 3600 + secondValue * 60 + thirdValue);
}

int? _boundedSeconds(int seconds) =>
    seconds > 0 && seconds <= hanimeMaxDurationSeconds ? seconds : null;

class _DurationEntry {
  const _DurationEntry(this.seconds, this.fetchedAt);

  /// Runtime seconds, or null for a negative (failed) lookup.
  final int? seconds;
  final DateTime fetchedAt;
}

/// Bounded single-flight cache over [HanimeDurationFetch].
///
/// At most [maxEntries] slugs are retained (least-recently-used evicted;
/// hits refresh recency). Positive entries live for [ttl]; negative
/// entries live for [negativeTtl] so a Cloudflare-blocked client does
/// not re-hit hanime.tv on every detail open, yet recovers quickly.
/// Concurrent lookups for one slug share one fetch.
class HanimeDurationCache {
  HanimeDurationCache({
    this._dio,
    this._logger,
    this.fetcher,
    this.timeout = const Duration(seconds: 5),
    this.ttl = const Duration(hours: 24),
    this.negativeTtl = const Duration(minutes: 5),
    this.maxEntries = 200,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    assert(
      fetcher != null || _dio != null,
      'HanimeDurationCache needs either a fetcher or a Dio',
    );
  }

  /// Production fetch used when no test [fetcher] is injected.
  static const int streamByteCap = 1048576;

  final Dio? _dio;
  final Logger? _logger;
  final HanimeDurationFetch? fetcher;
  final Duration timeout;
  final Duration ttl;
  final Duration negativeTtl;
  final int maxEntries;
  final DateTime Function() _clock;

  // Insertion-ordered: front is least-recently used.
  final Map<String, _DurationEntry> _entries = {};
  final Map<String, Future<int?>> _inflight = {};

  /// Cached runtime seconds for [slug], fetching best-effort on a miss.
  ///
  /// Never throws for fetch/parse failures (returns null); a caller
  /// [cancelToken] cancellation is rethrown so detail aborts stay real.
  Future<int?> durationSeconds(String slug, {CancelToken? cancelToken}) async {
    final now = _clock();
    final cached = _entries[slug];
    if (cached != null) {
      final age = now.difference(cached.fetchedAt);
      final fresh = cached.seconds != null ? age < ttl : age < negativeTtl;
      if (fresh) {
        _entries.remove(slug);
        _entries[slug] = cached;
        return cached.seconds;
      }
      _entries.remove(slug);
    }
    final inflight = _inflight[slug];
    if (inflight != null) return inflight;

    final future = _fetch(slug, cancelToken: cancelToken);
    _inflight[slug] = future;
    try {
      return await future;
    } finally {
      _inflight.remove(slug);
    }
  }

  Future<int?> _fetch(String slug, {CancelToken? cancelToken}) async {
    int? seconds;
    try {
      seconds = fetcher != null
          ? await fetcher!(slug, cancelToken: cancelToken)
          : await _fetchFromPage(slug, cancelToken: cancelToken);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel ||
          (cancelToken?.isCancelled ?? false)) {
        // Caller cancellation is never masked as a miss — and never
        // negative-cached, since _store below is skipped on rethrow.
        throw DioException(
          requestOptions: e.requestOptions,
          type: DioExceptionType.cancel,
          error: e.error,
        );
      }
      _logger?.w(
        'hanime: duration fetch failed for "$slug" '
        '(${e.response?.statusCode ?? e.type.name})',
      );
      seconds = null;
    } catch (e) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(path: slug),
          type: DioExceptionType.cancel,
          error: e,
        );
      }
      // Fail-soft by contract: any transport/parse surprise is a miss.
      _logger?.w('hanime: duration fetch failed for "$slug"');
      seconds = null;
    }
    _store(slug, seconds);
    return seconds;
  }

  void _store(String slug, int? seconds) {
    _entries.remove(slug);
    _entries[slug] = _DurationEntry(seconds, _clock());
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  Future<int?> _fetchFromPage(String slug, {CancelToken? cancelToken}) async {
    final dio = _dio!;
    final response = await dio.get<ResponseBody>(
      'https://hanime.tv/videos/hentai/$slug',
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        sendTimeout: timeout,
        receiveTimeout: timeout,
        headers: const {'Referer': 'https://hanime.tv/'},
        validateStatus: (status) =>
            status != null && status >= 200 && status < 300,
      ),
    );
    final body = response.data;
    if (body == null) return null;
    final builder = BytesBuilder(copy: false);
    final deadline = _clock().add(timeout);
    await for (final chunk in body.stream) {
      // A cancelled caller aborts the detail load, not a parse miss:
      // surface cancel instead of parsing a partial body (which would
      // also poison the negative cache).
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: response.requestOptions,
          type: DioExceptionType.cancel,
        );
      }
      if (builder.length + chunk.length > streamByteCap) break;
      builder.add(chunk);
      if (_clock().isAfter(deadline)) break;
    }
    if (cancelToken?.isCancelled ?? false) {
      throw DioException(
        requestOptions: response.requestOptions,
        type: DioExceptionType.cancel,
      );
    }
    final html = utf8.decode(builder.takeBytes(), allowMalformed: true);
    return parseHanimeDurationSeconds(html);
  }
}
