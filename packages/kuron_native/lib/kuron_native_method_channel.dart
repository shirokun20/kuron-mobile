import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'kuron_native_platform_interface.dart';
import 'src/jni/kuron_jni_bridge.dart';

// An implementation of [KuronNativePlatform] that uses method channels.
class MethodChannelKuronNative extends KuronNativePlatform {
  // The method channel used to interact with the native platform.
  @visibleForTesting
  final methodChannel = const MethodChannel('kuron_native');

  @visibleForTesting
  final videoProgressChannel = const EventChannel(
    'kuron_native/video_progress',
  );

  @visibleForTesting
  final videoDiagnosticChannel = const EventChannel(
    'kuron_native/video_diagnostic',
  );

  Stream<Map<String, dynamic>>? _videoProgressStream;
  Stream<Map<String, dynamic>>? _videoDiagnosticStream;

  // Progress callback for PDF conversion
  Function(int progress, String message)? _onPdfProgress;

  // Progress callback for ZIP extraction
  Function(int processed, int total, int imageCount, String currentFile)?
  _onZipExtractionProgress;

  // Progress callbacks for native animated-WebP thumbnail preparation.
  final Map<String, Function(int receivedBytes, int? totalBytes)>
  _onWebPThumbnailProgress =
      <String, Function(int receivedBytes, int? totalBytes)>{};
  // Progress callbacks for AVIF→WebP conversion, keyed by output path.
  // A list (not single) because the reader dedupes concurrent conversions
  // of the same file: every waiter gets progress events.
  final Map<String, List<void Function(double progress)>>
  _onAvifConvertProgress = <String, List<void Function(double progress)>>{};
  // In-flight native conversions keyed by output path. Concurrent callers
  // share one run (see convertAvifToWebP).
  final Map<String, Future<String?>> _inflightAvifConverts =
      <String, Future<String?>>{};
  static int _nextWebPThumbnailRequestId = 0;

  // Constructor
  MethodChannelKuronNative() {
    methodChannel.setMethodCallHandler(_handleMethodCall);
  }

  @visibleForTesting
  Future<void> handleMethodCallForTest(MethodCall call) =>
      _handleMethodCall(call);

  Future<void> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onProgress') {
      if (_onPdfProgress != null) {
        try {
          final args = call.arguments as Map;
          final progress = (args['progress'] as num).toInt();
          final message = args['message'] as String;

          _onPdfProgress!(progress, message);
        } catch (e) {
          // Silently ignore or log if needed
          // print('Error handling onProgress: $e');
        }
      }
    } else if (call.method == 'onZipExtractionProgress') {
      if (_onZipExtractionProgress != null) {
        try {
          final args = call.arguments as Map;
          final processed = (args['processed'] as num).toInt();
          final total = (args['total'] as num).toInt();
          final imageCount = (args['imageCount'] as num).toInt();
          final currentFile = args['currentFile'] as String;

          _onZipExtractionProgress!(processed, total, imageCount, currentFile);
        } catch (e) {
          // Silently ignore or log if needed
          // print('Error handling onZipExtractionProgress: $e');
        }
      }
    } else if (call.method == 'onWebPThumbnailProgress') {
      try {
        final args = call.arguments as Map;
        final requestId = args['requestId'] as String?;
        if (requestId == null) return;

        final callback = _onWebPThumbnailProgress[requestId];
        if (callback == null) return;

        final receivedBytes = (args['receivedBytes'] as num?)?.toInt() ?? 0;
        final totalRaw = args['totalBytes'];
        final totalBytes = totalRaw is num && totalRaw > 0
            ? totalRaw.toInt()
            : null;

        callback(receivedBytes, totalBytes);
      } catch (e) {
        // Silently ignore or log if needed
        // print('Error handling onWebPThumbnailProgress: $e');
      }
    } else if (call.method == 'onAvifConvertProgress') {
      try {
        final args = call.arguments as Map;
        final outputPath = args['outputPath'] as String?;
        if (outputPath == null) return;

        final callbacks = _onAvifConvertProgress[outputPath];
        if (callbacks == null || callbacks.isEmpty) return;

        final raw = args['progress'];
        final progress = raw is num ? raw.toDouble().clamp(0.0, 1.0) : null;
        if (progress == null) return;

        for (final callback in List.of(callbacks)) {
          callback(progress);
        }
      } catch (e) {
        // Silently ignore or log if needed
        // print('Error handling onAvifConvertProgress: $e');
      }
    }
  }

  @override
  Future<String?> getPlatformVersion() async {
    final version = await methodChannel.invokeMethod<String>(
      'getPlatformVersion',
    );
    return version;
  }

  @override
  Future<Map<Object?, Object?>?> getSystemInfo(String type) async {
    // Fase 1.1: seam evaluated BEFORE any JNI symbol is touched so host
    // tests fall back to the channel instead of crashing.
    if (KuronJniBridge.useJni) {
      try {
        return await KuronJniBridge.getSystemInfo(type);
      } on PlatformException {
        rethrow;
      } catch (_) {
        // JNI unavailable (host test) or unexpected native failure:
        // fall through to the MethodChannel path.
      }
    }
    final result = await methodChannel.invokeMethod('getSystemInfo', {
      'type': type,
    });
    return result as Map<Object?, Object?>?;
  }

  @override
  Future<String?> pickDirectory() async {
    final path = await methodChannel.invokeMethod<String>('pickDirectory');
    return path;
  }

  @override
  Future<String?> pickTextFile({String? mimeType}) async {
    final content = await methodChannel.invokeMethod<String>('pickTextFile', {
      'mimeType': mimeType,
    });
    return content;
  }

  @override
  Future<Uint8List?> pickBinaryFile({String? mimeType}) async {
    final bytes = await methodChannel.invokeMethod<Uint8List>(
      'pickBinaryFile',
      {'mimeType': mimeType},
    );
    return bytes;
  }

  @override
  Future<String?> pickZipFile() async {
    final uri = await methodChannel.invokeMethod<String>('pickZipFile');
    return uri;
  }

  @override
  Future<List<String>?> pickZipFiles() async {
    final uris = await methodChannel.invokeMethod<List<dynamic>>(
      'pickZipFiles',
    );
    return uris?.whereType<String>().toList(growable: false);
  }

  @override
  Future<Uint8List?> readZipBytes(String contentUri) async {
    final bytes = await methodChannel.invokeMethod<Uint8List>('readZipBytes', {
      'contentUri': contentUri,
    });
    return bytes;
  }

  @override
  Future<String?> getZipDisplayName(String contentUri) async {
    final name = await methodChannel.invokeMethod<String>('getZipDisplayName', {
      'contentUri': contentUri,
    });
    return name;
  }

  @override
  Future<Map<String, dynamic>?> extractZipFile({
    required String contentUri,
    required String destinationPath,
    Function(int processed, int total, int imageCount, String currentFile)?
    onProgress,
  }) async {
    _onZipExtractionProgress = onProgress;
    try {
      final result = await methodChannel.invokeMapMethod<String, dynamic>(
        'extractZipFile',
        {'contentUri': contentUri, 'destinationPath': destinationPath},
      );
      return result;
    } finally {
      _onZipExtractionProgress = null;
    }
  }

  @override
  Future<String?> startDownload({
    required String url,
    required String fileName,
    String? destinationDir,
    String? savePath,
    String? outputDir,
    String? title,
    String? description,
    String? mimeType,
    String? cookie,
    String? userAgent,
    String? referer,
    String? sourceId,
    String? contentId,
  }) async {
    final downloadId = await methodChannel.invokeMethod<String>(
      'startDownload',
      {
        'url': url,
        'fileName': fileName,
        'destinationDir': destinationDir,
        'savePath': savePath,
        'outputDir': outputDir,
        'title': title,
        'description': description,
        'mimeType': mimeType,
        'cookie': cookie,
        'userAgent': userAgent,
        'referer': referer,
        'sourceId': sourceId,
        'contentId': contentId,
      },
    );
    return downloadId;
  }

  @override
  Future<bool> deleteContentUri(String uri) async {
    final deleted = await methodChannel.invokeMethod<bool>('deleteContentUri', {
      'uri': uri,
    });
    return deleted ?? false;
  }

  @override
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
  }) => methodChannel.invokeMethod<String>('startHlsDownload', {
    'url': url,
    'fileName': fileName,
    'audioUrl': audioUrl,
    'sourceUrl': sourceUrl,
    'outputDir': outputDir,
    'referer': referer,
    'headers': headers,
    'estimatedBytes': estimatedBytes,
    'unmeteredOnly': unmeteredOnly,
    'notifyOnTerminal': notifyOnTerminal,
  });

  @override
  Future<bool> cancelHlsDownload(String downloadId) async =>
      await methodChannel.invokeMethod<bool>('cancelHlsDownload', {
        'downloadId': downloadId,
      }) ??
      false;

  @override
  Future<Map<String, dynamic>?> getHlsDownloadEnvironment({
    String? outputDir,
  }) => methodChannel.invokeMapMethod<String, dynamic>(
    'getHlsDownloadEnvironment',
    {'outputDir': outputDir},
  );

  @override
  Future<Map<String, dynamic>?> fetchHlsPlaylist({
    required String url,
    required String sourceUrl,
    String? referer,
    Map<String, String> headers = const {},
    bool unmeteredOnly = false,
  }) => methodChannel.invokeMapMethod<String, dynamic>('fetchHlsPlaylist', {
    'url': url,
    'sourceUrl': sourceUrl,
    'referer': referer,
    'headers': headers,
    'unmeteredOnly': unmeteredOnly,
  });

  @override
  Future<Map<String, dynamic>?> getDownloadStatus(String downloadId) async {
    return await methodChannel.invokeMapMethod<String, dynamic>(
      'getDownloadStatus',
      {'downloadId': downloadId},
    );
  }

  @override
  Future<Map<String, dynamic>?> convertImagesToPdf({
    required List<String> imagePaths,
    required String outputPath,
    Function(int progress, String message)? onProgress,
  }) async {
    _onPdfProgress = onProgress;
    try {
      final result = await methodChannel.invokeMapMethod<String, dynamic>(
        'convertImagesToPdf',
        {'imagePaths': imagePaths, 'outputPath': outputPath},
      );
      return result;
    } finally {
      _onPdfProgress = null;
    }
  }

  @override
  Future<void> cancelConvertPdf({String? outputPath}) {
    return methodChannel.invokeMethod<void>('cancelConvertPdf', {
      'outputPath': outputPath,
    });
  }

  @override
  Future<void> openWebView({
    required String url,
    bool enableJavaScript = true,
    String? backgroundColor,
    String? textColor,
  }) async {
    await methodChannel.invokeMethod('openWebView', {
      'url': url,
      'enableJavaScript': enableJavaScript,
      'backgroundColor': backgroundColor,
      'textColor': textColor,
    });
  }

  @override
  Future<bool> openInteractiveWebView({
    required String url,
    String? userAgent,
    String? title,
    String? backgroundColor,
    String? textColor,
  }) async {
    final result = await methodChannel.invokeMethod<bool>(
      'openInteractiveWebView',
      {
        'url': url,
        'userAgent': userAgent,
        'title': title,
        'backgroundColor': backgroundColor,
        'textColor': textColor,
      },
    );
    return result ?? false;
  }

  @override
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
  }) async {
    final strip = webSourceStripSelector?.trim();
    final orientation = orientationMode?.trim().toLowerCase();
    await methodChannel.invokeMethod('openVideoPlayer', {
      'url': url,
      'referer': referer,
      'title': title,
      'openInBrowserLabel': openInBrowserLabel,
      'copyLinkLabel': copyLinkLabel,
      if (subtitles.isNotEmpty) 'subtitles': subtitles,
      if (strip != null && strip.isNotEmpty) 'webSourceStripSelector': strip,
      if (webSourceHostKeywords.isNotEmpty)
        'webSourceHostKeywords': webSourceHostKeywords,
      if (extraAdHosts.isNotEmpty) 'extraAdHosts': extraAdHosts,
      if (webAllowedHosts.isNotEmpty) 'webAllowedHosts': webAllowedHosts,
      if (fallbackReferer != null && fallbackReferer.trim().isNotEmpty)
        'fallbackReferer': fallbackReferer.trim(),
      if (webHeaders.isNotEmpty) 'webHeaders': webHeaders,
      if (webBaseHost != null && webBaseHost.trim().isNotEmpty)
        'webBaseHost': webBaseHost.trim(),
      if (webBaseOrigin != null && webBaseOrigin.trim().isNotEmpty)
        'webBaseOrigin': webBaseOrigin.trim(),
      if (webRequiresBypass) 'webRequiresBypass': true,
      if (webBypassUserAgent != null && webBypassUserAgent.trim().isNotEmpty)
        'webBypassUserAgent': webBypassUserAgent.trim(),
      if (sourceId != null && sourceId.trim().isNotEmpty) 'sourceId': sourceId,
      if (orientation != null && orientation.isNotEmpty)
        'orientationMode': orientation,
      if (themeColors != null && themeColors.isNotEmpty)
        'themeColors': themeColors,
    });
  }

  @override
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
  }) async {
    final strip = webSourceStripSelector?.trim();
    final orientation = orientationMode?.trim().toLowerCase();
    await methodChannel.invokeMethod('openVideoPlaylist', {
      'sources': sources,
      'selectedSourceId': selectedSourceId,
      'fallbackPageUrl': fallbackPageUrl,
      if (rescueFallbackPageUrl != null &&
          rescueFallbackPageUrl.trim().isNotEmpty)
        'rescueFallbackPageUrl': rescueFallbackPageUrl.trim(),
      'title': title,
      'sourcesLabel': sourcesLabel,
      'openInBrowserLabel': openInBrowserLabel,
      'copyLinkLabel': copyLinkLabel,
      if (strip != null && strip.isNotEmpty) 'webSourceStripSelector': strip,
      if (webSourceHostKeywords.isNotEmpty)
        'webSourceHostKeywords': webSourceHostKeywords,
      if (extraAdHosts.isNotEmpty) 'extraAdHosts': extraAdHosts,
      if (webAllowedHosts.isNotEmpty) 'webAllowedHosts': webAllowedHosts,
      if (fallbackReferer != null && fallbackReferer.trim().isNotEmpty)
        'fallbackReferer': fallbackReferer.trim(),
      if (webHeaders.isNotEmpty) 'webHeaders': webHeaders,
      if (webBaseHost != null && webBaseHost.trim().isNotEmpty)
        'webBaseHost': webBaseHost.trim(),
      if (webBaseOrigin != null && webBaseOrigin.trim().isNotEmpty)
        'webBaseOrigin': webBaseOrigin.trim(),
      if (webRequiresBypass) 'webRequiresBypass': true,
      if (webBypassUserAgent != null && webBypassUserAgent.trim().isNotEmpty)
        'webBypassUserAgent': webBypassUserAgent.trim(),
      if (sourceId != null && sourceId.trim().isNotEmpty) 'sourceId': sourceId,
      if (orientation != null && orientation.isNotEmpty)
        'orientationMode': orientation,
      if (themeColors != null && themeColors.isNotEmpty)
        'themeColors': themeColors,
    });
  }

  @override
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
  }) async {
    final strip = webSourceStripSelector?.trim();
    final orientation = orientationMode?.trim().toLowerCase();
    final result = await methodChannel.invokeMapMethod<String, dynamic>(
      'openTrackedVideoPlaylist',
      {
        'sessionId': sessionId,
        'sources': sources,
        'initialPositionMs': initialPositionMs < 0 ? 0 : initialPositionMs,
        'selectedSourceId': selectedSourceId,
        'fallbackPageUrl': fallbackPageUrl,
        if (rescueFallbackPageUrl != null &&
            rescueFallbackPageUrl.trim().isNotEmpty)
          'rescueFallbackPageUrl': rescueFallbackPageUrl.trim(),
        'title': title,
        'sourcesLabel': sourcesLabel,
        'openInBrowserLabel': openInBrowserLabel,
        'copyLinkLabel': copyLinkLabel,
        if (strip != null && strip.isNotEmpty) 'webSourceStripSelector': strip,
        if (webSourceHostKeywords.isNotEmpty)
          'webSourceHostKeywords': webSourceHostKeywords,
        if (extraAdHosts.isNotEmpty) 'extraAdHosts': extraAdHosts,
        if (webAllowedHosts.isNotEmpty) 'webAllowedHosts': webAllowedHosts,
        if (fallbackReferer != null && fallbackReferer.trim().isNotEmpty)
          'fallbackReferer': fallbackReferer.trim(),
        if (webHeaders.isNotEmpty) 'webHeaders': webHeaders,
        if (webBaseHost != null && webBaseHost.trim().isNotEmpty)
          'webBaseHost': webBaseHost.trim(),
        if (webBaseOrigin != null && webBaseOrigin.trim().isNotEmpty)
          'webBaseOrigin': webBaseOrigin.trim(),
        if (webRequiresBypass) 'webRequiresBypass': true,
        if (webBypassUserAgent != null && webBypassUserAgent.trim().isNotEmpty)
          'webBypassUserAgent': webBypassUserAgent.trim(),
        if (sourceId != null && sourceId.trim().isNotEmpty)
          'sourceId': sourceId,
        if (orientation != null && orientation.isNotEmpty)
          'orientationMode': orientation,
        if (themeColors != null && themeColors.isNotEmpty)
          'themeColors': themeColors,
      },
    );
    return result;
  }

  @override
  Stream<Map<String, dynamic>> get videoProgressEvents {
    return _videoProgressStream ??= videoProgressChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => Map<String, dynamic>.from(event as Map));
  }

  @override
  Stream<Map<String, dynamic>> get videoDiagnosticEvents {
    return _videoDiagnosticStream ??= videoDiagnosticChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => Map<String, dynamic>.from(event as Map));
  }

  @override
  Future<void> setVideoDiagnosticsEnabled(bool enabled) async {
    await methodChannel.invokeMethod('setVideoDiagnosticsEnabled', {
      'enabled': enabled,
    });
  }

  @override
  Future<void> openPdf({
    required String filePath,
    String? title,
    int? startPage,
    String? backgroundColor,
    String? textColor,
  }) async {
    await methodChannel.invokeMethod('openPdf', {
      'filePath': filePath,
      'title': title,
      'startPage': startPage,
      'backgroundColor': backgroundColor,
      'textColor': textColor,
    });
  }

  @override
  Future<void> openAvif({required String filePath}) async {
    await methodChannel.invokeMethod('openAvif', {'filePath': filePath});
  }

  @override
  Future<String?> convertAvifToWebP({
    required String inputPath,
    int quality = 45,
    String? outputPath,
    void Function(double progress)? onProgress,
  }) {
    // Key callbacks by the requested output path — the same key the native
    // side echoes back with each progress event. Null outputPath means the
    // native side picks the path, so no progress routing is possible.
    final progressKey = outputPath;
    // Concurrent conversions of the same file share one native run (ffmpeg
    // costs ~30s per animated AVIF): every waiter registers its own
    // progress callback and awaits the same in-flight future.
    if (onProgress != null && progressKey != null) {
      (_onAvifConvertProgress[progressKey] ??= []).add(onProgress);
    }
    Future<String?> outcome;
    try {
      final existing = progressKey != null
          ? _inflightAvifConverts[progressKey]
          : null;
      if (existing != null) {
        outcome = existing;
      } else {
        final started = methodChannel.invokeMapMethod<String, dynamic>(
          'convertAvifToWebP',
          {
            'inputPath': inputPath,
            'quality': quality,
            'outputPath': outputPath,
          },
        );
        final shared = started.then((result) {
          final path = result?['outputPath'];
          return path is String && path.isNotEmpty ? path : null;
        });
        if (progressKey != null) {
          _inflightAvifConverts[progressKey] = shared;
        }
        outcome = shared;
      }
    } catch (_) {
      _dropAvifConvertState(progressKey, onProgress, null);
      rethrow;
    }
    // Drop our callback (and the in-flight entry, if still ours) only after
    // the shared run settles — a `finally` here would run before any event.
    return outcome.whenComplete(
      () => _dropAvifConvertState(progressKey, onProgress, outcome),
    );
  }

  @override
  Future<void> cancelAllAvifConverts() async {
    // Drop local progress routing: no page is listening anymore. The shared
    // in-flight entries stay so a late re-request joins the dying run and
    // gets a clean null instead of starting a second native ffmpeg run.
    _onAvifConvertProgress.clear();
    await methodChannel.invokeMethod<void>('cancelAllAvifConverts');
  }

  void _dropAvifConvertState(
    String? progressKey,
    void Function(double progress)? onProgress,
    Future<String?>? owned,
  ) {
    if (progressKey == null) return;
    if (owned != null && identical(_inflightAvifConverts[progressKey], owned)) {
      _inflightAvifConverts.remove(progressKey);
    }
    if (onProgress != null) {
      final callbacks = _onAvifConvertProgress[progressKey];
      callbacks?.remove(onProgress);
      if (callbacks != null && callbacks.isEmpty) {
        _onAvifConvertProgress.remove(progressKey);
      }
    }
  }

  @override
  Future<void> clearCookies() async {
    await methodChannel.invokeMethod<void>('clearCookies');
  }

  @override
  Future<void> clearAnimatedWebPCache() async {
    await methodChannel.invokeMethod<void>('clearAnimatedWebPCache');
  }

  @override
  Future<Object?> getThumbnailForWebP({
    required String url,
    String? filePath,
    Map<String, String> headers = const {},
    String? requestId,
    int? targetWidth,
    Function(int receivedBytes, int? totalBytes)? onProgress,
  }) async {
    final resolvedRequestId =
        requestId ??
        'webp_thumb_${DateTime.now().microsecondsSinceEpoch}_${_nextWebPThumbnailRequestId++}';
    final filePathPayload = filePath != null
        ? <String, Object>{'filePath': filePath}
        : null;

    if (onProgress != null) {
      _onWebPThumbnailProgress[resolvedRequestId] = onProgress;
    }

    try {
      return await methodChannel.invokeMethod<Object>('getThumbnailForWebP', {
        'url': url,
        ...?filePathPayload,
        if (headers.isNotEmpty) 'headers': headers,
        'requestId': resolvedRequestId,
        if (targetWidth != null && targetWidth > 0) 'targetWidth': targetWidth,
      });
    } finally {
      _onWebPThumbnailProgress.remove(resolvedRequestId);
    }
  }

  @override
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
  }) async {
    final result = await methodChannel.invokeMapMethod<String, dynamic>(
      'showLoginWebView',
      {
        'url': url,
        'successUrlFilters': successUrlFilters,
        'initialCookie': initialCookie,
        'userAgent': userAgent,
        'autoCloseOnCookie': autoCloseOnCookie,
        'ssoRedirectUrl': ssoRedirectUrl,
        'domImageSelectors': domImageSelectors,
        'domImageAttributes': domImageAttributes,
        'domLinkSelectors': domLinkSelectors,
        'captureRequestPatterns': captureRequestPatterns,
        'allowRequestPatterns': allowRequestPatterns,
        'pageFinishedScript': pageFinishedScript,
        'blockNetworkImages': blockNetworkImages,
        'readerSession': readerSession,
        'contentHideSelectors': contentHideSelectors,
        'enableAdBlock': enableAdBlock,
        'clearCookies': clearCookies,
        'backgroundColor': backgroundColor,
        'textColor': textColor,
      },
    );
    return result;
  }

  @override
  Future<Map<String, dynamic>?> getHeadlessClearance({
    required String url,
    String? userAgent,
  }) async {
    final result = await methodChannel.invokeMapMethod<String, dynamic>(
      'getHeadlessClearance',
      {'url': url, 'userAgent': userAgent},
    );
    return result;
  }

  @override
  Future<Map<String, dynamic>?> showCaptchaWebView({
    required String provider,
    required String siteKey,
    String? baseUrl,
    String? backgroundColor,
    String? textColor,
  }) async {
    final result = await methodChannel.invokeMapMethod<String, dynamic>(
      'showCaptchaWebView',
      {
        'provider': provider,
        'siteKey': siteKey,
        'baseUrl': baseUrl,
        'backgroundColor': backgroundColor,
        'textColor': textColor,
      },
    );
    return result;
  }

  @override
  Future<String?> headlessGetClearance({
    required String url,
    required String script,
    int timeoutMs = 10000,
  }) async {
    return await methodChannel.invokeMethod<String>('headlessGetClearance', {
      'url': url,
      'script': script,
      'timeoutMs': timeoutMs,
    });
  }

  @override
  Future<bool?> setCookies({
    required String url,
    required String cookies,
  }) async {
    // Fase 1.2: Isolate.run keeps flush() off the UI isolate.
    if (KuronJniBridge.useJni) {
      try {
        return await KuronJniBridge.setCookies(url: url, cookies: cookies);
      } on PlatformException {
        rethrow;
      } catch (_) {
        // Fall through to the MethodChannel path.
      }
    }
    return await methodChannel.invokeMethod<bool>('setCookies', {
      'url': url,
      'cookies': cookies,
    });
  }

  @override
  Future<String?> getCookies({required String url}) async {
    if (KuronJniBridge.useJni) {
      try {
        return await KuronJniBridge.getCookies(url: url);
      } on PlatformException {
        rethrow;
      } catch (_) {
        // Fall through to the MethodChannel path.
      }
    }
    return await methodChannel.invokeMethod<String>('getCookies', {'url': url});
  }

  @override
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
  }) async {
    final result = await methodChannel.invokeMethod<String>('runProxyWebView', {
      'pageUrl': pageUrl,
      'html': html,
      'userAgent': userAgent,
      'allowedHosts': allowedHosts,
      'bridgeName': bridgeName,
      'errorBridgeName': errorBridgeName,
      'bootstrapScript': bootstrapScript,
      'captureScript': captureScript,
      'pollIntervalMs': pollIntervalMs,
      'extendDeadlineOnApiTraffic': extendDeadlineOnApiTraffic,
    });
    if (result == null) {
      throw StateError('runProxyWebView returned null');
    }
    return result;
  }

  @override
  Future<void> cancelProxyWebView({required String bridgeName}) async {
    await methodChannel.invokeMethod<void>('cancelProxyWebView', {
      'bridgeName': bridgeName,
    });
  }

  @override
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
  }) async {
    final result = await methodChannel.invokeListMethod<dynamic>(
      'sniffVideoStreams',
      {
        'url': url,
        'headers': headers,
        'timeoutMs': timeoutMs,
        'allowedHosts': allowedHosts,
        if (extraAdHosts.isNotEmpty) 'extraAdHosts': extraAdHosts,
        if (enforceAllowedHosts.isNotEmpty)
          'enforceAllowedHosts': enforceAllowedHosts,
        'sniffQueryStrip': ?sniffQueryStrip,
        if (sniffTriggerSelectors.isNotEmpty)
          'sniffTriggerSelectors': sniffTriggerSelectors,
        'profile': ?profile,
        'requestId': ?requestId,
      },
    );
    if (result == null) return const [];
    return result
        .whereType<Map<Object?, Object?>>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList(growable: false);
  }

  @override
  Future<bool> cancelSniffVideoStreams({required String requestId}) async {
    final result = await methodChannel.invokeMethod<bool>(
      'cancelSniffVideoStreams',
      {'requestId': requestId},
    );
    return result ?? false;
  }

  @override
  Future<bool> setDohProvider(int provider) async {
    final result = await methodChannel.invokeMethod<bool>('setDohProvider', {
      'provider': provider,
    });
    return result ?? false;
  }

  @override
  Future<int> getDohProvider() async {
    final result = await methodChannel.invokeMethod<int>('getDohProvider');
    return result ?? -1;
  }

  @override
  Future<Map<String, dynamic>> makeHttpRequest({
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
  }) async {
    final result = await methodChannel.invokeMapMethod<String, dynamic>(
      'makeHttpRequest',
      {'url': url, 'method': method, 'headers': headers, 'body': body},
    );
    return result ?? {};
  }

  @override
  Future<Uint8List> downloadBinary({
    required String url,
    Map<String, String>? headers,
  }) async {
    final result = await methodChannel.invokeMethod<Uint8List>(
      'downloadBinary',
      {'url': url, 'headers': headers},
    );
    return result ?? Uint8List(0);
  }

  @override
  Future<Map<String, dynamic>> getDnsProviderState() async {
    final result = await methodChannel.invokeMapMethod<String, dynamic>(
      'getDnsProviderState',
    );
    return result ??
        {'currentProvider': -1, 'providerName': 'Disabled', 'isEnabled': false};
  }

  @override
  Future<Map<String, dynamic>?> getPrivateDnsDiagnostics() async {
    return await methodChannel.invokeMapMethod<String, dynamic>(
      'getPrivateDnsDiagnostics',
    );
  }

  @override
  Future<void> cancelWebPThumbnail(String requestId) async {
    await methodChannel.invokeMethod<void>('cancelWebPThumbnail', {
      'requestId': requestId,
    });
  }

  @override
  Future<bool> openDnsSettings() async {
    final result = await methodChannel.invokeMethod<bool>('openDnsSettings');
    return result ?? false;
  }

  @override
  Future<List<Map<String, dynamic>>?> detectBubbles({
    required Uint8List imageBytes,
    required int imageWidth,
    required int imageHeight,
  }) async {
    // Fase 2.2: heavy inference stays off the UI isolate via Isolate.run.
    if (KuronJniBridge.useJni) {
      try {
        return await KuronJniBridge.detectBubbles(
          imageBytes: imageBytes,
          imageWidth: imageWidth,
          imageHeight: imageHeight,
        );
      } on PlatformException {
        rethrow;
      } catch (_) {
        // Fall through to the MethodChannel path.
      }
    }
    final raw = await methodChannel.invokeMethod('detectBubbles', {
      'imageBytes': imageBytes,
      'imageWidth': imageWidth,
      'imageHeight': imageHeight,
    });
    if (raw == null) return null;
    final list = raw as List<dynamic>;
    return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  @override
  Future<Map<String, dynamic>?> getModelStatus({String? version}) async {
    final raw = await methodChannel.invokeMethod('getModelStatus', {
      'version': version,
    });
    if (raw == null) return null;
    return Map<String, dynamic>.from(raw as Map);
  }

  @override
  Future<bool> startModelDownload({
    required String url,
    required String sha256,
  }) async {
    final result = await methodChannel.invokeMethod<bool>(
      'startModelDownload',
      {'url': url, 'sha256': sha256},
    );
    return result ?? false;
  }

  @override
  Future<bool> cancelModelDownload() async {
    final result = await methodChannel.invokeMethod<bool>(
      'cancelModelDownload',
    );
    return result ?? false;
  }

  @override
  Future<bool> deleteModel() async {
    final result = await methodChannel.invokeMethod<bool>('deleteModel');
    return result ?? false;
  }

  @override
  Future<bool> compressImageFile({
    required String inputPath,
    required String outputPath,
    int maxDimension = 1600,
    int quality = 85,
  }) async {
    final result = await methodChannel.invokeMethod<bool>('compressImageFile', {
      'inputPath': inputPath,
      'outputPath': outputPath,
      'maxDimension': maxDimension,
      'quality': quality,
    });
    return result ?? false;
  }

  @override
  Future<bool> buildBubbleMosaicFile({
    required String inputPath,
    required String outputPath,
    required List<Map<String, int>> boxes,
    int quality = 85,
    int capBytes = 1024 * 1024,
  }) async {
    final result = await methodChannel.invokeMethod<bool>(
      'buildBubbleMosaicFile',
      {
        'inputPath': inputPath,
        'outputPath': outputPath,
        'boxes': boxes,
        'quality': quality,
        'capBytes': capBytes,
      },
    );
    return result ?? false;
  }

  @override
  Future<bool> decodeStaticPreviewFile({
    required String inputPath,
    required String outputPath,
    int quality = 85,
  }) async {
    final result = await methodChannel.invokeMethod<bool>(
      'decodeStaticPreviewFile',
      {'inputPath': inputPath, 'outputPath': outputPath, 'quality': quality},
    );
    return result ?? false;
  }
}
