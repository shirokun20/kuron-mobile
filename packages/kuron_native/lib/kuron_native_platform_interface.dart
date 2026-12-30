import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'dart:typed_data';

import 'kuron_native_method_channel.dart';

abstract class KuronNativePlatform extends PlatformInterface {
  // Constructs a KuronNativePlatform.
  KuronNativePlatform() : super(token: _token);

  static final Object _token = Object();

  static KuronNativePlatform _instance = MethodChannelKuronNative();

  // The default instance of [KuronNativePlatform] to use.
  ///
  // Defaults to [MethodChannelKuronNative].
  static KuronNativePlatform get instance => _instance;

  // Platform-specific implementations should set this with their own
  // platform-specific class that extends [KuronNativePlatform] when
  // they register themselves.
  static set instance(KuronNativePlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<String?> getPlatformVersion() {
    throw UnimplementedError('platformVersion() has not been implemented.');
  }

  // Get System Info (RAM, Storage, Battery)
  Future<Map<Object?, Object?>?> getSystemInfo(String type) {
    throw UnimplementedError('getSystemInfo() has not been implemented.');
  }

  // Pick local directory with native picker
  Future<String?> pickDirectory() {
    throw UnimplementedError('pickDirectory() has not been implemented.');
  }

  // Pick a text file and return its content.
  ///
  // [mimeType] defaults can be provided by caller, e.g. `application/json`.
  Future<String?> pickTextFile({String? mimeType}) {
    throw UnimplementedError('pickTextFile() has not been implemented.');
  }

  // Pick a binary file and return raw bytes.
  Future<Uint8List?> pickBinaryFile({String? mimeType}) {
    throw UnimplementedError('pickBinaryFile() has not been implemented.');
  }

  // Pick a ZIP file using native file picker and return content URI.
  Future<String?> pickZipFile() {
    throw UnimplementedError('pickZipFile() has not been implemented.');
  }

  // Pick multiple ZIP files using native file picker and return content URIs.
  Future<List<String>?> pickZipFiles() {
    throw UnimplementedError('pickZipFiles() has not been implemented.');
  }

  // Read ZIP file bytes from content URI.
  Future<Uint8List?> readZipBytes(String contentUri) {
    throw UnimplementedError('readZipBytes() has not been implemented.');
  }

  // Resolve ZIP display name from content URI.
  Future<String?> getZipDisplayName(String contentUri) {
    throw UnimplementedError('getZipDisplayName() has not been implemented.');
  }

  // Extract ZIP file natively to destination directory with progress notifications.
  // Returns a map with 'success', 'imageCount', and 'destinationPath'.
  Future<Map<String, dynamic>?> extractZipFile({
    required String contentUri,
    required String destinationPath,
    Function(int processed, int total, int imageCount, String currentFile)?
    onProgress,
  }) {
    throw UnimplementedError('extractZipFile() has not been implemented.');
  }

  // Start a system download
  Future<String?> startDownload({
    required String url,
    required String fileName,
    String? destinationDir, // Optional: Subdirectory in Downloads
    String? savePath, // Optional: Absolute path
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
    throw UnimplementedError('startDownload() has not been implemented.');
  }

  Future<bool> deleteContentUri(String uri) {
    throw UnimplementedError('deleteContentUri() has not been implemented.');
  }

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
  }) => throw UnimplementedError('startHlsDownload');

  Future<bool> cancelHlsDownload(String downloadId) =>
      throw UnimplementedError('cancelHlsDownload');

  Future<Map<String, dynamic>?> getHlsDownloadEnvironment({
    String? outputDir,
  }) => throw UnimplementedError('getHlsDownloadEnvironment');

  Future<Map<String, dynamic>?> fetchHlsPlaylist({
    required String url,
    required String sourceUrl,
    String? referer,
    Map<String, String> headers = const {},
    bool unmeteredOnly = false,
  }) => throw UnimplementedError('fetchHlsPlaylist');

  /// Queries progress for a progressive or HLS download.
  Future<Map<String, dynamic>?> getDownloadStatus(String downloadId) {
    throw UnimplementedError('getDownloadStatus() has not been implemented.');
  }

  // Convert a list of images to a PDF file natively
  Future<Map<String, dynamic>?> convertImagesToPdf({
    required List<String> imagePaths,
    required String outputPath,
    Function(int progress, String message)? onProgress,
  }) {
    throw UnimplementedError('convertImagesToPdf() has not been implemented.');
  }

  // Cancel an in-flight native PDF conversion (e.g. user left the queue).
  // Best-effort: no-op when nothing is running. When [outputPath] is given
  // only that conversion is cancelled, otherwise every in-flight PDF convert
  // is aborted. Cancelled converts complete with PDF_CONVERSION_CANCELLED.
  Future<void> cancelConvertPdf({String? outputPath}) {
    throw UnimplementedError('cancelConvertPdf() has not been implemented.');
  }

  // Open a URL in a native WebView (Custom Tabs on Android)
  Future<void> openWebView({
    required String url,
    bool enableJavaScript = true,
    String? backgroundColor,
    String? textColor,
  }) {
    throw UnimplementedError('openWebView() has not been implemented.');
  }

  /// Open [url] in an in-app dialog `android.webkit.WebView` that shares
  /// the `CookieManager` jar with the proxy WebViews (unlike a Custom Tab,
  /// whose cookie jar is isolated). Completes with true only when the user
  /// dismisses the dialog — await it before retrying challenged requests.
  Future<bool> openInteractiveWebView({
    required String url,
    String? userAgent,
    String? title,
    String? backgroundColor,
    String? textColor,
  }) {
    throw UnimplementedError(
      'openInteractiveWebView() has not been implemented.',
    );
  }

  /// Play [url] in the app's own video player screen.
  ///
  /// Use this for chapter video, not [openWebView]: a Custom Tab cannot send
  /// request headers, and a hotlink-protected host (cossora.stream) rejects
  /// the request without the embedder's origin as `Referer`. [referer] is that
  /// origin. [openInBrowserLabel] is passed only when a browser would actually
  /// work — omit it for a protected host rather than offering a dead action.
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
    throw UnimplementedError('openVideoPlayer() has not been implemented.');
  }

  /// Play a chapter's structured [sources] in [VideoPlayerActivity] with
  /// in-player source/quality switching and optional [fallbackPageUrl].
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
    String? sourceId,
    String? orientationMode,
    Map<String, int>? themeColors,
  }) {
    throw UnimplementedError('openVideoPlaylist() has not been implemented.');
  }

  /// Play a chapter's structured [sources] in [VideoPlayerActivity] with
  /// progress tracking bound to [sessionId] and optional [initialPositionMs].
  /// Completes with the terminal progress snapshot when the player exits.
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
    throw UnimplementedError(
      'openTrackedVideoPlaylist() has not been implemented.',
    );
  }

  /// Broadcast stream of progress snapshots emitted by the native player via
  /// `kuron_native/video_progress`.
  Stream<Map<String, dynamic>> get videoProgressEvents {
    throw UnimplementedError('videoProgressEvents has not been implemented.');
  }

  /// Broadcast stream of secret-safe Web Page diagnostics emitted by the
  /// native video player via `kuron_native/video_diagnostic`.
  Stream<Map<String, dynamic>> get videoDiagnosticEvents {
    throw UnimplementedError('videoDiagnosticEvents has not been implemented.');
  }

  /// Opt-in gate for native diagnostic collection (Item #227).
  /// Default no-op so platform fakes that extend this interface keep
  /// working; the method-channel implementation forwards to Kotlin,
  /// where collection is OFF by default.
  Future<void> setVideoDiagnosticsEnabled(bool enabled) async {}

  // Clears all cookies from the native WebView.
  Future<void> clearCookies() {
    throw UnimplementedError('clearCookies() has not been implemented.');
  }

  // Per-request headless WebView for the WebView proxy engine (comix /
  // mangafire cipher capture). Loads [html] with [bootstrapScript] injected,
  // evaluates [captureScript] on page events + poll, resolves with the JSON
  // string posted to the [bridgeName] bridge. The WebView is destroyed after
  // exactly one settlement.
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
    throw UnimplementedError('runProxyWebView() has not been implemented.');
  }

  /// Aborts an in-flight [runProxyWebView] request identified by
  /// [bridgeName], destroying its WebView. Unknown or already-settled
  /// bridge names are ignored.
  Future<void> cancelProxyWebView({required String bridgeName}) {
    throw UnimplementedError('cancelProxyWebView() has not been implemented.');
  }

  /// Sniffs playable video stream URLs (`.m3u8`, `.mp4`, `.webm`) from [url]
  /// using an offscreen native WebView with ad/popunder blocking.
  ///
  /// Returns a list of stream maps containing `url`, `referer`, `userAgent`,
  /// and `mimeHint`.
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
    throw UnimplementedError('sniffVideoStreams() has not been implemented.');
  }

  Future<bool> cancelSniffVideoStreams({required String requestId}) {
    throw UnimplementedError(
      'cancelSniffVideoStreams() has not been implemented.',
    );
  }

  Future<void> clearAnimatedWebPCache() {
    throw UnimplementedError(
      'clearAnimatedWebPCache() has not been implemented.',
    );
  }

  // Prepare/generate a thumbnail for an animated WebP while optionally
  // reporting byte-level download progress from the native side.
  ///
  // [requestId] — if provided, allows this call to be cancelled via
  // [cancelWebPThumbnail] from the widget's dispose method.
  Future<Object?> getThumbnailForWebP({
    required String url,
    String? filePath,
    Map<String, String> headers = const {},
    String? requestId,
    int? targetWidth,
    Function(int receivedBytes, int? totalBytes)? onProgress,
  }) {
    throw UnimplementedError('getThumbnailForWebP() has not been implemented.');
  }

  // Open a PDF file in a native reader/viewer
  Future<void> openPdf({
    required String filePath,
    String? title,
    int? startPage,
    String? backgroundColor,
    String? textColor,
  }) {
    throw UnimplementedError('openPdf() has not been implemented.');
  }

  // Open a local AVIF image with an external Android image/gallery app.
  Future<void> openAvif({required String filePath}) {
    throw UnimplementedError('openAvif() has not been implemented.');
  }

  // Convert local AVIF file into WebP via native FFmpeg.
  // Returns output path on success or null on failure.
  // [onProgress] receives 0.0–1.0 conversion progress when the native side
  // can determine the input duration; null/absent means indeterminate.
  Future<String?> convertAvifToWebP({
    required String inputPath,
    int quality = 45,
    String? outputPath,
    void Function(double progress)? onProgress,
  }) {
    throw UnimplementedError('convertAvifToWebP() has not been implemented.');
  }

  // Cancel every in-flight AVIF→WebP conversion (e.g. reader closed).
  // Best-effort: no-op when nothing is running. Pending convert calls
  // settle with null so their waiters clean up normally.
  Future<void> cancelAllAvifConverts() {
    throw UnimplementedError(
      'cancelAllAvifConverts() has not been implemented.',
    );
  }

  /// Open a native WebView Activity for login/verification
  ///
  /// [url] The initial URL to load.
  /// [successUrlFilters] List of URL substrings that indicate success.
  /// [initialCookie] Optional initial cookie string to sync session.
  /// [userAgent] Optional user agent string.
  ///
  /// Returns a Map with `cookies` (List< String >), `userAgent` (String),
  /// optional DOM-derived fields like `currentUrl` / `resolvedImageUrl`,
  /// and `success` (bool).
  ///
  /// [readerSession] marks a visible-reader session (default off): Back/Up
  /// with no history reports `cancelled` instead of finishing with an empty
  /// success payload. Login/repair flows leave it off.
  ///
  /// [contentHideSelectors] carries validated declarative ad-slot tokens
  /// (see `ReaderContentFilter`); null/empty disables filtering. Enforced
  /// on the visible route only, never for login/repair/challenge flows.
  Future<Map<String, dynamic>?> showLoginWebView({
    required String url,
    List<String>? successUrlFilters,
    String? initialCookie,
    String? userAgent,
    String? autoCloseOnCookie,
    String? ssoRedirectUrl, // NEW
    List<String>? domImageSelectors,
    List<String>? domImageAttributes,
    List<String>? domLinkSelectors,
    List<String>? captureRequestPatterns,
    List<String>? allowRequestPatterns,
    String? pageFinishedScript,
    bool blockNetworkImages = false,
    bool readerSession = false,
    List<String>? contentHideSelectors,
    bool enableAdBlock = false, // NEW
    bool clearCookies = false,
    String? backgroundColor,
    String? textColor,
  }) {
    throw UnimplementedError('showLoginWebView() has not been implemented.');
  }

  // Open a native WebView Activity for CAPTCHA solving and return token.
  ///
  // Returns a Map with:
  // - `success` (bool)
  // - `token` (String?)
  // - `errorCode` (String?)
  // - `errorMessage` (String?)
  Future<Map<String, dynamic>?> showCaptchaWebView({
    required String provider,
    required String siteKey,
    String? baseUrl,
    String? backgroundColor,
    String? textColor,
  }) {
    throw UnimplementedError('showCaptchaWebView() has not been implemented.');
  }

  // Set DNS over HTTPS provider.
  // Provider values: -1 (disabled), 1 (Cloudflare), 2 (Google), 3 (AdGuard), 4 (Quad9)
  Future<bool> setDohProvider(int provider) {
    throw UnimplementedError('setDohProvider() has not been implemented.');
  }

  // Create headless WebView (no UI, no Activity) to execute JS and return result.
  // Replicates Tachiyomi's getClearance() approach.
  Future<String?> headlessGetClearance({
    required String url,
    required String script,
    int timeoutMs = 10000,
  }) {
    throw UnimplementedError(
      'headlessGetClearance() has not been implemented.',
    );
  }

  // Write cookies into the native WebView cookie store (shared with
  // headless loads).
  Future<bool?> setCookies({required String url, required String cookies}) {
    throw UnimplementedError('setCookies() has not been implemented.');
  }

  // Read cookies from the native WebView cookie store for [url].
  // Returns the raw `name=value; ...` header value, or null/empty when
  // the store has none. Used to give direct Dio calls the same session
  // the proxied WebView already holds (e.g. comix `/api/v1/manga`
  // answers 403 `missing_token` without it).
  Future<String?> getCookies({required String url}) {
    throw UnimplementedError('getCookies() has not been implemented.');
  }

  // Get current DNS over HTTPS provider.
  // Returns: -1 (disabled), 1 (Cloudflare), 2 (Google), 3 (AdGuard), 4 (Quad9)
  Future<int> getDohProvider() {
    throw UnimplementedError('getDohProvider() has not been implemented.');
  }

  // Make HTTP request using native OkHttp with DoH support.
  // Returns map with 'statusCode', 'body', and 'headers'.
  Future<Map<String, dynamic>> makeHttpRequest({
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
  }) {
    throw UnimplementedError('makeHttpRequest() has not been implemented.');
  }

  // Gets the clearance token headlessly
  Future<Map<String, dynamic>?> getHeadlessClearance({
    required String url,
    String? userAgent,
  }) {
    throw UnimplementedError(
      'getHeadlessClearance() has not been implemented.',
    );
  }

  // Solves clearance with a real user browser (headed Chromium driven over
  // CDP) and returns the minted token. macOS-only: other platforms have no
  // native implementation and callers must treat any error as "unsupported".
  //
  // Download binary data (images, files) using native OkHttp with DoH support.
  // Returns raw bytes.
  Future<Uint8List> downloadBinary({
    required String url,
    Map<String, String>? headers,
  }) {
    throw UnimplementedError('downloadBinary() has not been implemented.');
  }

  // Get app DNS provider state with richer details.
  // Returns map with 'currentProvider', 'providerName', 'isEnabled'.
  Future<Map<String, dynamic>> getDnsProviderState() {
    throw UnimplementedError('getDnsProviderState() has not been implemented.');
  }

  // Get device-level Android Private DNS diagnostics.
  // Returns map with 'isActive', 'serverName', optional 'reason'.
  Future<Map<String, dynamic>?> getPrivateDnsDiagnostics() {
    throw UnimplementedError(
      'getPrivateDnsDiagnostics() has not been implemented.',
    );
  }

  // Cancel an in-flight [getThumbnailForWebP] request by [requestId].
  Future<void> cancelWebPThumbnail(String requestId) {
    throw UnimplementedError('cancelWebPThumbnail() has not been implemented.');
  }

  // Open Android DNS-related system settings with fallback.
  Future<bool> openDnsSettings() {
    throw UnimplementedError('openDnsSettings() has not been implemented.');
  }

  // Detect manga speech bubbles using on-device ONNX model.
  // Returns list of {x, y, w, h, confidence} maps.
  Future<List<Map<String, dynamic>>?> detectBubbles({
    required Uint8List imageBytes,
    required int imageWidth,
    required int imageHeight,
  }) {
    throw UnimplementedError('detectBubbles() has not been implemented.');
  }

  /// Runtime ONNX model status: {state, bytesReceived, totalBytes, version,
  /// sizeBytes, fileName, errorCode, errorMessage}. See [OnnxModelManager].
  Future<Map<String, dynamic>?> getModelStatus({String? version}) {
    throw UnimplementedError('getModelStatus() has not been implemented.');
  }

  /// Start (or resume) the model download. Ack-only; poll [getModelStatus].
  Future<bool> startModelDownload({
    required String url,
    required String sha256,
  }) {
    throw UnimplementedError('startModelDownload() has not been implemented.');
  }

  Future<bool> cancelModelDownload() {
    throw UnimplementedError('cancelModelDownload() has not been implemented.');
  }

  /// Delete the downloaded model file. Returns true when a file was removed.
  Future<bool> deleteModel() {
    throw UnimplementedError('deleteModel() has not been implemented.');
  }

  /// Compress [inputPath] to JPEG at [outputPath], downscaling the longest side
  /// to [maxDimension] if larger. Returns true on success.
  Future<bool> compressImageFile({
    required String inputPath,
    required String outputPath,
    int maxDimension = 1600,
    int quality = 85,
  }) {
    throw UnimplementedError('compressImageFile() has not been implemented.');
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
    throw UnimplementedError(
      'buildBubbleMosaicFile() has not been implemented.',
    );
  }

  /// Decode frame 0 of [inputPath] and write a JPEG preview to [outputPath].
  Future<bool> decodeStaticPreviewFile({
    required String inputPath,
    required String outputPath,
    int quality = 85,
  }) {
    throw UnimplementedError(
      'decodeStaticPreviewFile() has not been implemented.',
    );
  }
}
