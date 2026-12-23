import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class KuronMascotNotificationHandler {
  KuronMascotNotificationHandler({
    this.onDownloadPause,
    this.onDownloadResume,
    this.onDownloadCancel,
    this.onDownloadPriority,
    this.onDownloadOpen,
    this.onViewQueue,
    this.onPauseAll,
    this.onCancelAll,
    this.onResumeAll,
    this.onCancelPdf,
  }) {
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  static const MethodChannel _channel = MethodChannel(
    'id.nhasix.app/kuron_notification',
  );

  void Function(String contentId)? onDownloadPause;
  void Function(String contentId)? onDownloadResume;
  void Function(String contentId)? onDownloadCancel;
  void Function(String contentId)? onDownloadPriority;
  void Function(String contentId)? onDownloadOpen;
  VoidCallback? onViewQueue;
  // Bulk callbacks receive the durable intent token. The owner must call
  // [acknowledgeBulkAction] after the bulk work + DB writes succeed, or
  // [releaseBulkActionToken] when the event is dropped without applying.
  void Function(String? token)? onPauseAll;
  void Function(String? token)? onCancelAll;
  void Function(String? token)? onResumeAll;
  // PDF queue is global (no per-content id): cancelling aborts the active
  // conversion via PdfConversionQueueManager.cancelCurrent.
  VoidCallback? onCancelPdf;

  void setCallbacks({
    void Function(String contentId)? onDownloadPause,
    void Function(String contentId)? onDownloadResume,
    void Function(String contentId)? onDownloadCancel,
    void Function(String contentId)? onDownloadPriority,
    void Function(String contentId)? onDownloadOpen,
    VoidCallback? onViewQueue,
    void Function(String? token)? onPauseAll,
    void Function(String? token)? onCancelAll,
    void Function(String? token)? onResumeAll,
    VoidCallback? onCancelPdf,
  }) {
    if (onDownloadPause != null) {
      this.onDownloadPause = onDownloadPause;
    }
    if (onDownloadResume != null) {
      this.onDownloadResume = onDownloadResume;
    }
    if (onDownloadCancel != null) {
      this.onDownloadCancel = onDownloadCancel;
    }
    if (onDownloadPriority != null) {
      this.onDownloadPriority = onDownloadPriority;
    }
    if (onDownloadOpen != null) {
      this.onDownloadOpen = onDownloadOpen;
    }
    if (onViewQueue != null) {
      this.onViewQueue = onViewQueue;
    }
    if (onPauseAll != null) {
      this.onPauseAll = onPauseAll;
    }
    if (onCancelAll != null) {
      this.onCancelAll = onCancelAll;
    }
    if (onResumeAll != null) {
      this.onResumeAll = onResumeAll;
    }
    if (onCancelPdf != null) {
      this.onCancelPdf = onCancelPdf;
    }
  }

  // Debounce state is keyed by `method:notificationId`: distinct cards
  // (single download vs batch group vs PDF/task) must never cancel each
  // other's trailing update. One shared timer let a batch update inside
  // the 500ms window silently drop a pending individual paused flush.
  final Map<String, DateTime> _lastUpdateTimes = <String, DateTime>{};
  final Map<String, Timer> _debounceTimers = <String, Timer>{};

  static const Duration _debounceWindow = Duration(milliseconds: 500);

  /// Bounds [_lastUpdateTimes]: entries whose window has elapsed and that
  /// have no pending trailing timer no longer throttle anything, so they
  /// are dropped on insert instead of accumulating per notification id
  /// for the handler's lifetime.
  void _pruneStaleLastUpdateTimes(DateTime now) {
    _lastUpdateTimes.removeWhere(
      (key, last) =>
          !_debounceTimers.containsKey(key) &&
          now.difference(last) >= _debounceWindow,
    );
  }

  /// Cancels every pending trailing update and clears debounce state.
  /// NotificationService is an app-lifetime singleton with no dispose
  /// lifecycle, so production never calls this; it bounds timer lifetime
  /// for owners/tests that do.
  void dispose() {
    for (final timer in _debounceTimers.values) {
      timer.cancel();
    }
    _debounceTimers.clear();
    _lastUpdateTimes.clear();
  }

  /// Drops pending trailing updates for [notificationId] only (terminal
  /// cards and [cancel]); other cards keep their own debounce timers.
  void _cancelPendingFor(int notificationId) {
    final suffix = ':$notificationId';
    for (final key
        in _debounceTimers.keys.where((k) => k.endsWith(suffix)).toList()) {
      _debounceTimers.remove(key)?.cancel();
    }
    _lastUpdateTimes.removeWhere((key, _) => key.endsWith(suffix));
  }

  /// Bulk-action delivery lifecycle (Pause All / Cancel All / Resume All).
  ///
  /// The native receiver persists every group tap under a UUID token AND
  /// forwards it live, so one tap can arrive twice (live fast path + durable
  /// drain). Tokens claimed here are in-flight: owned by exactly one leg
  /// until the owner resolves them. A duplicate of an in-flight token is
  /// dropped without executing (and without acking — the in-flight owner
  /// resolves it). Crucially, claiming is NOT acknowledging: the durable
  /// entry is removed natively only via [acknowledgeBulkAction], which the
  /// bloc calls after the bulk operation and all DB writes succeed. A kill
  /// before that keeps the entry, and redelivery replays against current DB
  /// state where applied rows are no-ops — retries converge without
  /// executing twice.
  final Set<String> _inflightTokens = <String>{};

  /// Tokens currently owned by an in-flight leg (for tests).
  @visibleForTesting
  Set<String> get processedTokens => Set.unmodifiable(_inflightTokens);

  Future<void> _handleMethodCall(MethodCall call) async {
    if (call.method != 'onNotificationAction') return;

    final args = call.arguments;
    final rawAction = args is Map ? args['action']?.toString() : null;
    final contentId = args is Map ? args['contentId']?.toString() : null;
    final token = args is Map ? args['token']?.toString() : null;
    final action =
        rawAction
            ?.replaceFirst('id.nhasix.app.ACTION_KURON_', '')
            .toLowerCase() ??
        '';

    final hasToken = token != null && token.isNotEmpty;
    if (token != null && token.isNotEmpty && !_inflightTokens.add(token)) {
      // Duplicate of an in-flight intent: drop without executing. Do NOT
      // ack — the in-flight owner resolves the durable entry on completion,
      // so a kill before that still redelivers.
      return;
    }

    switch (action) {
      case 'pause':
        if (contentId != null) onDownloadPause?.call(contentId);
        break;
      case 'resume':
        if (contentId != null) onDownloadResume?.call(contentId);
        break;
      case 'cancel':
        if (contentId != null) onDownloadCancel?.call(contentId);
        break;
      case 'priority':
        if (contentId != null) onDownloadPriority?.call(contentId);
        break;
      case 'open':
        if (contentId != null && contentId.isNotEmpty) {
          onDownloadOpen?.call(contentId);
        } else {
          onViewQueue?.call();
        }
        break;
      case 'view_queue':
        onViewQueue?.call();
        break;
      case 'pause_all':
        onPauseAll?.call(token);
        break;
      case 'cancel_all':
        onCancelAll?.call(token);
        break;
      case 'resume_all':
        onResumeAll?.call(token);
        break;
      case 'cancel_pdf':
        onCancelPdf?.call();
        break;
      default:
        // Unknown actions never own the token: release the claim so a
        // future drain can still see the entry.
        if (hasToken) _inflightTokens.remove(token);
        break;
    }
    // NOTE: no acknowledgement here. Dispatch only queues the bloc event;
    // the bloc resolves the token after the work completes (see
    // [acknowledgeBulkAction]/[releaseBulkActionToken]). Acking at dispatch
    // would delete the durable intent before WorkManager calls and DB writes
    // run, losing the action on a kill in between.
  }

  /// Pulls cold-process bulk intents natively queued while the MethodChannel
  /// was absent, claiming each unseen token for the boot replay. Tokens
  /// already owned by a live leg are excluded so the two legs never apply
  /// the same intent concurrently; the live owner resolves them. Entries
  /// stay queued until [acknowledgeBulkAction], so a crash between drain and
  /// apply loses nothing. Empty off-Android.
  Future<List<Map<String, dynamic>>> drainPendingBulkActions() async {
    try {
      final result = await _channel.invokeMethod('drainPendingBulkActions');
      if (result is! List) return const [];
      final fresh = <Map<String, dynamic>>[];
      for (final m in result.whereType<Map>()) {
        final intent = Map<String, dynamic>.from(m);
        final intentToken = intent['token']?.toString() ?? '';
        if (intentToken.isEmpty || !_inflightTokens.add(intentToken)) {
          continue;
        }
        fresh.add(intent);
      }
      return fresh;
    } catch (_) {
      return const [];
    }
  }

  /// Confirms [token] was fully applied (bulk work + all DB writes) so
  /// native can drop its durable entry. Also releases the in-flight claim.
  /// Never throws: dispatch must survive a missing plugin.
  Future<void> acknowledgeBulkAction(String token) async {
    _inflightTokens.remove(token);
    try {
      await _channel.invokeMethod<void>('ackBulkAction', <String, dynamic>{
        'token': token,
      });
    } catch (_) {
      // Best-effort: the entry stays queued and replays as a no-op.
    }
  }

  /// Releases an in-flight claim WITHOUT removing the durable entry, for
  /// events dropped without applying (e.g. bloc not loaded). The intent
  /// stays queued and is replayed by a later drain.
  void releaseBulkActionToken(String token) {
    _inflightTokens.remove(token);
  }

  bool _isImmediateProgress(int? progress, {String? status}) {
    if (progress != null && progress >= 100) return true;
    final normalized = status?.toLowerCase();
    return normalized == 'completed' ||
        normalized == 'finished' ||
        normalized == 'done' ||
        normalized == 'failed' ||
        normalized == 'cancelled' ||
        normalized == 'canceled';
  }

  Future<void> _throttledInvoke(
    String method,
    Map<String, dynamic> payload, {
    required bool immediate,
  }) async {
    final key = '$method:${payload['notificationId']}';
    final now = DateTime.now();
    _pruneStaleLastUpdateTimes(now);
    if (immediate) {
      _debounceTimers.remove(key)?.cancel();
      _lastUpdateTimes[key] = DateTime.now();
      await _channel.invokeMethod<void>(method, payload);
      return;
    }

    final last = _lastUpdateTimes[key];
    if (last == null || now.difference(last) >= _debounceWindow) {
      _debounceTimers.remove(key)?.cancel();
      _lastUpdateTimes[key] = now;
      await _channel.invokeMethod<void>(method, payload);
      return;
    }

    final remaining = _debounceWindow - now.difference(last);
    _debounceTimers.remove(key)?.cancel();
    _debounceTimers[key] = Timer(remaining, () {
      _lastUpdateTimes[key] = DateTime.now();
      _debounceTimers.remove(key);
      unawaited(_channel.invokeMethod<void>(method, payload));
    });
  }

  Future<void> updateSingleDownload({
    required int notificationId,
    required String title,
    required int progress,
    String? contentId,
    int? pagesPacked,
    int? totalPages,
    double? mbDownloaded,
    double? totalMb,
    int? etaSeconds,
    String? speechText,
    String? status,
    String? activityText,
  }) async {
    final metaParts = <String>[];
    if (pagesPacked != null && totalPages != null) {
      metaParts.add('$pagesPacked/$totalPages Pages ($progress%)');
    } else {
      metaParts.add('$progress%');
    }
    // In-flight image activity (e.g. `Page 20 · 62%`): advisory only, the
    // completed page count above stays the source of truth.
    if (activityText != null && activityText.isNotEmpty) {
      metaParts.add(activityText);
    }
    if (mbDownloaded != null && totalMb != null) {
      metaParts.add(
        '${mbDownloaded.toStringAsFixed(1)} / ${totalMb.toStringAsFixed(1)} MB',
      );
    }
    if (etaSeconds != null && etaSeconds > 0) {
      metaParts.add('~${etaSeconds}s left');
    }
    final metaStr = metaParts.join(' • ');

    final speech =
        speechText ??
        (progress >= 100
            ? 'Kuron: Delivery complete! All packed~'
            : (status == 'paused'
                  ? 'Kuron: Napping right now... zzz'
                  : 'Kuron: $progress% packed! Almost ready~'));

    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'title': title,
      'progress': progress,
      'contentId': contentId,
      'speech': speech,
      'speechText': speech,
      'meta': metaStr,
      'pagesPacked': pagesPacked,
      'totalPages': totalPages,
      'mbDownloaded': mbDownloaded,
      'totalMb': totalMb,
      'etaSeconds': etaSeconds,
      'status': status,
    };
    await _throttledInvoke(
      'updateSingleDownload',
      payload,
      immediate: _isImmediateProgress(progress, status: status),
    );
  }

  Future<void> updateBatchDownload({
    required int notificationId,
    required String activeTitle,
    required int activeProgress,
    int? totalChapters,
    int? queuePages,
    int? queueTotalPages,
    double? queueMb,
    double? queueTotalMb,
    int? etaSeconds,
    String? speechText,
    String? upNextText,
    String? status,
    String? pauseActionLabel,
  }) async {
    final metaParts = <String>[];
    if (queuePages != null && queueTotalPages != null) {
      metaParts.add('Queue: $queuePages/$queueTotalPages pgs');
    }
    if (queueMb != null && queueTotalMb != null) {
      metaParts.add(
        '${queueMb.toStringAsFixed(1)}/${queueTotalMb.toStringAsFixed(1)} MB',
      );
    }
    if (etaSeconds != null && etaSeconds > 0) {
      metaParts.add('~${etaSeconds}s left');
    }
    final metaStr = metaParts.isNotEmpty
        ? metaParts.join(' • ')
        : 'Queue: $activeProgress% in progress';

    final speech =
        speechText ??
        (totalChapters != null && totalChapters > 1
            ? 'Kuron: $totalChapters chapters loaded! Packing away~'
            : 'Kuron: Packing the whole queue~');

    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'activeTitle': activeTitle,
      'title': activeTitle,
      'progress': activeProgress,
      'activeProgress': activeProgress,
      'speech': speech,
      'speechText': speech,
      'meta': metaStr,
      'totalChapters': totalChapters,
      'upNext': upNextText ?? '',
      'upNextText': upNextText ?? '',
      'queuePages': queuePages,
      'queueTotalPages': queueTotalPages,
      'queueMb': queueMb,
      'queueTotalMb': queueTotalMb,
      'etaSeconds': etaSeconds,
      'status': ?status,
      'pauseActionLabel': ?pauseActionLabel,
    };
    await _throttledInvoke(
      'updateBatchDownload',
      payload,
      immediate: activeProgress >= 100,
    );
  }

  Future<void> showDownloadCompleted({
    required int notificationId,
    required String title,
    String? contentId,
    String? speechText,
    String? metaText,
    String? actionType,
    String? actionLabel,
  }) async {
    _cancelPendingFor(notificationId);
    final speech =
        speechText ?? '🐾 Kuron: Delivery arrived! Ready to read~ 🎉';
    final meta =
        metaText ?? 'All pages packed! • 100% Complete • Ready offline';
    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'title': title,
      'contentId': contentId,
      'speech': speech,
      'meta': meta,
      'actionType': ?actionType,
      'actionLabel': ?actionLabel,
    };
    await _channel.invokeMethod<void>('showCompleteNotification', payload);
  }

  Future<void> cancel(int id) async {
    _cancelPendingFor(id);
    await _channel.invokeMethod<void>('cancel', <String, dynamic>{'id': id});
  }

  /// PDF conversion progress (500ms IPC debounce, immediate at 100%).
  ///
  /// Renders in PDF mode on the single-download RemoteViews layouts —
  /// Nap is hidden, Cancel aborts the conversion, Open PDF reads it.
  Future<void> showPdfProgress({
    required int notificationId,
    required String title,
    required int progress,
    String? contentId,
    int? pagesRendered,
    int? totalPages,
    String? speechText,
    String? metaSuffix,
  }) async {
    final metaParts = <String>[];
    if (pagesRendered != null && totalPages != null) {
      metaParts.add('Merangkai halaman $pagesRendered/$totalPages');
    }
    metaParts.add('$progress%');
    if (metaSuffix != null && metaSuffix.isNotEmpty) {
      metaParts.add(metaSuffix);
    }
    final metaStr = metaParts.join(' • ');
    final speech = speechText ?? '🐾 Kuron: Merangkai halaman jadi PDF...';
    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'title': title,
      'progress': progress,
      'contentId': contentId,
      'speech': speech,
      'speechText': speech,
      'meta': metaStr,
      'pagesRendered': pagesRendered,
      'totalPages': totalPages,
      'status': 'converting',
    };
    await _throttledInvoke(
      'updatePdfDownload',
      payload,
      immediate: _isImmediateProgress(progress),
    );
  }

  /// PDF conversion finished — terminal card with Open PDF / Close.
  Future<void> showPdfCompleted({
    required int notificationId,
    required String title,
    String? contentId,
    String? speechText,
    String? metaText,
  }) async {
    _cancelPendingFor(notificationId);
    final speech = speechText ?? '🐾 Kuron: PDF siap dibaca! Rapi & bersih ✨';
    final meta = metaText ?? 'PDF Created Successfully • Tap to open';
    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'title': title,
      'contentId': contentId,
      'speech': speech,
      'meta': meta,
    };
    await _channel.invokeMethod<void>('showPdfCompleted', payload);
  }

  /// PDF conversion cancelled by the user — terminal card, Close only.
  Future<void> showPdfCancelled({
    required int notificationId,
    String? title,
    String? contentId,
    String? speechText,
    String? metaText,
  }) async {
    _cancelPendingFor(notificationId);
    final speech = speechText ?? '⚠️ PDF Cancelled';
    final meta = metaText ?? 'Conversion cancelled • Nothing saved';
    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'title': title ?? 'PDF Cancelled',
      'contentId': contentId,
      'speech': speech,
      'meta': meta,
    };
    await _channel.invokeMethod<void>('showPdfCancelled', payload);
  }

  // ─── Generic Kuron task notifications ───
  // Shared by sync, ZIP extraction, file verification, backup/restore and AI
  // model download. IPC is debounced like download progress and flushed
  // immediately at 100% (or while indeterminate with no progress yet).

  Future<void> showTaskProgress({
    required int notificationId,
    required String title,
    required String speechText,
    required String metaText,
    int progress = 0,
    int max = 100,
    bool indeterminate = false,
    bool ongoing = true,
  }) async {
    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'title': title,
      'speech': speechText,
      'meta': metaText,
      'progress': progress,
      'max': max,
      'indeterminate': indeterminate,
      'ongoing': ongoing,
    };
    await _throttledInvoke(
      'showTaskProgress',
      payload,
      immediate:
          _isImmediateProgress(progress) || (indeterminate && progress == 0),
    );
  }

  Future<void> showTaskCompleted({
    required int notificationId,
    required String title,
    required String speechText,
    required String metaText,
  }) async {
    _cancelPendingFor(notificationId);
    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'title': title,
      'speech': speechText,
      'meta': metaText,
    };
    await _channel.invokeMethod<void>('showTaskCompleted', payload);
  }

  Future<void> showTaskError({
    required int notificationId,
    required String title,
    required String speechText,
    required String metaText,
  }) async {
    _cancelPendingFor(notificationId);
    final payload = <String, dynamic>{
      'notificationId': notificationId,
      'title': title,
      'speech': speechText,
      'meta': metaText,
    };
    await _channel.invokeMethod<void>('showTaskError', payload);
  }
}
