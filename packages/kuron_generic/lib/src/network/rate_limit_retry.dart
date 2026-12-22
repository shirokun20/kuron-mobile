// Bounded HTTP 429 handling shared by the generic/special HTTP paths.
//
// Policy (strictly bounded — no retry storm):
// - at most [rateLimitMaxRetries] retries after a 429,
// - each wait honors `Retry-After` (seconds or HTTP-date) but is capped
//   at [rateLimitMaxDelay]; a missing/invalid header waits
//   [rateLimitDefaultDelay],
// - cancellation via [CancelToken] aborts the wait and the retry,
// - non-429 errors (and non-Dio errors) pass through untouched,
// - a still-429 response after the last retry surfaces a clear
//   user-facing rate-limit [DioException] (status preserved).
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';

/// Maximum retries after an HTTP 429 (total attempts = 1 + this).
const int rateLimitMaxRetries = 2;

/// Hard ceiling for any single `Retry-After` wait.
const Duration rateLimitMaxDelay = Duration(seconds: 3);

/// Wait used when `Retry-After` is absent or unparseable.
const Duration rateLimitDefaultDelay = Duration(seconds: 1);

/// User-facing message carried by the final 429 [DioException].
const String rateLimitExceededMessage =
    'Rate limited by the server (HTTP 429). Please wait a moment and try again.';

Duration _clampDelay(Duration delay) {
  if (delay.isNegative) return Duration.zero;
  if (delay > rateLimitMaxDelay) return rateLimitMaxDelay;
  return delay;
}

/// Parses a `Retry-After` header (delta-seconds or HTTP-date) into a
/// bounded wait. [now] is injectable for tests; defaults to UTC now.
///
/// Duplicate/multi-value headers are handled safely: values are scanned
/// in order and the first parseable one wins (a combined `2, 5` value
/// falls back to its first token). Nothing here throws — unparseable
/// input yields [rateLimitDefaultDelay].
Duration rateLimitRetryDelay(Headers? headers, {DateTime? now}) {
  final values = headers?['retry-after'] ?? const <String>[];
  final reference = now ?? DateTime.now().toUtc();
  for (final value in values) {
    final parsed = _parseRetryAfterValue(value, reference);
    if (parsed != null) return parsed;
  }
  return rateLimitDefaultDelay;
}

/// Numeric seconds → bounded [Duration]. The value is clamped BEFORE
/// any `Duration` conversion, so absurd headers (`99999999999999999999`)
/// can never overflow: ints clamp in the int domain, and values too
/// large for an int fall through to a bounded double clamp.
Duration? _boundedSecondsDelay(String raw) {
  final seconds = int.tryParse(raw);
  if (seconds != null) {
    final clamped = seconds.clamp(0, rateLimitMaxDelay.inSeconds).toInt();
    return Duration(seconds: clamped);
  }
  final asDouble = double.tryParse(raw);
  if (asDouble != null && asDouble.isFinite) {
    final clampedMs = (asDouble * 1000)
        .clamp(0.0, rateLimitMaxDelay.inMilliseconds.toDouble())
        .round();
    return Duration(milliseconds: clampedMs);
  }
  return null;
}

Duration? _parseRetryAfterValue(String rawValue, DateTime reference) {
  final raw = rawValue.trim();
  if (raw.isEmpty) return null;
  final numeric = _boundedSecondsDelay(raw);
  if (numeric != null) return numeric;
  try {
    return _clampDelay(HttpDate.parse(raw).difference(reference));
  } catch (_) {
    // Combined duplicate header (`2, 5`): retry with the first token.
    // HTTP-dates contain a comma but parse whole above, so they never
    // reach this split.
    final comma = raw.indexOf(',');
    if (comma > 0) {
      return _boundedSecondsDelay(raw.substring(0, comma).trim());
    }
    return null;
  }
}

/// True when [error] is an HTTP 429 [DioException] (thrown surface;
/// response-valued 429s under permissive `validateStatus` must be
/// rethrown as DioExceptions by the caller to be detected).
bool isRateLimitDioException(Object? error) =>
    error is DioException && error.response?.statusCode == 429;

DioException _cancelledError(DioException cause) {
  final tokenError = cause.requestOptions.cancelToken?.cancelError;
  if (tokenError != null) return tokenError;
  return DioException(
    requestOptions: cause.requestOptions,
    response: cause.response,
    type: DioExceptionType.cancel,
    error: 'Cancelled while waiting to retry HTTP 429',
    message: 'Request cancelled while waiting to retry (HTTP 429).',
  );
}

/// Waits [delay] in bounded slices, returning early once [token] is
/// cancelled. Deliberately does NOT subscribe to `token.whenCancel`:
/// listeners on a reused token's completer future accumulate for the
/// token's whole lifetime (a leak across requests sharing one token),
/// whereas slice checks observe cancellation with ≤50ms latency and
/// retain no state. The loop is bounded by [delay] itself.
Future<void> _cancellableDelay(Duration delay, CancelToken? token) async {
  if (delay <= Duration.zero) return;
  if (token == null) {
    await Future<void>.delayed(delay);
    return;
  }
  const step = Duration(milliseconds: 50);
  var remaining = delay;
  while (remaining > Duration.zero) {
    if (token.isCancelled) return;
    final chunk = remaining < step ? remaining : step;
    await Future<void>.delayed(chunk);
    remaining -= chunk;
  }
}

/// Runs [request], retrying HTTP 429 responses per the bounded policy
/// documented at the top of this file. [delay] is a test seam for the
/// wait implementation; production callers omit it.
Future<T> executeWithRateLimitRetry<T>(
  Future<T> Function() request, {
  CancelToken? cancelToken,
  int maxRetries = rateLimitMaxRetries,
  Future<void> Function(Duration delay, CancelToken? token)? delay,
  Logger? logger,
}) async {
  // Hard policy ceiling: callers can never widen the retry budget.
  final effectiveMaxRetries = maxRetries.clamp(0, rateLimitMaxRetries);
  var attempt = 0;
  while (true) {
    try {
      return await request();
    } on DioException catch (e) {
      if (!isRateLimitDioException(e)) rethrow;
      // The caller's token wins; fall back to the token Dio recorded on
      // the failed request so closures that capture a token are still
      // guarded without threading it through every call site.
      final token = cancelToken ?? e.requestOptions.cancelToken;
      if (token?.isCancelled ?? false) {
        throw _cancelledError(e);
      }
      if (attempt >= effectiveMaxRetries) {
        logger?.w(
          'HTTP 429 persisted after $attempt retries; surfacing rate-limit error',
          error: e,
        );
        throw DioException(
          requestOptions: e.requestOptions,
          response: e.response,
          type: DioExceptionType.badResponse,
          error: e.error,
          message: rateLimitExceededMessage,
        );
      }
      final wait = rateLimitRetryDelay(e.response?.headers);
      attempt++;
      logger?.d(
        'HTTP 429 (attempt $attempt/$effectiveMaxRetries); waiting $wait before retry',
      );
      if (delay != null) {
        await delay(wait, token);
      } else {
        await _cancellableDelay(wait, token);
      }
      if (token?.isCancelled ?? false) {
        throw _cancelledError(e);
      }
    }
  }
}
