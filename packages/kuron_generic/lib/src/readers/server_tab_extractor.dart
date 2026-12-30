import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:html/dom.dart' as dom;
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
  /// Reads a JSON object assigned at the start of an inline script.
  /// The configured field is read from the decoded object after checking
  /// MacCMS's optional encryption flag.
  static Uri? extractJsonAssignmentUrl({
    required dom.Document document,
    required Object? config,
  }) {
    if (config is! Map) return null;
    final variable = config['variable'];
    final urlField = config['urlField'];
    if (variable is! String ||
        !RegExp(r'^[A-Za-z_$][\w$]*$').hasMatch(variable) ||
        urlField is! String ||
        urlField.isEmpty) {
      return null;
    }

    final payload = _decodeJsonAssignment(document, variable);
    if (payload == null) return null;
    final value = payload[urlField];
    if (value is! String) return null;
    return Uri.tryParse(value.trim());
  }

  /// Every image-like URL carried by the same JSON assignment MacCMS
  /// players use for streams: the configured [urlField] first, then the
  /// conventional `url_next` (next episode/page) when it is a distinct
  /// string. Bounded to those two fields by construction — no scanning.
  /// Callers classify each candidate (extension) and dedupe; this only
  /// extracts, mirroring [extractJsonAssignmentUrl]'s strict decode.
  static List<Uri> extractJsonAssignmentImageUrls({
    required dom.Document document,
    required Object? config,
  }) {
    if (config is! Map) return const [];
    final variable = config['variable'];
    final urlField = config['urlField'];
    if (variable is! String ||
        !RegExp(r'^[A-Za-z_$][\w$]*$').hasMatch(variable) ||
        urlField is! String ||
        urlField.isEmpty) {
      return const [];
    }
    final payload = _decodeJsonAssignment(document, variable);
    if (payload == null) return const [];
    final out = <Uri>[];
    for (final field in [urlField, 'url_next']) {
      final value = payload[field];
      if (value is! String) continue;
      final uri = Uri.tryParse(value.trim());
      if (uri != null) out.add(uri);
    }
    return out;
  }

  /// Strictly decodes the first `var <variable> = {...}`assignment shared
  /// by the JSON-assignment extractors above. Returns null on any
  /// malformation, encryption flag, or trailing-expression ambiguity —
  /// never a partial payload.
  static Map<String, dynamic>? _decodeJsonAssignment(
    dom.Document document,
    String variable,
  ) {
    final assignment = RegExp(
      r'^\s*var\s+' + RegExp.escape(variable) + r'\s*=\s*',
    );
    final terminator = RegExp(r'\s*(?:;|$)');
    for (final script in document.querySelectorAll('script:not([src])')) {
      final text = script.text;
      final match = assignment.firstMatch(text);
      if (match == null) continue;
      final end = _jsonObjectEnd(text, match.end);
      if (end == null || terminator.matchAsPrefix(text, end) == null) {
        return null;
      }
      try {
        final payload = jsonDecode(text.substring(match.end, end));
        if (payload is! Map<String, dynamic> ||
            (payload.containsKey('encrypt') && payload['encrypt'] != 0)) {
          return null;
        }
        return payload;
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  static int? _jsonObjectEnd(String text, int start) {
    if (start == text.length || text[start] != '{') return null;
    var depth = 0;
    var inString = false;
    for (var i = start; i < text.length; i++) {
      final char = text[i];
      if (inString) {
        if (char == r'\') {
          i++;
        } else if (char == '"') {
          inString = false;
        }
      } else if (char == '"') {
        inString = true;
      } else if (char == '{') {
        depth++;
      } else if (char == '}') {
        depth--;
        if (depth == 0) return i + 1;
      }
    }
    return null;
  }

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
        (config['embedSelector'] as String?)?.trim() ??
        'iframe[src], iframe[data-src]';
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
      final text = _extractCleanLabel(anchor);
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
              // LK21 Server 2/3 leave a placeholder `src=""` (or
              // `about:blank`) with the real URL in `data-src`.
              var rawSrc = embedEl?.attributes['src']?.trim() ?? '';
              if (rawSrc.isEmpty || rawSrc.toLowerCase() == 'about:blank') {
                rawSrc = embedEl?.attributes['data-src']?.trim() ?? '';
              }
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
      final inlineUri = Uri.tryParse(raw);
      if (inlineUri == null) continue;
      final resolved = (chapterUri?.resolveUri(inlineUri) ?? inlineUri)
          .toString();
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

  /// Item #246 — derives one embed URL from a string-reversed opaque token
  /// (SupJav `.btn-server[data-link]`: the attribute stores the token
  /// reversed, and the page's JumpChain builds the lk1 wrapper URL from the
  /// un-reversed value). [template] must contain the `{token}` placeholder
  /// exactly where the encoded token belongs; the token is reversed and
  /// then query-component encoded (the crawler form is
  /// Python `quote(reversed, safe='')`, i.e. no reserved char survives).
  ///
  /// The app deliberately does NOT hardcode the wrapper host or query
  /// parameter: #245 evidence shows two distinct live forms
  /// (`supjav.php?c=<token>` from the public crawler vs `supjav.php?l=<token>`
  /// observed in-browser) without establishing which the server selects, so
  /// the resolved parameter is a config decision (`template`), verified
  /// against the live site before an extensions config enables this mode.
  /// The placeholder must occur EXACTLY once, as a whole query value:
  /// immediately after a query `=` (`...?c={token}` or `...?c={token}&x=1`),
  /// never in scheme/host/path/fragment and never repeated — interpolation
  /// into a host or path position would let a token forge the authority.
  /// [baseUrl] (optional chapter URL) resolves a RELATIVE template AFTER
  /// substitution, so the encoded token can never alter resolution.
  /// Returns null for blank/oversized tokens, an invalid placeholder, a
  /// non-http(s)/hostless result, or a malformed URL. Pure.
  static String? deriveReversedDataLinkEmbedUrl({
    required String token,
    required String template,
    String? baseUrl,
  }) {
    final rawToken = token.trim();
    if (rawToken.isEmpty || rawToken.length > 4096) return null;
    final tpl = template.trim();
    if (tpl.length > 4096) return null;
    final at = tpl.indexOf('{token}');
    if (at < 0 || tpl.indexOf('{token}', at + 1) >= 0) return null;
    final before = tpl.substring(0, at);
    final after = tpl.substring(at + '{token}'.length);
    // The placeholder must be the ENTIRE value of the CURRENT query
    // parameter: strictly one '?' query delimiter before '{token}', and
    // the segment after the last '&' (or '?') ends with its FIRST '=' —
    // `?a=prefix?c={token}` and `?c=prefix={token}` must both be rejected.
    final qAt = before.indexOf('?');
    final segStart = before.lastIndexOf(RegExp('[?&]'));
    final segment = segStart >= 0 ? before.substring(segStart + 1) : before;
    final eqAt = segment.indexOf('=');
    if (qAt < 0 ||
        qAt != before.lastIndexOf('?') ||
        before.contains('#') ||
        eqAt <= 0 ||
        eqAt != segment.lastIndexOf('=') ||
        !segment.endsWith('=') ||
        !(after.isEmpty || after.startsWith('&') || after.startsWith('#'))) {
      return null;
    }
    final reversed = rawToken.split('').reversed.join();
    final encoded = Uri.encodeComponent(reversed);
    final built = tpl.replaceRange(at, at + '{token}'.length, encoded);
    if (built.length > 4096) return null;
    var uri = Uri.tryParse(built);
    if (uri == null) return null;
    if (!uri.isAbsolute) {
      final base = baseUrl == null ? null : Uri.tryParse(baseUrl.trim());
      if (base == null || !base.isAbsolute) return null;
      uri = base.resolveUri(uri);
    }
    if (uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    final result = uri.toString();
    if (result.length > 4096) return null;
    return result;
  }

  /// Item #246 — reversed-`data-link` embed candidates (see
  /// [deriveReversedDataLinkEmbedUrl]). Config schema (under
  /// `reader.video.reversedDataLinkOptions`, or the same key inside a
  /// `serverTabs` block):
  /// `selector` (required, e.g. `.btn-server[data-link]`),
  /// `attribute` (optional, default `data-link`),
  /// `template` (required, must contain `{token}`),
  /// `maxOptions` (optional, clamped 1..64, default 24), plus the shared
  /// `excludeEmbedPatterns`. Bounded and deduped; inert HTML parsing only.
  static List<ServerEmbedCandidate> extractReversedDataLinkEmbeds({
    required String html,
    required String chapterUrl,
    required Map<String, dynamic> config,
  }) {
    final selector = (config['selector'] as String?)?.trim() ?? '';
    if (selector.isEmpty) return const [];
    final template = (config['template'] as String?)?.trim() ?? '';
    if (template.isEmpty || !template.contains('{token}')) return const [];
    final attribute =
        (config['attribute'] as String?)?.trim().isNotEmpty == true
        ? (config['attribute'] as String).trim()
        : 'data-link';
    final maxOptions = ((config['maxOptions'] as num?)?.toInt() ?? 24).clamp(
      1,
      64,
    );
    final excludes = <RegExp>[];
    final rawExcludes = config['excludeEmbedPatterns'];
    if (rawExcludes is List) {
      for (final item in rawExcludes) {
        final value = item.toString().trim();
        if (value.isNotEmpty) {
          excludes.add(RegExp(value, caseSensitive: false));
        }
      }
    }

    final chapterUri = Uri.tryParse(chapterUrl);
    final doc = html_parser.parse(html);
    final out = <ServerEmbedCandidate>[];
    final seen = <String>{};
    for (final element in doc.querySelectorAll(selector)) {
      if (out.length >= maxOptions) break;
      final rawToken = element.attributes[attribute]?.trim() ?? '';
      if (rawToken.isEmpty) continue;
      // Resolution of a relative template happens inside the derivation,
      // AFTER substitution (see deriveReversedDataLinkEmbedUrl); an
      // absolute template (the lk1 wrapper form) parses as-is and the
      // base is ignored.
      final derived = deriveReversedDataLinkEmbedUrl(
        token: rawToken,
        template: template,
        baseUrl: chapterUri?.toString(),
      );
      if (derived == null) continue;
      if (excludes.any((re) => re.hasMatch(derived))) continue;
      if (!seen.add(derived)) continue;
      final hostLabel = _friendlyHostLabel(derived);
      final cleanLabel = _extractCleanLabel(element);
      final idx = out.length;
      out.add(
        ServerEmbedCandidate(
          tabId: 'datalink-$idx',
          label: cleanLabel.isNotEmpty
              ? cleanLabel
              : hostLabel == null
              ? 'Server ${idx + 1}'
              : 'Server ${idx + 1} - $hostLabel',
          embedUrl: derived,
          ordinal: idx,
        ),
      );
    }
    return out;
  }

  /// Decodes base64-encoded HTML fragments carried by option-like attributes
  /// (Anisail `#pembed[data-default]`, `select.mirror option[data-em]` /
  /// `option[value]`, Anichin `.moe` mirrors). Plaintext `http(s)://` and
  /// protocol-relative option values (Anichin `select#acn-srv`) are also
  /// accepted as embed URLs directly. The decoded fragment is parsed
  /// as inert HTML — no scripts are executed — and its first iframe becomes
  /// an embed candidate.
  static List<ServerEmbedCandidate> extractBase64OptionEmbeds({
    required String html,
    required String chapterUrl,
    required Map<String, dynamic> config,
  }) {
    final optionSel =
        (config['optionSelector'] as String?)?.trim() ??
        '#pembed[data-default], select.mirror option[data-em], '
            'select.mirror option[value], option[data-em], option[value]';
    final attributes = <String>[];
    final rawAttributes = config['attributes'];
    if (rawAttributes is List) {
      for (final item in rawAttributes) {
        final value = item.toString().trim();
        if (value.isNotEmpty) attributes.add(value);
      }
    }
    if (attributes.isEmpty) {
      attributes.addAll(['data-default', 'data-em', 'value']);
    }
    final embedSel =
        (config['embedSelector'] as String?)?.trim() ??
        'iframe[src], iframe[data-src]';
    final maxOptions = ((config['maxOptions'] as num?)?.toInt() ?? 24).clamp(
      1,
      64,
    );
    final excludes = <RegExp>[];
    final rawExcludes = config['excludeEmbedPatterns'];
    if (rawExcludes is List) {
      for (final item in rawExcludes) {
        final value = item.toString().trim();
        if (value.isNotEmpty) {
          excludes.add(RegExp(value, caseSensitive: false));
        }
      }
    }

    final chapterUri = Uri.tryParse(chapterUrl);
    final doc = html_parser.parse(html);
    final out = <ServerEmbedCandidate>[];
    final seen = <String>{};

    for (final element in doc.querySelectorAll(optionSel)) {
      if (out.length >= maxOptions) break;
      final rawLabel = _extractCleanLabel(element);
      for (final attribute in attributes) {
        if (out.length >= maxOptions) break;
        final rawValue = element.attributes[attribute]?.trim() ?? '';
        if (rawValue.isEmpty) continue;
        // Plaintext option values (Anichin `select#acn-srv option[value]`
        // carries the embed URL itself) skip base64 decoding entirely;
        // `_resolveOptionEmbed` handles absolute and protocol-relative URLs.
        final lowerValue = rawValue.toLowerCase();
        final isPlaintextUrl =
            lowerValue.startsWith('http://') ||
            lowerValue.startsWith('https://') ||
            rawValue.startsWith('//');
        final decoded = isPlaintextUrl
            ? rawValue
            : _decodeBase64Fragment(rawValue);
        if (decoded == null || decoded.isEmpty) continue;

        final resolved = _resolveOptionEmbed(
          decoded: decoded,
          embedSelector: embedSel,
          chapterUri: chapterUri,
        );
        if (resolved == null ||
            resolved.isEmpty ||
            !seen.add(resolved) ||
            excludes.any((re) => re.hasMatch(resolved))) {
          continue;
        }
        final hostLabel = _friendlyHostLabel(resolved);
        final label = rawLabel.isNotEmpty
            ? rawLabel
            : (hostLabel ?? 'Server ${out.length + 1}');
        out.add(
          ServerEmbedCandidate(
            tabId: 'b64-${out.length}',
            label: label,
            embedUrl: resolved,
            ordinal: out.length,
          ),
        );
      }
    }
    return List<ServerEmbedCandidate>.unmodifiable(out);
  }

  /// Follows `.muvipro-player-tabs a[href]` GET tabs (`?player=N`, used by
  /// Ngefilm / DutaMovie21) and returns the player iframe of each tab page.
  static Future<List<ServerEmbedCandidate>> extractFormGetEmbeds({
    required Dio dio,
    required String html,
    required String chapterUrl,
    required Map<String, dynamic> config,
    CancelToken? cancelToken,
  }) async {
    final mode = (config['mode'] as String?)?.trim() ?? '';
    if (mode.isNotEmpty && mode != 'formGet') return const [];

    final chapterUri = Uri.tryParse(chapterUrl);
    if (chapterUri == null || !chapterUri.hasAuthority) return const [];
    final tabSel =
        (config['tabSelector'] as String?)?.trim() ??
        '.muvipro-player-tabs a[href]';
    final tabAttr = (config['tabAttribute'] as String?)?.trim() ?? 'href';
    final patternRaw =
        (config['tabValuePattern'] as String?)?.trim() ?? r'player=(\d+)';
    final embedSel =
        (config['embedSelector'] as String?)?.trim() ??
        'iframe[src], iframe[data-src]';
    final maxTabs = ((config['maxTabs'] as num?)?.toInt() ?? 12).clamp(1, 24);

    final excludes = <RegExp>[
      RegExp(r'googletagmanager', caseSensitive: false),
      RegExp(r'google-analytics', caseSensitive: false),
      RegExp(r'doubleclick', caseSensitive: false),
      RegExp(r'(?:youtube\.com/embed/|youtu\.be/)', caseSensitive: false),
    ];
    final rawExcludes = config['excludeEmbedPatterns'];
    if (rawExcludes is List) {
      for (final item in rawExcludes) {
        final value = item.toString().trim();
        if (value.isNotEmpty) {
          excludes.add(RegExp(value, caseSensitive: false));
        }
      }
    }

    final regex = RegExp(patternRaw);
    final tabSpecs = <({String tabId, String label, String url})>[];
    final seenTabs = <String>{};
    for (final anchor in html_parser.parse(html).querySelectorAll(tabSel)) {
      if (tabSpecs.length >= maxTabs) break;
      final rawAttr = anchor.attributes[tabAttr]?.trim() ?? '';
      if (rawAttr.isEmpty) continue;
      final match = regex.firstMatch(rawAttr);
      final rawId = (match != null && match.groupCount >= 1)
          ? (match.group(1) ?? '').trim()
          : rawAttr;
      if (rawId.isEmpty || !seenTabs.add(rawId)) continue;
      final tabUri = chapterUri.resolve(rawAttr);
      if (tabUri.scheme != chapterUri.scheme ||
          tabUri.host.toLowerCase() != chapterUri.host.toLowerCase() ||
          tabUri.port != chapterUri.port) {
        continue;
      }
      final rawLabel = _extractCleanLabel(anchor);
      tabSpecs.add((
        tabId: 'p$rawId',
        label: rawLabel.isNotEmpty ? rawLabel : 'Server $rawId',
        url: tabUri.toString(),
      ));
    }
    if (tabSpecs.isEmpty) return const [];

    final origin = '${chapterUri.scheme}://${chapterUri.authority}';
    final results = List<ServerEmbedCandidate?>.filled(tabSpecs.length, null);
    for (var start = 0; start < tabSpecs.length; start += 2) {
      final end = (start + 2).clamp(0, tabSpecs.length);
      await Future.wait([
        for (var i = start; i < end; i++)
          () async {
            final spec = tabSpecs[i];
            try {
              final resp = await dio.get<String>(
                spec.url,
                options: Options(
                  responseType: ResponseType.plain,
                  headers: {'Referer': chapterUrl, 'Origin': origin},
                ),
                cancelToken: cancelToken,
              );
              if (resp.statusCode != 200) return;
              final frag = html_parser.parseFragment(resp.data ?? '');
              final tabPageUri = Uri.parse(spec.url);
              for (final embed in frag.querySelectorAll(embedSel)) {
                // Placeholder `src=""` (or `about:blank`) with the real URL
                // in `data-src` — same fallback as `extractFormAjaxEmbeds`.
                var rawSrc = embed.attributes['src']?.trim() ?? '';
                if (rawSrc.isEmpty || rawSrc.toLowerCase() == 'about:blank') {
                  rawSrc = embed.attributes['data-src']?.trim() ?? '';
                }
                if (rawSrc.isEmpty) continue;
                final resolved = tabPageUri.resolve(rawSrc).toString();
                if (!resolved.startsWith('http://') &&
                    !resolved.startsWith('https://')) {
                  continue;
                }
                if (excludes.any((re) => re.hasMatch(resolved))) continue;
                results[i] = ServerEmbedCandidate(
                  tabId: spec.tabId,
                  label: spec.label,
                  embedUrl: resolved,
                  ordinal: i,
                );
                break;
              }
            } on DioException catch (e) {
              if (e.type == DioExceptionType.cancel) rethrow;
            } catch (_) {
              // A dead tab must not hide the other mirrors.
            }
          }(),
      ]);
    }
    return List<ServerEmbedCandidate>.unmodifiable(
      results.whereType<ServerEmbedCandidate>(),
    );
  }

  /// Opt-in gate for `reader.video.includeUnresolvedServerPages`: decides
  /// whether an embed candidate that pure Dart could not resolve may be kept
  /// as a WebView page entry (`VideoStreamKind.page`).
  ///
  /// Pure and isolate-safe: only string inputs are inspected. Accepts an
  /// `https` URL with no userinfo whose host is either listed in the source's
  /// confirmed embed hosts ([allowedHosts], lowercased) or the chapter's own
  /// first-party host (e.g. a query-less Server 1 tab on the canonical
  /// chapter URL). Everything else (non-HTTPS, unknown third-party hosts,
  /// userinfo URLs) is rejected so ads/trackers never become Sources entries.
  static bool isUnresolvedPageCandidate({
    required String embedUrl,
    required String chapterUrl,
    required Set<String> allowedHosts,
  }) {
    final uri = Uri.tryParse(embedUrl.trim());
    if (uri == null) return false;
    if (uri.scheme != 'https') return false;
    final host = uri.host.trim().toLowerCase();
    if (host.isEmpty || uri.userInfo.isNotEmpty) return false;
    if (allowedHosts.contains(host)) return true;
    // Subdomain match mirrors `VideoPlayerActivity.isHostAllowed`: CDN nodes
    // (`edge1.x.owphbf24.com` under `owphbf24.com`) are the same embed
    // family, not popunder bounces.
    for (final allowed in allowedHosts) {
      final a = allowed.trim().toLowerCase();
      if (a.isNotEmpty && (host == a || host.endsWith('.$a'))) return true;
    }
    final chapterHost =
        Uri.tryParse(chapterUrl)?.host.trim().toLowerCase() ?? '';
    return chapterHost.isNotEmpty &&
        (host == chapterHost || host.endsWith('.$chapterHost'));
  }

  static String? _resolveOptionEmbed({
    required String decoded,
    required String embedSelector,
    required Uri? chapterUri,
  }) {
    final text = _decodeHtmlEntities(decoded).trim();
    if (text.startsWith('http://') || text.startsWith('https://')) return text;
    if (text.startsWith('//')) {
      final resolved = (chapterUri?.resolve(text).toString() ?? 'https:$text');
      if (!resolved.startsWith('http://') && !resolved.startsWith('https://')) {
        return null;
      }
      return _decodeHtmlEntities(resolved);
    }
    final frag = html_parser.parseFragment(text);
    final embed = frag.querySelector(embedSelector);
    final rawSrc = (embed?.attributes['src'] ?? embed?.attributes['data-src'])
        ?.trim();
    if (rawSrc == null || rawSrc.isEmpty) return null;
    final resolved = chapterUri?.resolve(rawSrc).toString() ?? rawSrc;
    if (!resolved.startsWith('http://') && !resolved.startsWith('https://')) {
      return null;
    }
    return _decodeHtmlEntities(resolved);
  }

  static String? _decodeBase64Fragment(String raw) {
    var value = raw.trim().replaceAll('-', '+').replaceAll('_', '/');
    if (value.length < 8 || !RegExp(r'^[A-Za-z0-9+/=]+$').hasMatch(value)) {
      return null;
    }
    while (value.length % 4 != 0) {
      value += '=';
    }
    try {
      return utf8.decode(base64Decode(value));
    } catch (_) {
      return null;
    }
  }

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

      final allMirrorKeys = <String>[];
      final seen = <String>{};
      final first = kp?.attributes['data-first']?.trim() ?? '';
      if (first.isNotEmpty && seen.add(first)) allMirrorKeys.add(first);
      for (final el in doc.querySelectorAll('[data-p]')) {
        final key = el.attributes['data-p']?.trim() ?? '';
        if (key.isNotEmpty && seen.add(key)) allMirrorKeys.add(key);
      }
      if (allMirrorKeys.isEmpty) return [candidate];

      // Prioritize pure-Dart extractable mirrors (Streamtape) before
      // WebView-only mirrors (VikingFile/Hydrax) so maxMirrors never truncates
      // Streamtape when it appears after 4+ VikingFile/Hydrax entries.
      allMirrorKeys.sort((a, b) {
        int rank(String k) {
          final lower = k.toLowerCase();
          if (lower.startsWith('streamtape')) return 0;
          if (lower.startsWith('vikingfile')) return 1;
          if (lower.startsWith('hydrax')) return 2;
          return 3;
        }

        final ra = rank(a);
        final rb = rank(b);
        if (ra != rb) return ra.compareTo(rb);
        return 0;
      });
      final mirrorKeys = allMirrorKeys.take(maxMirrors).toList(growable: false);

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

  /// Visible label for a tab/option element that can never leak raw inline
  /// `<script>`/`<style>` text (AnimeSail `#pembed` carried an inline script
  /// whose `element.text` became the verbatim Sources sheet label).
  /// Non-mutating: walks text nodes while skipping script/style/noscript
  /// subtrees, then rejects anything that still looks like raw JS so the
  /// existing "Server N" / host fallback is used instead.
  /// Bounds for [_extractCleanLabel]'s iterative DOM walk. The visit budget
  /// caps how many nodes are visited (time), while the output budget caps
  /// label characters (output size). They are independent on purpose: a chain
  /// of 100k empty elements exhausts visits without producing output, and a
  /// single 1MB text node exhausts output after a single visit.
  static const int _labelMaxVisits = 2048;
  static const int _labelMaxOutputChars = 1024;

  static String _extractCleanLabel(dom.Element element) {
    final buf = StringBuffer();
    var visits = 0;
    var chars = 0;

    bool isSkipped(dom.Element el) {
      final tag = el.localName?.toLowerCase() ?? '';
      return tag == 'script' || tag == 'style' || tag == 'noscript';
    }

    /// Appends [text] within the output budget. Returns false when the budget
    /// is exhausted (caller must stop the walk).
    bool appendChunk(String text) {
      if (text.isEmpty) return true;
      final remaining = _labelMaxOutputChars - chars;
      if (remaining <= 0) return false;
      final chunk = text.length <= remaining
          ? text
          : text.substring(0, remaining);
      buf.write(chunk);
      chars += chunk.length;
      if (chars >= _labelMaxOutputChars || chunk.length < text.length) {
        return false;
      }
      buf.write(' ');
      chars += 1;
      return true;
    }

    if (isSkipped(element)) return '';
    // Explicit stack instead of recursion: a malicious or broken page can
    // nest elements thousands deep, which overflowed the call stack via the
    // old recursive visit() closure. Each frame holds an element plus its
    // next child index, so a node with massive fan-out only ever
    // materializes one sibling ref at a time — visits and allocation stay
    // capped by _labelMaxVisits instead of pushing every sibling first.
    // Pre-order document order is preserved exactly.
    final frames = <({dom.Element el, int next})>[(el: element, next: 0)];
    visits = 1; // root element
    while (frames.isNotEmpty) {
      if (visits >= _labelMaxVisits || chars >= _labelMaxOutputChars) break;
      final top = frames.last;
      final children = top.el.nodes;
      if (top.next >= children.length) {
        frames.removeLast();
        continue;
      }
      frames[frames.length - 1] = (el: top.el, next: top.next + 1);
      final child = children[top.next];
      // Every examined child consumes visit budget — including comment nodes
      // and skipped script/style/noscript elements — so a wide run of such
      // children cannot walk past _labelMaxVisits for free.
      visits++;
      if (visits > _labelMaxVisits) break;
      if (child is dom.Element) {
        if (isSkipped(child)) continue;
        frames.add((el: child, next: 0));
      } else if (child is dom.Text) {
        if (!appendChunk(child.text)) break;
      }
    }

    final label = buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    if (label.isEmpty || _looksLikeScript(label)) return '';
    return label;
  }

  static bool _looksLikeScript(String label) {
    if (RegExp(r'\b(var|let|const|function)\b').hasMatch(label) &&
        (label.contains(';') || label.contains('='))) {
      return true;
    }
    return label.length > 80 &&
        (label.contains('{') ||
            label.contains('}') ||
            label.contains(';') ||
            label.contains('()'));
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
