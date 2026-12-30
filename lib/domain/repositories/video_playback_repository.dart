/// Decoded native playback progress checkpoint from `kuron_native`.
class VideoProgressEvent {
  const VideoProgressEvent({
    required this.sessionId,
    required this.sequence,
    required this.positionMs,
    this.durationMs,
    this.completed = false,
  });

  final String sessionId;
  final int sequence;
  final int positionMs;
  final int? durationMs;
  final bool completed;
}

/// Request payload to launch native video playback.
class VideoPlaybackLaunchRequest {
  const VideoPlaybackLaunchRequest({
    required this.sessionId,
    required this.sources,
    this.initialPositionMs = 0,
    this.selectedSourceId,
    this.fallbackPageUrl,
    this.rescueFallbackPageUrl,
    this.title,
    this.sourcesLabel,
    this.openInBrowserLabel,
    this.copyLinkLabel,
    this.webSourceStripSelector,
    this.webSourceHostKeywords = const [],
    this.extraAdHosts = const [],
    this.webAllowedHosts = const [],
    this.fallbackReferer,
    this.webHeaders = const <String, String>{},
    this.webBaseHost,
    this.webBaseOrigin,
    this.webRequiresBypass = false,
    this.webBypassUserAgent,
    this.sourceId,
    this.iwaraRelayTemplate,
    this.orientationMode,
    this.themeColors,
  });

  final String sessionId;
  final List<Map<String, dynamic>> sources;
  final int initialPositionMs;
  final String? selectedSourceId;
  final String? fallbackPageUrl;

  /// Item 328 RCA: recovery-only rescue page for the native terminal
  /// branch; never user-visible (no Web Page entry / Copy Link change).
  final String? rescueFallbackPageUrl;
  final String? title;
  final String? sourcesLabel;
  final String? openInBrowserLabel;
  final String? copyLinkLabel;
  final String? webSourceStripSelector;
  final List<String> webSourceHostKeywords;
  final List<String> extraAdHosts;
  final List<String> webAllowedHosts;

  /// Chapter `Referer` (`ChapterData.videoReferer`) for the Web Page
  /// fallback page; wins over any per-stream referer on a Web Page hop.
  final String? fallbackReferer;

  /// Sanitized `network.headers` forwarded to the WebView fallback load.
  final Map<String, String> webHeaders;

  /// Strictly sanitized source `baseUrl` host; cookies are only ever
  /// applied natively when the Web Page target matches this host.
  final String? webBaseHost;

  /// Configured source base origin (`scheme://host[:port]`); native
  /// header forwarding compares scheme+port against this origin.
  final String? webBaseOrigin;

  /// Item #242 Fix A: true for `requiresBypass` sources — the native Web
  /// Page WebView must use [webBypassUserAgent] (or the stock WebView UA
  /// when null) instead of any config/per-entry desktop UA.
  final bool webRequiresBypass;

  /// Stored bypass-session UA winning over config UA for bypass sources;
  /// null = stock WebView UA. Meaningless when [webRequiresBypass] is false.
  final String? webBypassUserAgent;

  /// Owning source ID (`iwara`/`iwaraai`): lets the native player scope
  /// its range transport to Iwara even for non-iwara-host URLs.
  final String? sourceId;

  /// Normalized BYO Iwara relay template (`{url}` form), or null when the
  /// relay is disabled. Rewrites only `url` strings of Iwara `view` maps —
  /// `kind`, `headers` and `expiresAt` pass through untouched.
  final String? iwaraRelayTemplate;

  /// Video orientation: `auto` (system auto-rotate), `portrait`,
  /// `landscape`. Null = native default (`auto`).
  final String? orientationMode;

  /// Active app theme colors (opaque ARGB ints) for native player chrome.
  /// Null = native dark-warm defaults.
  final Map<String, int>? themeColors;
}

/// Abstraction over native/external video playback and progress telemetry.
abstract class VideoPlaybackRepository {
  /// Broadcast stream of progress checkpoints from the native player.
  Stream<VideoProgressEvent> get progressEvents;

  /// Launches the native player in tracked mode and resolves with the terminal
  /// snapshot (if native playback actually started) when the player exits.
  Future<VideoProgressEvent?> openTrackedPlaylist(
    VideoPlaybackLaunchRequest request,
  );

  /// Launches the native player in fire-and-forget legacy mode.
  Future<void> openLegacyPlaylist(VideoPlaybackLaunchRequest request);

  /// Opens a magnet/external browser URL outside the native Media3 player.
  Future<bool> openExternalUrl(String url);
}
