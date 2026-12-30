import 'package:kuron_generic/kuron_generic.dart' show IwaraRelay;
import 'package:kuron_native/kuron_native.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/repositories/video_playback_repository.dart';

/// Implementation of [VideoPlaybackRepository] backed by [KuronNative] and
/// `url_launcher`.
class VideoPlaybackRepositoryImpl implements VideoPlaybackRepository {
  VideoPlaybackRepositoryImpl({KuronNative? kuronNative})
    : _kuronNative = kuronNative ?? KuronNative.instance;

  final KuronNative _kuronNative;

  @override
  Stream<VideoProgressEvent> get progressEvents => _kuronNative
      .videoProgressEvents
      .map(decodeProgressEvent)
      .where((event) => event != null)
      .cast<VideoProgressEvent>();

  /// Opt-in BYO Iwara relay: rewrites only the `url` string of Iwara `view`
  /// source maps. `kind`, `headers` (per-source `X-Site`), `referer` and
  /// `expiresAt` keys pass through untouched, so resolution selection and
  /// auth survive the wrap. Non-Iwara maps are returned as-is.
  static List<Map<String, dynamic>> _relayedSources(
    List<Map<String, dynamic>> sources,
    String? template,
  ) {
    final relay = IwaraRelay.normalizeTemplate(template);
    if (relay == null) return sources;
    return [
      for (final source in sources)
        if (source['url'] is String &&
            IwaraRelay.isViewUrl(source['url'] as String))
          {...source, 'url': IwaraRelay.wrap(source['url'] as String, relay)}
        else
          source,
    ];
  }

  @override
  Future<VideoProgressEvent?> openTrackedPlaylist(
    VideoPlaybackLaunchRequest request,
  ) async {
    final result = await _kuronNative.openTrackedVideoPlaylist(
      sessionId: request.sessionId,
      sources: _relayedSources(request.sources, request.iwaraRelayTemplate),
      initialPositionMs: request.initialPositionMs,
      selectedSourceId: request.selectedSourceId,
      fallbackPageUrl: request.fallbackPageUrl,
      rescueFallbackPageUrl: request.rescueFallbackPageUrl,
      title: request.title,
      sourcesLabel: request.sourcesLabel,
      openInBrowserLabel: request.openInBrowserLabel,
      copyLinkLabel: request.copyLinkLabel,
      webSourceStripSelector: request.webSourceStripSelector,
      webSourceHostKeywords: request.webSourceHostKeywords,
      extraAdHosts: request.extraAdHosts,
      webAllowedHosts: request.webAllowedHosts,
      fallbackReferer: request.fallbackReferer,
      webHeaders: request.webHeaders,
      webBaseHost: request.webBaseHost,
      webBaseOrigin: request.webBaseOrigin,
      webRequiresBypass: request.webRequiresBypass,
      webBypassUserAgent: request.webBypassUserAgent,
      sourceId: request.sourceId,
      orientationMode: request.orientationMode,
      themeColors: request.themeColors,
    );
    if (result == null) return null;
    return decodeProgressEvent(result);
  }

  @override
  Future<void> openLegacyPlaylist(VideoPlaybackLaunchRequest request) {
    return _kuronNative.openVideoPlaylist(
      sources: _relayedSources(request.sources, request.iwaraRelayTemplate),
      selectedSourceId: request.selectedSourceId,
      fallbackPageUrl: request.fallbackPageUrl,
      rescueFallbackPageUrl: request.rescueFallbackPageUrl,
      title: request.title,
      sourcesLabel: request.sourcesLabel,
      openInBrowserLabel: request.openInBrowserLabel,
      copyLinkLabel: request.copyLinkLabel,
      webSourceStripSelector: request.webSourceStripSelector,
      webSourceHostKeywords: request.webSourceHostKeywords,
      extraAdHosts: request.extraAdHosts,
      webAllowedHosts: request.webAllowedHosts,
      fallbackReferer: request.fallbackReferer,
      webHeaders: request.webHeaders,
      webBaseHost: request.webBaseHost,
      webBaseOrigin: request.webBaseOrigin,
      webRequiresBypass: request.webRequiresBypass,
      webBypassUserAgent: request.webBypassUserAgent,
      sourceId: request.sourceId,
      orientationMode: request.orientationMode,
      themeColors: request.themeColors,
    );
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    if (!await canLaunchUrl(uri)) return false;
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// Defensively decodes a raw channel map into [VideoProgressEvent], returning
  /// `null` for malformed payloads instead of throwing.
  static VideoProgressEvent? decodeProgressEvent(Map<dynamic, dynamic>? raw) {
    if (raw == null) return null;
    final rawSessionId = raw['sessionId'];
    if (rawSessionId is! String || rawSessionId.trim().isEmpty) {
      return null;
    }

    final rawSequence = raw['sequence'];
    final rawPosition = raw['positionMs'];
    if (rawSequence is! num || rawPosition is! num) {
      return null;
    }

    final sequence = rawSequence.toInt();
    if (sequence < 0) return null;

    var positionMs = rawPosition.toInt();
    if (positionMs < 0) positionMs = 0;

    final rawDuration = raw['durationMs'];
    final durationMs = rawDuration is num && rawDuration.toInt() > 0
        ? rawDuration.toInt()
        : null;
    if (durationMs != null && positionMs > durationMs) {
      positionMs = durationMs;
    }

    final completed = raw['completed'] is bool
        ? raw['completed'] as bool
        : false;

    return VideoProgressEvent(
      sessionId: rawSessionId,
      sequence: sequence,
      positionMs: positionMs,
      durationMs: durationMs,
      completed: completed,
    );
  }
}
