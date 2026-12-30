import 'kuron_native_platform_interface.dart';

import 'dart:typed_data';

import 'src/bubble_box.dart';

export 'utils/backup_utils.dart'; // Export for users
export 'widgets/kuron_widgets.dart'; // Export Widgets
export 'widgets/animated_webp_view.dart'; // Export native animated-WebP viewer
export 'src/doh_provider.dart'; // Export DoH provider constants
export 'src/native_download_payload.dart'; // v2 download payload model (§7)
export 'src/bubble_box.dart'; // Export BubbleBox model
export 'src/onnx_model_pin.dart'; // Export ONNX runtime-download pin loader
export 'src/jni/jni_ping_smoke.dart'; // Fase 0 JNIgen runtime smoke (opt-in)

class KuronNative {
  // Singleton instance
  static final KuronNative instance = KuronNative();

  Future<String?> getPlatformVersion() {
    return KuronNativePlatform.instance.getPlatformVersion();
  }

  // Get System Info. Types: 'ram', 'storage', 'battery'
  Future<Map<Object?, Object?>?> getSystemInfo(String type) {
    return KuronNativePlatform.instance.getSystemInfo(type);
  }

  // Pick a directory using the native system picker.
  // Returns the path if selected, or null if cancelled.
  Future<String?> pickDirectory() {
    return KuronNativePlatform.instance.pickDirectory();
  }

  // Pick a text file using native file picker and return file content.
  Future<String?> pickTextFile({String? mimeType}) {
    return KuronNativePlatform.instance.pickTextFile(mimeType: mimeType);
  }

  // Pick a binary file using native file picker and return raw bytes.
  Future<Uint8List?> pickBinaryFile({String? mimeType}) {
    return KuronNativePlatform.instance.pickBinaryFile(mimeType: mimeType);
  }

  // Pick a ZIP file using native file picker and return content URI.
  // Returns the content URI of the selected ZIP file, or null if cancelled.
  Future<String?> pickZipFile() {
    return KuronNativePlatform.instance.pickZipFile();
  }

  // Pick multiple ZIP files using native file picker and return content URIs.
  Future<List<String>?> pickZipFiles() {
    return KuronNativePlatform.instance.pickZipFiles();
  }

  // Read ZIP file bytes from content URI.
  // Returns the bytes of the ZIP file.
  Future<Uint8List?> readZipBytes(String contentUri) {
    return KuronNativePlatform.instance.readZipBytes(contentUri);
  }

  // Resolve ZIP display name from content URI.
  Future<String?> getZipDisplayName(String contentUri) {
    return KuronNativePlatform.instance.getZipDisplayName(contentUri);
  }

  // Extract ZIP file natively to destination directory with progress notifications.
  ///
  // This is a native Android implementation that:
  // - Streams ZIP data directly to disk (no memory loading)
  // - Shows system notifications with progress
  // - Calls onProgress callback for real-time updates
  ///
  // Returns a map with 'success', 'imageCount', and 'destinationPath'.
  Future<Map<String, dynamic>?> extractZipFile({
    required String contentUri,
    required String destinationPath,
    Function(int processed, int total, int imageCount, String currentFile)?
    onProgress,
  }) {
    return KuronNativePlatform.instance.extractZipFile(
      contentUri: contentUri,
      destinationPath: destinationPath,
      onProgress: onProgress,
    );
  }

  Future<String?> startDownload({
    required String url,
    required String fileName,
    String? destinationDir, // Optional: Subdirectory in Downloads
    String? savePath,
    String? outputDir, // Optional: Custom storage root directory
    String? title,
    String? description,
    String? mimeType,
    String? cookie,
    String? userAgent,
    String? referer,
    String?
    sourceId, // Optional: structured nhasix/<source>/<id>/video foldering
    String?
    contentId, // Optional: structured nhasix/<source>/<id>/video foldering
  }) {
    return KuronNativePlatform.instance.startDownload(
      url: url,
      fileName: fileName,
      destinationDir: destinationDir,
      savePath: savePath,
      outputDir: outputDir,
      title: title,
      description: description,
      mimeType: mimeType,
      cookie: cookie,
      userAgent: userAgent,
      referer: referer,
      sourceId: sourceId,
      contentId: contentId,
    );
  }

  Future<bool> deleteContentUri(String uri) {
    return KuronNativePlatform.instance.deleteContentUri(uri);
  }

  /// Queues a selected, unencrypted VOD media playlist and optional audio.
  /// The returned ID can be polled with [getDownloadStatus].
  Future<String?> startHlsDownload({
    required String url,
    required String fileName,
    String? audioUrl,
    String? sourceUrl,
    String? outputDir,
    String? referer,
    Map<String, String> headers = const {},
    int? estimatedBytes,
    bool unmeteredOnly = false,
    bool notifyOnTerminal = true,
  }) => KuronNativePlatform.instance.startHlsDownload(
    url: url,
    fileName: fileName,
    audioUrl: audioUrl,
    sourceUrl: sourceUrl,
    outputDir: outputDir,
    referer: referer,
    headers: headers,
    estimatedBytes: estimatedBytes,
    unmeteredOnly: unmeteredOnly,
    notifyOnTerminal: notifyOnTerminal,
  );

  /// Requests cancellation before the MP4 is published.
  Future<bool> cancelHlsDownload(String downloadId) =>
      KuronNativePlatform.instance.cancelHlsDownload(downloadId);

  Future<Map<String, dynamic>?> getHlsDownloadEnvironment({
    String? outputDir,
  }) => KuronNativePlatform.instance.getHlsDownloadEnvironment(
    outputDir: outputDir,
  );

  Future<Map<String, dynamic>?> fetchHlsPlaylist({
    required String url,
    required String sourceUrl,
    String? referer,
    Map<String, String> headers = const {},
    bool unmeteredOnly = false,
  }) => KuronNativePlatform.instance.fetchHlsPlaylist(
    url: url,
    sourceUrl: sourceUrl,
    referer: referer,
    headers: headers,
    unmeteredOnly: unmeteredOnly,
  );

  Future<Map<String, dynamic>?> getDownloadStatus(String downloadId) {
    return KuronNativePlatform.instance.getDownloadStatus(downloadId);
  }

  Future<Map<String, dynamic>?> convertImagesToPdf({
    required List<String> imagePaths,
    required String outputPath,
    Function(int progress, String message)? onProgress,
  }) {
    return KuronNativePlatform.instance.convertImagesToPdf(
      imagePaths: imagePaths,
      outputPath: outputPath,
      onProgress: onProgress,
    );
  }

  /// Cancel an in-flight native PDF conversion (e.g. user left the queue).
  ///
  /// Best-effort: no-op when nothing is running. When [outputPath] is given
  /// only that conversion is cancelled, otherwise every in-flight PDF convert
  /// is aborted and completes with `PDF_CONVERSION_CANCELLED`.
  Future<void> cancelConvertPdf({String? outputPath}) {
    return KuronNativePlatform.instance.cancelConvertPdf(
      outputPath: outputPath,
    );
  }

  Future<void> openWebView({
    required String url,
    bool enableJavaScript = true,
    String? backgroundColor,
    String? textColor,
  }) {
    return KuronNativePlatform.instance.openWebView(
      url: url,
      enableJavaScript: enableJavaScript,
      backgroundColor: backgroundColor,
      textColor: textColor,
    );
  }

  /// In-app dialog WebView sharing the proxy cookie jar. Awaits user
  /// dismissal — await before retrying challenged requests.
  Future<bool> openInteractiveWebView({
    required String url,
    String? userAgent,
    String? title,
    String? backgroundColor,
    String? textColor,
  }) {
    return KuronNativePlatform.instance.openInteractiveWebView(
      url: url,
      userAgent: userAgent,
      title: title,
      backgroundColor: backgroundColor,
      textColor: textColor,
    );
  }

  /// Play [url] in the app's own player screen rather than a Custom Tab.
  ///
  /// [referer] is sent as the request's `Referer` header — required by
  /// hotlink-protected players, and impossible to send from a Custom Tab.
  Future<void> openVideoPlayer({
    required String url,
    String? referer,
    String? title,
    String? openInBrowserLabel,
    String? copyLinkLabel,
    List<String> subtitles = const [],
    String? webSourceStripSelector,
    List<String> webSourceHostKeywords = const [],
    List<String> extraAdHosts = const [],
    List<String> webAllowedHosts = const [],
    String? fallbackReferer,
    Map<String, String> webHeaders = const {},
    String? webBaseHost,
    String? webBaseOrigin,
    bool webRequiresBypass = false,
    String? webBypassUserAgent,
    String? sourceId,
    String? orientationMode,
    Map<String, int>? themeColors,
  }) {
    return KuronNativePlatform.instance.openVideoPlayer(
      url: url,
      referer: referer,
      title: title,
      openInBrowserLabel: openInBrowserLabel,
      copyLinkLabel: copyLinkLabel,
      subtitles: subtitles,
      webSourceStripSelector: webSourceStripSelector,
      webSourceHostKeywords: webSourceHostKeywords,
      extraAdHosts: extraAdHosts,
      webAllowedHosts: webAllowedHosts,
      fallbackReferer: fallbackReferer,
      webHeaders: webHeaders,
      webBaseHost: webBaseHost,
      webBaseOrigin: webBaseOrigin,
      webRequiresBypass: webRequiresBypass,
      webBypassUserAgent: webBypassUserAgent,
      sourceId: sourceId,
      orientationMode: orientationMode,
      themeColors: themeColors,
    );
  }

  /// Open [VideoPlayerActivity] with a multi-source playlist so the user can
  /// switch servers/qualities inside the native Media3 player.
  Future<void> openVideoPlaylist({
    required List<Map<String, dynamic>> sources,
    String? selectedSourceId,
    String? fallbackPageUrl,
    String? rescueFallbackPageUrl,
    String? title,
    String? sourcesLabel,
    String? openInBrowserLabel,
    String? copyLinkLabel,
    String? webSourceStripSelector,
    List<String> webSourceHostKeywords = const [],
    List<String> extraAdHosts = const [],
    List<String> webAllowedHosts = const [],
    String? fallbackReferer,
    Map<String, String> webHeaders = const {},
    String? webBaseHost,
    String? webBaseOrigin,
    bool webRequiresBypass = false,
    String? webBypassUserAgent,
    // Owning source ID (`iwara`/`iwaraai`): scopes the native range
    // transport to Iwara even for non-iwara-host URLs.
    String? sourceId,
    // Video orientation: `auto` (system auto-rotate), `portrait`,
    // `landscape`. Null = native default (`auto`).
    String? orientationMode,
    // Active app theme colors (opaque ARGB ints) for native chrome.
    // Null = native dark-warm defaults.
    Map<String, int>? themeColors,
  }) {
    return KuronNativePlatform.instance.openVideoPlaylist(
      sources: sources,
      selectedSourceId: selectedSourceId,
      fallbackPageUrl: fallbackPageUrl,
      rescueFallbackPageUrl: rescueFallbackPageUrl,
      title: title,
      sourcesLabel: sourcesLabel,
      openInBrowserLabel: openInBrowserLabel,
      copyLinkLabel: copyLinkLabel,
      webSourceStripSelector: webSourceStripSelector,
      webSourceHostKeywords: webSourceHostKeywords,
      extraAdHosts: extraAdHosts,
      webAllowedHosts: webAllowedHosts,
      fallbackReferer: fallbackReferer,
      webHeaders: webHeaders,
      webBaseHost: webBaseHost,
      webBaseOrigin: webBaseOrigin,
      webRequiresBypass: webRequiresBypass,
      webBypassUserAgent: webBypassUserAgent,
      sourceId: sourceId,
      orientationMode: orientationMode,
      themeColors: themeColors,
    );
  }

  /// Open [VideoPlayerActivity] with progress tracking bound to [sessionId]
  /// and optional [initialPositionMs]. Resolves with the terminal snapshot when
  /// the player exits.
  Future<Map<String, dynamic>?> openTrackedVideoPlaylist({
    required String sessionId,
    required List<Map<String, dynamic>> sources,
    int initialPositionMs = 0,
    String? selectedSourceId,
    String? fallbackPageUrl,
    String? rescueFallbackPageUrl,
    String? title,
    String? sourcesLabel,
    String? openInBrowserLabel,
    String? copyLinkLabel,
    String? webSourceStripSelector,
    List<String> webSourceHostKeywords = const [],
    List<String> extraAdHosts = const [],
    List<String> webAllowedHosts = const [],
    String? fallbackReferer,
    Map<String, String> webHeaders = const {},
    String? webBaseHost,
    String? webBaseOrigin,
    bool webRequiresBypass = false,
    String? webBypassUserAgent,
    String? sourceId,
    String? orientationMode,
    Map<String, int>? themeColors,
  }) {
    return KuronNativePlatform.instance.openTrackedVideoPlaylist(
      sessionId: sessionId,
      sources: sources,
      initialPositionMs: initialPositionMs,
      selectedSourceId: selectedSourceId,
      fallbackPageUrl: fallbackPageUrl,
      rescueFallbackPageUrl: rescueFallbackPageUrl,
      title: title,
      sourcesLabel: sourcesLabel,
      openInBrowserLabel: openInBrowserLabel,
      copyLinkLabel: copyLinkLabel,
      webSourceStripSelector: webSourceStripSelector,
      webSourceHostKeywords: webSourceHostKeywords,
      extraAdHosts: extraAdHosts,
      webAllowedHosts: webAllowedHosts,
      fallbackReferer: fallbackReferer,
      webHeaders: webHeaders,
      webBaseHost: webBaseHost,
      webBaseOrigin: webBaseOrigin,
      webRequiresBypass: webRequiresBypass,
      webBypassUserAgent: webBypassUserAgent,
      sourceId: sourceId,
      orientationMode: orientationMode,
      themeColors: themeColors,
    );
  }

  /// Stream of native playback progress snapshots from `kuron_native/video_progress`.
  Stream<Map<String, dynamic>> get videoProgressEvents =>
      KuronNativePlatform.instance.videoProgressEvents;

  /// Stream of native Web Page diagnostics from `kuron_native/video_diagnostic`.
  Stream<Map<String, dynamic>> get videoDiagnosticEvents =>
      KuronNativePlatform.instance.videoDiagnosticEvents;

  /// Opt-in gate for native diagnostic collection (Item #227).
  Future<void> setVideoDiagnosticsEnabled(bool enabled) =>
      KuronNativePlatform.instance.setVideoDiagnosticsEnabled(enabled);

  // Clears all cookies from the native WebView storage.
  // Useful for logout.
  Future<void> clearCookies() {
    return KuronNativePlatform.instance.clearCookies();
  }

  Future<void> clearAnimatedWebPCache() {
    return KuronNativePlatform.instance.clearAnimatedWebPCache();
  }

  Future<Object?> getThumbnailForWebP({
    required String url,
    String? filePath,
    Map<String, String> headers = const {},
    String? requestId,
    int? targetWidth,
    Function(int receivedBytes, int? totalBytes)? onProgress,
  }) {
    return KuronNativePlatform.instance.getThumbnailForWebP(
      url: url,
      filePath: filePath,
      headers: headers,
      requestId: requestId,
      targetWidth: targetWidth,
      onProgress: onProgress,
    );
  }

  Future<Map<String, dynamic>?> showLoginWebView({
    required String url,
    List<String>? successUrlFilters,
    String? initialCookie,
    String? userAgent,
    String? autoCloseOnCookie,
    String? ssoRedirectUrl,
    List<String>? domImageSelectors,
    List<String>? domImageAttributes,
    List<String>? domLinkSelectors,
    List<String>? captureRequestPatterns,
    List<String>? allowRequestPatterns,
    String? pageFinishedScript,
    bool blockNetworkImages = false,
    bool readerSession = false,
    List<String>? contentHideSelectors,
    bool enableAdBlock = false,
    bool clearCookies = false,
    String? backgroundColor,
    String? textColor,
  }) {
    return KuronNativePlatform.instance.showLoginWebView(
      url: url,
      successUrlFilters: successUrlFilters,
      initialCookie: initialCookie,
      userAgent: userAgent,
      autoCloseOnCookie: autoCloseOnCookie,
      ssoRedirectUrl: ssoRedirectUrl,
      domImageSelectors: domImageSelectors,
      domImageAttributes: domImageAttributes,
      domLinkSelectors: domLinkSelectors,
      captureRequestPatterns: captureRequestPatterns,
      allowRequestPatterns: allowRequestPatterns,
      pageFinishedScript: pageFinishedScript,
      blockNetworkImages: blockNetworkImages,
      readerSession: readerSession,
      contentHideSelectors: contentHideSelectors,
      enableAdBlock: enableAdBlock,
      clearCookies: clearCookies,
      backgroundColor: backgroundColor,
      textColor: textColor,
    );
  }

  // Gets the clearance token headlessly
  Future<Map<String, dynamic>?> getHeadlessClearance({
    required String url,
    String? userAgent,
  }) {
    return KuronNativePlatform.instance.getHeadlessClearance(
      url: url,
      userAgent: userAgent,
    );
  }

  Future<Map<String, dynamic>?> showCaptchaWebView({
    required String provider,
    required String siteKey,
    String? baseUrl,
    String? backgroundColor,
    String? textColor,
  }) {
    return KuronNativePlatform.instance.showCaptchaWebView(
      provider: provider,
      siteKey: siteKey,
      baseUrl: baseUrl,
      backgroundColor: backgroundColor,
      textColor: textColor,
    );
  }

  Future<void> openPdf({
    required String filePath,
    String? title,
    int? startPage,
    String? backgroundColor,
    String? textColor,
  }) {
    return KuronNativePlatform.instance.openPdf(
      filePath: filePath,
      title: title,
      startPage: startPage,
      backgroundColor: backgroundColor,
      textColor: textColor,
    );
  }

  Future<String?> headlessGetClearance({
    required String url,
    required String script,
    int timeoutMs = 10000,
  }) {
    return KuronNativePlatform.instance.headlessGetClearance(
      url: url,
      script: script,
      timeoutMs: timeoutMs,
    );
  }

  /// Writes cookies into the native WebView cookie store (shared with
  /// headless loads) so JS-rendered pages pass Cloudflare with the same
  /// clearance the Dart cookie jar already holds.
  Future<bool?> setCookies({required String url, required String cookies}) {
    return KuronNativePlatform.instance.setCookies(url: url, cookies: cookies);
  }

  /// Reads cookies from the native WebView cookie store for [url].
  /// Returns the raw `name=value; ...` header value, or null/empty when
  /// the store has none (e.g. desktop, no WebView ran yet).
  Future<String?> getCookies({required String url}) {
    return KuronNativePlatform.instance.getCookies(url: url);
  }

  /// Per-request headless WebView for the WebView proxy engine.
  Future<String> runProxyWebView({
    required String pageUrl,
    required String html,
    required String userAgent,
    required List<String> allowedHosts,
    required String bridgeName,
    required String errorBridgeName,
    required String bootstrapScript,
    required String captureScript,
    int pollIntervalMs = 100,
    bool extendDeadlineOnApiTraffic = false,
  }) {
    return KuronNativePlatform.instance.runProxyWebView(
      pageUrl: pageUrl,
      html: html,
      userAgent: userAgent,
      allowedHosts: allowedHosts,
      bridgeName: bridgeName,
      errorBridgeName: errorBridgeName,
      bootstrapScript: bootstrapScript,
      captureScript: captureScript,
      pollIntervalMs: pollIntervalMs,
      extendDeadlineOnApiTraffic: extendDeadlineOnApiTraffic,
    );
  }

  /// Aborts an in-flight [runProxyWebView] request identified by
  /// [bridgeName], destroying its WebView. Fire-and-forget safe.
  Future<void> cancelProxyWebView({required String bridgeName}) {
    return KuronNativePlatform.instance.cancelProxyWebView(
      bridgeName: bridgeName,
    );
  }

  /// Sniffs playable video stream URLs (`.m3u8`, `.mp4`, `.webm`) from [url]
  /// using an offscreen native WebView with ad/popunder blocking.
  Future<List<Map<String, dynamic>>> sniffVideoStreams({
    required String url,
    Map<String, String> headers = const {},
    int timeoutMs = 15000,
    List<String> allowedHosts = const [],
    List<String> extraAdHosts = const [],
    List<String> enforceAllowedHosts = const [],
    Map<String, dynamic>? sniffQueryStrip,
    List<String> sniffTriggerSelectors = const [],
    String? profile,
    String? requestId,
  }) {
    return KuronNativePlatform.instance.sniffVideoStreams(
      url: url,
      headers: headers,
      timeoutMs: timeoutMs,
      allowedHosts: allowedHosts,
      extraAdHosts: extraAdHosts,
      enforceAllowedHosts: enforceAllowedHosts,
      sniffQueryStrip: sniffQueryStrip,
      sniffTriggerSelectors: sniffTriggerSelectors,
      profile: profile,
      requestId: requestId,
    );
  }

  Future<bool> cancelSniffVideoStreams({required String requestId}) {
    return KuronNativePlatform.instance.cancelSniffVideoStreams(
      requestId: requestId,
    );
  }

  // Open a local AVIF image in an external gallery/photo app.
  Future<void> openAvif({required String filePath}) {
    return KuronNativePlatform.instance.openAvif(filePath: filePath);
  }

  // Convert local AVIF file to WebP using native FFmpeg.
  // Returns converted file path or null when conversion fails.
  Future<String?> convertAvifToWebP({
    required String inputPath,
    int quality = 45,
    String? outputPath,
    void Function(double progress)? onProgress,
  }) {
    return KuronNativePlatform.instance.convertAvifToWebP(
      inputPath: inputPath,
      quality: quality,
      outputPath: outputPath,
      onProgress: onProgress,
    );
  }

  // Cancel every in-flight AVIF→WebP conversion. Call when leaving the
  // reader so orphan ffmpeg jobs stop burning CPU/battery for nobody.
  Future<void> cancelAllAvifConverts() {
    return KuronNativePlatform.instance.cancelAllAvifConverts();
  }

  // Set DNS over HTTPS provider.
  // Provider values: -1 (disabled), 1 (Cloudflare), 2 (Google), 3 (AdGuard), 4 (Quad9)
  Future<bool> setDohProvider(int provider) {
    return KuronNativePlatform.instance.setDohProvider(provider);
  }

  // Get current DNS over HTTPS provider.
  // Returns: -1 (disabled), 1 (Cloudflare), 2 (Google), 3 (AdGuard), 4 (Quad9)
  Future<int> getDohProvider() {
    return KuronNativePlatform.instance.getDohProvider();
  }

  // Make HTTP request using native OkHttp with DoH support.
  // Returns map with 'statusCode', 'body', and 'headers'.
  Future<Map<String, dynamic>> makeHttpRequest({
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
  }) {
    return KuronNativePlatform.instance.makeHttpRequest(
      url: url,
      method: method,
      headers: headers,
      body: body,
    );
  }

  // Download binary data (images, files) using native OkHttp with DoH support.
  // Returns raw bytes.
  Future<Uint8List> downloadBinary({
    required String url,
    Map<String, String>? headers,
  }) {
    return KuronNativePlatform.instance.downloadBinary(
      url: url,
      headers: headers,
    );
  }

  // Get app DNS provider state with richer details.
  Future<Map<String, dynamic>> getDnsProviderState() {
    return KuronNativePlatform.instance.getDnsProviderState();
  }

  // Get device-level Android Private DNS diagnostics.
  // Returns map with 'isActive', 'serverName', optional 'reason'.
  Future<Map<String, dynamic>?> getPrivateDnsDiagnostics() {
    return KuronNativePlatform.instance.getPrivateDnsDiagnostics();
  }

  // Open Android DNS-related system settings with fallback.
  Future<bool> openDnsSettings() {
    return KuronNativePlatform.instance.openDnsSettings();
  }

  // Cancel an in-flight [getThumbnailForWebP] request by [requestId].
  // Called from widget [dispose] so the native HTTP download stops early.
  Future<void> cancelWebPThumbnail(String requestId) {
    return KuronNativePlatform.instance.cancelWebPThumbnail(requestId);
  }

  // Detect manga speech bubbles using on-device ONNX model.
  // Returns list of [BubbleBox] in original image pixel coordinates,
  // or null when detection is unavailable/fails.
  Future<List<BubbleBox>?> detectBubbles({
    required Uint8List imageBytes,
    required int imageWidth,
    required int imageHeight,
  }) async {
    final raw = await KuronNativePlatform.instance.detectBubbles(
      imageBytes: imageBytes,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
    );
    return raw?.map(BubbleBox.fromMap).toList();
  }

  /// Runtime ONNX model status ({state, bytesReceived, totalBytes, version,
  /// sizeBytes, fileName, errorCode, errorMessage}).
  Future<Map<String, dynamic>?> getModelStatus({String? version}) {
    return KuronNativePlatform.instance.getModelStatus(version: version);
  }

  /// Start (or resume) the model download. Ack-only; poll [getModelStatus].
  Future<bool> startModelDownload({
    required String url,
    required String sha256,
  }) {
    return KuronNativePlatform.instance.startModelDownload(
      url: url,
      sha256: sha256,
    );
  }

  Future<bool> cancelModelDownload() {
    return KuronNativePlatform.instance.cancelModelDownload();
  }

  /// Delete the downloaded model file. Returns true when removed.
  Future<bool> deleteModel() {
    return KuronNativePlatform.instance.deleteModel();
  }

  /// Compress [inputPath] to JPEG at [outputPath], downscaling the longest side
  /// to [maxDimension] if larger. Returns true on success.
  Future<bool> compressImageFile({
    required String inputPath,
    required String outputPath,
    int maxDimension = 1600,
    int quality = 85,
  }) {
    return KuronNativePlatform.instance.compressImageFile(
      inputPath: inputPath,
      outputPath: outputPath,
      maxDimension: maxDimension,
      quality: quality,
    );
  }

  /// Crop and stack [boxes] from [inputPath] into a labeled JPEG mosaic at
  /// [outputPath], downscaling iteratively if output exceeds [capBytes].
  Future<bool> buildBubbleMosaicFile({
    required String inputPath,
    required String outputPath,
    required List<Map<String, int>> boxes,
    int quality = 85,
    int capBytes = 1024 * 1024,
  }) {
    return KuronNativePlatform.instance.buildBubbleMosaicFile(
      inputPath: inputPath,
      outputPath: outputPath,
      boxes: boxes,
      quality: quality,
      capBytes: capBytes,
    );
  }

  /// Decode frame 0 of [inputPath] and write a JPEG preview to [outputPath].
  Future<bool> decodeStaticPreviewFile({
    required String inputPath,
    required String outputPath,
    int quality = 85,
  }) {
    return KuronNativePlatform.instance.decodeStaticPreviewFile(
      inputPath: inputPath,
      outputPath: outputPath,
      quality: quality,
    );
  }

  /// Narrow, origin-scoped DOM image + pagination link extractor using the
  /// existing authorized user-visible WebView (`showLoginWebView`).
  ///
  /// [readerSession] marks a visible-reader session: Back/Up with no history
  /// reports `cancelled` out-of-band (quiet reader return) instead of
  /// finishing with an empty success payload. Stays off until single-session
  /// native pagination is finished; login/repair flows leave it off.
  Future<Map<String, dynamic>?> extractDomImages({
    required String url,
    required String imageSelector,
    required String imageAttribute,
    String? nextSelector,
    String? lastSelector,
    bool readerSession = false,
  }) async {
    final linkSelectors = <String>[
      if (nextSelector != null && nextSelector.isNotEmpty) nextSelector,
      if (lastSelector != null && lastSelector.isNotEmpty) lastSelector,
    ];
    return showLoginWebView(
      url: url,
      domImageSelectors: [imageSelector],
      domImageAttributes: [imageAttribute],
      domLinkSelectors: linkSelectors.isEmpty ? null : linkSelectors,
      readerSession: readerSession,
      enableAdBlock: true,
    );
  }
}
