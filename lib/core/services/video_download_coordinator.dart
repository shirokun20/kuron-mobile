import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;

import '../../domain/entities/download_status.dart';
import '../../domain/entities/user_preferences.dart';
import '../../domain/repositories/user_data_repository.dart';
import '../di/service_locator.dart';
import '../utils/native_theme_helper.dart';
import '../utils/storage_settings.dart';
import 'notification_service.dart';
import 'preferences_service.dart';

class VideoDownloadMetadata {
  const VideoDownloadMetadata({
    this.sourceId,
    this.contentId,
    this.episodeId,
    this.title,
    this.coverUrl,
    this.url,
  });

  final String? sourceId;
  final String? contentId;
  final String? episodeId;
  final String? title;
  final String? coverUrl;
  final String? url;
}

class VideoDownloadUpdate {
  const VideoDownloadUpdate({
    required this.status,
    this.progress,
    this.bytesDownloaded = 0,
    this.totalBytes = -1,
    this.localUri,
    this.errorCode,
    this.reason = 0,
  });

  final String status;
  final double? progress;
  final int bytesDownloaded;
  final int totalBytes;
  final String? localUri;
  final String? errorCode;
  final int reason;
}

/// Adaptive delay between native download-status polls.
///
/// Starts at [base] (500ms by default), doubles on every unchanged poll up
/// to [maxDelay] (5s by default), and resets to [base] immediately when the
/// caller reports a progress/status change. Pure value logic — the caller
/// owns the timer and the overall tick/timeout budget.
class AdaptivePollBackoff {
  AdaptivePollBackoff({
    this.base = const Duration(milliseconds: 500),
    this.maxDelay = const Duration(seconds: 5),
  }) : _current = base <= maxDelay ? base : maxDelay;

  final Duration base;
  final Duration maxDelay;
  Duration _current;

  Duration get current => _current;

  /// Returns the delay to wait before the next poll, then updates state:
  /// a changed poll resets to [base] and returns it immediately (no
  /// lingering slow wait); an unchanged poll returns the current delay
  /// and backs off (x2, capped) for the following one.
  Duration advance({required bool changed}) {
    final floor = base <= maxDelay ? base : maxDelay;
    if (changed) {
      _current = floor;
      return _current;
    }
    final delay = _current;
    final doubled = _current * 2;
    _current = doubled <= maxDelay ? doubled : maxDelay;
    return delay;
  }

  void reset() => _current = base <= maxDelay ? base : maxDelay;
}

/// Lifecycle-independent coordinator for progressive MP4 and HLS video saves.
///
/// Continues polling native download status even if the initiating widget
/// unmounts, persists completed entries to SQLite `downloads`, triggers
/// `DownloadRefreshEvent`, and owns progressive MP4 completion notifications.
class VideoDownloadCoordinator {
  VideoDownloadCoordinator({
    this._native,
    this._userDataRepository,
    this._notificationService,
    Future<String?> Function()? getCustomRootPath,
    this._onDownloadRecorded,
    this._pollInterval = const Duration(milliseconds: 500),
    Logger? logger,
    this._maxPollTicks = _defaultMaxPollTicks,
    Duration? statusTimeout,
  }) : _statusTimeout = statusTimeout ?? _defaultStatusTimeout(_pollInterval),
       _getCustomRootPath =
           getCustomRootPath ?? StorageSettings.getCustomRootPath,
       _logger = logger ?? Logger();

  static const String videoOpenPrefix = 'video_open|';
  static const int _defaultMaxPollTicks = 7200;

  /// Consecutive status-read timeouts tolerated before a download is
  /// declared timed out. A single transient timeout never abandons an
  /// otherwise active download.
  static const int _maxConsecutiveStatusTimeouts = 3;

  /// Default bound for one native status round-trip: 10x the poll interval,
  /// floored at 2s so legitimately slow providers still answer. An explicit
  /// constructor value always wins.
  static Duration _defaultStatusTimeout(Duration pollInterval) {
    final scaled = pollInterval * 10;
    return scaled < const Duration(seconds: 2)
        ? const Duration(seconds: 2)
        : scaled;
  }

  final KuronNative? _native;
  final UserDataRepository? _userDataRepository;
  final NotificationService? _notificationService;
  final Future<String?> Function() _getCustomRootPath;
  final void Function()? _onDownloadRecorded;
  final Duration _pollInterval;
  final Logger _logger;
  final int _maxPollTicks;
  final Duration _statusTimeout;

  KuronNative get _platform => _native ?? KuronNative.instance;

  final Map<String, StreamController<VideoDownloadUpdate>> _controllers = {};
  final Set<String> _activeIds = {};

  static String buildVideoOpenPayload(String localUri, String title) {
    final safeTitle = title.replaceAll('|', ' ').trim();
    return '$videoOpenPrefix$localUri|${safeTitle.isEmpty ? 'Video' : safeTitle}';
  }

  static ({String uri, String title})? parseVideoOpenPayload(String? payload) {
    if (payload == null || !payload.startsWith(videoOpenPrefix)) return null;
    final rest = payload.substring(videoOpenPrefix.length);
    final sep = rest.indexOf('|');
    if (sep < 0) {
      final uri = rest.trim();
      if (uri.isEmpty) return null;
      return (uri: uri, title: 'Video');
    }
    final uri = rest.substring(0, sep).trim();
    if (uri.isEmpty) return null;
    final title = rest.substring(sep + 1).trim();
    return (uri: uri, title: title.isEmpty ? 'Video' : title);
  }

  static String buildVideoRowId({
    String? sourceId,
    String? contentId,
    String? episodeId,
    required String fileName,
    int? timestampMicros,
  }) {
    String clean(String? raw, String fallback) {
      final normalized = (raw ?? '')
          .trim()
          .replaceAll(RegExp(r'[^a-zA-Z0-9_-]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      if (normalized.isEmpty) return fallback;
      return normalized.length > 48 ? normalized.substring(0, 48) : normalized;
    }

    final src = clean(sourceId, 'video');
    final key = clean(episodeId ?? contentId ?? fileName, 'item');
    final stamp = timestampMicros ?? DateTime.now().microsecondsSinceEpoch;
    return 'video_${src}_${key}_$stamp';
  }

  Stream<VideoDownloadUpdate> watch(String downloadId) {
    final controller = _controllers.putIfAbsent(
      downloadId,
      () => StreamController<VideoDownloadUpdate>.broadcast(),
    );
    return controller.stream;
  }

  Future<String?> startProgressive({
    required String url,
    required String fileName,
    required String displayTitle,
    required String mimeType,
    String? referer,
    VideoDownloadMetadata? metadata,
    NotificationService? fallbackNotificationService,
  }) async {
    final customRoot = await _getCustomRootPath();
    final outputDir = (customRoot == null || customRoot.trim().isEmpty)
        ? null
        : customRoot.trim();
    final downloadId = await _platform.startDownload(
      url: url,
      fileName: fileName,
      destinationDir: 'Kuron',
      outputDir: outputDir,
      title: displayTitle,
      mimeType: mimeType,
      referer: referer,
      sourceId: metadata?.sourceId,
      contentId: metadata?.contentId ?? metadata?.episodeId,
    );
    if (downloadId == null || downloadId.isEmpty) {
      return null;
    }
    trackProgressive(
      downloadId: downloadId,
      fileName: fileName,
      displayTitle: displayTitle,
      metadata: metadata,
      fallbackNotificationService: fallbackNotificationService,
    );
    return downloadId;
  }

  void trackProgressive({
    required String downloadId,
    required String fileName,
    required String displayTitle,
    VideoDownloadMetadata? metadata,
    NotificationService? fallbackNotificationService,
  }) {
    if (!_activeIds.add(downloadId)) return;
    final startTime = DateTime.now();
    unawaited(
      _pollProgressive(
        downloadId: downloadId,
        fileName: fileName,
        displayTitle: displayTitle,
        metadata: metadata,
        startTime: startTime,
        notifService: _notificationService ?? fallbackNotificationService,
      ),
    );
  }

  void trackHls({
    required String downloadId,
    required String fileName,
    required String displayTitle,
    VideoDownloadMetadata? metadata,
  }) {
    if (!_activeIds.add(downloadId)) return;
    final startTime = DateTime.now();
    unawaited(
      _pollHls(
        downloadId: downloadId,
        fileName: fileName,
        displayTitle: displayTitle,
        metadata: metadata,
        startTime: startTime,
      ),
    );
  }

  Future<void> _pollProgressive({
    required String downloadId,
    required String fileName,
    required String displayTitle,
    required DateTime startTime,
    VideoDownloadMetadata? metadata,
    NotificationService? notifService,
  }) async {
    final notifId = 'video_$downloadId';
    try {
      await notifService?.showDownloadStarted(
        contentId: notifId,
        title: displayTitle,
      );

      var lastNotifiedPct = -1;
      var lastNotifiedMb = -1;
      var consecutiveTimeouts = 0;
      final backoff = AdaptivePollBackoff(
        base: _pollInterval,
        maxDelay: _pollInterval >= const Duration(seconds: 5)
            ? _pollInterval
            : const Duration(seconds: 5),
      );
      var nextDelay = backoff.current;
      String? lastSignature;
      // Overall budget preserved from the fixed-rate era: tick count alone
      // must not stretch a stuck download from ~1h to ~10h at max backoff.
      final deadline = startTime.add(
        Duration(milliseconds: _pollInterval.inMilliseconds * _maxPollTicks),
      );

      for (
        var tick = 0;
        tick < _maxPollTicks && DateTime.now().isBefore(deadline);
        tick++
      ) {
        await Future<void>.delayed(nextDelay);
        Map<String, dynamic>? info;
        try {
          info = await _platform
              .getDownloadStatus(downloadId)
              .timeout(_statusTimeout);
        } on TimeoutException {
          consecutiveTimeouts++;
          if (consecutiveTimeouts >= _maxConsecutiveStatusTimeouts) {
            rethrow;
          }
          _logger.w(
            'VideoDownloadCoordinator: transient status timeout '
            'x$consecutiveTimeouts for $downloadId',
          );
          nextDelay = backoff.advance(changed: false);
          continue;
        }
        consecutiveTimeouts = 0;
        if (info == null) {
          _emitUpdate(
            downloadId,
            const VideoDownloadUpdate(status: 'failed', reason: 1),
          );
          // Native entry vanished: drop the orphaned ONGOING progress card.
          await notifService?.cancelDownloadNotification(notifId);
          return;
        }

        final update = _parseUpdate(info);
        _emitUpdate(downloadId, update);
        nextDelay = backoff.advance(
          changed: _pollSignature(update) != lastSignature,
        );
        lastSignature = _pollSignature(update);

        if (update.status == 'successful') {
          final localUri = update.localUri;
          if (localUri != null && localUri.isNotEmpty) {
            await _recordCompletedDownload(
              fileName: fileName,
              displayTitle: displayTitle,
              localUri: localUri,
              fileSize: update.bytesDownloaded,
              startTime: startTime,
              metadata: metadata,
            );
            // Completion posts under a different notification ID
            // (video_open payload), so cancel the ONGOING progress card
            // first — otherwise both linger as duplicates.
            await notifService?.cancelDownloadNotification(notifId);
            await notifService?.showDownloadCompleted(
              contentId: buildVideoOpenPayload(localUri, displayTitle),
              title: displayTitle,
              downloadPath: localUri,
              isVideo: true,
            );
          } else {
            await notifService?.showDownloadCompleted(
              contentId: notifId,
              title: displayTitle,
              downloadPath: 'Download/Kuron/$fileName',
              isVideo: true,
            );
          }
          return;
        }

        if (update.status == 'failed') {
          final errorMsg = (update.reason >= 400 && update.reason < 600)
              ? 'Download failed (HTTP ${update.reason})'
              : update.reason > 0
              ? 'Download failed (${update.reason})'
              : 'Download failed';
          await notifService?.showDownloadError(
            contentId: notifId,
            title: displayTitle,
            error: errorMsg,
          );
          return;
        }

        if (update.status == 'running' ||
            update.status == 'pending' ||
            update.status == 'paused') {
          if (update.progress != null) {
            final pct = (update.progress! * 100).round().clamp(0, 100);
            if (lastNotifiedPct < 0 || pct - lastNotifiedPct >= 5) {
              lastNotifiedPct = pct;
              await notifService?.updateDownloadProgress(
                contentId: notifId,
                progress: pct,
                title: displayTitle,
              );
            }
          } else if (update.bytesDownloaded > 0) {
            // Total still unknown: report honest MB text instead of
            // re-posting a fake 0% progress bar.
            final mb = update.bytesDownloaded / (1024 * 1024);
            final mbInt = mb.floor();
            if (mbInt > lastNotifiedMb &&
                (mbInt % 2 == 0 || lastNotifiedMb < 0)) {
              lastNotifiedMb = mbInt;
              await notifService?.updateDownloadProgress(
                contentId: notifId,
                progress: lastNotifiedPct >= 0 ? lastNotifiedPct : 0,
                title: displayTitle,
                mbDownloaded: mb,
                activityText: '${mb.toStringAsFixed(1)} MB downloaded',
              );
            }
          }
        }
      }
      // Poll budget exhausted without a terminal state: drop the orphaned
      // ONGOING progress card instead of leaving it stuck.
      _emitUpdate(
        downloadId,
        const VideoDownloadUpdate(status: 'failed', reason: 1),
      );
      await notifService?.cancelDownloadNotification(notifId);
    } catch (e) {
      _logger.w('VideoDownloadCoordinator progressive poll error: $e');
      _emitUpdate(
        downloadId,
        const VideoDownloadUpdate(status: 'failed', reason: 1),
      );
      await notifService?.cancelDownloadNotification(notifId);
    } finally {
      _closeController(downloadId);
    }
  }

  static String _pollSignature(VideoDownloadUpdate update) =>
      '${update.status}|${update.bytesDownloaded}|${update.totalBytes}|'
      '${update.localUri}|${update.reason}|${update.errorCode}';

  Future<void> _pollHls({
    required String downloadId,
    required String fileName,
    required String displayTitle,
    required DateTime startTime,
    VideoDownloadMetadata? metadata,
  }) async {
    try {
      final backoff = AdaptivePollBackoff(
        base: _pollInterval,
        maxDelay: _pollInterval >= const Duration(seconds: 5)
            ? _pollInterval
            : const Duration(seconds: 5),
      );
      String? lastSignature;
      var consecutiveTimeouts = 0;
      final deadline = startTime.add(
        Duration(milliseconds: _pollInterval.inMilliseconds * _maxPollTicks),
      );
      for (var tick = 0; tick < _maxPollTicks; tick++) {
        Map<String, dynamic>? info;
        try {
          info = await _platform
              .getDownloadStatus(downloadId)
              .timeout(_statusTimeout);
        } on TimeoutException {
          consecutiveTimeouts++;
          // Deadline first: if expiry already passed while this read was
          // in flight, fail immediately — zero extra sleeps or reads.
          final expired = !DateTime.now().isBefore(deadline);
          if (expired || consecutiveTimeouts >= _maxConsecutiveStatusTimeouts) {
            _emitUpdate(
              downloadId,
              const VideoDownloadUpdate(
                status: 'failed',
                errorCode: 'HLS_TIMEOUT',
              ),
            );
            return;
          }
          _logger.w(
            'VideoDownloadCoordinator: transient HLS status timeout '
            'x$consecutiveTimeouts for $downloadId',
          );
          await Future<void>.delayed(backoff.advance(changed: false));
          // The retry sleep itself may have crossed expiry: surface it
          // now instead of starting an ordinary retry read.
          if (!DateTime.now().isBefore(deadline)) {
            _emitUpdate(
              downloadId,
              const VideoDownloadUpdate(
                status: 'failed',
                errorCode: 'HLS_TIMEOUT',
              ),
            );
            return;
          }
          continue;
        }
        consecutiveTimeouts = 0;
        if (info == null) {
          _emitUpdate(
            downloadId,
            const VideoDownloadUpdate(
              status: 'failed',
              errorCode: 'HLS_FAILED',
            ),
          );
          return;
        }
        final update = _parseUpdate(info);
        _emitUpdate(downloadId, update);
        final changed = _pollSignature(update) != lastSignature;
        lastSignature = _pollSignature(update);

        if (update.status == 'successful') {
          final localUri = update.localUri;
          if (localUri != null && localUri.isNotEmpty) {
            await _recordCompletedDownload(
              fileName: fileName,
              displayTitle: displayTitle,
              localUri: localUri,
              fileSize: update.bytesDownloaded,
              startTime: startTime,
              metadata: metadata,
            );
          }
          return;
        }
        if (update.status != 'running' && update.status != 'pending') {
          return;
        }
        await Future<void>.delayed(backoff.advance(changed: changed));
        if (DateTime.now().isBefore(deadline)) continue;
        // The sleep crossed expiry: perform ONE final bounded status read
        // instead of silently skipping the last check — the download may
        // have completed while we slept.
        Map<String, dynamic>? finalInfo;
        try {
          finalInfo = await _platform
              .getDownloadStatus(downloadId)
              .timeout(_statusTimeout);
        } on TimeoutException {
          _emitUpdate(
            downloadId,
            const VideoDownloadUpdate(
              status: 'failed',
              errorCode: 'HLS_TIMEOUT',
            ),
          );
          return;
        }
        if (finalInfo == null) {
          _emitUpdate(
            downloadId,
            const VideoDownloadUpdate(
              status: 'failed',
              errorCode: 'HLS_FAILED',
            ),
          );
          return;
        }
        final finalUpdate = _parseUpdate(finalInfo);
        _emitUpdate(downloadId, finalUpdate);
        if (finalUpdate.status == 'successful') {
          final localUri = finalUpdate.localUri;
          if (localUri != null && localUri.isNotEmpty) {
            await _recordCompletedDownload(
              fileName: fileName,
              displayTitle: displayTitle,
              localUri: localUri,
              fileSize: finalUpdate.bytesDownloaded,
              startTime: startTime,
              metadata: metadata,
            );
          }
          return;
        }
        if (finalUpdate.status != 'running' &&
            finalUpdate.status != 'pending') {
          return;
        }
        break;
      }
      // Poll budget/deadline exhausted without a terminal state: surface
      // the expiry explicitly instead of closing the stream silently.
      _logger.w('VideoDownloadCoordinator HLS poll exhausted for $downloadId');
      _emitUpdate(
        downloadId,
        const VideoDownloadUpdate(status: 'failed', errorCode: 'HLS_TIMEOUT'),
      );
    } catch (e) {
      _logger.w('VideoDownloadCoordinator HLS poll error: $e');
      _emitUpdate(
        downloadId,
        const VideoDownloadUpdate(status: 'failed', errorCode: 'HLS_FAILED'),
      );
    } finally {
      _closeController(downloadId);
    }
  }

  VideoDownloadUpdate _parseUpdate(Map<String, dynamic> info) {
    final status = info['status'] as String? ?? 'unknown';
    final bytes = (info['bytesDownloaded'] as num?)?.toInt() ?? 0;
    final total = (info['totalBytes'] as num?)?.toInt() ?? -1;
    final progress = total > 0 ? (bytes / total).clamp(0.0, 1.0) : null;
    final localUri = (info['localUri'] as String?)?.trim();
    final errorCode = info['errorCode'] as String?;
    final reason = (info['reason'] as num?)?.toInt() ?? 0;
    return VideoDownloadUpdate(
      status: status,
      progress: progress,
      bytesDownloaded: bytes,
      totalBytes: total,
      localUri: localUri,
      errorCode: errorCode,
      reason: reason,
    );
  }

  Future<void> _recordCompletedDownload({
    required String fileName,
    required String displayTitle,
    required String localUri,
    required int fileSize,
    required DateTime startTime,
    VideoDownloadMetadata? metadata,
  }) async {
    final repo = _userDataRepository;
    if (repo == null) return;
    // P0: never record empty/invalid completions (0-byte or negative sizes
    // are truncated/failed transfers the native floor rejected or missed).
    if (fileSize <= 0) {
      _logger.w(
        'VideoDownloadCoordinator ignoring empty completion: '
        'file=$fileName size=$fileSize uri=$localUri',
      );
      return;
    }
    final rowId = buildVideoRowId(
      sourceId: metadata?.sourceId,
      contentId: metadata?.contentId,
      episodeId: metadata?.episodeId,
      fileName: fileName,
    );
    final status = DownloadStatus(
      contentId: rowId,
      sourceId: (metadata?.sourceId?.trim().isNotEmpty ?? false)
          ? metadata!.sourceId!.trim()
          : 'video',
      title: displayTitle,
      coverUrl: metadata?.coverUrl,
      state: DownloadState.completed,
      downloadedPages: 0,
      totalPages: 0,
      downloadPath: localUri,
      fileSize: fileSize,
      startTime: startTime,
      endTime: DateTime.now(),
    );
    await repo.saveDownloadStatus(status);
    await _writeVideoMetadataSidecar(
      localUri: localUri,
      displayTitle: displayTitle,
      fileName: fileName,
      fileSize: fileSize,
      metadata: metadata,
      endTime: status.endTime ?? DateTime.now(),
    );
    _onDownloadRecorded?.call();
  }

  /// Writes `metadata.json` next to a structured video download so offline
  /// resync can rediscover it (mirrors the manga sidecar schema subset plus
  /// `media_kind: video`). Only applies to filesystem (`file://`) URIs whose
  /// parent dir is the structured `video/` leaf — legacy flat files and
  /// MediaStore `content://` rows are left untouched. Best-effort: any I/O
  /// failure is logged, never thrown.
  Future<void> _writeVideoMetadataSidecar({
    required String localUri,
    required String displayTitle,
    required String fileName,
    required int fileSize,
    required VideoDownloadMetadata? metadata,
    required DateTime endTime,
  }) async {
    try {
      final uri = Uri.tryParse(localUri.trim());
      if (uri == null || uri.scheme != 'file') return;
      final videoDir = File.fromUri(uri).parent;
      if (p.basename(videoDir.path) != 'video') return;
      final contentDir = videoDir.parent;
      final sidecar = File(p.join(contentDir.path, 'metadata.json'));
      final doc = <String, dynamic>{
        'schemaVersion': '2.1',
        'source': (metadata?.sourceId?.trim().isNotEmpty ?? false)
            ? metadata!.sourceId!.trim()
            : 'video',
        'content_id': (metadata?.contentId?.trim().isNotEmpty ?? false)
            ? metadata!.contentId!.trim()
            : (metadata?.episodeId?.trim().isNotEmpty ?? false)
            ? metadata!.episodeId!.trim()
            : fileName,
        'title': displayTitle,
        'url': metadata?.url ?? '',
        'download_date': endTime.toIso8601String(),
        'cover_url': metadata?.coverUrl ?? '',
        'files': [fileName],
        'media_kind': 'video',
        'local_uri': localUri,
        'file_name': fileName,
        'file_size': fileSize,
      };
      await sidecar.writeAsString(
        const JsonEncoder.withIndent('  ').convert(doc),
      );
    } catch (e) {
      _logger.w('VideoDownloadCoordinator sidecar write failed: $e');
    }
  }

  void _emitUpdate(String downloadId, VideoDownloadUpdate update) {
    final controller = _controllers[downloadId];
    if (controller != null && !controller.isClosed) {
      controller.add(update);
    }
  }

  void _closeController(String downloadId) {
    _activeIds.remove(downloadId);
    final controller = _controllers.remove(downloadId);
    if (controller != null && !controller.isClosed) {
      unawaited(controller.close());
    }
  }
}

const Set<String> _videoFileExtensions = {
  '.mp4',
  '.webm',
  '.mov',
  '.m4v',
  '.mkv',
};

/// Returns true if [download] represents a saved video entry rather than
/// an image gallery.
bool isVideoDownloadEntry(DownloadStatus download) {
  if (download.contentId.startsWith('video_')) return true;
  final rawPath = download.downloadPath?.trim() ?? '';
  if (rawPath.isEmpty) return false;
  final lower = rawPath.toLowerCase();
  if (lower.startsWith('content://')) return true;
  final cleanPath = lower.split('?').first.split('#').first;
  return _videoFileExtensions.any(cleanPath.endsWith);
}

/// Checks if a local `file://` or filesystem path exists (always returns true
/// for `content://` URIs since ContentResolver validates them natively).
Future<bool> localVideoUriExists(String uri) async {
  final trimmed = uri.trim();
  if (trimmed.isEmpty) return false;
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('content://')) return true;
  final filePath = lower.startsWith('file://')
      ? Uri.parse(trimmed).toFilePath()
      : trimmed;
  return File(filePath).exists();
}

/// Deletes a local video file or MediaStore `content://` URI.
Future<bool> deleteVideoLocalUri(String uri, {KuronNative? native}) async {
  final trimmed = uri.trim();
  if (trimmed.isEmpty) return false;
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('content://')) {
    return (native ?? KuronNative.instance).deleteContentUri(trimmed);
  }
  final filePath = lower.startsWith('file://')
      ? Uri.parse(trimmed).toFilePath()
      : trimmed;
  final file = File(filePath);
  if (!await file.exists()) return false;
  await file.delete();
  return true;
}

/// Current video orientation mode for local playback, resolved from stored
/// user preferences. Returns `'auto'` when preferences are unavailable
/// (e.g. isolated unit tests without DI) so callers never block playback.
Future<String> activeLocalVideoOrientationMode() async {
  try {
    if (getIt.isRegistered<PreferencesService>()) {
      final prefs = await getIt<PreferencesService>().getUserPreferences();
      return UserPreferences.normalizeVideoOrientationMode(
            prefs.videoOrientationMode,
          ) ??
          'auto';
    }
  } catch (_) {
    // Fall through to the safe default below.
  }
  return 'auto';
}

/// Opens a local video URI (`file://` or `content://`) in [VideoPlayerActivity].
Future<bool> openLocalVideoUri(
  String uri, {
  String? title,
  KuronNative? native,
  String? orientationMode,
  // Active theme colors for native chrome; null reads the active theme.
  Map<String, int>? themeColors,
}) async {
  if (!await localVideoUriExists(uri)) return false;
  final cleanTitle = (title != null && title.trim().isNotEmpty)
      ? title.trim()
      : 'Video';
  await (native ?? KuronNative.instance).openVideoPlaylist(
    themeColors: themeColors ?? NativeThemeHelper.videoPlayerThemeColors,
    orientationMode: orientationMode,
    sources: [
      {
        'id': 'local-video',
        'label': cleanTitle,
        'url': uri.trim(),
        'kind': 'progressive',
      },
    ],
    selectedSourceId: 'local-video',
    title: cleanTitle,
  );
  return true;
}
