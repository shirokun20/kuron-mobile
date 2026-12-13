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
        host.contains('nontonanime.id') ||
        host == 'hstream.moe' ||
        host.endsWith('.hstream.moe') ||
        host == 'aihuangdou.com' ||
        host.endsWith('.aihuangdou.com');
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
    if (host == 'hstream.moe' || host.endsWith('.hstream.moe')) {
      return _extractHstream(
        dio: dio,
        uri: uri,
        pageUrl: pageUrl,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host == 'aihuangdou.com' || host.endsWith('.aihuangdou.com')) {
      return _extractAihuangdou(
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
    if (playback is! Map) return const [];

    // The watch page ships `{"videoId":…,"playback":{"ticket":"…"}}` with no
    // endpoint: its script derives `/video/{videoId}/playback` and POSTs the
    // ticket (form-encoded) to get the sources. Older configs carried an
    // explicit `playback.endpoint`; keep honoring those for compatibility.
    final ticket = (playback['ticket'] ?? '').toString().trim();
    var endpointRaw = (playback['endpoint'] ?? '').toString().trim();
    if (endpointRaw.isEmpty) {
      final videoId = (config['videoId'] ?? '').toString().trim();
      if (ticket.isEmpty || videoId.isEmpty) return const [];
      endpointRaw = '/video/$videoId/playback';
    }
    final endpoint = uri.resolve(_unescape(endpointRaw));
    if (endpoint.host.toLowerCase() != uri.host.toLowerCase()) {
      return const [];
    }
    final body = ticket.isEmpty ? '' : 'ticket=${Uri.encodeComponent(ticket)}';

    try {
      final resp = await dio.post<dynamic>(
        endpoint.toString(),
        data: body,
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
        final crossOrigin = (item['crossOrigin'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        final targetHost = Uri.tryParse(url)?.host.toLowerCase() ?? '';
        final needsOrigin =
            crossOrigin == 'anonymous' ||
            targetHost == 'cdn.jav.si' ||
            targetHost.endsWith('.jav.si') ||
            targetHost == uri.host.toLowerCase();
        final mediaHeaders = (needsOrigin && uri.hasScheme)
            ? <String, String>{'Origin': uri.origin}
            : const <String, String>{};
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
            headers: mediaHeaders,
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

  // ── hstream.moe ──────────────────────────────────────────────────────────

  /// HStream renders a source-less player. The site's axios POSTs the hidden
  /// `e_id` to `/player/api` with a guest session cookie and CSRF header, and
  /// the reply carries a `stream_url` plus a list of CDN domains. Reproduce
  /// that bootstrap statically: one GET for the guest cookie + token, one POST
  /// for the stream. No WebView is involved.
  static Future<List<VideoStreamSource>> _extractHstream({
    required Dio dio,
    required Uri uri,
    required String pageUrl,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    try {
      final bootstrap = await dio.get<String>(
        pageUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': pageUrl},
        ),
        cancelToken: cancelToken,
      );
      final doc = html_parser.parse(bootstrap.data ?? '');
      final episodeId =
          doc.getElementById('e_id')?.attributes['value']?.trim() ?? '';
      if (episodeId.isEmpty) return const [];

      // Laravel's guest session sets both cookies. axios sends the URL-decoded
      // XSRF-TOKEN as `X-XSRF-TOKEN`; fall back to the page's `_token` input.
      final cookies = <String>[];
      for (final raw in bootstrap.headers['set-cookie'] ?? const <String>[]) {
        final pair = raw.split(';').first.trim();
        if (pair.contains('=') && !cookies.contains(pair)) cookies.add(pair);
      }
      final xsrfCookie = cookies.firstWhere(
        (c) => c.startsWith('XSRF-TOKEN='),
        orElse: () => '',
      );
      final xsrf = xsrfCookie.isEmpty
          ? ''
          : Uri.decodeComponent(xsrfCookie.substring('XSRF-TOKEN='.length));
      final csrf =
          doc
              .querySelector('input[name="_token"]')
              ?.attributes['value']
              ?.trim() ??
          '';

      final resp = await dio.post<dynamic>(
        uri.resolve('/player/api').toString(),
        data: jsonEncode({'episode_id': episodeId}),
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.plain,
          headers: <String, String>{
            'X-Requested-With': 'XMLHttpRequest',
            'Accept': 'application/json',
            'Referer': pageUrl,
            if (cookies.isNotEmpty) 'Cookie': cookies.join('; '),
            if (xsrf.isNotEmpty) 'X-XSRF-TOKEN': xsrf,
            if (xsrf.isEmpty && csrf.isNotEmpty) 'X-CSRF-TOKEN': csrf,
          },
        ),
        cancelToken: cancelToken,
      );
      final decoded = resp.data is Map
          ? resp.data
          : jsonDecode(resp.data?.toString().trim() ?? '');
      if (decoded is! Map) return const [];
      final streamUrl = (decoded['stream_url'] ?? '').toString().trim();
      final domains = decoded['stream_domains'];
      if (streamUrl.isEmpty || domains is! List) return const [];

      final labelPrefix = serverLabelPrefix?.trim() ?? '';
      final out = <VideoStreamSource>[];
      var index = 0;
      for (final raw in domains) {
        final domain = raw.toString().trim().replaceAll(RegExp(r'/+$'), '');
        if (!_isHttp(domain)) continue;
        final mediaUrl =
            '$domain/${streamUrl.replaceAll(RegExp(r'^/+'), '')}/x264.720p.mp4';
        if (!_isHttp(mediaUrl)) continue;
        out.add(
          VideoStreamSource(
            id: '${serverIdPrefix ?? 'hstream'}-$index',
            label: labelPrefix.isNotEmpty
                ? labelPrefix
                : 'HStream ${index + 1}',
            url: mediaUrl,
            kind: VideoStreamKind.progressive,
            mimeType: 'video/mp4',
            qualityHeight: 720,
            referer: pageUrl,
            headers: <String, String>{'Referer': uri.origin},
          ),
        );
        index++;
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
    final anchors = html_parser
        .parse(html)
        .querySelectorAll('a.wp-btn-iframe__shortcode[data-localize]');
    if (anchors.isEmpty) return const [];

    final seenUrls = <String>{};
    final out = <VideoStreamSource>[];
    final regex = RegExp(
      r'''(?:(?:https?:)?//|/)[^\s\x22\x27<>\\]+?\.m3u8(?:\?[^\s\x22\x27<>\\]*)?''',
      caseSensitive: false,
    );

    for (var mIdx = 0; mIdx < anchors.length; mIdx++) {
      final shortcode = anchors[mIdx];
      final objectName = shortcode.attributes['data-localize']?.trim() ?? '';
      if (objectName.isEmpty) continue;
      final shortcodeObj = _findJsObject(html, objectName);
      if (shortcodeObj == null) continue;
      final iframeRaw = _decodeBase64Text(
        (shortcodeObj['iframe_url'] ?? '').toString().trim(),
      );
      if (iframeRaw == null || iframeRaw.isEmpty) continue;

      final gatewayUri = uri.resolve(_unescape(iframeRaw));
      if (!_isHttp(gatewayUri.toString()) ||
          gatewayUri.host.toLowerCase() != uri.host.toLowerCase() ||
          !gatewayUri.path.toLowerCase().contains('/searcho')) {
        continue;
      }

      final anchorLabel = shortcode.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      final mirrorLabel = anchorLabel.isNotEmpty
          ? anchorLabel
          : ((serverLabelPrefix != null && serverLabelPrefix.trim().isNotEmpty)
                ? serverLabelPrefix.trim()
                : 'JAV Guru ${mIdx + 1}');

      try {
        final gatewayUrl = gatewayUri.toString();
        final gatewayResp = await dio.get<String>(
          gatewayUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: {'Referer': pageUrl},
          ),
          cancelToken: cancelToken,
        );
        if (gatewayResp.statusCode != 200) continue;
        final gatewayHtml = gatewayResp.data ?? '';
        final cfg = _parseJavGuruCfg(gatewayHtml);
        if (cfg == null) continue;
        final base = (cfg['base'] ?? '').toString().trim();
        final cid = (cfg['cid'] ?? '').toString().trim();
        final rtype = (cfg['rtype'] ?? '').toString().trim();
        final keys = cfg['keys'];
        if (base.isEmpty || cid.isEmpty || rtype.isEmpty) continue;

        final gatewayDoc = html_parser.parse(gatewayHtml);
        final element = gatewayDoc.getElementById(cid);
        if (element == null) continue;
        final token = _gatewayToken(
          element.attributes.map((k, v) => MapEntry(k.toString(), v)),
          keys,
        );
        if (token.isEmpty) continue;

        final mirrorUrl = '$base?${rtype}r=$token';
        final mirrorResp = await dio.get<String>(
          mirrorUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: {'Referer': gatewayUrl},
          ),
          cancelToken: cancelToken,
        );
        if (mirrorResp.statusCode != 200) continue;
        final realUri = mirrorResp.realUri;
        final finalUri = _isHttp(realUri.toString())
            ? realUri
            : Uri.tryParse(mirrorUrl);
        if (finalUri == null) continue;

        final body = mirrorResp.data ?? '';
        final sections = <String>[...PackerUnpacker.unpackAll(body), body];
        for (final section in sections) {
          for (final match in regex.allMatches(_unescape(section))) {
            var raw = match.group(0)!.replaceFirst(RegExp(r'[,;)\]}]+$'), '');
            if (raw.startsWith('//')) raw = '${finalUri.scheme}:$raw';
            final url = finalUri.resolve(raw).toString();
            if (!_isHttp(url) || !seenUrls.add(url)) continue;
            out.add(
              VideoStreamSource(
                id: '${serverIdPrefix ?? 'javguru'}-${out.length}',
                label: mirrorLabel,
                url: url,
                kind: VideoStreamKind.hls,
                mimeType: 'application/x-mpegURL',
                referer: finalUri.toString(),
              ),
            );
          }
        }
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        continue;
      } catch (_) {
        continue;
      }
    }
    return out;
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

    var currentUri = uri;
    String? outer;
    for (var depth = 0; depth < 4; depth++) {
      final segments = currentUri.pathSegments;
      final idx = segments.indexOf('v2');
      if (idx < 0 || idx + 1 >= segments.length) break;
      final decoded = _decodeBase64Text(Uri.decodeComponent(segments[idx + 1]));
      if (decoded == null || decoded.isEmpty) break;
      outer = _unescape(decoded).trim();
      final nextUri = Uri.tryParse(outer);
      if (nextUri != null &&
          nextUri.path.toLowerCase().contains('/stream/v2/')) {
        currentUri = nextUri;
        continue;
      }
      break;
    }
    if (outer == null || outer.isEmpty) return const [];
    final wrapper = Uri.tryParse(outer);
    if (wrapper == null) return const [];

    var mediaRaw = _decodeBase64Text(
      wrapper.queryParameters['link']?.trim() ?? '',
    );
    if (mediaRaw == null || mediaRaw.isEmpty) {
      // Some wrappers carry the final URL directly or in the page body.
      mediaRaw = _isHttp(outer) && _looksLikeMedia(outer)
          ? outer
          : _firstMediaMatch(_unescape(html), excludePattern: '/iklan/');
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

  static Map<String, dynamic>? _parseJavGuruCfg(String source) {
    final strict =
        _findJsObject(source, 'window.cfg') ?? _findJsObject(source, 'cfg');
    if (strict != null) return strict;

    final objMatch = RegExp(
      r'(?:window\.)?cfg\s*=\s*\{(.*?)\}\s*;',
      dotAll: true,
    ).firstMatch(source);
    if (objMatch == null) return null;
    final body = objMatch.group(1) ?? '';

    String? strProp(String key) {
      final m = RegExp('''(?:['"]?)$key(?:['"]?)\\s*:\\s*(['"])([^'"]*)\\1''')
          .firstMatch(body);
      return m?.group(2)?.trim();
    }

    final keysMatch = RegExp(
      r'''(?:['"]?)keys(?:['"]?)\s*:\s*\[([^\]]*)\]''',
      dotAll: true,
    ).firstMatch(body);
    final keys = <String>[];
    if (keysMatch != null) {
      for (final km in RegExp(
        r'''(['"])([^'"]*)\1''',
      ).allMatches(keysMatch.group(1) ?? '')) {
        final v = km.group(2)?.trim() ?? '';
        if (v.isNotEmpty) keys.add(v);
      }
    }

    final base = strProp('base');
    final cid = strProp('cid');
    final rtype = strProp('rtype');
    if (base == null || cid == null || rtype == null) return null;
    return <String, dynamic>{
      'base': base,
      'cid': cid,
      'rtype': rtype,
      if (keys.isNotEmpty) 'keys': keys,
    };
  }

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
        if (value.isEmpty) return '';
        values.add(value);
      }
    }
    // The site's script joins the ordered attribute parts and reverses the full string.
    return _reverse(values.join());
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

  static String? _firstMediaMatch(String html, {String? excludePattern}) {
    final matches = RegExp(
      r'https?://[^\s\x22\x27<>\\]+?\.(?:mp4|m3u8)(?:\?[^\s\x22\x27<>]*)?',
      caseSensitive: false,
    ).allMatches(html);
    for (final match in matches) {
      final candidate = match.group(0);
      if (candidate == null) continue;
      if (excludePattern != null &&
          candidate.toLowerCase().contains(excludePattern.toLowerCase())) {
        continue;
      }
      return candidate;
    }
    return null;
  }

  static int? _qualityHeight(String label) {
    final match = RegExp(r'(\d{3,4})p', caseSensitive: false).firstMatch(label);
    return match == null ? null : int.tryParse(match.group(1) ?? '');
  }

  // ── aihuangdou.com ────────────────────────────────────────────────────────

  static Future<List<VideoStreamSource>> _extractAihuangdou({
    required Dio dio,
    required Uri uri,
    required String pageUrl,
    required String html,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final origin = '${uri.scheme}://${uri.host}';
    final referer = '$origin/';

    var apiPath = '';
    if (html.isNotEmpty) {
      final playDataEl = html_parser.parse(html).querySelector('#ninePlayData');
      final rawJson = playDataEl?.text.trim() ?? '';
      if (rawJson.isNotEmpty) {
        try {
          final parsed = json.decode(rawJson);
          if (parsed is Map) {
            final endpoint =
                parsed['playbackEndpoint']?.toString().trim() ?? '';
            final current = parsed['current'];
            final epNum = (current is Map ? current['n'] : null)
                ?.toString()
                .trim();
            if (endpoint.isNotEmpty && epNum != null && epNum.isNotEmpty) {
              apiPath = endpoint.replaceAll('__EP__', epNum);
            }
          }
        } catch (_) {}
      }
    }

    if (apiPath.isEmpty) {
      final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      final videoIdx = segs.indexOf('video');
      if (videoIdx == -1 || videoIdx + 1 >= segs.length) {
        return const [];
      }
      final dramaId = segs[videoIdx + 1];
      final ep = videoIdx + 2 < segs.length ? segs[videoIdx + 2] : '1';
      apiPath = '/api/videos/$dramaId/episodes/$ep/playback';
    }

    final apiUrl = apiPath.startsWith('http') ? apiPath : '$origin$apiPath';

    try {
      final res = await dio.post<dynamic>(
        apiUrl,
        data: '{}',
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.json,
          headers: <String, dynamic>{
            'Referer': pageUrl,
            'Origin': origin,
            'Content-Type': 'application/json',
          },
        ),
      );
      final body = res.data is String
          ? json.decode(res.data as String)
          : res.data;
      if (body is! Map) return const [];
      final data = body['data'];
      if (data is! Map) return const [];

      final headers = <String, String>{'Referer': referer};
      final cdn = data['cdn'];
      if (cdn is Map) {
        final authKey = cdn['authKey']?.toString().trim() ?? '';
        final authValue = cdn['authValue']?.toString().trim() ?? '';
        final app = cdn['app']?.toString().trim() ?? '';
        if (authKey.isNotEmpty && authValue.isNotEmpty) {
          headers[authKey] = authValue;
        }
        if (app.isNotEmpty) {
          headers['x-cdn-app'] = app;
        }
      }

      final prefix = (serverIdPrefix == null || serverIdPrefix.isEmpty)
          ? 'aihuangdou'
          : serverIdPrefix;
      final baseLabel = (serverLabelPrefix == null || serverLabelPrefix.isEmpty)
          ? 'Main'
          : serverLabelPrefix;

      final candidates = <MapEntry<String, String>>[];
      final streams = data['streams'];
      if (streams is Map) {
        final mainUrl = streams['main']?.toString().trim() ?? '';
        final hevcUrl = streams['hevc']?.toString().trim() ?? '';
        if (mainUrl.isNotEmpty) {
          candidates.add(MapEntry('Main', mainUrl));
        }
        if (hevcUrl.isNotEmpty && hevcUrl != mainUrl) {
          candidates.add(MapEntry('HEVC', hevcUrl));
        }
      }
      final fallbackSrc = data['src']?.toString().trim() ?? '';
      if (fallbackSrc.isNotEmpty &&
          candidates.every((e) => e.value != fallbackSrc)) {
        candidates.add(MapEntry('Main', fallbackSrc));
      }

      final out = <VideoStreamSource>[];
      final seen = <String>{};
      for (var i = 0; i < candidates.length; i++) {
        final label = candidates[i].key;
        final rawUrl = _unescape(candidates[i].value).trim();
        if (!_isHttp(rawUrl) || !seen.add(rawUrl)) continue;
        final path = Uri.tryParse(rawUrl)?.path.toLowerCase() ?? '';
        final isMp4 = path.endsWith('.mp4');
        out.add(
          VideoStreamSource(
            id: '$prefix-$i',
            label: label,
            url: rawUrl,
            kind: isMp4 ? VideoStreamKind.progressive : VideoStreamKind.hls,
            mimeType: isMp4 ? 'video/mp4' : 'application/x-mpegURL',
            serverId: prefix,
            serverLabel: '$baseLabel ($label)',
            referer: referer,
            headers: headers,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}
