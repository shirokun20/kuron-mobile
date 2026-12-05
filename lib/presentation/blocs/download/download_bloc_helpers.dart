part of 'download_bloc.dart';

// ============================================================
// EHentai Constants
// ============================================================

const String _ehentaiSourceId = 'ehentai';
const String _ehentaiPartPrefix = '__ehpart__';
const String _ehentaiChunkPrefix = '__ehchunk__';

// ============================================================
// EHentai Helpers
// ============================================================

bool _isEhentaiSource(String? sourceId) {
  if (sourceId == null || sourceId.isEmpty) return false;
  return sourceId.toLowerCase() == _ehentaiSourceId;
}

bool _hasPaginationConfig(String? sourceId) {
  if (sourceId == null || sourceId.isEmpty) return false;
  final rawConfig = getIt<RemoteConfigService>().getRawConfig(sourceId);
  if (rawConfig == null) return false;
  final scraper = rawConfig['scraper'];
  if (scraper is! Map<String, dynamic>) return false;
  final selectors = scraper['selectors'];
  if (selectors is! Map<String, dynamic>) return false;
  final reader = selectors['reader'];
  if (reader is! Map<String, dynamic>) return false;
  return reader.containsKey('pagination') && reader['pagination'] != null;
}

bool _isEhentaiChunkId(String chapterId) {
  return chapterId.startsWith(_ehentaiChunkPrefix);
}

bool _isEhentaiPartId(String chapterId) {
  return chapterId.startsWith(_ehentaiPartPrefix);
}

bool _isEhentaiVirtualChapterId(String chapterId) {
  return _isEhentaiPartId(chapterId) || _isEhentaiChunkId(chapterId);
}

// ============================================================
// Config Helpers
// ============================================================

String? _extractEndpointPath(dynamic endpoint) {
  if (endpoint is String && endpoint.isNotEmpty) return endpoint;
  if (endpoint is Map) {
    final pathValue = endpoint['path'];
    if (pathValue is String && pathValue.isNotEmpty) return pathValue;
    final urlValue = endpoint['url'];
    if (urlValue is String && urlValue.isNotEmpty) return urlValue;
  }
  return null;
}

// ============================================================
// Cold-Start Bulk Intent Replay
// ============================================================

/// One drained bulk intent plus the DB rows replaying it must write.
/// An empty [updates] still consumes its token: the intent was valid but
/// matched no eligible rows (e.g. Pause All with nothing downloading).
/// Resume replays to `queued` (not straight to `downloading`) so the normal
/// queue gate re-starts workers; Cancel consumes paused rows too, matching
/// the live group Cancel All contract.
class BulkIntentEffect {
  const BulkIntentEffect({required this.token, required this.updates});

  final String token;
  final List<DownloadStatus> updates;
}

/// Replays natively queued bulk intents (Pause All / Cancel All tapped while
/// the MethodChannel was absent) in FIFO tap order against [downloads].
///
/// Rules, mirroring live [DownloadBulkActionEvent] targeting exactly:
/// - `pause_all` touches `downloading` rows; `cancel_all` touches
///   `downloading` + `queued` + `paused` rows; `resume_all` touches `paused`
///   rows. Anything else is never consumed and stays queued for a future
///   drain.
/// - A token replays at most once per call, so fast-path + drain duplicates
///   collapse to a single effect.
/// - Later intents see earlier intents' results, so Pause All then Cancel
///   All leaves rows cancelled (cancel consumes paused rows), identical to
///   live.
/// Pure: no I/O, safe to unit test.
List<BulkIntentEffect> replayBulkIntents({
  required List<DownloadStatus> downloads,
  required List<Map<String, dynamic>> intents,
}) {
  final seenTokens = <String>{};
  final effects = <BulkIntentEffect>[];
  var current = List<DownloadStatus>.from(downloads);

  for (final intent in intents) {
    final token = intent['token']?.toString() ?? '';
    if (token.isEmpty || !seenTokens.add(token)) continue;
    final action = (intent['action']?.toString() ?? '')
        .replaceFirst('id.nhasix.app.ACTION_KURON_', '')
        .toLowerCase();

    late final List<DownloadStatus> targets;
    late final DownloadState newState;
    late final DateTime? endTime;
    switch (action) {
      case 'pause_all':
        targets = current
            .where((d) => d.state == DownloadState.downloading)
            .toList();
        newState = DownloadState.paused;
        endTime = DateTime.now();
      case 'cancel_all':
        targets = current
            .where(
              (d) =>
                  d.state == DownloadState.downloading ||
                  d.state == DownloadState.queued ||
                  d.state == DownloadState.paused,
            )
            .toList();
        newState = DownloadState.cancelled;
        endTime = DateTime.now();
      case 'resume_all':
        targets = current
            .where((d) => d.state == DownloadState.paused)
            .toList();
        newState = DownloadState.queued;
        endTime = null;
      default:
        continue;
    }

    final updates = targets
        .map((d) => d.copyWith(state: newState, endTime: endTime))
        .toList();
    if (updates.isNotEmpty) {
      final byId = {for (final u in updates) u.contentId: u};
      current = [for (final d in current) byId[d.contentId] ?? d];
    }
    effects.add(BulkIntentEffect(token: token, updates: updates));
  }
  return effects;
}

// ============================================================
// Error Type Helper
// ============================================================

DownloadErrorType _determineErrorType(dynamic error) {
  final errorString = error.toString().toLowerCase();

  if (errorString.contains('network') ||
      errorString.contains('connection') ||
      errorString.contains('timeout')) {
    return DownloadErrorType.network;
  } else if (errorString.contains('storage') ||
      errorString.contains('space') ||
      errorString.contains('disk')) {
    return DownloadErrorType.storage;
  } else if (errorString.contains('permission') ||
      errorString.contains('denied')) {
    return DownloadErrorType.permission;
  } else if (errorString.contains('server') || errorString.contains('5')) {
    return DownloadErrorType.server;
  } else if (errorString.contains('parse') || errorString.contains('format')) {
    return DownloadErrorType.parsing;
  } else if (errorString.contains('timeout')) {
    return DownloadErrorType.timeout;
  } else if (errorString.contains('cancel')) {
    return DownloadErrorType.cancelled;
  } else {
    return DownloadErrorType.unknown;
  }
}

// ============================================================
// Image Counting Helper
// ============================================================

Future<int> _countDownloadedImages({
  required String contentId,
  required String? sourceId,
  String? downloadPath,
}) async {
  bool isImageFile(String filePath) {
    final lower = filePath.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.avif') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.bmp');
  }

  Future<int> countFromBasePath(String basePath) async {
    final baseDir = Directory(basePath);
    if (!await baseDir.exists()) return 0;

    final imagesDir = Directory(
      path.join(baseDir.path, AppStorage.imagesSubfolder),
    );
    final targetDir = await imagesDir.exists() ? imagesDir : baseDir;

    final entities = await targetDir.list().toList();
    return entities.whereType<File>().where((f) => isImageFile(f.path)).length;
  }

  if (downloadPath != null && downloadPath.isNotEmpty) {
    final directCount = await countFromBasePath(downloadPath);
    if (directCount > 0) return directCount;
  }

  try {
    final resolvedPaths = await DownloadStorageUtils.getDownloadedImagePaths(
      contentId,
      sourceId: sourceId,
    );
    return resolvedPaths.length;
  } catch (e) {
    return 0;
  }
}
