import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/utils/native_temp_file.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:dio/dio.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';

// Internal class for memory cache data
class _CachedImageData {
  final File file;
  final DateTime cachedAt;
  final int size;

  _CachedImageData({
    required this.file,
    required this.cachedAt,
    required this.size,
  });
}

// Service for caching images to improve loading performance and reduce network usage
// Provides memory and disk caching with TTL (Time To Live) support
class ImageCacheService {
  ImageCacheService({bool Function()? isAndroid})
    : _isAndroid = isAndroid ?? (() => Platform.isAndroid);

  /// Android gate, injectable so unit tests can drive the native path on a
  /// host VM (where `Platform.isAndroid` is always false).
  final bool Function() _isAndroid;

  static const String _cacheMetadataKey = 'image_cache_metadata';
  static const String _cacheVersion = '1.0.0';
  static const Duration _defaultCacheDuration = Duration(hours: 24); // 24 hours
  static const int _maxCacheSizeMB = 100; // 100MB max cache size
  static const int _maxMemoryEntries = 100; // max entries in memory cache

  final Logger _logger = getIt<Logger>();

  // In-memory cache for fast access with LRU eviction
  final Map<String, _CachedImageData> _memoryCache = {};

  // Global gate for static animated previews: full GIF/WebP decode inflates
  // ALL frames (hundreds of MB transient per file). Duplicate widgets + fast
  // scrolling used to spawn one isolate per request. Same-source requests
  // share one future; at most 2 decodes run concurrently, the rest queue.
  static const int _maxConcurrentStaticDecodes = 2;
  static int _activeStaticDecodes = 0;
  static final List<Completer<void>> _staticDecodeWaiters = [];
  static final Map<String, Future<File?>> _staticDecodeInFlight = {};

  // Fallback client for direct network fetches when DI Dio is unavailable
  // (e.g. isolated tests). Production reuses `getIt<Dio>()` (Cronet + native DNS).
  static Dio? _fallbackFetchClient;

  static Dio _resolveFetchClient() {
    if (getIt.isRegistered<Dio>()) {
      return getIt<Dio>();
    }
    return _fallbackFetchClient ??= Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 30),
        maxRedirects: 5,
        responseType: ResponseType.bytes,
      ),
    );
  }

  // Sanitized fetch-failure diagnostics (bounded, stop-at-cap):
  // host + numeric status + cf-mitigated PRESENCE only. Raw URLs,
  // query strings, cookie values and error text (all of which the
  // DioException string carries) never reach the log.
  static final Set<String> _loggedFetchFailures = <String>{};
  static final RegExp _logHostRe = RegExp(
    r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$',
  );

  /// Strict host-only extraction for log lines (`unknown` when the
  /// URL has no usable host) — path/query never survive.
  static String _logHostOf(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host.length <= 253 && _logHostRe.hasMatch(host) ? host : 'unknown';
  }

  /// Pure builder for the sanitized message; [url] contributes its
  /// host only (strict-parsed, `unknown` when unusable).
  @visibleForTesting
  static String buildSanitizedFetchFailureMessage({
    required String url,
    int? statusCode,
    required bool cfMitigated,
  }) {
    final safeHost = _logHostOf(url);
    final status = statusCode != null && statusCode >= 100 && statusCode <= 599
        ? '$statusCode'
        : 'none';
    return 'image fetch failed host=$safeHost status=$status '
        'cfMitigated=$cfMitigated';
  }

  static void _noteSanitizedFetchFailure(String url, DioException e) {
    try {
      if (!getIt.isRegistered<Logger>()) return;
      final response = e.response;
      final message = buildSanitizedFetchFailureMessage(
        url: url,
        statusCode: response?.statusCode,
        cfMitigated: response?.headers['cf-mitigated']?.isNotEmpty ?? false,
      );
      if (_loggedFetchFailures.contains(message)) return;
      if (_loggedFetchFailures.length >= 24) return;
      _loggedFetchFailures.add(message);
      getIt<Logger>().w(message);
    } catch (_) {
      // Diagnostics must never mask the real fetch failure.
    }
  }

  /// Fetches raw bytes for a remote image URL (throws on failure).
  static Future<Uint8List> _fetchNetworkBytes(
    String url, [
    Map<String, String>? headers,
  ]) async {
    final Response<List<int>> response;
    try {
      response = await _resolveFetchClient().get<List<int>>(
        url,
        options: Options(
          headers: headers,
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
    } on DioException catch (e) {
      _noteSanitizedFetchFailure(url, e);
      rethrow;
    }
    final data = response.data;
    if (data == null || data.isEmpty) {
      throw StateError('Empty response');
    }
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  // Get cached image data by URL
  // If [isStaticGif] is true, it looks for the processed static version of the GIF
  Future<File?> getCachedImage(
    String imageUrl, {
    bool isStaticGif = false,
    String? authScope,
  }) async {
    try {
      final cacheKey = _generateCacheKey(
        imageUrl,
        isStaticGif: isStaticGif,
        authScope: authScope,
      );

      // Check memory cache first
      final memoryData = _memoryCache[cacheKey];
      if (memoryData != null && !_isExpired(memoryData.cachedAt)) {
        _logger.d(
          'Image cache hit (memory) host=${_logHostOf(imageUrl)} '
          '(static: $isStaticGif)',
        );
        return memoryData.file;
      }

      // Check disk cache
      final cacheDir = await _getCacheDirectory();
      final cacheFile = File('${cacheDir.path}/$cacheKey');

      if (await cacheFile.exists()) {
        // Check if cache is expired
        final metadata = await _getCacheMetadata();
        final cacheEntry = metadata[cacheKey];

        if (cacheEntry != null && !_isExpired(cacheEntry['cachedAt'])) {
          // Load into memory cache for faster future access
          _memoryCache[cacheKey] = _CachedImageData(
            file: cacheFile,
            cachedAt: DateTime.parse(cacheEntry['cachedAt']),
            size: await cacheFile.length(),
          );
          _evictMemoryCacheIfNeeded();

          _logger.d(
            'Image cache hit (disk) host=${_logHostOf(imageUrl)} '
            '(static: $isStaticGif)',
          );
          return cacheFile;
        } else {
          // Remove expired cache
          await cacheFile.delete();
          await _removeFromMetadata(cacheKey);
          _logger.d('Removed expired image cache host=${_logHostOf(imageUrl)}');
        }
      }

      _logger.d(
        'Image cache miss host=${_logHostOf(imageUrl)} (static: $isStaticGif)',
      );
      return null;
    } catch (e) {
      _logger.w(
        'Error getting cached image host=${_logHostOf(imageUrl)} '
        'type=${e.runtimeType}',
      );
      return null;
    }
  }

  // Get or process a static image from a GIF URL
  // Returns a cached File of the static JPG
  Future<File?> getOrProcessStaticGif(
    String url,
    Map<String, String>? headers,
  ) async {
    return getOrProcessStaticImage(url, headers: headers);
  }

  // Get or process a static first-frame preview for a remote or local image.
  ///
  // This is primarily used for thumbnail surfaces where animated payloads
  // should stay lightweight and deterministic.
  Future<File?> getOrProcessStaticImage(
    String source, {
    Map<String, String>? headers,
    bool isLocalFile = false,
  }) {
    // Snapshot the decryption spec once per operation: the in-flight
    // dedupe key and the on-disk cache partition both include its
    // fingerprint, so a config flip mid-flight can neither join the
    // old-spec future nor reuse the old-spec decrypted file. The
    // fingerprint is a stable truncated SHA-256, never key material.
    final spec = _resolveDecryptionSpec(source);
    final specHash = spec == null ? null : _specFingerprintOf(spec);
    final key = '$source|$headers|$isLocalFile|$specHash';
    return _staticDecodeInFlight.putIfAbsent(key, () async {
      await _acquireStaticDecodeSlot();
      try {
        return await _processStaticImage(
          source,
          headers: headers,
          isLocalFile: isLocalFile,
          decryptionSpec: spec,
        );
      } finally {
        _releaseStaticDecodeSlot();
        _staticDecodeInFlight.remove(key);
      }
    });
  }

  static Future<void> _acquireStaticDecodeSlot() async {
    while (_activeStaticDecodes >= _maxConcurrentStaticDecodes) {
      final waiter = Completer<void>();
      _staticDecodeWaiters.add(waiter);
      await waiter.future;
    }
    _activeStaticDecodes++;
  }

  static void _releaseStaticDecodeSlot() {
    _activeStaticDecodes--;
    if (_staticDecodeWaiters.isNotEmpty) {
      _staticDecodeWaiters.removeAt(0).complete();
    }
  }

  ImageBytesDecryptionSpec? _resolveDecryptionSpec(String url) {
    if (!getIt.isRegistered<RemoteConfigService>()) return null;
    final remoteConfig = getIt<RemoteConfigService>();
    for (final cfg in remoteConfig.getAllSourceConfigsRaw()) {
      final raw = remoteConfig.getRawConfig(cfg.source);
      final spec = ImageBytesDecryptionSpec.tryParse(raw);
      if (spec != null && spec.matchesUrl(url)) {
        return spec;
      }
    }
    return null;
  }

  /// Returns true when [url] matches a source config's `network.imageDecryption`.
  bool requiresDecryption(String url) => _resolveDecryptionSpec(url) != null;

  /// Stable fingerprint of the decryption spec matching [url]
  /// (truncated SHA-256 hex, never key material). Null when no spec
  /// matches. Callers compare across config reloads to detect
  /// eligibility/key changes.
  String? decryptionFingerprint(String url) {
    final spec = _resolveDecryptionSpec(url);
    return spec == null ? null : _specFingerprintOf(spec);
  }

  /// Stable opaque identity for a decryption spec, folded into disk
  /// cache filenames: truncated SHA-256 (hex) over algorithm+key+iv.
  /// Stable across app restarts (unlike Object.hash/String.hashCode,
  /// which are per-run randomized), so the same spec always resolves
  /// to the same cache partition; the digest is never key material.
  static String _specFingerprintOf(ImageBytesDecryptionSpec spec) {
    final digest = sha256.convert([
      ...utf8.encode(spec.algorithm),
      0,
      ...spec.key,
      0,
      ...spec.iv,
    ]);
    return digest.bytes
        .sublist(0, 8)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  /// Magic-byte image sniff for decrypted output. AES decryption of a
  /// real image must start with one of these; anything else means the
  /// decrypt failed (the spec helper returns its input unchanged on
  /// failure) or the body was not an image at all.
  static bool _looksLikeImage(Uint8List bytes) {
    if (bytes.length < 4) return false;
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return true; // JPEG
    }
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true; // PNG
    }
    if (bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return true; // GIF
    }
    if (bytes[0] == 0x42 && bytes[1] == 0x4D) return true; // BMP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true; // WebP
    }
    if (_isAvif(bytes)) return true; // AVIF/AVIS (ftyp + av* brand)
    return false;
  }

  static bool _isAvif(Uint8List bytes) =>
      bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70 &&
      bytes[8] == 0x61 &&
      bytes[9] == 0x76 &&
      (bytes[10] == 0x69 || bytes[10] == 0x73);

  Future<File?> _processStaticImage(
    String source, {
    Map<String, String>? headers,
    bool isLocalFile = false,
    ImageBytesDecryptionSpec? decryptionSpec,
  }) async {
    try {
      // Cookie-bearing fetches use a header-fingerprinted `_auth`
      // cache partition (see _generateCacheKey); local files never
      // carry headers, so they stay in the anonymous namespace.
      // Decrypted results additionally partition by the snapshot
      // spec fingerprint so a key/iv rotation never reuses (or joins)
      // the previous spec's output.
      final baseScope = isLocalFile ? null : _authScopeFor(headers);
      final authScope = decryptionSpec == null
          ? baseScope
          : '${baseScope ?? ''}_dec${_specFingerprintOf(decryptionSpec)}';
      // 1. Check if we already have the static version cached
      final cachedFile = await getCachedImage(
        source,
        isStaticGif: true,
        authScope: authScope,
      );
      if (cachedFile != null) return cachedFile;

      // 2. Read the original bytes from local disk or network.
      // (Previously via flutter_cache_manager; retired in favour of a
      // direct fetch — the static preview is cached in our own store below.)
      final rawBytes = isLocalFile
          ? await File(source).readAsBytes()
          : await _fetchNetworkBytes(source, headers);

      final bytes = decryptionSpec != null
          ? decryptionSpec.decrypt(rawBytes)
          : rawBytes;
      if (decryptionSpec != null && !isLocalFile) {
        if (!_looksLikeImage(bytes)) {
          // Failed decrypt (wrong/rotated key) or non-image 200 body:
          // the spec helper returns its input unchanged on failure.
          // Never cache ciphertext as a successful cover — return
          // null so callers can bounded-retry instead of freezing.
          return null;
        }
        if (!_isAvif(bytes)) {
          // Magic-valid truncated/corrupt payloads (e.g. PNG header +
          // garbage) must not cache as successful covers either: the
          // widget would sit on a decode error forever, outside its
          // bounded retry path. Probe-decode before committing (native
          // fast-path, else the compute decoder); AVIF is exempt
          // because neither decoder covers it everywhere and the
          // widget codec is authoritative there.
          final probe = await _tryNativeStaticPreview(
            bytes: bytes,
            isLocalFile: false,
            localPath: null,
          );
          if (probe == null &&
              await compute(_decodeImageToStaticImage, bytes) == null) {
            return null;
          }
        }
        await cacheImage(
          source,
          bytes,
          isStaticGif: true,
          authScope: authScope,
        );
        return await getCachedImage(
          source,
          isStaticGif: true,
          authScope: authScope,
        );
      }

      // 3. Android native fast-path: decode frame 0 straight to JPEG without
      // spawning a Dart `compute` isolate that inflates every animated frame.
      final nativePreview = await _tryNativeStaticPreview(
        bytes: bytes,
        isLocalFile: isLocalFile,
        localPath: isLocalFile ? source : null,
      );
      if (nativePreview != null) {
        await cacheImage(
          source,
          nativePreview,
          isStaticGif: true,
          authScope: authScope,
        );
        return await getCachedImage(
          source,
          isStaticGif: true,
          authScope: authScope,
        );
      }

      // 4. Convert to a static JPG in isolate
      final staticBytes = await compute(_decodeImageToStaticImage, bytes);
      if (staticBytes == null) return null;

      // 5. Cache the result
      await cacheImage(
        source,
        staticBytes,
        isStaticGif: true,
        authScope: authScope,
      );

      // 6. Return the newly cached file
      return await getCachedImage(
        source,
        isStaticGif: true,
        authScope: authScope,
      );
    } catch (e) {
      // Sanitized + bounded: the raw error text carries the full
      // URL. Status/cf-mitigated were already logged at the fetch
      // site; this adds one bounded (host|type) line per shape.
      _noteSanitizedProcessFailure(source, e);
      return null;
    }
  }

  /// Native fast-path for the static preview: decode frame 0 via Kotlin
  /// (`BitmapFactory`/`ImageDecoder`) into a temp JPEG and return its bytes.
  /// Local files are handed over by path; network bytes are staged to a temp
  /// file first. Returns null when off-Android, when native returns `false`,
  /// or when the channel is unavailable/throws — the caller then falls back
  /// to the `compute` isolate path. Temp files are always cleaned up.
  Future<Uint8List?> _tryNativeStaticPreview({
    required Uint8List bytes,
    required bool isLocalFile,
    required String? localPath,
  }) async {
    if (!_isAndroid()) return null;
    File? tempInput;
    File? tempOut;
    try {
      final inputPath = isLocalFile && localPath != null
          ? localPath
          : (tempInput = await writeNativeTempInput(bytes, 'preview_in')).path;
      tempOut = nativeTempOutput('preview');
      final ok = await KuronNative.instance.decodeStaticPreviewFile(
        inputPath: inputPath,
        outputPath: tempOut.path,
        quality: 85,
      );
      if (!ok || !await tempOut.exists()) return null;
      return await tempOut.readAsBytes();
    } on MissingPluginException {
      // No native channel (unit tests, non-Android embedder) → fallback.
      return null;
    } catch (_) {
      // Any native failure → `compute` fallback in the caller.
      return null;
    } finally {
      await deleteNativeTempFile(tempInput);
      await deleteNativeTempFile(tempOut);
    }
  }

  // Static function for isolate processing
  static Future<Uint8List?> _decodeImageToStaticImage(Uint8List bytes) async {
    try {
      // Decode the image (GIF/WebP/AVIF/etc.) and keep only the first frame.
      final image = img.decodeImage(bytes);
      if (image == null) return null;

      // Encode as optimized JPEG (static image)
      // This strips animation frames and returns just the first frame
      return Uint8List.fromList(img.encodeJpg(image, quality: 85));
    } catch (e) {
      getIt<Logger>().w('Error decoding static image preview in isolate: $e');
      return null;
    }
  }

  // Cache image data
  Future<void> cacheImage(
    String imageUrl,
    List<int> imageData, {
    bool isStaticGif = false,
    String? authScope,
  }) async {
    try {
      final cacheKey = _generateCacheKey(
        imageUrl,
        isStaticGif: isStaticGif,
        authScope: authScope,
      );
      final cacheDir = await _getCacheDirectory();
      final cacheFile = File('${cacheDir.path}/$cacheKey');

      // Write image data to file
      await cacheFile.writeAsBytes(imageData);

      final cachedAt = DateTime.now();
      final fileSize = imageData.length;

      // Add to memory cache
      _memoryCache[cacheKey] = _CachedImageData(
        file: cacheFile,
        cachedAt: cachedAt,
        size: fileSize,
      );
      _evictMemoryCacheIfNeeded();

      // Update metadata
      await _addToMetadata(cacheKey, cachedAt, fileSize);

      // Clean up old entries if cache size exceeds limit
      await _cleanupIfNeeded();

      _logger.d(
        'Cached image host=${_logHostOf(imageUrl)} (${_formatBytes(fileSize)})',
      );
    } catch (e) {
      _logger.w(
        'Error caching image host=${_logHostOf(imageUrl)} '
        'type=${e.runtimeType}',
      );
    }
  }

  // Check if image is cached
  Future<bool> isImageCached(String imageUrl) async {
    final cachedFile = await getCachedImage(imageUrl);
    return cachedFile != null;
  }

  // Clear cache for specific content ID
  Future<void> clearContentCache(String contentId) async {
    try {
      final metadata = await _getCacheMetadata();
      final keysToRemove = <String>[];

      // Find all cache entries for this content
      metadata.forEach((key, value) {
        final url = value['url'] as String?;
        if (url != null && url.contains('/galleries/$contentId/')) {
          keysToRemove.add(key);
        }
      });

      // Remove files and metadata
      final cacheDir = await _getCacheDirectory();
      for (final key in keysToRemove) {
        final cacheFile = File('${cacheDir.path}/$key');
        if (await cacheFile.exists()) {
          await cacheFile.delete();
        }
        await _removeFromMetadata(key);
        _memoryCache.remove(key);
      }

      _logger.i(
        'Cleared image cache for content: $contentId (${keysToRemove.length} files)',
      );
    } catch (e) {
      _logger.w('Error clearing content cache for $contentId: $e');
    }
  }

  // Clear all cached images
  Future<void> clearAllCache() async {
    try {
      final cacheDir = await _getCacheDirectory();

      // Delete all cache files
      final files = cacheDir.listSync();
      for (final file in files) {
        if (file is File) {
          await file.delete();
        }
      }

      // Clear metadata and memory cache
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cacheMetadataKey);
      _memoryCache.clear();

      _logger.i('Cleared all image cache');
    } catch (e) {
      _logger.w('Error clearing all image cache: $e');
    }
  }

  // Get cache statistics
  Future<Map<String, dynamic>> getCacheStats() async {
    try {
      final metadata = await _getCacheMetadata();
      int totalSize = 0;
      final int totalFiles = metadata.length;

      for (final entry in metadata.values) {
        totalSize += entry['size'] as int? ?? 0;
      }

      return {
        'totalFiles': totalFiles,
        'totalSize': totalSize,
        'totalSizeMB': (totalSize / (1024 * 1024)).round(),
        'memoryCacheSize': _memoryCache.length,
        'cacheVersion': _cacheVersion,
      };
    } catch (e) {
      _logger.w('Error getting cache stats: $e');
      return {'error': e.toString()};
    }
  }

  // Generate cache key from URL. Static entries are VERSIONED
  // (`_static2`): legacy `_static` entries — which may hold bytes
  // fetched under bypass clearance — are orphaned unread. An
  // [authScope] (fingerprint of the exact request headers, see
  // [_authScopeFor]) further partitions credentialed fetches so
  // bytes fetched under one clearance are never served to a
  // request carrying different headers (and vice versa).
  String _generateCacheKey(
    String url, {
    bool isStaticGif = false,
    String? authScope,
  }) {
    final bytes = utf8.encode(url);
    final hash = sha256.convert(bytes);
    final suffix = StringBuffer()
      ..write(isStaticGif ? '_static2' : '')
      ..write(authScope != null ? '_auth$authScope' : '');
    return '$hash$suffix';
  }

  /// Mirrors the widget-side cookie-presence check: non-empty
  /// `Cookie` value under a case-insensitive key. Values are never
  /// read beyond emptiness.
  static bool _hasCookieHeader(Map<String, String>? headers) =>
      headers?.entries.any(
        (e) => e.key.toLowerCase() == 'cookie' && e.value.trim().isNotEmpty,
      ) ??
      false;

  /// Request-scope fingerprint for credentialed fetches: first 16
  /// hex chars of sha256 over the normalized (sorted) header set.
  /// Only the fingerprint is stored (in cache filenames); raw
  /// header values — the clearance itself — never persist.
  static String? _authScopeFor(Map<String, String>? headers) {
    if (!_hasCookieHeader(headers)) return null;
    final keys = headers!.keys.toList()..sort();
    // Length-prefixed chunks: `keyLen:key=valueLen:value` joined by a
    // newline can never collide across different header sets (a plain
    // `k=v&k2=v2` join lets a Cookie containing `&`/`=` impersonate a
    // separate header, merging two scopes into one cache partition).
    final normalized = keys
        .map((k) {
          final v = headers[k] ?? '';
          return '${k.length}:$k=${v.length}:$v';
        })
        .join('\n');
    return sha256.convert(utf8.encode(normalized)).toString().substring(0, 16);
  }

  // Bounded process-failure diagnostics (stop-at-cap, like the
  // fetch-failure notes): one line per (host|type) shape.
  static final Set<String> _loggedProcessFailures = <String>{};

  void _noteSanitizedProcessFailure(String source, Object e) {
    try {
      final key = '${_logHostOf(source)}|${e.runtimeType}';
      if (_loggedProcessFailures.contains(key)) return;
      if (_loggedProcessFailures.length >= 24) return;
      _loggedProcessFailures.add(key);
      _logger.e(
        'image process failed host=${_logHostOf(source)} '
        'type=${e.runtimeType}',
      );
    } catch (_) {
      // Diagnostics must never mask the real failure.
    }
  }

  // Get cache directory
  Future<Directory> _getCacheDirectory() async {
    final cacheDir = await getApplicationCacheDirectory();
    final imageCacheDir = Directory('${cacheDir.path}/images');

    if (!await imageCacheDir.exists()) {
      await imageCacheDir.create(recursive: true);
    }

    return imageCacheDir;
  }

  // Check if cache entry is expired
  bool _isExpired(dynamic cachedAt) {
    if (cachedAt is String) {
      final date = DateTime.parse(cachedAt);
      return DateTime.now().difference(date) > _defaultCacheDuration;
    } else if (cachedAt is DateTime) {
      return DateTime.now().difference(cachedAt) > _defaultCacheDuration;
    }
    return true; // Consider expired if format is unknown
  }

  // Get cache metadata from SharedPreferences
  Future<Map<String, dynamic>> _getCacheMetadata() async {
    final prefs = await SharedPreferences.getInstance();
    final metadataJson = prefs.getString(_cacheMetadataKey);

    if (metadataJson == null) return {};

    try {
      return Map<String, dynamic>.from(json.decode(metadataJson));
    } catch (e) {
      _logger.w('Error parsing cache metadata: $e');
      return {};
    }
  }

  // Add entry to metadata
  Future<void> _addToMetadata(
    String cacheKey,
    DateTime cachedAt,
    int size,
  ) async {
    final metadata = await _getCacheMetadata();
    metadata[cacheKey] = {
      'cachedAt': cachedAt.toIso8601String(),
      'size': size,
      'url': '', // Could be stored for debugging but increases metadata size
    };

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cacheMetadataKey, json.encode(metadata));
  }

  // Remove entry from metadata
  Future<void> _removeFromMetadata(String cacheKey) async {
    final metadata = await _getCacheMetadata();
    metadata.remove(cacheKey);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cacheMetadataKey, json.encode(metadata));
  }

  // Clean up old entries if cache size exceeds limit
  Future<void> _cleanupIfNeeded() async {
    try {
      final metadata = await _getCacheMetadata();
      int totalSize = 0;

      // Calculate total cache size
      for (final entry in metadata.values) {
        totalSize += entry['size'] as int? ?? 0;
      }

      const maxSizeBytes = _maxCacheSizeMB * 1024 * 1024;

      if (totalSize > maxSizeBytes) {
        _logger.i(
          'Cache size exceeded limit (${_formatBytes(totalSize)}), cleaning up...',
        );

        // Sort by cached date (oldest first)
        final sortedEntries = metadata.entries.toList()
          ..sort((a, b) {
            final dateA = DateTime.parse(a.value['cachedAt']);
            final dateB = DateTime.parse(b.value['cachedAt']);
            return dateA.compareTo(dateB);
          });

        // Remove oldest entries until we're under the limit
        final cacheDir = await _getCacheDirectory();
        int removedSize = 0;

        for (final entry in sortedEntries) {
          if (totalSize - removedSize <= maxSizeBytes * 0.8) {
            break; // Keep 80% of limit
          }

          final cacheKey = entry.key;
          final cacheFile = File('${cacheDir.path}/$cacheKey');

          if (await cacheFile.exists()) {
            await cacheFile.delete();
            removedSize += entry.value['size'] as int? ?? 0;
          }

          await _removeFromMetadata(cacheKey);
          _memoryCache.remove(cacheKey);
        }

        _logger.i('Cleaned up ${_formatBytes(removedSize)} from image cache');
      }
    } catch (e) {
      _logger.w('Error during cache cleanup: $e');
    }
  }

  // Evict oldest entries from memory cache when over limit
  void _evictMemoryCacheIfNeeded() {
    while (_memoryCache.length > _maxMemoryEntries) {
      final oldestKey = _memoryCache.keys.first;
      _memoryCache.remove(oldestKey);
      _logger.d('Evicted oldest memory cache entry: $oldestKey');
    }
  }

  // Format bytes to human readable format
  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
