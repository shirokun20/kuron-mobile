import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:kuron_core/kuron_core.dart';

import 'jav_phase4_extractor.dart';
import 'packer_unpacker.dart';
import 'putarin_extractor.dart';
import 'subtitle_url_filter.dart';

/// Pure-Dart 0-WebView extractors for common embed hosts (`nhplayer.com`,
/// `blogger.com/video.g`, `dailymotion.com`, `streamtape.*`).
class EmbedHostExtractor {
  /// True when [url]'s parsed host is allowed for collected sniffed media.
  ///
  /// Empty [allowedHosts] is permissive (backward compat). Otherwise the
  /// host must equal an entry or be a subdomain of it (`host == entry` or
  /// `host.endsWith('.$entry')`) — lookalikes (`evileporner.com` vs
  /// `eporner.com`) and userinfo spoofs (`https://eporner.com@evil.example/`,
  /// whose real host is `evil.example`) never match. Malformed/hostless
  /// URLs are rejected. Entries are normalized (trim/lowercase, leading
  /// `.` and trailing `.` stripped). Pure string logic.
  static bool isSniffedMediaHostAllowed(String url, List<String> allowedHosts) {
    if (allowedHosts.isEmpty) return true;
    final entries = <String>[
      for (final raw in allowedHosts) ?_normalizeAllowEntry(raw),
    ];
    // All entries blank/malformed: ignored cleanly, gate is permissive.
    if (entries.isEmpty) return true;
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !_isStrictHttpAuthority(url.trim(), uri)) return false;
    final host = uri.host.trim().toLowerCase();
    for (final entry in entries) {
      if (host == entry || host.endsWith('.$entry')) return true;
    }
    return false;
  }

  /// Strict authority gate (Dart/Kotlin parity): http/https scheme only,
  /// no userinfo, valid hostname, and a well-formed port when present
  /// (digits, 0–65535). Malformed ports throw on access in Dart Uri and
  /// are caught here.
  static bool _isStrictHttpAuthority(String rawUrl, Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.userInfo.isNotEmpty || uri.authority.isEmpty) return false;
    // Raw authority (before Uri normalization drops an empty port, e.g.
    // `host:` parses as bare `host`): everything between `://` and the
    // first `/`, `?` or `#`.
    final schemeEnd = rawUrl.indexOf('://');
    if (schemeEnd < 0) return false;
    final rest = rawUrl.substring(schemeEnd + 3);
    var authorityEnd = rest.length;
    for (final sep in const ['/', '?', '#']) {
      final idx = rest.indexOf(sep);
      if (idx >= 0 && idx < authorityEnd) authorityEnd = idx;
    }
    final rawAuthority = rest.substring(0, authorityEnd);
    if (rawAuthority.isEmpty || rawAuthority.contains('@')) return false;
    final host = uri.host.trim().toLowerCase();
    if (host.isEmpty || !_isValidHostName(host)) return false;
    try {
      final port = uri.port;
      if (port < 0 || port > 65535) return false;
    } catch (_) {
      return false;
    }
    // Authority-level port grammar (Kotlin parity): a present ':' must
    // introduce non-empty digits forming the port, and the authority host
    // part must be exactly the parsed host. Catches `host:` (empty port),
    // which Uri.port silently defaults.
    final authority = rawAuthority;
    final colon = authority.lastIndexOf(':');
    if (colon >= 0) {
      final portPart = authority.substring(colon + 1);
      if (portPart.isEmpty || !portPart.contains(RegExp(r'^[0-9]+$'))) {
        return false;
      }
      final portValue = int.tryParse(portPart);
      if (portValue == null || portValue > 65535) return false;
      if (authority.substring(0, colon).toLowerCase() != host) return false;
    } else if (authority.toLowerCase() != host) {
      return false;
    }
    return true;
  }

  static final RegExp _validHostLabel = RegExp(
    r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$',
  );

  static bool _isValidHostName(String host) =>
      host.isNotEmpty &&
      host.split('.').every((label) => _validHostLabel.hasMatch(label));

  /// Normalized allow-list entry, or null when the entry is blank or not a
  /// plain hostname (scheme/path/port/wildcard/underscore junk is ignored,
  /// mirroring the Kotlin gate exactly).
  static String? _normalizeAllowEntry(String raw) {
    final entry = raw
        .trim()
        .toLowerCase()
        .replaceFirst(RegExp(r'^\.+'), '')
        .replaceFirst(RegExp(r'\.+$'), '');
    if (entry.isEmpty || !_isValidHostName(entry)) return null;
    return entry;
  }

  static const _streamtapeHosts = <String>{
    'streamtape.net',
    'streamtape.to',
    'streamta.pe',
    'streamtape.xyz',
    'strtape.cloud',
    'streamtape.com',
  };

  static bool _isStreamtapeHost(String host) =>
      _streamtapeHosts.any((h) => host == h || host.endsWith('.$h'));

  // Wrapper pages (HentaiTube /new_player/, HentaiMama dt_embed) are tiny
  // player shells; bound both the fetch and the accepted payload.
  static const _wrapperTimeout = Duration(seconds: 15);
  static const _wrapperMaxHtmlChars = 2 * 1024 * 1024;

  static final _xtwapIndexM3u8Regex = RegExp(
    r'(?:(?:https?:)?//)[^\s\x22\x27<>\\]+index\.m3u8[^\s\x22\x27<>\\]*',
    caseSensitive: false,
  );
  static final _iframeSrcRegex = RegExp(
    r'''<iframe\b[^>]*?\b(?:src|data-src)\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  // Live HentaiMama JW setup order: {"file": "...mp4", "label": "1080p",
  // "type": "mp4"} (slashes may be JSON-escaped; callers unescape first).
  static final _jwMp4SourceRegex = RegExp(
    r'"file"\s*:\s*"([^"]+)"\s*,\s*"label"\s*:\s*"([^"]*)"\s*,\s*"type"\s*:\s*"([^"]*)"',
  );
  static final _qualityHeightRegex = RegExp(
    r'(\d{3,4})\s*p',
    caseSensitive: false,
  );

  /// Classifies direct media separately from embed pages, which need fetching.
  static VideoStreamKind? directMediaKind(Uri uri) {
    var path = uri.path.toLowerCase();
    // Tokenized direct links trail a slash after the extension
    // (`.../4294.mp4/?v-acctoken=...`); strip it like
    // `VideoStreamSource.inferKindFromUrl` so they classify as media,
    // not embed pages. `path` excludes the query, so `?` needs no handling.
    while (path.endsWith('/') && path.length > 1) {
      path = path.substring(0, path.length - 1);
    }
    if (path.endsWith('.m3u8')) return VideoStreamKind.hls;
    if (path.endsWith('.mpd')) return VideoStreamKind.dash;
    if (path.endsWith('.mp4') || path.endsWith('.webm')) {
      return VideoStreamKind.progressive;
    }
    return null;
  }

  /// Symmetric counterpart to [directMediaKind]: still-image media by
  /// path extension (query excluded via [Uri.path], tokenized trailing
  /// `/` tolerated like [directMediaKind]). Used to branch dynamic
  /// MacCMS `player_aaaa` payloads that carry comic/photo images
  /// instead of a stream — never a video kind.
  static bool isImageMediaUrl(Uri uri) {
    var path = uri.path.toLowerCase();
    while (path.endsWith('/') && path.length > 1) {
      path = path.substring(0, path.length - 1);
    }
    return path.endsWith('.jpg') ||
        path.endsWith('.jpeg') ||
        path.endsWith('.png') ||
        path.endsWith('.webp') ||
        path.endsWith('.gif') ||
        path.endsWith('.avif');
  }

  static bool canHandle(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    return host.contains('nhplayer.com') ||
        (host.contains('blogger.com') && path.contains('video.g')) ||
        host.contains('dailymotion.com') ||
        _isStreamtapeHost(host) ||
        host.contains('xtwap.top') ||
        host.contains('mp4upload.com') ||
        _isOdcdnHost(host) ||
        host.contains('filedon.co') ||
        _isPackerHost(host) ||
        _isHentaimoEmbed(host, path) ||
        _isHentaiTubeNewPlayer(host, path) ||
        _isHentaiMamaDtEmbed(uri) ||
        PutarinExtractor.canHandle(url) ||
        JavPhase4Extractor.canHandle(url);
  }

  /// Direct chapter-page extraction. Phase 4 hosts already have their HTML in
  /// the adapter, so [html] is reused instead of issuing a duplicate GET.
  /// Other hosts fall back to the usual embed-page fetch.
  static Future<List<VideoStreamSource>> extractFromPage({
    required Dio dio,
    required String pageUrl,
    required String html,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) {
    if (JavPhase4Extractor.canHandle(pageUrl)) {
      return JavPhase4Extractor.extract(
        dio: dio,
        pageUrl: pageUrl,
        html: html,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    return _extractWithHtmlTracks(
      dio: dio,
      pageUrl: pageUrl,
      html: html,
      referer: referer,
      serverIdPrefix: serverIdPrefix,
      serverLabelPrefix: serverLabelPrefix,
      cancelToken: cancelToken,
    );
  }

  static Future<List<VideoStreamSource>> _extractWithHtmlTracks({
    required Dio dio,
    required String pageUrl,
    required String html,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final results = await extract(
      dio: dio,
      embedUrl: pageUrl,
      referer: referer,
      serverIdPrefix: serverIdPrefix,
      serverLabelPrefix: serverLabelPrefix,
      cancelToken: cancelToken,
    );
    if (results.isEmpty || html.isEmpty) return results;
    final base = Uri.tryParse(pageUrl);
    if (base == null) return results;
    return _attachTracks(results, _extractHtmlSubtitleTracks(html, base));
  }

  static bool _isOdcdnHost(String host) =>
      host.contains('desustream.net') ||
      host.contains('odcdn') ||
      (host.contains('dstream') && !host.contains('google'));

  static bool _isPackerHost(String host) =>
      host.contains('morencius.com') ||
      host.contains('streamhihi') ||
      host.contains('minochinos.com');

  static bool _isHentaimoEmbed(String host, String path) =>
      (host.contains('hentaimo.com') || host.contains('aidorama.org')) &&
      path.contains('embed.php');

  static bool _isHentaiTubeNewPlayer(String host, String path) =>
      host.contains('hentaitube.online') && path.contains('new_player');

  static bool _isHentaiMamaDtEmbed(Uri uri) =>
      uri.host.toLowerCase().contains('hentaimama.io') &&
      uri.queryParameters['dt_embed'] == 'r2-mp4';

  static Future<List<VideoStreamSource>> extract({
    required Dio dio,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final uri = Uri.tryParse(embedUrl);
    if (uri == null) return const [];
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();

    if (PutarinExtractor.canHandle(embedUrl)) {
      return PutarinExtractor.extract(
        dio: dio,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host.contains('nhplayer.com')) {
      return _extractNhPlayer(
        dio: dio,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host.contains('blogger.com') && path.contains('video.g')) {
      return _extractBlogger(
        dio: dio,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host.contains('dailymotion.com')) {
      return _extractDailymotion(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        serverIdPrefix: serverIdPrefix,
        cancelToken: cancelToken,
      );
    }
    if (_isStreamtapeHost(host)) {
      return _extractStreamtape(
        dio: dio,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host.contains('xtwap.top')) {
      return _extractXtwap(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (_isHentaiTubeNewPlayer(host, path)) {
      return _extractHentaiTubeNewPlayer(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        cancelToken: cancelToken,
      );
    }
    if (_isHentaiMamaDtEmbed(uri)) {
      return _extractHentaiMamaDtEmbed(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host.contains('mp4upload.com')) {
      return _extractMp4Upload(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (_isOdcdnHost(host)) {
      return _extractOdcdn(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (host.contains('filedon.co')) {
      return _extractFiledon(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (_isPackerHost(host)) {
      return _extractPackedHost(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (_isHentaimoEmbed(host, path)) {
      return _extractHentaimoEmbed(
        dio: dio,
        uri: uri,
        embedUrl: embedUrl,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    if (JavPhase4Extractor.canHandle(embedUrl)) {
      final pageHtml = await _fetchHtml(
        dio: dio,
        embedUrl: embedUrl,
        referer: referer,
        cancelToken: cancelToken,
      );
      if (pageHtml == null) return const [];
      return JavPhase4Extractor.extract(
        dio: dio,
        pageUrl: embedUrl,
        html: pageHtml,
        referer: referer,
        serverIdPrefix: serverIdPrefix,
        serverLabelPrefix: serverLabelPrefix,
        cancelToken: cancelToken,
      );
    }
    return const [];
  }

  // The `vid` param decodes to a bare unsigned `r2.1hanime.com/*.mp4`
  // URL (the `|expiry|hash` tail is not a query signature). That URL
  // always answers HTTP 403; the playable signed stream only exists
  // after the real nhplayer page JS runs. Emitting it here also marks
  // the tab Dart-handled, suppressing the caller's WebView embed-sniff.
  // Return empty instead (extractor failure convention): callers in
  // generic_scraper_adapter_reader keep the embed URL unresolved, so
  // Phase 2 / chapter-page sniffing (webviewSniff + fallbackToPage in
  // anihentai-config) captures the signed stream from the live player.
  // The signature/PoW flow must not be forged in Dart.
  static Future<List<VideoStreamSource>> _extractNhPlayer({
    required Dio dio,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    CancelToken? cancelToken,
  }) async {
    return const [];
  }

  static Future<List<VideoStreamSource>> _extractBlogger({
    required Dio dio,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await dio.get<String>(
        embedUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': referer},
        ),
        cancelToken: cancelToken,
      );
      if (resp.statusCode != 200) return const [];
      final html = resp.data ?? '';
      final match = RegExp(
        r'VIDEO_CONFIG\s*=\s*(\{.*?\})\s*;',
        dotAll: true,
      ).firstMatch(html);
      if (match == null) return const [];
      final decoded = jsonDecode(match.group(1)!);
      if (decoded is! Map) return const [];
      final streams = decoded['streams'];
      if (streams is! List) return const [];

      final out = <VideoStreamSource>[];
      for (var i = 0; i < streams.length; i++) {
        final item = streams[i];
        if (item is! Map) continue;
        final playUrl = item['play_url']?.toString().trim() ?? '';
        if (!playUrl.startsWith('http://') && !playUrl.startsWith('https://')) {
          continue;
        }
        final itag = (item['format_id'] as num?)?.toInt();
        final quality = switch (itag) {
          37 => '1080p',
          22 => '720p',
          59 || 78 => '480p',
          18 => '360p',
          _ => 'Stream ${i + 1}',
        };
        out.add(
          VideoStreamSource(
            id: '${serverIdPrefix ?? 'blogger'}-$i',
            label: 'Blogger $quality',
            url: playUrl,
            kind: VideoStreamKind.progressive,
            qualityHeight: switch (itag) {
              37 => 1080,
              22 => 720,
              59 || 78 => 480,
              18 => 360,
              _ => null,
            },
            referer: 'https://www.blogger.com/',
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

  static Future<List<VideoStreamSource>> _extractDailymotion({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    String? serverIdPrefix,
    CancelToken? cancelToken,
  }) async {
    var videoId = uri.queryParameters['video']?.trim() ?? '';
    if (videoId.isEmpty && uri.pathSegments.isNotEmpty) {
      final idx = uri.pathSegments.indexOf('video');
      if (idx >= 0 && idx + 1 < uri.pathSegments.length) {
        videoId = uri.pathSegments[idx + 1].trim();
      }
    }
    if (videoId.isEmpty) return const [];

    try {
      final resp = await dio.get<dynamic>(
        'https://www.dailymotion.com/player/metadata/video/$videoId',
        options: Options(headers: {'Referer': embedUrl}),
        cancelToken: cancelToken,
      );
      if (resp.statusCode != 200) return const [];
      final data = resp.data is Map
          ? resp.data as Map
          : jsonDecode(resp.data?.toString() ?? '{}');
      if (data is! Map) return const [];
      final qualities = data['qualities'];
      if (qualities is! Map) return const [];

      final out = <VideoStreamSource>[];
      final seen = <String>{};
      final autoList = qualities['auto'];
      if (autoList is List) {
        for (final entry in autoList) {
          if (entry is! Map) continue;
          final url = entry['url']?.toString().trim() ?? '';
          if (url.isEmpty || !seen.add(url)) continue;
          out.add(
            VideoStreamSource(
              id: '${serverIdPrefix ?? 'dm'}-auto',
              label: 'Dailymotion Auto',
              url: url,
              kind: VideoStreamKind.hls,
              mimeType: entry['type']?.toString() ?? 'application/x-mpegURL',
              referer: 'https://www.dailymotion.com/',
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

  static Future<List<VideoStreamSource>> _extractStreamtape({
    required Dio dio,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await dio.get<String>(
        embedUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': referer},
        ),
        cancelToken: cancelToken,
      );
      if (resp.statusCode != 200) return const [];
      final html = resp.data ?? '';

      // Streamtape assigns e.g.:
      // document.getElementById('robotlink').innerHTML = '//streamtape.n'+ ('xcdet/get_video?...').substring(2).substring(1);
      final match = RegExp(
        r'''getElementById\(\s*['"](?:robotlink|norobotlink|ideoolink)['"]\s*\)\.innerHTML\s*=\s*['"]([^'"]+)['"]\s*\+\s*(?:''\s*\+\s*)?\(\s*['"]([^'"]+)['"]\s*\)((?:\.substring\(\s*\d+\s*\))+)''',
      ).firstMatch(html);
      if (match == null) return const [];

      final prefix = match.group(1) ?? '';
      var suffix = match.group(2) ?? '';
      final subs = match.group(3) ?? '';
      for (final subMatch in RegExp(
        r'\.substring\(\s*(\d+)\s*\)',
      ).allMatches(subs)) {
        final offset = int.tryParse(subMatch.group(1) ?? '') ?? 0;
        if (offset >= suffix.length) return const [];
        suffix = suffix.substring(offset);
      }

      var rawUrl = '$prefix$suffix'.trim();
      if (rawUrl.startsWith('//')) {
        rawUrl = 'https:$rawUrl';
      } else if (rawUrl.startsWith('/')) {
        rawUrl = 'https:/$rawUrl';
      }
      if (!rawUrl.startsWith('http://') && !rawUrl.startsWith('https://')) {
        return const [];
      }
      final streamUrl = rawUrl.contains('stream=1')
          ? rawUrl
          : '$rawUrl${rawUrl.contains('?') ? '&' : '?'}stream=1';

      final label =
          (serverLabelPrefix != null && serverLabelPrefix.trim().isNotEmpty)
          ? serverLabelPrefix.trim()
          : 'Streamtape';
      final qualityMatch = RegExp(
        r'(\d{3,4})p',
        caseSensitive: false,
      ).firstMatch(label);
      final qualityHeight = qualityMatch != null
          ? int.tryParse(qualityMatch.group(1) ?? '')
          : null;

      return [
        VideoStreamSource(
          id: '${serverIdPrefix ?? 'streamtape'}-0',
          label: label,
          url: streamUrl,
          kind: VideoStreamKind.progressive,
          mimeType: 'video/mp4',
          qualityHeight: qualityHeight,
          referer: embedUrl,
        ),
      ];
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<List<VideoStreamSource>> _extractXtwap({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final html = await _fetchHtml(
      dio: dio,
      embedUrl: embedUrl,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (html == null || html.isEmpty) return const [];
    final path = uri.path.toLowerCase();

    if (path.contains('cepat2') || path.contains('hls.php')) {
      // CEPAT and AnimeIndo's hls.php both keep the HLS master on
      // hls.xtwap.top in a JW `sources[].file` (live sample 2026-12-20:
      // `"file":"https://hls.xtwap.top/.../index.m3u8","type":...
      // ,"label":"AUTO"`); the JSON may escape slashes (`https:\/\/...`)
      // or encode `&` as `&amp;`.
      final cleaned = _unescapeForUrl(html);
      final fallbackLabel = path.contains('hls.php')
          ? 'XTwap HLS'
          : 'XTwap CEPAT';
      final pageOrigin =
          (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty
          ? uri.origin
          : null;
      final headers = pageOrigin == null
          ? const <String, String>{}
          : <String, String>{'Origin': pageOrigin};
      final out = <VideoStreamSource>[];
      final seen = <String>{};
      for (final match in _xtwapIndexM3u8Regex.allMatches(cleaned)) {
        final resolved = _resolveUrl(_trimUrlTail(match.group(0)!), uri);
        if (resolved == null || !resolved.contains('xtwap')) continue;
        if (!seen.add(resolved)) continue;
        out.add(
          VideoStreamSource(
            id: '${serverIdPrefix ?? 'xtwap'}-${out.length}',
            label: _label(fallbackLabel, serverLabelPrefix),
            url: resolved,
            kind: VideoStreamKind.hls,
            mimeType: 'application/x-mpegURL',
            referer: embedUrl,
            headers: headers,
          ),
        );
      }
      return _attachTracks(out, _extractHtmlSubtitleTracks(html, uri));
    }

    if (path.contains('btube3')) {
      final doc = html_parser.parse(html);
      final video = doc.querySelector('video#mediaplayer');
      final source = video?.querySelector('source[src]');
      final raw = (source?.attributes['src'] ?? video?.attributes['src'] ?? '')
          .trim();
      final resolved = raw.isEmpty ? null : _resolveUrl(raw, uri);
      if (resolved == null) return const [];
      final type = source?.attributes['type']?.trim().toLowerCase() ?? '';
      return _attachTracks([
        VideoStreamSource(
          id: '${serverIdPrefix ?? 'xtwap'}-0',
          label: _label('XTwap B-TUBE', serverLabelPrefix),
          url: resolved,
          kind: VideoStreamKind.progressive,
          mimeType: type.startsWith('video/') ? type : 'video/mp4',
          referer: embedUrl,
        ),
      ], _extractHtmlSubtitleTracks(html, uri));
    }
    return const [];
  }

  static Future<List<VideoStreamSource>> _extractHentaiTubeNewPlayer({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    CancelToken? cancelToken,
  }) async {
    final wrapperHtml = await _fetchBoundedHtml(
      dio: dio,
      url: embedUrl,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (wrapperHtml == null || wrapperHtml.isEmpty) return const [];
    // Bounded 1 hop: only a nested Blogger video.g iframe is followed
    // (with the wrapper as its frame Referer); anything else — including
    // another /new_player/ wrapper — is not recursed into.
    for (final match in _iframeSrcRegex.allMatches(wrapperHtml)) {
      final resolved = _resolveUrl(match.group(1) ?? '', uri);
      if (resolved == null) continue;
      final inner = Uri.tryParse(resolved);
      if (inner == null) continue;
      final innerHost = inner.host.toLowerCase();
      final innerPath = inner.path.toLowerCase();
      if (!innerHost.contains('blogger.com') ||
          !innerPath.contains('video.g')) {
        continue;
      }
      return _extractBlogger(
        dio: dio,
        embedUrl: resolved,
        referer: embedUrl,
        serverIdPrefix: serverIdPrefix,
        cancelToken: cancelToken,
      );
    }
    return const [];
  }

  static Future<List<VideoStreamSource>> _extractHentaiMamaDtEmbed({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final html = await _fetchBoundedHtml(
      dio: dio,
      url: embedUrl,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (html == null || html.isEmpty) return const [];

    // Live wrapper is a JW player whose setup sources are gdvid.info MP4s
    // (1080p/720p/480p); the browser renders them as <video src>, so the
    // static <video> shape is kept as a fallback below.
    final cleaned = _unescapeForUrl(html);
    final out = <VideoStreamSource>[];
    final seen = <String>{};
    for (final match in _jwMp4SourceRegex.allMatches(cleaned)) {
      final resolved = _resolveUrl(match.group(1) ?? '', uri);
      if (resolved == null || !seen.add(resolved)) continue;
      final resolvedUri = Uri.tryParse(resolved);
      final type = (match.group(3) ?? '').trim().toLowerCase();
      final isMp4 =
          type == 'mp4' ||
          type == 'video/mp4' ||
          (resolvedUri?.path.toLowerCase().endsWith('.mp4') ?? false);
      if (!isMp4) continue;
      final qualityLabel = (match.group(2) ?? '').trim();
      final qualityHeight = int.tryParse(
        _qualityHeightRegex.firstMatch(qualityLabel)?.group(1) ?? '',
      );
      final baseLabel = _label('HentaiMama', serverLabelPrefix);
      final label =
          qualityLabel.isEmpty ||
              baseLabel.toLowerCase().endsWith(qualityLabel.toLowerCase())
          ? baseLabel
          : '$baseLabel $qualityLabel';
      out.add(
        VideoStreamSource(
          id: '${serverIdPrefix ?? 'hentaimama'}-${out.length}',
          label: label,
          url: resolved,
          kind: VideoStreamKind.progressive,
          mimeType: 'video/mp4',
          qualityHeight: qualityHeight,
          referer: embedUrl,
        ),
      );
    }
    if (out.isNotEmpty) {
      return _attachTracks(out, _extractHtmlSubtitleTracks(html, uri));
    }

    final doc = html_parser.parse(html);
    final video =
        doc.querySelector('video[src]') ??
        doc.querySelector('video source[src]');
    final raw = (video?.attributes['src'] ?? '').trim();
    final resolved = raw.isEmpty ? null : _resolveUrl(raw, uri);
    if (resolved == null) return const [];
    final resolvedUri = Uri.tryParse(resolved);
    if (resolvedUri == null ||
        !resolvedUri.path.toLowerCase().endsWith('.mp4')) {
      return const [];
    }
    return _attachTracks([
      VideoStreamSource(
        id: '${serverIdPrefix ?? 'hentaimama'}-0',
        label: _label('HentaiMama', serverLabelPrefix),
        url: resolved,
        kind: VideoStreamKind.progressive,
        mimeType: 'video/mp4',
        referer: embedUrl,
      ),
    ], _extractHtmlSubtitleTracks(html, uri));
  }

  static Future<List<VideoStreamSource>> _extractMp4Upload({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final html = await _fetchHtml(
      dio: dio,
      embedUrl: embedUrl,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (html == null || html.isEmpty) return const [];
    final doc = html_parser.parse(html);
    final container = doc.querySelector('.media-container');
    final video =
        container?.querySelector('video[src]') ??
        doc.querySelector('video[src]') ??
        doc.querySelector('video source[src]');
    final raw = (video?.attributes['src'] ?? '').trim();
    final resolved = raw.isEmpty ? null : _resolveUrl(raw, uri);
    if (resolved == null) return const [];
    return _attachTracks([
      VideoStreamSource(
        id: '${serverIdPrefix ?? 'mp4upload'}-0',
        label: _label('MP4Upload', serverLabelPrefix),
        url: resolved,
        kind: VideoStreamKind.progressive,
        mimeType: 'video/mp4',
        referer: embedUrl,
      ),
    ], _extractHtmlSubtitleTracks(html, uri));
  }

  static Future<List<VideoStreamSource>> _extractOdcdn({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final html = await _fetchHtml(
      dio: dio,
      embedUrl: embedUrl,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (html == null || html.isEmpty) return const [];
    final match = RegExp(
      r'\b(?:const|var|let)\s+videoURL\s*=\s*([\x22\x27])(.*?)\1',
      dotAll: true,
    ).firstMatch(html);
    if (match == null) return const [];
    final resolved = _resolveUrl(match.group(2) ?? '', uri);
    if (resolved == null) return const [];
    return _attachTracks([
      VideoStreamSource(
        id: '${serverIdPrefix ?? 'odcdn'}-0',
        label: _label('ODCDN', serverLabelPrefix),
        url: resolved,
        kind: VideoStreamKind.progressive,
        mimeType: 'video/mp4',
        referer: embedUrl,
      ),
    ], _extractHtmlSubtitleTracks(html, uri));
  }

  static Future<List<VideoStreamSource>> _extractFiledon({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final html = await _fetchHtml(
      dio: dio,
      embedUrl: embedUrl,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (html == null || html.isEmpty) return const [];
    final pageEl = html_parser.parse(html).querySelector('[data-page]');
    final rawPage = pageEl?.attributes['data-page']?.trim() ?? '';
    if (rawPage.isEmpty) return const [];

    Object? decoded;
    try {
      decoded = jsonDecode(_decodeHtmlEntities(rawPage));
    } catch (_) {
      return const [];
    }
    if (decoded is! Map) return const [];
    final props = decoded['props'];
    if (props is! Map) return const [];

    // Inertia route definitions also carry an `hls.m3u8` template — only the
    // actual `media.hls_url` value is a stream.
    final media = props['media'];
    final hlsRaw = media is Map
        ? ((media['hls_url'] ?? media['preview_url'])?.toString().trim() ?? '')
        : '';
    final hlsUrl = hlsRaw.isEmpty ? null : _resolveUrl(hlsRaw, uri);
    if (hlsUrl != null) {
      return _attachTracks([
        VideoStreamSource(
          id: '${serverIdPrefix ?? 'filedon'}-0',
          label: _label('Filedon', serverLabelPrefix),
          url: hlsUrl,
          kind: VideoStreamKind.hls,
          mimeType: 'application/x-mpegURL',
          referer: embedUrl,
        ),
      ], _extractHtmlSubtitleTracks(html, uri));
    }

    final fileUrl = _resolveUrl(props['url']?.toString().trim() ?? '', uri);
    if (fileUrl == null) return const [];
    final files = props['files'];
    var mimeType = 'video/mp4';
    if (files is Map) {
      final declared = files['mime_type']?.toString().trim() ?? '';
      if (declared.startsWith('video/')) mimeType = declared;
    }
    return _attachTracks([
      VideoStreamSource(
        id: '${serverIdPrefix ?? 'filedon'}-0',
        label: _label('Filedon', serverLabelPrefix),
        url: fileUrl,
        kind: VideoStreamKind.progressive,
        mimeType: mimeType,
        referer: embedUrl,
      ),
    ], _extractHtmlSubtitleTracks(html, uri));
  }

  static Future<List<VideoStreamSource>> _extractPackedHost({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final html = await _fetchHtml(
      dio: dio,
      embedUrl: embedUrl,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (html == null || html.isEmpty) return const [];
    final lowerHost = uri.host.toLowerCase();
    final fallback = lowerHost.contains('streamhihi')
        ? 'Streamhihi'
        : (lowerHost.contains('minochinos.com') ? 'Minochinos' : 'Morencius');
    final sections = <String>[...PackerUnpacker.unpackAll(html), html];
    final regex = RegExp(
      r'(?:(?:https?:)?//)[^\s\x22\x27<>\\]+\.m3u8[^\s\x22\x27<>\\]*',
      caseSensitive: false,
    );
    // LK21 `streamrevlino.xyz` serves its HLS playlist as `.txt`
    // (`.../links.hls3/master.txt`, `index-v1-a1.txt`): match HLS-ish `.txt`
    // basenames alongside `.m3u8`, absolute or relative. A bare `.txt` match
    // would misclassify subtitles/robots as HLS, so the stem is required.
    final txtRegex = RegExp(
      r'(?:(?:https?:)?//)[^\s\x22\x27<>\\]*?/(?:master|playlist|chunklist|media|index[^/\s\x22\x27<>\\]*|links[^/\s\x22\x27<>\\]*\.hls\d*)[^\s\x22\x27<>\\]*\.txt(?:[?#][^\s\x22\x27<>\\]*)?',
      caseSensitive: false,
    );
    final out = <VideoStreamSource>[];
    final seen = <String>{};
    // Hotlink guard for hosts that check it (morencius `/stream/...`).
    final pageOrigin =
        (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty
        ? uri.origin
        : null;
    final headers = pageOrigin == null
        ? const <String, String>{}
        : <String, String>{'Origin': pageOrigin};
    // Quoted relative manifests (e.g. morencius `/stream/.../master.m3u8`,
    // LK21 `streamrevlino.xyz` `/.../master.txt`).
    final relativeRegex = RegExp(
      r'''["'](/[^\s\x22\x27<>\\]+\.m3u8[^\s\x22\x27<>\\]*)["']''',
      caseSensitive: false,
    );
    final relativeTxtRegex = RegExp(
      r'''["'](/[^\s\x22\x27<>\\]*?/(?:master|playlist|chunklist|media|index[^/\s\x22\x27<>\\]*)[^\s\x22\x27<>\\]*\.txt(?:[?#][^\s\x22\x27<>\\]*)?)["']''',
      caseSensitive: false,
    );
    void addResolved(String? resolved) {
      if (resolved == null || !seen.add(resolved)) return;
      out.add(
        VideoStreamSource(
          id: '${serverIdPrefix ?? 'packer'}-${out.length}',
          label: _label(fallback, serverLabelPrefix),
          url: resolved,
          kind: VideoStreamKind.hls,
          mimeType: 'application/x-mpegURL',
          referer: embedUrl,
          headers: headers,
        ),
      );
    }

    for (final section in sections) {
      final cleaned = _unescapeForUrl(section);
      for (final match in regex.allMatches(cleaned)) {
        addResolved(_resolveUrl(_trimUrlTail(match.group(0)!), uri));
      }
      for (final match in txtRegex.allMatches(cleaned)) {
        addResolved(_resolveUrl(_trimUrlTail(match.group(0)!), uri));
      }
      for (final match in relativeRegex.allMatches(cleaned)) {
        addResolved(_resolveUrl(match.group(1)!, uri));
      }
      for (final match in relativeTxtRegex.allMatches(cleaned)) {
        addResolved(_resolveUrl(match.group(1)!, uri));
      }
    }
    return _attachTracks(out, _extractHtmlSubtitleTracks(html, uri));
  }

  static Future<List<VideoStreamSource>> _extractHentaimoEmbed({
    required Dio dio,
    required Uri uri,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final html = await _fetchHtml(
      dio: dio,
      embedUrl: embedUrl,
      referer: referer,
      cancelToken: cancelToken,
    );
    if (html == null || html.isEmpty) return const [];

    final match = RegExp(
      r'"sources"\s*:\s*(\[[^\]]*\])',
      dotAll: true,
    ).firstMatch(html);
    if (match == null) return const [];

    List<dynamic> rawSources;
    try {
      rawSources = jsonDecode(match.group(1)!) as List<dynamic>;
    } catch (_) {
      return const [];
    }

    final seen = <String>{};
    final out = <VideoStreamSource>[];
    for (final item in rawSources) {
      if (item is! Map) continue;
      final rawSrc = item['src']?.toString() ?? '';
      final resolved = _resolveUrl(rawSrc, uri);
      if (resolved == null || !seen.add(resolved)) continue;
      final rawType = item['type']?.toString().toLowerCase() ?? '';
      final isHls =
          rawType.contains('mpegurl') ||
          resolved.toLowerCase().contains('.m3u8');
      final kind = isHls
          ? VideoStreamKind.hls
          : (directMediaKind(Uri.parse(resolved)) ??
                VideoStreamKind.progressive);
      final itemLabel = item['label']?.toString().trim() ?? '';
      final fallbackLabel =
          itemLabel.isEmpty || itemLabel.toLowerCase() == 'auto'
          ? 'Server ${out.length + 1}'
          : itemLabel;
      out.add(
        VideoStreamSource(
          id: '${serverIdPrefix ?? 'hentaimo'}-${out.length}',
          label: _label(fallbackLabel, serverLabelPrefix),
          url: resolved,
          kind: kind,
          mimeType: isHls ? 'application/x-mpegURL' : null,
          referer: embedUrl,
        ),
      );
    }
    return _attachTracks(out, _extractHtmlSubtitleTracks(html, uri));
  }

  /// HTML scan cap for subtitle extraction: only the first 512 KiB of a
  /// page is scanned, so a hostile/huge page cannot force unbounded work.
  static const int _subtitleHtmlScanCapChars = 512 * 1024;

  /// Retained subtitle tracks per extraction (bounded-everything).
  static const int _maxSubtitleTracks = 16;

  /// Subtitle tracks declared by [html] itself (JW `tracks[]` and
  /// `<track kind="subtitles|captions">`), resolved against [base].
  /// Public for the generic reader's MacCMS `jsonAssignment` lane, whose
  /// tracks belong to the chapter page. Never throws; capped at
  /// [_maxSubtitleTracks] dialogue tracks.
  ///
  /// Wired exits (HTML-in-hand extractors attach these tracks to their
  /// own sources): xtwap, packed, hentaimo, hentaimama, mp4upload,
  /// odcdn, filedon, plus [extractFromPage]'s supplied-HTML wrapper.
  /// Deliberately unwired: blogger/dailymotion/streamtape (structured
  /// non-JW payloads — they can supply captions via the sniff lane when
  /// sniffing runs, though a successful Dart source may skip embed
  /// sniffing) and nhplayer (stub, plan B9).
  static List<VideoSubtitleTrack> subtitleTracksFromHtml(
    String html,
    Uri base,
  ) => _extractHtmlSubtitleTracks(html, base);

  static List<VideoSubtitleTrack> _extractHtmlSubtitleTracks(
    String html,
    Uri base,
  ) {
    if (html.isEmpty) return const [];
    final scan = _subtitleScanPrefix(html);
    final out = <VideoSubtitleTrack>[];
    final seen = <String>{};
    void addTrack(
      String? rawUrl,
      String? label,
      String? language, {
      String? kind,
    }) {
      if (out.length >= _maxSubtitleTracks) return;
      if (kind != null) {
        final normalizedKind = kind.trim().toLowerCase();
        if (normalizedKind != 'subtitles' && normalizedKind != 'captions') {
          return;
        }
      }
      final raw = rawUrl?.trim() ?? '';
      if (raw.isEmpty) return;
      // Malformed percent-escapes would be silently re-encoded by
      // Uri.resolve (`%zz` -> `%25zz`, a dead URL); skip the candidate.
      if (RegExp(r'%(?![0-9A-Fa-f]{2})').hasMatch(raw)) return;
      String? resolved;
      try {
        resolved = _resolveUrl(raw, base);
      } catch (_) {
        // A malformed candidate (bad percent-encoding, invalid host, ...)
        // must never abort extraction of the remaining tracks/sources.
        return;
      }
      if (resolved == null) return;
      if (!SubtitleUrlFilter.isDialogueSubtitleUrl(resolved)) return;
      if (!seen.add(resolved)) return;
      final cleanLabel = label?.trim() ?? '';
      final cleanLanguage = language?.trim() ?? '';
      out.add(
        VideoSubtitleTrack(
          url: resolved,
          mimeType: VideoSubtitleTrack.inferSubtitleMimeType(resolved),
          label: cleanLabel.isEmpty ? null : cleanLabel,
          language: cleanLanguage.isEmpty ? null : cleanLanguage,
        ),
      );
    }

    // Non-overlapping `tracks[` arrays only: a marker inside an array
    // already consumed (or after an unclosed array, which consumes the
    // rest of the prefix) is never rescanned — total work stays linear
    // in the scanned prefix. The cap counts ACCEPTED unique dialogue
    // tracks (addTrack filters sprites/duplicates/kinds), so filtered
    // candidates never consume retention slots.
    var consumedUntil = -1;
    for (final match in RegExp(
      r"""["']?tracks["']?\s*:\s*\[""",
    ).allMatches(scan)) {
      if (out.length >= _maxSubtitleTracks) break;
      final start = match.end - 1;
      if (start < consumedUntil) continue;
      final close = _findMatchingBracket(scan, start);
      final arrayText = close < 0
          ? scan.substring(start)
          : scan.substring(start, close + 1);
      for (final track in _jwCandidates(arrayText)) {
        addTrack(track.file, track.label, track.language, kind: track.kind);
        if (out.length >= _maxSubtitleTracks) break;
      }
      if (close < 0) break;
      consumedUntil = close + 1;
    }
    if (out.length < _maxSubtitleTracks) {
      try {
        final doc = html_parser.parse(scan);
        for (final el in doc.querySelectorAll('track')) {
          final kind = (el.attributes['kind'] ?? '').trim().toLowerCase();
          if (kind != 'subtitles' && kind != 'captions') continue;
          addTrack(
            el.attributes['src'],
            el.attributes['label'],
            el.attributes['srclang'] ?? el.attributes['language'],
          );
          if (out.length >= _maxSubtitleTracks) break;
        }
      } catch (_) {
        // Malformed markup must never break stream extraction.
      }
    }
    return out;
  }

  /// First prefix of [html] whose UTF-8 encoding fits the scan cap.
  /// Measured in BYTES (a 512 KiB char cap would admit ~1.5 MiB of
  /// 3-byte characters); stops before the cap is exceeded, never splits
  /// a surrogate pair.
  static String _subtitleScanPrefix(String html) {
    var bytes = 0;
    var i = 0;
    while (i < html.length) {
      final unit = html.codeUnitAt(i);
      final int charBytes;
      final int step;
      if (unit < 0x80) {
        charBytes = 1;
        step = 1;
      } else if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < html.length) {
        final next = html.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          charBytes = 4;
          step = 2;
        } else {
          charBytes = 3;
          step = 1;
        }
      } else if (unit < 0x800) {
        charBytes = 2;
        step = 1;
      } else {
        charBytes = 3;
        step = 1;
      }
      if (bytes + charBytes > _subtitleHtmlScanCapChars) break;
      bytes += charBytes;
      i += step;
    }
    return i >= html.length ? html : html.substring(0, i);
  }

  /// Raw JW candidates of ONE `tracks[...]` array text: JSON-decode
  /// attempt, then per-object field regexes. Generation stops after
  /// [_maxJwRawCandidates] raw candidates (acceptance filtering and the
  /// retained-track cap live in the caller, so filtered candidates here
  /// never consume retention slots).
  static const int _maxJwRawCandidates = 256;

  static List<({String file, String? label, String? language, String? kind})>
  _jwCandidates(String arrayText) {
    final out =
        <({String file, String? label, String? language, String? kind})>[];
    try {
      final decoded = jsonDecode(arrayText);
      if (decoded is List) {
        for (final item in decoded) {
          if (out.length >= _maxJwRawCandidates) break;
          if (item is! Map) continue;
          final file = (item['file'] ?? item['src'])?.toString().trim() ?? '';
          if (file.isEmpty) continue;
          out.add((
            file: file,
            label: item['label']?.toString(),
            language: (item['language'] ?? item['srclang'])?.toString(),
            kind: item['kind']?.toString(),
          ));
        }
        return out;
      }
    } catch (_) {
      // Fall through to the per-object regexes below.
    }
    for (final object in RegExp(
      r'\{[^{}]*\}',
      dotAll: true,
    ).allMatches(arrayText)) {
      if (out.length >= _maxJwRawCandidates) break;
      final body = object.group(0)!;
      final file = _jwField(body, 'file') ?? _jwField(body, 'src');
      if (file == null || file.trim().isEmpty) continue;
      out.add((
        file: file,
        label: _jwField(body, 'label'),
        language: _jwField(body, 'language') ?? _jwField(body, 'srclang'),
        kind: _jwField(body, 'kind'),
      ));
    }
    return out;
  }

  static String? _jwField(String body, String key) {
    final match = RegExp('''["']?$key["']?\\s*:\\s*["']([^"']*)["']''')
        .firstMatch(body);
    return match?.group(1);
  }

  /// Index of the `]` matching the `[` at [start], respecting quoted
  /// strings; -1 when the array never closes within [scan].
  static int _findMatchingBracket(String scan, int start) {
    var depth = 0;
    String? quote;
    for (var i = start; i < scan.length; i++) {
      final ch = scan[i];
      if (quote != null) {
        if (ch == r'\') {
          i++;
        } else if (ch == quote) {
          quote = null;
        }
        continue;
      }
      if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch == '[' || ch == '{') {
        depth++;
      } else if (ch == ']' || ch == '}') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  /// Merge [tracks] into every source of one extraction (same-page
  /// attribution), deduped by URL against tracks the source already has.
  static List<VideoStreamSource> _attachTracks(
    List<VideoStreamSource> sources,
    List<VideoSubtitleTrack> tracks,
  ) {
    if (sources.isEmpty || tracks.isEmpty) return sources;
    return [
      for (final source in sources)
        source.copyWith(
          subtitles: [
            ...source.subtitles,
            for (final track in tracks)
              if (!source.subtitles.any((s) => s.url == track.url)) track,
          ].take(_maxSubtitleTracks).toList(),
        ),
    ];
  }

  /// Bounded fetch for the small known wrapper shells: fixed timeouts and
  /// a payload-size guard on top of the caller's Dio/CancelToken (the Dio
  /// itself stays caller-owned, so there is nothing extra to close).
  static Future<String?> _fetchBoundedHtml({
    required Dio dio,
    required String url,
    required String referer,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': referer},
          sendTimeout: _wrapperTimeout,
          receiveTimeout: _wrapperTimeout,
        ),
        cancelToken: cancelToken,
      );
      if (resp.statusCode != 200) return null;
      final data = resp.data ?? '';
      if (data.length > _wrapperMaxHtmlChars) return null;
      return data;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _fetchHtml({
    required Dio dio,
    required String embedUrl,
    required String referer,
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await dio.get<String>(
        embedUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': referer},
        ),
        cancelToken: cancelToken,
      );
      if (resp.statusCode != 200) return null;
      return resp.data ?? '';
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return null;
    } catch (_) {
      return null;
    }
  }

  static String _label(String fallback, String? prefix) {
    final value = prefix?.trim() ?? '';
    return value.isEmpty ? fallback : value;
  }

  static String _unescapeForUrl(String raw) {
    var s = _decodeHtmlEntities(raw).replaceAll(r'\/', '/');
    s = s.replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})'), (m) {
      final cp = int.tryParse(m.group(1)!, radix: 16);
      return cp == null ? m.group(0)! : String.fromCharCode(cp);
    });
    return s.replaceAll(r'\x3A', ':').replaceAll(r'\x2F', '/');
  }

  static String _trimUrlTail(String raw) =>
      raw.replaceFirst(RegExp(r'[,;)\]}]+$'), '');

  static String? _resolveUrl(String raw, Uri base) {
    var value = _unescapeForUrl(raw).trim();
    if (value.isEmpty) return null;
    if (value.startsWith('//')) value = '${base.scheme}:$value';
    final resolved = base.resolve(value).toString();
    if (!resolved.startsWith('http://') && !resolved.startsWith('https://')) {
      return null;
    }
    return resolved;
  }

  static String _decodeHtmlEntities(String raw) {
    var s = raw.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);?'), (m) {
      final cp = int.tryParse(m.group(1)!, radix: 16);
      return cp == null ? m.group(0)! : _codePoint(cp);
    });
    s = s.replaceAllMapped(RegExp(r'&#(\d+);?'), (m) {
      final cp = int.tryParse(m.group(1) ?? '');
      return cp == null ? m.group(0)! : _codePoint(cp);
    });
    return s
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&');
  }

  static String _codePoint(int cp) {
    try {
      return String.fromCharCode(cp);
    } catch (_) {
      return '';
    }
  }
}
