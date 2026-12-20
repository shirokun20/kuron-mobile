import 'dart:async';

import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../domain/repositories/user_data_repository.dart';
import '../../domain/services/hls_master_playlist_parser.dart';
import '../utils/storage_settings.dart';
import 'video_download_coordinator.dart';

typedef HlsQuality = ({HlsVariant variant, int? estimatedBytes});
typedef HlsDownloadOptions = ({List<HlsQuality> qualities, bool cellular});

extension HlsQualityWarning on HlsQuality {
  bool get isLarge => (estimatedBytes ?? 0) > 1000000000;
}

extension HlsDownloadSelection on HlsDownloadOptions {
  bool get needsQualitySelection => qualities.length > 1;
}

class HlsDownloadRefused implements Exception {
  const HlsDownloadRefused(this.code);

  final String code;
}

class HlsDownloadService {
  const HlsDownloadService({this._native, this._preferences, this.coordinator});

  final KuronNative? _native;
  final UserDataRepository? _preferences;
  final VideoDownloadCoordinator? coordinator;
  KuronNative get _platform => _native ?? KuronNative.instance;

  Future<HlsDownloadOptions> prepare(VideoStreamSource source) async {
    final unmeteredOnly = await _unmeteredOnly();
    final environment = await _environment(await _outputDir(), unmeteredOnly);
    final manifests = <Uri, ({Uri uri, String text})>{};

    Future<({Uri uri, String text})> fetch(Uri uri) async {
      if (manifests[uri] case final existing?) return existing;
      final result = await _platform.fetchHlsPlaylist(
        url: uri.toString(),
        sourceUrl: source.url,
        headers: source.headers,
        referer: source.referer,
        unmeteredOnly: unmeteredOnly,
      );
      final finalUri = Uri.tryParse(result?['url'] as String? ?? '');
      final text = result?['playlist'] as String?;
      if (finalUri == null || !finalUri.hasAuthority || text == null) {
        throw const HlsDownloadRefused('HLS_FAILED');
      }
      final manifest = (uri: finalUri, text: text);
      manifests[uri] = manifest;
      manifests[finalUri] = manifest;
      return manifest;
    }

    const parser = HlsMasterPlaylistParser();
    final origin = await fetch(Uri.parse(source.url));
    final variants = parser.parse(origin.text, origin.uri);
    final qualities = <HlsQuality>[];
    HlsPlaylistException? rejected;
    for (final variant in variants) {
      final media = await fetch(variant.uri);
      try {
        final duration = parser.mediaDuration(media.text);
        final audioUri = variant.audioUri;
        if (audioUri != null) {
          parser.mediaDuration((await fetch(audioUri)).text);
        }
        qualities.add((
          variant: variant,
          estimatedBytes: variant.estimatedBytes(duration),
        ));
      } on HlsPlaylistException catch (error) {
        if (rejected == null || error.encrypted) rejected = error;
      }
    }
    if (qualities.isEmpty) throw rejected ?? const HlsPlaylistException();
    final known = qualities
        .where((quality) => quality.variant.codec != HlsCodecFamily.unknown)
        .toList();
    return (
      qualities: List<HlsQuality>.unmodifiable(
        known.isEmpty ? qualities : known,
      ),
      cellular: environment['cellular'] == true,
    );
  }

  Future<String> start(
    VideoStreamSource source,
    HlsQuality quality, {
    required String fileName,
    required bool allowLargeCellular,
  }) async {
    final preferences = await _preferences?.getUserPreferences();
    final unmeteredOnly = preferences?.wifiOnly ?? false;
    final outputDir = await _outputDir();
    final environment = await _environment(outputDir, unmeteredOnly);
    if (environment['cellular'] == true &&
        quality.isLarge &&
        !allowLargeCellular) {
      throw const HlsDownloadRefused('HLS_CELLULAR_CONFIRMATION');
    }
    final temp = (environment['tempBytes'] as num?)?.toInt() ?? 0;
    final output = (environment['outputBytes'] as num?)?.toInt() ?? 0;
    final bytes = quality.estimatedBytes ?? 0;
    final shared = environment['sharedVolume'] == true;
    if (temp <= 0 ||
        output <= 0 ||
        bytes > temp ~/ 2 ||
        bytes > output ||
        (shared && (bytes > temp ~/ 3 || bytes > output ~/ 3))) {
      throw const HlsDownloadRefused('HLS_SPACE');
    }
    if (environment['legacyStorage'] == true &&
        !(await Permission.storage.request()).isGranted) {
      throw const HlsDownloadRefused('HLS_OUTPUT');
    }
    final id = await _platform.startHlsDownload(
      url: quality.variant.uri.toString(),
      audioUrl: quality.variant.audioUri?.toString(),
      sourceUrl: source.url,
      outputDir: outputDir,
      fileName: fileName,
      referer: source.referer,
      headers: source.headers,
      estimatedBytes: quality.estimatedBytes,
      unmeteredOnly: unmeteredOnly,
      notifyOnTerminal: preferences?.enableNotifications ?? true,
    );
    if (id == null || id.isEmpty) throw const HlsDownloadRefused('HLS_FAILED');
    return id;
  }

  Future<bool> cancel(String id) => _platform.cancelHlsDownload(id);

  Stream<
    ({
      String status,
      double? progress,
      String? errorCode,
      String? localUri,
      int bytesDownloaded,
    })
  >
  updates(
    String id,
    bool Function() observing, {
    // Tick budget: 500ms polls, ~2h ceiling — a stuck native job can never
    // poll forever, even if the observer stays alive.
    int maxTicks = 14400,
    // Per-status stall timeout: no status/bytes movement within this window
    // ends observation (the platform download itself is untouched).
    Duration stallTimeout = const Duration(minutes: 10),
  }) async* {
    var ticks = 0;
    var lastStatus = '';
    var lastBytes = -1;
    var lastAdvance = DateTime.now();
    while (observing()) {
      if (++ticks > maxTicks) return;
      // Per-status call timeout: a hung platform Future must not stall the
      // loop past the tick ceiling or the stall timeout below.
      Map<String, dynamic>? info;
      try {
        info = await _platform
            .getDownloadStatus(id)
            .timeout(const Duration(seconds: 30));
      } on TimeoutException {
        return;
      }
      if (info == null) throw const HlsDownloadRefused('HLS_FAILED');
      final status = info['status'] as String;
      final bytes = (info['bytesDownloaded'] as num?)?.toInt() ?? 0;
      if (status != lastStatus || bytes != lastBytes) {
        lastStatus = status;
        lastBytes = bytes;
        lastAdvance = DateTime.now();
      } else if (DateTime.now().difference(lastAdvance) > stallTimeout) {
        return;
      }
      final total = (info['totalBytes'] as num?) ?? 0;
      final localUri = (info['localUri'] as String?)?.trim();
      yield (
        status: status,
        progress: total > 0 ? (bytes / total).clamp(0.0, 1.0) : null,
        errorCode: info['errorCode'] as String?,
        localUri: localUri,
        bytesDownloaded: bytes,
      );
      if (status != 'running' && status != 'pending') return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  Future<bool> _unmeteredOnly() async =>
      (await _preferences?.getUserPreferences())?.wifiOnly ?? false;

  Future<String?> _outputDir() async {
    final path = await StorageSettings.getCustomRootPath();
    return path == null || path.trim().isEmpty ? null : path;
  }

  Future<Map<String, dynamic>> _environment(
    String? outputDir,
    bool unmeteredOnly,
  ) async {
    final environment = await _platform.getHlsDownloadEnvironment(
      outputDir: outputDir,
    );
    if (environment == null) throw const HlsDownloadRefused('HLS_FAILED');
    if (unmeteredOnly && environment['metered'] == true) {
      throw const HlsDownloadRefused('HLS_METERED');
    }
    return environment;
  }
}
