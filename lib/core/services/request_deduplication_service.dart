import 'dart:async';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/di/service_locator.dart';

// Service for deduplicating concurrent API requests
// Prevents multiple simultaneous requests for the same resource
class RequestDeduplicationService {
  static const Duration _defaultTimeout = Duration(seconds: 30);

  final Logger _logger = getIt<Logger>();
  final Map<String, _PendingRequest> _pendingRequests = {};

  // Execute a request with deduplication.
  // If a request for the same key is already in progress, the caller
  // attaches as a waiter to the shared future instead of starting a
  // second transport. [requestFunction] receives the shared
  // [CancelToken]: it is cancelled when the last active waiter leaves
  // (ref-counted) or on timeout, so the underlying transport (e.g.
  // Cronet via Dio) actually stops — a bare `Future.timeout` would
  // abandon the future while bytes keep flowing. A single waiter
  // cancelling only fails that waiter's own future; it never cancels
  // the shared token out from under its peers.
  Future<T> deduplicate<T>(
    String requestKey,
    Future<T> Function(CancelToken sharedToken) requestFunction, {
    Duration? timeout,
    CancelToken? cancelToken,
  }) async {
    final timeoutDuration = timeout ?? _defaultTimeout;

    // Check if request is already in progress
    final existing = _pendingRequests[requestKey];
    if (existing != null) {
      final pendingRequest = existing as _PendingRequest<T>;

      // A previous generation whose shared token was cancelled (last
      // waiter left, but its transport has not settled yet) must
      // never be joined: evict it so a fresh request starts instead
      // of instantly aborting the new caller with the stale token.
      if (pendingRequest.sharedToken.isCancelled) {
        _logger.w(
          'Request $requestKey shared token already cancelled, '
          'evicting stale entry',
        );
        _pendingRequests.remove(requestKey);
      } else if (DateTime.now().difference(pendingRequest.startTime) >
          timeoutDuration) {
        // Check if the request has timed out
        _logger.w(
          'Request $requestKey timed out, removing from pending requests',
        );
        // Cancel the transport, not just the bookkeeping entry.
        if (!pendingRequest.sharedToken.isCancelled) {
          pendingRequest.sharedToken.cancel('Timed out: $requestKey');
        }
        if (!pendingRequest.completer.isCompleted) {
          pendingRequest.completer.completeError(
            TimeoutException('Request timed out: $requestKey', timeoutDuration),
          );
        }
        _pendingRequests.remove(requestKey);
      } else {
        _logger.d(
          'Request $requestKey already in progress, reusing existing future',
        );
        return _attachWaiter<T>(pendingRequest, requestKey, cancelToken);
      }
    }

    // Early exit if caller already cancelled
    if (cancelToken?.isCancelled == true) {
      throw DioException(
        requestOptions: RequestOptions(path: requestKey),
        type: DioExceptionType.cancel,
        error: 'Cancelled before start',
      );
    }

    // Create new request. The shared token is owned by this entry;
    // waiters (including the first caller) only hold ref-counted
    // futures on it via [_attachWaiter].
    final sharedToken = CancelToken();
    final completer = Completer<T>();
    final pendingRequest = _PendingRequest<T>(
      completer: completer,
      startTime: DateTime.now(),
      sharedToken: sharedToken,
    );
    _pendingRequests[requestKey] = pendingRequest;

    Future<void> run() async {
      try {
        _logger.d('Starting new request: $requestKey');
        final result = await requestFunction(sharedToken)
            .timeout(timeoutDuration);

        if (!completer.isCompleted) completer.complete(result);
        _logger.d('Request $requestKey completed successfully');
      } catch (error, stackTrace) {
        if (error is TimeoutException && !sharedToken.isCancelled) {
          // Future.timeout alone abandons the future; cancelling the
          // shared token is what stops the underlying transport.
          sharedToken.cancel('Request timed out: $requestKey');
        }
        _logger.w('Request $requestKey failed: $error');
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      } finally {
        // Clean up the pending request (only if still ours to remove).
        if (identical(_pendingRequests[requestKey], pendingRequest)) {
          _pendingRequests.remove(requestKey);
        }
      }
    }

    unawaited(run());
    return _attachWaiter<T>(pendingRequest, requestKey, cancelToken);
  }

  // Attaches one caller to a pending shared request. The caller's own
  // [cancelToken] failing completes only this waiter's future; the
  // shared token is cancelled when the active-waiter count drops to 0.
  Future<T> _attachWaiter<T>(
    _PendingRequest<T> pending,
    String requestKey,
    CancelToken? cancelToken,
  ) {
    pending.activeWaiters++;
    final waiter = Completer<T>();
    var detached = false;

    void detach() {
      if (detached) return;
      detached = true;
      pending.activeWaiters--;
      if (pending.activeWaiters <= 0 && !pending.sharedToken.isCancelled) {
        pending.sharedToken.cancel('All dedup waiters cancelled');
      }
    }

    cancelToken?.whenCancel.then((_) {
      detach();
      if (!waiter.isCompleted) {
        waiter.completeError(
          DioException(
            requestOptions: RequestOptions(path: requestKey),
            type: DioExceptionType.cancel,
            error: 'Cancelled via dedup waiter token',
          ),
        );
      }
    });

    pending.completer.future.then(
      (value) {
        detach();
        if (!waiter.isCompleted) waiter.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        detach();
        if (!waiter.isCompleted) waiter.completeError(error, stackTrace);
      },
    );

    return waiter.future;
  }

  // Check if a request is currently in progress
  bool isRequestInProgress(String requestKey) {
    return _pendingRequests.containsKey(requestKey);
  }

  // Get the number of currently pending requests
  int get pendingRequestsCount => _pendingRequests.length;

  // Get statistics about pending requests
  Map<String, dynamic> getPendingRequestsStats() {
    final now = DateTime.now();
    final stats = <String, dynamic>{};

    for (final entry in _pendingRequests.entries) {
      final duration = now.difference(entry.value.startTime);
      stats[entry.key] = {
        'durationMs': duration.inMilliseconds,
        'isCompleted': entry.value.completer.isCompleted,
      };
    }

    return {'totalPending': _pendingRequests.length, 'requests': stats};
  }

  // Cancel all pending requests
  void cancelAllPendingRequests() {
    for (final entry in _pendingRequests.entries) {
      if (!entry.value.sharedToken.isCancelled) {
        entry.value.sharedToken.cancel(
          'Cancelled via cancelAllPendingRequests',
        );
      }
      if (!entry.value.completer.isCompleted) {
        entry.value.completer.completeError(
          Exception('Request cancelled: ${entry.key}'),
        );
      }
    }
    _pendingRequests.clear();
    _logger.i('Cancelled all pending requests');
  }

  // Clean up timed out requests
  void cleanupTimedOutRequests({Duration? customTimeout}) {
    final timeout = customTimeout ?? _defaultTimeout;
    final now = DateTime.now();
    final timedOutKeys = <String>[];

    for (final entry in _pendingRequests.entries) {
      if (now.difference(entry.value.startTime) > timeout) {
        if (!entry.value.sharedToken.isCancelled) {
          entry.value.sharedToken.cancel('Timed out: ${entry.key}');
        }
        if (!entry.value.completer.isCompleted) {
          entry.value.completer.completeError(
            TimeoutException('Request timed out: ${entry.key}'),
          );
        }
        timedOutKeys.add(entry.key);
      }
    }

    for (final key in timedOutKeys) {
      _pendingRequests.remove(key);
    }

    if (timedOutKeys.isNotEmpty) {
      _logger.i('Cleaned up ${timedOutKeys.length} timed out requests');
    }
  }
}

// Internal class to track pending requests
class _PendingRequest<T> {
  _PendingRequest({
    required this.completer,
    required this.startTime,
    required this.sharedToken,
  });

  final Completer<T> completer;
  final DateTime startTime;

  /// Dedup-owned token handed to the request function. Cancelled on
  /// timeout, [RequestDeduplicationService.cancelAllPendingRequests],
  /// or when [activeWaiters] drops to 0.
  final CancelToken sharedToken;

  /// Ref-count of attached callers (first caller + waiters) that have
  /// not yet settled or cancelled.
  int activeWaiters = 0;
}
