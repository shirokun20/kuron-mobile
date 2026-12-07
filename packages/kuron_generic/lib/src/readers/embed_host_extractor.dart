import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';

/// Pure-Dart 0-WebView extractors for common embed hosts (`nhplayer.com`,
/// `blogger.com/video.g`, `dailymotion.com`, `streamtape.*`).
class EmbedHostExtractor {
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

  static bool canHandle(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    return host.contains('nhplayer.com') ||
        (host.contains('blogger.com') && path.contains('video.g')) ||
        host.contains('dailymotion.com') ||
        _isStreamtapeHost(host);
  }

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
    return const [];
  }

  static Future<List<VideoStreamSource>> _extractNhPlayer({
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
      final match = RegExp(r"""player\.php\?([^"'\s<>]+)""").firstMatch(html);
      if (match == null) return const [];
      final params = Uri.splitQueryString(match.group(1)!);
      final vidRaw = _decodeBase64Safe(params['vid']);
      if (vidRaw == null || vidRaw.isEmpty) return const [];
      final videoUrl = vidRaw.split('|').first.trim();
      if (!videoUrl.startsWith('http://') && !videoUrl.startsWith('https://')) {
        return const [];
      }

      final subtitles = <VideoSubtitleTrack>[];
      final subUrl = _decodeBase64Safe(params['s'])?.trim() ?? '';
      if (subUrl.startsWith('http://') || subUrl.startsWith('https://')) {
        subtitles.add(
          VideoSubtitleTrack(
            url: subUrl,
            mimeType: VideoSubtitleTrack.inferSubtitleMimeType(subUrl),
          ),
        );
      }

      return [
        VideoStreamSource(
          id: '${serverIdPrefix ?? 'nhplayer'}-0',
          label: 'NhPlayer',
          url: videoUrl,
          kind: VideoStreamSource.inferKindFromUrl(videoUrl),
          referer: embedUrl,
          subtitles: subtitles,
        ),
      ];
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return const [];
    } catch (_) {
      return const [];
    }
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

  static String? _decodeBase64Safe(String? input) {
    if (input == null || input.trim().isEmpty) return null;
    try {
      var normalized = input.trim().replaceAll('-', '+').replaceAll('_', '/');
      while (normalized.length % 4 != 0) {
        normalized += '=';
      }
      return utf8.decode(base64Decode(normalized));
    } catch (_) {
      return null;
    }
  }
}
