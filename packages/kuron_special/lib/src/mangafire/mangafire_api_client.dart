import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';

import '../webview_proxy/webview_proxy_engine.dart';
import 'mangafire_payload_decoder.dart';
import 'mangafire_vrf_signer.dart';

/// Direct `/api/v2/` client for MangaFire with `vrf` request signing,
/// server `Date` clock synchronization, `x-enc: 1` AES-GCM decryption,
/// max-1 `key_retired` retry, and strict user-in-the-loop
/// [WebViewChallengeException] routing on challenges / non-`key_retired` 403s.
class MangafireApiClient {
  MangafireApiClient({
    required this._dio,
    required String baseUrl,
    required this._clockSync,
    this.getKeys,
    this.refreshKeys,
    this._logger,
    DateTime Function()? localNowProvider,
  }) : _baseUrl = baseUrl.endsWith('/')
           ? baseUrl.substring(0, baseUrl.length - 1)
           : baseUrl,
       _localNow = localNowProvider ?? DateTime.now;

  static const String _keyRetiredMarker = '"key_retired"';
  static const String _defaultChallengePath = '/@waf/challenge';
  static const int _maxPagesCeiling = 200;

  final Dio _dio;
  final String _baseUrl;
  final MangafireClockSync _clockSync;
  final MangafireKeys? Function()? getKeys;
  final Future<MangafireKeys?> Function()? refreshKeys;
  final Logger? _logger;
  final DateTime Function() _localNow;

  String get _userAgent =>
      _dio.options.headers['User-Agent']?.toString() ??
      'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

  /// Fetches and decodes a signed `/api/v2/` JSON response.
  /// Returns `null` when signing keys are unavailable so callers can fall back
  /// gracefully to the existing WebView capture path.
  Future<Map<String, dynamic>?> getJson(
    String path, {
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
  }) async {
    final initialKeys = getKeys?.call();
    if (initialKeys == null || !initialKeys.isValid) return null;
    var keys = initialKeys;

    var hasRetried = false;
    while (true) {
      if (cancelToken?.isCancelled == true) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: path),
          reason: 'cancelled',
        );
      }

      final normalizedPath = path.startsWith('/') ? path : '/$path';
      final unsignedUri = _buildUnsignedUri(normalizedPath, queryParameters);
      final signer = MangafireVrfSigner(keys, clockSync: _clockSync);
      final vrf = signer.sign(
        unsignedUri.path,
        unsignedUri.query,
        localNow: _localNow(),
      );
      final signedQuery = unsignedUri.query.isEmpty
          ? 'vrf=${Uri.encodeQueryComponent(vrf)}'
          : '${unsignedUri.query}&vrf=${Uri.encodeQueryComponent(vrf)}';
      final signedUri = unsignedUri.replace(query: signedQuery);

      final response = await _dio.getUri<List<int>>(
        signedUri,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.bytes,
          followRedirects: false,
          validateStatus: (status) => status != null,
          headers: const {'Accept': 'application/json'},
        ),
      );

      _clockSync.updateFromDateHeader(
        response.headers.value('date'),
        localNow: _localNow(),
      );

      final wafPath = _findWafChallengePath(response);
      if (wafPath != null) {
        throw WebViewChallengeException(
          wafPath,
          pageUrl: signedUri.toString(),
          userAgent: _userAgent,
        );
      }

      final rawBytes = Uint8List.fromList(response.data ?? const <int>[]);
      final status = response.statusCode ?? 200;

      if (status == 403) {
        final preview = utf8.decode(rawBytes, allowMalformed: true);
        if (_isChallengeBody(preview)) {
          throw WebViewChallengeException(
            _defaultChallengePath,
            pageUrl: signedUri.toString(),
            userAgent: _userAgent,
          );
        }
        if (preview.contains(_keyRetiredMarker)) {
          if (hasRetried || refreshKeys == null) {
            throw const FormatException('MangaFire signing key retired');
          }
          _logger?.i('mangafire: key_retired on $normalizedPath, refreshing');
          final fresh = await refreshKeys!();
          if (fresh == null || !fresh.isValid) {
            throw const FormatException(
              'Failed to refresh MangaFire signing key',
            );
          }
          keys = fresh;
          hasRetried = true;
          continue;
        }
        throw WebViewChallengeException(
          _defaultChallengePath,
          pageUrl: signedUri.toString(),
          userAgent: _userAgent,
        );
      }

      if (status >= 400) {
        final preview = utf8.decode(rawBytes, allowMalformed: true);
        if (_isChallengeBody(preview)) {
          String challengePath = _defaultChallengePath;
          try {
            final parsed = jsonDecode(preview);
            if (parsed is Map<String, dynamic>) {
              challengePath =
                  parsed['challenge_path']?.toString() ??
                  parsed['challengePath']?.toString() ??
                  _defaultChallengePath;
            }
          } on FormatException {
            // Non-JSON challenge body (e.g. HTML interstitial).
          }
          throw WebViewChallengeException(
            challengePath,
            pageUrl: signedUri.toString(),
            userAgent: _userAgent,
          );
        }
        if (status >= 500) {
          throw DioException.badResponse(
            statusCode: status,
            requestOptions: response.requestOptions,
            response: response,
          );
        }
        return null;
      }

      final isEncrypted = response.headers.value('x-enc')?.trim() == '1';
      final jsonText = isEncrypted
          ? MangafirePayloadDecoder.decryptXEnc1(rawBytes, keys.dataKeyBytes)
          : utf8.decode(rawBytes);

      final decoded = jsonDecode(jsonText);
      _throwIfChallengePayload(
        decoded,
        pageUrl: signedUri.toString(),
        userAgent: _userAgent,
      );
      if (decoded is Map<String, dynamic>) return decoded;
      return {'data': decoded};
    }
  }

  Future<Map<String, dynamic>?> fetchTitles({
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
  }) => getJson(
    '/api/v2/titles',
    queryParameters: queryParameters,
    cancelToken: cancelToken,
  );

  Future<Map<String, dynamic>?> fetchTitleDetail(
    String hid, {
    CancelToken? cancelToken,
  }) => getJson('/api/v2/titles/$hid', cancelToken: cancelToken);

  Future<List<Map<String, dynamic>>?> fetchAllChaptersOrVolumes({
    required String hid,
    required bool isVolume,
    required String language,
    int limit = 200,
    int maxPages = 50,
    CancelToken? cancelToken,
  }) async {
    final safeLimit = limit.clamp(1, 200);
    final safeMaxPages = maxPages.clamp(1, _maxPagesCeiling);
    final endpoint = isVolume
        ? '/api/v2/titles/$hid/volumes'
        : '/api/v2/titles/$hid/chapters';

    final out = <Map<String, dynamic>>[];
    var page = 1;
    var lastPage = 1;

    while (page <= lastPage && page <= safeMaxPages) {
      final response = await getJson(
        endpoint,
        queryParameters: {
          'language': language,
          'order': 'desc',
          'page': '$page',
          'limit': '$safeLimit',
          'with_total': '1',
        },
        cancelToken: cancelToken,
      );
      if (response == null) return page == 1 ? null : out;

      final data = response['data'];
      if (data is List) {
        for (final entry in data) {
          if (entry is Map<String, dynamic>) {
            out.add(entry);
          } else if (entry is Map) {
            out.add(Map<String, dynamic>.from(entry));
          }
        }
      }

      final meta = response['meta'];
      if (meta is Map) {
        final reportedLast = meta['last_page'];
        if (reportedLast is num) {
          lastPage = reportedLast.toInt();
        } else if (reportedLast is String) {
          lastPage = int.tryParse(reportedLast) ?? lastPage;
        }
        if (meta['has_more'] == false) break;
      }

      if (data is! List || data.isEmpty) break;
      page++;
    }

    return out;
  }

  Future<Map<String, dynamic>?> fetchPages({
    required String id,
    required bool isVolume,
    CancelToken? cancelToken,
  }) => getJson(
    isVolume ? '/api/v2/volumes/$id' : '/api/v2/chapters/$id',
    cancelToken: cancelToken,
  );

  Future<Map<String, dynamic>?> fetchRecommendations(
    String hid, {
    String language = 'en',
    int page = 1,
    int limit = 30,
    CancelToken? cancelToken,
  }) => getJson(
    '/api/v2/titles/$hid/recommendations',
    queryParameters: {
      'languages[]': language,
      'page': '$page',
      'limit': '$limit',
    },
    cancelToken: cancelToken,
  );

  Future<Map<String, dynamic>?> fetchFilterOptions({
    CancelToken? cancelToken,
  }) => getJson('/api/v2/filter-options', cancelToken: cancelToken);

  Future<Map<String, dynamic>?> searchTags(
    String keyword, {
    CancelToken? cancelToken,
  }) => getJson(
    '/api/v2/tags',
    queryParameters: {'keyword': keyword},
    cancelToken: cancelToken,
  );

  Uri _buildUnsignedUri(String path, Map<String, dynamic>? queryParameters) {
    final baseUri = Uri.parse('$_baseUrl$path');
    if (queryParameters == null || queryParameters.isEmpty) return baseUri;
    final normalized = <String, dynamic>{};
    queryParameters.forEach((key, value) {
      if (value == null) return;
      if (value is Iterable) {
        normalized[key] = value.map((e) => e.toString()).toList();
      } else {
        normalized[key] = value.toString();
      }
    });
    return baseUri.replace(queryParameters: normalized);
  }

  static bool _isChallengeBody(String body) {
    final lower = body.toLowerCase();
    return lower.contains('cf-chl-') ||
        lower.contains('cf-turnstile') ||
        lower.contains('challenges.cloudflare.com') ||
        lower.contains('just a moment') ||
        lower.contains('attention required') ||
        lower.contains('checking your browser') ||
        lower.contains('captcha_required') ||
        lower.contains('/@waf/challenge');
  }

  static String? _findWafChallengePath(Response<dynamic> response) {
    if (response.realUri.toString().contains(_defaultChallengePath)) {
      return response.realUri.path;
    }
    final location = response.headers.value('location');
    if (location != null && location.contains(_defaultChallengePath)) {
      return Uri.tryParse(location)?.path ?? _defaultChallengePath;
    }
    for (final redirect in response.redirects) {
      if (redirect.location.toString().contains(_defaultChallengePath)) {
        return redirect.location.path;
      }
    }
    return null;
  }

  static void _throwIfChallengePayload(
    dynamic decoded, {
    required String pageUrl,
    required String userAgent,
  }) {
    if (decoded is! Map<String, dynamic>) return;
    final error = decoded['error']?.toString();
    final code = decoded['code']?.toString();
    if (error == 'captcha_required' || code == 'captcha_required') {
      throw WebViewChallengeException(
        decoded['challenge_path']?.toString() ??
            decoded['challengePath']?.toString() ??
            _defaultChallengePath,
        pageUrl: pageUrl,
        userAgent: userAgent,
      );
    }
  }
}
