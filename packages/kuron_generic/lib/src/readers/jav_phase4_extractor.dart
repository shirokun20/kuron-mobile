import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:kuron_core/kuron_core.dart';

import 'packer_unpacker.dart';

/// Pure-Dart 0-WebView chapter-page extractors for the Phase 4 sources.
///
/// These hosts expose a playable stream only after reading an inline JSON
/// bootstrap (`javtiful.com`), a WordPress shortcode + `/searcho/` gateway
/// (`jav.guru`), or a double-base64 Blogger wrapper (`nontonanime.id`).
/// Everything is parsed statically — no JavaScript is executed.
class JavPhase4Extractor {
  static bool canHandle(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host.contains('javtiful.com') ||
        host == 'jav.guru' ||
        host.endsWith('.jav.guru') ||
        host.contains('nontonanime.id');
  }

  static Future<List<VideoStreamSource>> extract({
    required Dio dio,
    required String pageUrl,
    required String html,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final uri = Uri.tryParse(pageUrl);
    if (uri == null) return const [];
    final host = uri.host.toLowerCase();
    if (host.contains('javtiful.com')) {
      return _extractJavtiful(
        dio: dio,
        uri: uri,
        pageUrl: pageUrl,
        html: html,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host == 'jav.guru' || host.endsWith('.jav.guru')) {
      return _extractJavGuru(
        dio: dio,
        uri: uri,
        pageUrl: pageUrl,
        html: html,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host.contains('nontonanime.id')) {
      return _extractNontonanime(
        dio: dio,
        uri: uri,
        pageUrl: pageUrl,
        html: html,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    return const [];
  }

  // ── javtiful.com ─────────────────────────────────────────────────────────

  static Future<List<VideoStreamSource>> _extractJavtiful({
    required Dio dio,
    required Uri uri,
    required String pageUrl,
    required String html,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final script = html_parser.parse(html).querySelector('script#watch-config');
    if (script == null) return const [];
    Object? config;
    try {
      config = jsonDecode(script.text.trim());
    } catch (_) {
      return const [];
    }
    if (config is! Map) return const [];
    final playback = config['playback'];
    final endpointRaw = playback is Map
        ? (playback['endpoint'] ?? '').toString().trim()
        : '';
    if (endpointRaw.isEmpty) return const [];
    final endpoint = uri.resolve(_unescape(endpointRaw));
    if (endpoint.host.toLowerCase() != uri.host.toLowerCase()) {
      return const [];
    }

    try {
      final resp = await dio.post<dynamic>(
        endpoint.toString(),
        data: const <String, String>{},
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
          headers: {
            'X-Requested-With': 'XMLHttpRequest',
            'Accept': 'application/json',
            'Referer': pageUrl,
          },
        ),
        cancelToken: cancelToken,
      );
      if (resp.statusCode != 200) return const [];
      final decoded = resp.data is Map
          ? resp.data
          : jsonDecode(resp.data?.toString().trim() ?? '');
      if (decoded is! Map) return const [];
      final sources = decoded['sources'];
      if (sources is! List) return const [];

      final out = <VideoStreamSource>[];
      for (var i = 0; i < sources.length; i++) {
        final item = sources[i];
        if (item is! Map) continue;
        final raw = (item['src'] ?? '').toString().trim();
        // Card thumbnails use `*_preview.mp4`; never promote them to playback.
        if (raw.isEmpty || raw.contains('_preview.mp4')) continue;
        final url = uri.resolve(_unescape(raw)).toString();
        if (!_isHttp(url)) continue;
        final rawType = (item['type'] ?? '').toString().trim();
        final type = rawType.toLowerCase();
        final kind =
            type.contains('mpegurl') || url.toLowerCase().contains('.m3u8')
            ? VideoStreamKind.hls
            : VideoStreamKind.progressive;
        final qualityRaw = (item['label'] ?? '').toString().trim();
        final quality = _qualityHeight(qualityRaw);
        final label =
            (serverLabelPrefix != null && serverLabelPrefix.trim().isNotEmpty)
            ? serverLabelPrefix.trim()
            : (qualityRaw.isNotEmpty
                  ? 'Javtiful $qualityRaw'
                  : 'Javtiful ${i + 1}');
        out.add(
          VideoStreamSource(
            id: '${serverIdPrefix ?? 'javtiful'}-$i',
            label: label,
            url: url,
            kind: kind,
            mimeType: rawType.isNotEmpty
                ? rawType
                : (kind == VideoStreamKind.hls
                      ? 'application/x-mpegURL'
                      : 'video/mp4'),
            qualityHeight: quality,
            referer: pageUrl,
          ),
        );
      }
      return out;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return const [];
    } catch (_) {
      return const [];
    }
  }

  // ── jav.guru ─────────────────────────────────────────────────────────────

  static Future<List<VideoStreamSource>> _extractJavGuru({
    required Dio dio,
    required Uri uri,
    required String pageUrl,
    required String html,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final shortcode = html_parser
        .parse(html)
        .querySelector('a.wp-btn-iframe__shortcode[data-localize]');
    if (shortcode == null) return const [];
    final objectName = shortcode.attributes['data-localize']?.trim() ?? '';
    if (objectName.isEmpty) return const [];
    final shortcodeObj = _findJsObject(html, objectName);
    if (shortcodeObj == null) return const [];
    final iframeRaw = _decodeBase64Text(
      (shortcodeObj['iframe_url'] ?? '').toString().trim(),
    );
    if (iframeRaw == null || iframeRaw.isEmpty) return const [];
    // The decoded value is an embed hop; only the /searcho/ gateway is fetched
    // here, so an unrelated iframe cannot pull us off-origin.
    if (!_isHttp(iframeRaw) && !iframeRaw.startsWith('//')) return const [];

    final gatewayUrl = uri.resolve('/searcho/').toString();
    try {
      final gatewayResp = await dio.get<String>(
        gatewayUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': pageUrl},
        ),
        cancelToken: cancelToken,
      );
      if (gatewayResp.statusCode != 200) return const [];
      final gatewayHtml = gatewayResp.data ?? '';
      final cfg =
          _findJsObject(gatewayHtml, 'window.cfg') ??
          _findJsObject(gatewayHtml, 'cfg');
      if (cfg == null) return const [];
      final base = (cfg['base'] ?? '').toString().trim();
      final cid = (cfg['cid'] ?? '').toString().trim();
      final rtype = (cfg['rtype'] ?? '').toString().trim();
      final keys = cfg['keys'];
      if (base.isEmpty || cid.isEmpty || rtype.isEmpty) return const [];

      final gatewayDoc = html_parser.parse(gatewayHtml);
      final element = gatewayDoc.getElementById(cid);
      if (element == null) return const [];
      final token = _gatewayToken(
        element.attributes.map((k, v) => MapEntry(k.toString(), v)),
        keys,
      );
      if (token.isEmpty) return const [];
      final mirrorUrl = '$base?${rtype}r=$token';
      final mirrorResp = await dio.get<String>(
        mirrorUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': gatewayUrl},
        ),
        cancelToken: cancelToken,
      );
      if (mirrorResp.statusCode != 200) return const [];
      final finalUri =
          Uri.tryParse(mirrorResp.requestOptions.uri.toString()) ??
          Uri.tryParse(mirrorUrl);
      if (finalUri == null) return const [];

      final sections = <String>[
        ...PackerUnpacker.unpackAll(mirrorResp.data ?? ''),
        mirrorResp.data ?? '',
      ];
      final regex = RegExp(
        r'(?:(?:https?:)?//)[^\s\x22\x27<>\\]+master\.m3u8[^\s\x22\x27<>\\]*',
        caseSensitive: false,
      );
      final seen = <String>{};
      final out = <VideoStreamSource>[];
      for (final section in sections) {
        for (final match in regex.allMatches(_unescape(section))) {
          var raw = match.group(0)!.replaceFirst(RegExp(r'[,;)\]}]+$'), '');
          if (raw.startsWith('//')) raw = '${finalUri.scheme}:$raw';
          final url = finalUri.resolve(raw).toString();
          if (!_isHttp(url) || !seen.add(url)) continue;
          out.add(
            VideoStreamSource(
              id: '${serverIdPrefix ?? 'javguru'}-${out.length}',
              label:
                  (serverLabelPrefix != null &&
                      serverLabelPrefix.trim().isNotEmpty)
                  ? serverLabelPrefix.trim()
                  : 'JAV Guru ${out.length + 1}',
              url: url,
              kind: VideoStreamKind.hls,
              mimeType: 'application/x-mpegURL',
              referer: finalUri.toString(),
            ),
          );
        }
      }
      return out;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return const [];
    } catch (_) {
      return const [];
    }
  }

  // ── nontonanime.id ───────────────────────────────────────────────────────

  static Future<List<VideoStreamSource>> _extractNontonanime({
    required Dio dio,
    required Uri uri,
    required String pageUrl,
    required String html,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    // Episode page → follow its `/stream/v2/{base64}` iframe once.
    if (!uri.path.toLowerCase().contains('/stream/v2/')) {
      final doc = html_parser.parse(html);
      final iframe = doc.querySelector(
        '#video-player-container iframe[src], iframe[src*="/stream/v2/"]',
      );
      final raw = (iframe?.attributes['src'] ?? '').trim();
      if (raw.isEmpty) return const [];
      final iframeUrl = uri.resolve(_unescape(raw)).toString();
      try {
        final resp = await dio.get<String>(
          iframeUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: {'Referer': pageUrl},
          ),
          cancelToken: cancelToken,
        );
        if (resp.statusCode != 200) return const [];
        return await _extractNontonanime(
          dio: dio,
          uri: Uri.parse(resp.requestOptions.uri.toString()),
          pageUrl: resp.requestOptions.uri.toString(),
          html: resp.data ?? '',
          serverIdPrefix: serverIdPrefix,
          serverLabelPrefix: serverLabelPrefix,
          cancelToken: cancelToken,
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        return const [];
      }
    }

    final segments = uri.pathSegments;
    final idx = segments.indexOf('v2');
    if (idx < 0 || idx + 1 >= segments.length) return const [];
    final outer = _decodeBase64Text(Uri.decodeComponent(segments[idx + 1]));
    if (outer == null || outer.isEmpty) return const [];
    final wrapper = Uri.tryParse(_unescape(outer));
    if (wrapper == null) return const [];

    var mediaRaw = _decodeBase64Text(
      wrapper.queryParameters['link']?.trim() ?? '',
    );
    if (mediaRaw == null || mediaRaw.isEmpty) {
      // Some wrappers carry the final URL directly or in the page body.
      mediaRaw = _isHttp(outer) && _looksLikeMedia(outer)
          ? outer
          : _firstMediaMatch(_unescape(html));
    }
    if (mediaRaw == null || mediaRaw.isEmpty) return const [];
    final mediaUrl = uri.resolve(_unescape(mediaRaw)).toString();
    if (!_isHttp(mediaUrl)) return const [];

    final kind = mediaUrl.toLowerCase().contains('.m3u8')
        ? VideoStreamKind.hls
        : VideoStreamKind.progressive;
    return [
      VideoStreamSource(
        id: '${serverIdPrefix ?? 'nontonanime'}-0',
        label:
            (serverLabelPrefix != null && serverLabelPrefix.trim().isNotEmpty)
            ? serverLabelPrefix.trim()
            : 'Nontonanime',
        url: mediaUrl,
        kind: kind,
        mimeType: kind == VideoStreamKind.hls
            ? 'application/x-mpegURL'
            : 'video/mp4',
        referer: pageUrl,
      ),
    ];
  }

  // ── shared helpers ───────────────────────────────────────────────────────

  static Map<String, dynamic>? _findJsObject(String source, String name) {
    final escaped = RegExp.escape(name);
    final regex = RegExp(
      '(?:var|let|const)?\\s*$escaped\\s*=\\s*(\\{.*?\\})\\s*;',
      dotAll: true,
    );
    final match = regex.firstMatch(source);
    if (match == null) return null;
    try {
      final decoded = jsonDecode(match.group(1)!);
      return decoded is Map ? decoded.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  static String _gatewayToken(Map<String, String> attributes, Object? keys) {
    final requested = <String>[];
    if (keys is List) {
      for (final item in keys) {
        final value = item.toString().trim();
        if (value.isNotEmpty) requested.add(value);
      }
    } else if (keys is String) {
      for (final part in keys.split(RegExp(r'[,|\s]+'))) {
        final value = part.trim();
        if (value.isNotEmpty) requested.add(value);
      }
    }
    final values = <String>[];
    if (requested.isEmpty) {
      for (final entry in attributes.entries) {
        if (!entry.key.startsWith('data-') || entry.key == 'data-id') continue;
        values.add(entry.value.trim());
        if (values.length == 3) break;
      }
    } else {
      for (final key in requested) {
        final normalized = key.startsWith('data-') ? key : 'data-$key';
        final value = attributes[normalized]?.trim() ?? '';
        if (value.isNotEmpty) values.add(value);
      }
    }
    // The site's script reverses each data value before concatenating.
    return values.map(_reverse).join();
  }

  static String _reverse(String value) => value.split('').reversed.join();

  static String? _decodeBase64Text(String? input) {
    if (input == null || input.trim().isEmpty) return null;
    var value = input
        .trim()
        .replaceAll('-', '+')
        .replaceAll('_', '/')
        .replaceAll('%3D', '=');
    while (value.length % 4 != 0) {
      value += '=';
    }
    try {
      return utf8.decode(base64Decode(value));
    } catch (_) {
      return null;
    }
  }

  static String _unescape(String raw) =>
      _decodeHtmlEntities(raw)
          .replaceAll(r'\/', '/')
          .replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})'), (m) {
            final cp = int.tryParse(m.group(1)!, radix: 16);
            return cp == null ? m.group(0)! : String.fromCharCode(cp);
          });

  static String _decodeHtmlEntities(String raw) {
    var s = raw.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);?'), (m) {
      final cp = int.tryParse(m.group(1)!, radix: 16);
      return cp == null ? m.group(0)! : String.fromCharCode(cp);
    });
    s = s.replaceAllMapped(RegExp(r'&#(\d+);?'), (m) {
      final cp = int.tryParse(m.group(1) ?? '');
      return cp == null ? m.group(0)! : String.fromCharCode(cp);
    });
    return s
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&');
  }

  static bool _isHttp(String url) =>
      url.startsWith('http://') || url.startsWith('https://');

  static bool _looksLikeMedia(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return path.endsWith('.mp4') || path.endsWith('.m3u8');
  }

  static String? _firstMediaMatch(String html) {
    final match = RegExp(
      r'https?://[^\s\x22\x27<>\\]+?\.(?:mp4|m3u8)(?:\?[^\s\x22\x27<>]*)?',
      caseSensitive: false,
    ).firstMatch(html);
    return match?.group(0);
  }

  static int? _qualityHeight(String label) {
    final match = RegExp(r'(\d{3,4})p', caseSensitive: false).firstMatch(label);
    return match == null ? null : int.tryParse(match.group(1) ?? '');
  }
}
