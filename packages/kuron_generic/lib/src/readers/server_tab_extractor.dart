import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;

class ServerEmbedCandidate {
  const ServerEmbedCandidate({
    required this.tabId,
    required this.label,
    required this.embedUrl,
    required this.ordinal,
  });

  final String tabId;
  final String label;
  final String embedUrl;
  final int ordinal;
}

/// Extracts ordered embed candidates from AJAX tab players (e.g., WordPress
/// Muvipro on LK21) or inline SSR JSON/Next.js flight payloads (e.g., PusatFilm21).
class ServerTabExtractor {
  static Future<List<ServerEmbedCandidate>> extractFormAjaxEmbeds({
    required Dio dio,
    required String html,
    required String chapterUrl,
    required Map<String, dynamic> config,
    CancelToken? cancelToken,
  }) async {
    final mode = (config['mode'] as String?)?.trim() ?? '';
    if (mode != 'formAjax') return const [];

    final chapterUri = Uri.tryParse(chapterUrl);
    if (chapterUri == null || !chapterUri.hasAuthority) return const [];

    final endpointRaw = (config['endpoint'] as String?)?.trim() ?? '';
    if (endpointRaw.isEmpty) return const [];
    final endpointUri = chapterUri.resolve(endpointRaw);
    if (endpointUri.scheme != chapterUri.scheme ||
        endpointUri.host.toLowerCase() != chapterUri.host.toLowerCase() ||
        endpointUri.port != chapterUri.port) {
      return const [];
    }

    final containerSel =
        (config['container'] as String?)?.trim() ??
        '#muvipro_player_content_id';
    final tabSel =
        (config['tabSelector'] as String?)?.trim() ??
        'ul.muvipro-player-tabs > li > a[href]';
    final postIdAttr =
        (config['postIdAttribute'] as String?)?.trim() ?? 'data-id';
    final tabAttr = (config['tabAttribute'] as String?)?.trim() ?? 'href';
    final tabPatternRaw =
        (config['tabValuePattern'] as String?)?.trim() ?? r'^#(p[1-9][0-9]*)$';
    final action =
        (config['action'] as String?)?.trim() ?? 'muvipro_player_content';
    final embedSel =
        (config['embedSelector'] as String?)?.trim() ?? 'iframe[src]';
    final maxTabs = ((config['maxTabs'] as num?)?.toInt() ?? 12).clamp(1, 24);

    final doc = html_parser.parse(html);
    final container = doc.querySelector(containerSel);
    final postId = container?.attributes[postIdAttr]?.trim() ?? '';
    if (postId.isEmpty) return const [];

    final tabRegex = RegExp(tabPatternRaw);
    final tabSpecs = <({String tabId, String label, int ordinal})>[];
    final seenTabs = <String>{};

    for (final anchor in doc.querySelectorAll(tabSel)) {
      if (tabSpecs.length >= maxTabs) break;
      final rawAttr = anchor.attributes[tabAttr]?.trim() ?? '';
      if (rawAttr.isEmpty) continue;
      final match = tabRegex.firstMatch(rawAttr);
      final tabId = (match != null && match.groupCount >= 1)
          ? (match.group(1) ?? '').trim()
          : rawAttr;
      if (tabId.isEmpty || !seenTabs.add(tabId)) continue;
      final text = anchor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      final label = text.isNotEmpty ? text : 'Server ${tabSpecs.length + 1}';
      tabSpecs.add((tabId: tabId, label: label, ordinal: tabSpecs.length));
    }

    if (tabSpecs.isEmpty) return const [];

    final origin = '${chapterUri.scheme}://${chapterUri.authority}';
    final results = List<ServerEmbedCandidate?>.filled(tabSpecs.length, null);

    // Bounded concurrency of 2 to avoid tripping site rate limits.
    for (var start = 0; start < tabSpecs.length; start += 2) {
      final end = (start + 2).clamp(0, tabSpecs.length);
      await Future.wait([
        for (var i = start; i < end; i++)
          () async {
            final spec = tabSpecs[i];
            try {
              final postTarget = dio.options.baseUrl.startsWith(origin)
                  ? '${endpointUri.path}${endpointUri.hasQuery ? '?${endpointUri.query}' : ''}'
                  : endpointUri.toString();
              final resp = await dio.post<String>(
                postTarget,
                data: {'action': action, 'tab': spec.tabId, 'post_id': postId},
                options: Options(
                  contentType: Headers.formUrlEncodedContentType,
                  responseType: ResponseType.plain,
                  headers: {'Referer': chapterUrl, 'Origin': origin},
                ),
                cancelToken: cancelToken,
              );
              if (resp.statusCode != 200) return;
              final body = resp.data?.trim() ?? '';
              if (body.isEmpty || body == '0' || body == '-1') return;
              final frag = html_parser.parseFragment(body);
              final embedEl = frag.querySelector(embedSel);
              final rawSrc =
                  (embedEl?.attributes['src'] ??
                          embedEl?.attributes['data-src'])
                      ?.trim() ??
                  '';
              if (rawSrc.isEmpty) return;
              final resolved = chapterUri.resolve(rawSrc);
              if (resolved.scheme != 'http' && resolved.scheme != 'https') {
                return;
              }
              results[i] = ServerEmbedCandidate(
                tabId: spec.tabId,
                label: spec.label,
                embedUrl: resolved.toString(),
                ordinal: spec.ordinal,
              );
            } on DioException catch (e) {
              if (e.type == DioExceptionType.cancel) rethrow;
            } catch (_) {
              // Ignore dead/malformed tab fragment and keep other servers.
            }
          }(),
      ]);
    }

    return results.whereType<ServerEmbedCandidate>().toList(growable: false);
  }

  static List<ServerEmbedCandidate> extractInlineEmbeds({
    required String html,
    required String chapterUrl,
    required Map<String, dynamic> config,
  }) {
    final patternRaw = (config['inlineEmbedPattern'] as String?)?.trim() ?? '';
    if (patternRaw.isEmpty) return const [];

    final chapterUri = Uri.tryParse(chapterUrl);
    final regex = RegExp(patternRaw);
    final excludes = <RegExp>[];
    final rawExcludes = config['excludeEmbedPatterns'];
    if (rawExcludes is List) {
      for (final item in rawExcludes) {
        final s = item.toString().trim();
        if (s.isNotEmpty) excludes.add(RegExp(s, caseSensitive: false));
      }
    }

    final seen = <String>{};
    final out = <ServerEmbedCandidate>[];
    for (final match in regex.allMatches(html)) {
      if (match.groupCount < 1) continue;
      var raw = (match.group(1) ?? '').trim();
      if (raw.isEmpty) continue;
      raw = raw
          .replaceAll(r'\u0026', '&')
          .replaceAll(r'\/', '/')
          .replaceAll('&amp;', '&');
      final resolved = chapterUri != null
          ? chapterUri.resolve(raw).toString()
          : raw;
      if (!resolved.startsWith('http://') && !resolved.startsWith('https://')) {
        continue;
      }
      if (excludes.any((re) => re.hasMatch(resolved))) continue;
      if (!seen.add(resolved)) continue;
      final hostLabel = _friendlyHostLabel(resolved);
      final idx = out.length;
      out.add(
        ServerEmbedCandidate(
          tabId: 'embed-$idx',
          label: hostLabel == null
              ? 'Server ${idx + 1}'
              : 'Server ${idx + 1} - $hostLabel',
          embedUrl: resolved,
          ordinal: idx,
        ),
      );
    }
    return out;
  }

  /// Expands `kotakajaib.me/embed/{share}` into its underlying mirror URLs
  /// (`vikingfile-1080`, `vikingfile-720`, `hydrax`, etc.) via its JSON source
  /// endpoint so the sniffer can load each mirror as a top-level frame.
  static Future<List<ServerEmbedCandidate>> expandKotakajaibMirrors({
    required Dio dio,
    required ServerEmbedCandidate candidate,
    required String chapterUrl,
    int maxMirrors = 6,
    CancelToken? cancelToken,
  }) async {
    final embedUri = Uri.tryParse(candidate.embedUrl);
    if (embedUri == null ||
        !embedUri.host.toLowerCase().contains('kotakajaib')) {
      return [candidate];
    }
    try {
      final pageResp = await dio.get<String>(
        candidate.embedUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': chapterUrl},
        ),
        cancelToken: cancelToken,
      );
      if (pageResp.statusCode != 200) return [candidate];
      final html = pageResp.data ?? '';
      final doc = html_parser.parse(html);
      final kp = doc.querySelector('#kp');
      final share = kp?.attributes['data-share']?.trim() ?? '';
      final token = kp?.attributes['data-token']?.trim() ?? '';
      if (share.isEmpty || token.isEmpty) return [candidate];

      final mirrorKeys = <String>[];
      final seen = <String>{};
      final first = kp?.attributes['data-first']?.trim() ?? '';
      if (first.isNotEmpty && seen.add(first)) mirrorKeys.add(first);
      for (final el in doc.querySelectorAll('[data-p]')) {
        if (mirrorKeys.length >= maxMirrors) break;
        final key = el.attributes['data-p']?.trim() ?? '';
        if (key.isNotEmpty && seen.add(key)) mirrorKeys.add(key);
      }
      if (mirrorKeys.isEmpty) return [candidate];

      final origin = '${embedUri.scheme}://${embedUri.authority}';
      final encodedToken = Uri.encodeQueryComponent(token);
      final expanded = <ServerEmbedCandidate>[];

      for (var i = 0; i < mirrorKeys.length; i++) {
        final key = mirrorKeys[i];
        try {
          final apiResp = await dio.get<dynamic>(
            '$origin/embed/$share/source/$key?t=$encodedToken',
            options: Options(
              responseType: ResponseType.plain,
              headers: {'Referer': candidate.embedUrl},
            ),
            cancelToken: cancelToken,
          );
          if (apiResp.statusCode != 200) continue;
          final rawData = apiResp.data;
          final decoded = rawData is Map
              ? rawData
              : jsonDecode(rawData?.toString().trim() ?? '');
          if (decoded is! Map) continue;
          final rawUrl = decoded['u']?.toString().trim() ?? '';
          if (rawUrl.isEmpty) continue;
          final resolved = embedUri.resolve(rawUrl).toString();
          if (!resolved.startsWith('http://') &&
              !resolved.startsWith('https://')) {
            continue;
          }
          expanded.add(
            ServerEmbedCandidate(
              tabId: '${candidate.tabId}-$key',
              label: _formatMirrorLabel(key),
              embedUrl: resolved,
              ordinal: expanded.length,
            ),
          );
        } on DioException catch (e) {
          if (e.type == DioExceptionType.cancel) rethrow;
        } catch (_) {
          // Ignore broken mirror and keep others.
        }
      }
      return expanded.isNotEmpty ? expanded : [candidate];
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return [candidate];
    } catch (_) {
      return [candidate];
    }
  }

  static String _formatMirrorLabel(String key) {
    final parts = key.split('-');
    if (parts.length == 2 && int.tryParse(parts[1]) != null) {
      final host = parts[0][0].toUpperCase() + parts[0].substring(1);
      return '$host ${parts[1]}p';
    }
    return key[0].toUpperCase() + key.substring(1);
  }

  static String? _friendlyHostLabel(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return null;
    final clean = host.startsWith('www.') ? host.substring(4) : host;
    final first = clean.split('.').first;
    if (first.isEmpty) return null;
    return first[0].toUpperCase() + first.substring(1);
  }
}
