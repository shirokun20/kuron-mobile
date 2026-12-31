// Shared pure-Dart HTML field extraction for scraper-type sources.
//
// This module is the single source of truth for the DOM-walking half of
// `GenericScraperAdapter`: element/document field extraction, tag-object
// parsing, slug/regex transforms, image-URL sanitizing, and list-page
// pagination signals. Both the in-isolate sync path in the adapter AND the
// `Isolate.run()` jobs in `html_isolate_parse.dart` call these exact
// functions, so behavior (including `normalizeWhitespace` / `cleanText`
// handling) is identical wherever the parse runs.
//
// Rules for this file:
// - Pure Dart only (`dart:convert`, `package:html`, `kuron_core`).
// - No `Logger`, no `Dio`, no closures over non-sendable objects — every
//   function takes plain parameters so `Isolate.run()` entry points can call
//   them with values that cross isolate boundaries.
// - Tag objects cross isolates as `Map<String, dynamic>` rows
//   (`tagMapKeys` lists which result keys hold them); the adapter rebuilds
//   `Tag` entities on the calling isolate before handing fields to
//   `GenericContentMapper`.
library;

import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:kuron_core/kuron_core.dart';

import '../models/source_config_runtime.dart';
import 'generic_html_parser.dart';

/// Result key holding tag-object rows is recorded here so the caller can
/// rebuild `Tag` entities before mapping.
const String tagMapKeysMarker = '__tagMapKeys';

/// `Map<String, dynamic>` view of a raw config field definition.
Map<String, dynamic>? toDefMap(dynamic def) {
  if (def is Map<String, dynamic>) return def;
  if (def is Map) return def.cast<String, dynamic>();
  if (def is String) return <String, dynamic>{'selector': def};
  return null;
}

/// Converts a field definition map to a [FieldSelector].
///
/// Mirrors `ReaderImageResolver.fieldDefToSelector` exactly: `attribute` may
/// be a single string (legacy) or a list (first-non-empty-wins chain).
FieldSelector? fieldDefToSelector(Map<String, dynamic> def) {
  final selector = def['selector'] as String?;
  if (selector == null || selector.isEmpty) return null;
  final rawAttribute = def['attribute'];
  final chain = rawAttribute is List
      ? rawAttribute.map((e) => e.toString().trim()).toList()
      : const <String>[];
  return FieldSelector(
    selector: selector,
    attribute: chain.isNotEmpty ? chain.first : rawAttribute as String?,
    attributes: chain,
    type: (def['type'] as String?) ?? 'css',
    regex: def['regex'] as String?,
    prefix: def['prefix'] as String?,
    suffix: def['suffix'] as String?,
    fallback: def['fallback'] as String?,
  );
}

/// Adapter-style regex extraction (no `dotAll`): first capture group wins,
/// else the whole match. Returns null on no-match or bad pattern.
///
/// NOTE: `GenericHtmlParser` uses `dotAll: true`; the adapter helpers ported
/// here intentionally do not — call sites below run the adapter variant.
String? applyAdapterRegex(String input, String pattern) {
  try {
    final match = RegExp(pattern).firstMatch(input);
    if (match == null) return null;
    return match.groupCount > 0 ? match.group(1) : match.group(0);
  } catch (_) {
    return null;
  }
}

/// Decodes percent-encoded segments without throwing on malformed input.
///
/// Ported from `SearchQueryRouting.decodePercentEncodedSegments` (pure
/// algorithm, no instance state): returns null when a `%` escape is
/// incomplete or undecodable so callers can keep the raw slug.
String? decodePercentEncodedSegments(String slug) {
  bool isHexDigit(int codeUnit) =>
      (codeUnit >= 0x30 && codeUnit <= 0x39) ||
      (codeUnit >= 0x41 && codeUnit <= 0x46) ||
      (codeUnit >= 0x61 && codeUnit <= 0x66);

  final output = StringBuffer();
  var index = 0;
  while (index < slug.length) {
    final current = slug.codeUnitAt(index);
    if (current != 0x25) {
      output.writeCharCode(current);
      index++;
      continue;
    }

    if (index + 2 >= slug.length ||
        !isHexDigit(slug.codeUnitAt(index + 1)) ||
        !isHexDigit(slug.codeUnitAt(index + 2))) {
      return null;
    }

    final bytes = <int>[];
    while (index + 2 < slug.length && slug.codeUnitAt(index) == 0x25) {
      final first = slug.codeUnitAt(index + 1);
      final second = slug.codeUnitAt(index + 2);
      if (!isHexDigit(first) || !isHexDigit(second)) {
        return null;
      }
      bytes.add(int.parse(slug.substring(index + 1, index + 3), radix: 16));
      index += 3;
    }

    try {
      output.write(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
  }

  return output.toString();
}

/// Decode percent escapes in a slug, keeping the raw slug on failure.
String decodeSlugComponent(String slug) {
  if (!slug.contains('%')) return slug;
  try {
    return Uri.decodeComponent(slug);
  } catch (_) {
    return decodePercentEncodedSegments(slug) ?? slug;
  }
}

/// Extracts the last meaningful path slug from a URL.
///
/// Matches `/manga/<slug>` and `/<slug>-chapter-<n>` shapes before falling
/// back to `Uri.parse` segment logic. Regex matching tolerates raw Unicode
/// path characters which may throw inside `Uri.parse`.
String extractSlugFromUrl(String url) {
  if (url.isEmpty) return '';

  final patterns = <RegExp>[
    RegExp(r'/manga/([^/?#]+)'),
    RegExp(r'/manhwa/([^/?#]+(?:/[^/?#]+)?)'),
    RegExp(r'/([^/?#]+?-chapter-[\d.-]+)(?:/|[?#]|$)'),
  ];
  for (final pattern in patterns) {
    final match = pattern.firstMatch(url);
    final slug = match?.group(1);
    if (slug != null && slug.isNotEmpty) {
      return decodeSlugComponent(slug);
    }
  }

  try {
    final uri = Uri.parse(url);
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isNotEmpty) {
      final mangaIndex = segments.indexOf('manga');
      final slug = mangaIndex != -1 && mangaIndex + 1 < segments.length
          ? segments[mangaIndex + 1]
          : segments.last;
      return decodeSlugComponent(slug);
    }
  } catch (_) {}
  return '';
}

/// Base64-decodes a UTF-8 payload, tolerating missing padding.
String? decodeBase64Value(String value) {
  try {
    final padded = value.padRight((value.length + 3) ~/ 4 * 4, '=');
    return utf8.decode(base64.decode(padded));
  } catch (_) {
    return null;
  }
}

/// Applies a config field transform.
///
/// Config contract: `transform: 'cleanText'` trims and collapses internal
/// whitespace on title fields. The global normalization in
/// `GenericHtmlParser` / `GenericContentMapper` remains the defensive
/// fallback for configs that do not declare the transform.
String applyFieldTransform(String value, String? transform) {
  switch (transform) {
    case 'cleanText':
      return normalizeWhitespace(value);
    case 'slug':
      return extractSlugFromUrl(value);
    case 'base64':
      return decodeBase64Value(value) ?? value;
    default:
      return value;
  }
}

/// Sanitizes an extracted image URL: strips escaping/quotes, fixes broken
/// hostnames, and resolves relative paths against [baseUrl].
///
/// Ported from `ReaderImageResolver.sanitizeImageUrl`; [baseUrl] replaces the
/// resolver's `_urlBuilder.baseUrl` so the function stays isolate-safe.
String sanitizeImageUrl(String value, String baseUrl) {
  var cleaned = value.trim();
  if (cleaned.length >= 2 &&
      ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
          (cleaned.startsWith("'") && cleaned.endsWith("'")))) {
    cleaned = cleaned.substring(1, cleaned.length - 1);
  }

  cleaned = cleaned
      .replaceAll(r'\/', '/')
      .replaceAll(r'\n', '')
      .replaceAll(r'\r', '')
      .replaceAll('\n', '')
      .replaceAll('\r', '')
      .trim();

  //  fix broken hostname in HTML (missing dot):
  // "images2/imgbox.com" -> "images2.imgbox.com"
  cleaned = cleaned.replaceAllMapped(
    RegExp(r'//([^./]+)/((?:imgbox|imgbb|pixhost|ibucket|imagebam)\.com/)'),
    (m) => '//${m[1]}.${m[2]}',
  );

  if (cleaned.startsWith('//')) {
    cleaned = 'https:$cleaned';
  }

  // Relative paths resolve against the source baseUrl so list covers are
  // always fetchable.
  if (cleaned.startsWith('/') &&
      !cleaned.startsWith('//') &&
      !baseUrl.startsWith('/')) {
    cleaned = '$baseUrl$cleaned';
  }

  // Bare relative paths resolve against the source baseUrl the same way. An
  // empty value is NOT a relative path — resolving it would fabricate the
  // baseUrl as an image URL.
  final hasScheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(cleaned);
  if (cleaned.isNotEmpty &&
      !hasScheme &&
      !cleaned.startsWith('/') &&
      !baseUrl.startsWith('/')) {
    cleaned = '$baseUrl/$cleaned';
  }

  // Android network_security_config blocks cleartext http:// — native
  // image downloads fail with a transport error. Sites serving page markup
  // over https but embedding `http://` image srcs always also answer on
  // https (301 at worst), so upgrade when the host matches the source
  // baseUrl.
  if (cleaned.startsWith('http://')) {
    final baseHost = Uri.tryParse(baseUrl)?.host ?? '';
    final imgHost = Uri.tryParse(cleaned)?.host ?? '';
    if (baseHost.isNotEmpty && imgHost == baseHost) {
      cleaned = 'https:${cleaned.substring(5)}';
    }
  }

  // Literal spaces are invalid in a URL and fork cache keys (raw space
  // vs %20 md5s differ); encode consistently at ingestion.
  cleaned = cleaned.replaceAll(' ', '%20');

  return cleaned;
}

/// Rebuilds [Tag] entities from isolate-safe tag rows.
///
/// Rows carry `id` (num), `name`, `type`, `slug` (nullable String), `count`
/// (num) and `url` (String, may be absent).
Tag tagFromRow(Map<String, dynamic> row) {
  return Tag(
    id: (row['id'] as num?)?.toInt() ?? 0,
    name: row['name']?.toString() ?? '',
    type: (row['type']?.toString() ?? 'tag').trim().toLowerCase(),
    count: (row['count'] as num?)?.toInt() ?? 0,
    url: row['url'] is String ? row['url'] as String : '',
    slug: row['slug'] is String ? row['slug'] as String : null,
  );
}

// ── Element / document extraction ────────────────────────────────────────────
// Ports of `GenericScraperAdapter._extractElementFields` /
// `_extractDocumentFields` minus logging. [parser] performs selector queries;
// pass the adapter's live parser on the calling isolate or a silent one
// inside `Isolate.run()`. [baseUrl] feeds `sanitizeImageUrl`.

/// Extracts a fields map from a single list-item [el].
///
/// Values are `String` or `List<String>` only (isolate-safe). `coverUrl` is
/// sanitized against [baseUrl].
Map<String, dynamic> extractElementFields(
  GenericHtmlParser parser,
  dom.Element el,
  Map<String, dynamic> fieldsConfig,
  String baseUrl,
) {
  final result = <String, dynamic>{};
  for (final entry in fieldsConfig.entries) {
    final defMap = toDefMap(entry.value);
    if (defMap == null) continue;

    final multi = defMap['multi'] as bool? ?? false;
    final transform = defMap['transform'] as String?;
    final sel = fieldDefToSelector(defMap);
    if (sel == null) continue;

    if (multi) {
      var values = el
          .querySelectorAll(sel.selector)
          .map(
            (c) => sel.attribute != null
                ? (c.attributes[sel.attribute] ?? '')
                : c.text.trim(),
          )
          .where((s) => s.isNotEmpty)
          .toList();

      // Apply regex filter if present
      if (sel.regex != null) {
        values = values
            .map((v) => applyAdapterRegex(v, sel.regex!))
            .where((v) => v != null && v.isNotEmpty)
            .cast<String>()
            .toList();
      }

      if (transform == 'slug' || transform == 'cleanText') {
        values = values
            .map((v) => applyFieldTransform(v, transform))
            .where((v) => v.isNotEmpty)
            .toList();
      }
      result[entry.key] = _applySplitDelimiter(values, defMap);
    } else if (sel.selector == 'self') {
      var value = sel.attribute != null
          ? (el.attributes[sel.attribute] ?? '')
          : normalizeWhitespace(el.text);
      if (value.isEmpty) continue;
      if (sel.regex != null) {
        final matched = applyAdapterRegex(value, sel.regex!);
        if (matched != null && matched.isNotEmpty) value = matched;
      }
      if (transform == 'slug' && value.isNotEmpty) {
        value = extractSlugFromUrl(value);
      } else if (transform == 'cleanText' && value.isNotEmpty) {
        value = normalizeWhitespace(value);
      }
      result[entry.key] = value;
    } else {
      var value = parser.extractFromElement(el, sel) ?? '';
      if (transform == 'slug' && value.isNotEmpty) {
        value = extractSlugFromUrl(value);
      } else if (transform == 'cleanText' && value.isNotEmpty) {
        value = normalizeWhitespace(value);
      }
      if (entry.key == 'coverUrl' && value.isNotEmpty) {
        value = sanitizeImageUrl(value, baseUrl);
      }
      final delimiter = defMap['splitDelimiter']?.toString() ?? '';
      result[entry.key] = delimiter.isNotEmpty
          ? _applySplitDelimiter([value], defMap)
          : value;
    }
  }
  return result;
}

/// Splits combined tag/genre text (`"Action, Adventure, Fantasy, Shounen"`
/// on nontonanimeid) on a configured `splitDelimiter` (e.g. `","`),
/// trimming parts and dropping empties (order-preserving dedupe). A missing
/// or empty delimiter returns [values] unchanged.
List<String> _applySplitDelimiter(
  List<String> values,
  Map<String, dynamic> defMap,
) {
  final delimiter = defMap['splitDelimiter']?.toString() ?? '';
  if (delimiter.isEmpty) return values;
  final seen = <String>{};
  final out = <String>[];
  for (final value in values) {
    for (final part in value.split(delimiter)) {
      final trimmed = part.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) out.add(trimmed);
    }
  }
  return out;
}

int _parseTagCount(String countText) {
  double multiplier = 1.0;
  var numStr = countText;
  if (countText.endsWith('k')) {
    multiplier = 1000.0;
    numStr = countText.substring(0, countText.length - 1);
  } else if (countText.endsWith('m')) {
    multiplier = 1000000.0;
    numStr = countText.substring(0, countText.length - 1);
  }
  final parsedNum = double.tryParse(numStr);
  if (parsedNum == null) return 0;
  return (parsedNum * multiplier).toInt();
}

/// Extracts a fields map from a full detail [doc].
///
/// Tag-object entries (`extractTagObjects`, `parseTagNamespace`) are returned
/// as `List<Map<String, dynamic>>` rows; their keys are listed under
/// [tagMapKeysMarker] so the caller can rebuild `Tag` entities. Everything
/// else is `String` / `List<String>`.
Map<String, dynamic> extractDocumentFields(
  GenericHtmlParser parser,
  dom.Document doc,
  Map<String, dynamic> fieldsConfig,
  String baseUrl, {
  List<String>? genrePrefixes,
  List<String>? tagPrefixes,
}) {
  final result = <String, dynamic>{};
  // Tag objects from every `extractTagObjects` field (author/artist/genres/
  // tags) are merged into `tagObjects` so GenericContentMapper can build a
  // typed Tag list instead of losing the non-`tags` fields.
  final allTagObjectMaps = <Map<String, dynamic>>[];
  final tagMapKeys = <String>[];

  for (final entry in fieldsConfig.entries) {
    final defMap = toDefMap(entry.value);
    if (defMap == null) continue;

    final multi = defMap['multi'] as bool? ?? false;
    final transform = defMap['transform'] as String?;
    final sel = fieldDefToSelector(defMap);
    if (sel == null) continue;

    if (defMap['extractTagObjects'] == true) {
      final elements = parser.selectAll(doc, sel.selector);
      final tagRows = <Map<String, dynamic>>[];
      for (final el in elements) {
        // If the element contains multiple spans (like hentairead),
        // usually the first is the name and the second is the count.
        // Fallback to the element itself if no spans exist.
        final spans = el.querySelectorAll('span');
        final countBadgeRegex = RegExp(r'^\(\s*\d+[.0-9]*[kKmM]?\s*\)$');
        final countSpan = spans
            .where((s) => countBadgeRegex.hasMatch(s.text.trim()))
            .firstOrNull;
        final nonCountSpans = spans.where((s) {
          final t = s.text.trim();
          return t.isNotEmpty && !countBadgeRegex.hasMatch(t);
        }).toList();
        // Use a dedicated name span only when there are multiple meaningful
        // spans (e.g. hentairead: <span>Name</span><span>12</span>); if the
        // only non-empty span is a count badge like (2), read from `el`.
        final nameEl = (spans.length >= 2 && nonCountSpans.isNotEmpty)
            ? nonCountSpans.first
            : (spans.length == 1 &&
                  countSpan == null &&
                  nonCountSpans.isNotEmpty)
            ? nonCountSpans.first
            : el;

        // Honor the field's `attribute` + `transform`, otherwise fall back
        // to the element's display text as the tag name.
        final rawAttribute = sel.attribute?.trim();
        String rawName = nameEl.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (rawAttribute != null &&
            rawAttribute.isNotEmpty &&
            rawAttribute != 'text') {
          rawName = nameEl.attributes[rawAttribute] ?? rawName;
        }
        String name = rawName.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (sel.regex != null && sel.regex!.isNotEmpty && name.isNotEmpty) {
          final m = RegExp(sel.regex!).firstMatch(name);
          if (m != null) {
            name = (m.groupCount > 0 ? m.group(1) : m.group(0))?.trim() ?? name;
          }
        }
        if (transform == 'slug' && name.isNotEmpty) {
          name = extractSlugFromUrl(name);
        }
        if (name.isEmpty) continue;

        String segmentType = '';
        String slug = '';
        final preserveCase = defMap['preserveCase'] == true;
        final href = el.attributes['href'] ?? '';
        if (href.isNotEmpty) {
          final uri = Uri.tryParse(href);
          if (uri != null && uri.pathSegments.isNotEmpty) {
            final segments = uri.pathSegments
                .where((s) => s.isNotEmpty)
                .toList();
            if (segments.length >= 2) {
              segmentType = segments[segments.length - 2].toLowerCase();
              slug = preserveCase ? segments.last : segments.last.toLowerCase();
            } else if (segments.isNotEmpty && uri.queryParameters.isEmpty) {
              slug = preserveCase ? segments.last : segments.last.toLowerCase();
            }
            if (slug.endsWith('.html')) {
              slug = slug.substring(0, slug.length - 5);
            } else if (slug.endsWith('.htm')) {
              slug = slug.substring(0, slug.length - 4);
            }
          }
        }

        // `groupSelector` (e.g. "dt" for `<dl><dt>artist</dt><dd><ul><li><a>`):
        // the tag type is the text of the nearest preceding sibling
        // matching the selector, walking up from the matched element.
        // `tagTypeMap` may remap the label; the label is otherwise kept
        // verbatim (lowercased) so namespaces the URL never encodes
        // (single-segment `/tags/<slug>` hrefs) still type correctly.
        String? groupLabel;
        final groupSelector = defMap['groupSelector']?.toString().trim();
        if (groupSelector != null && groupSelector.isNotEmpty) {
          // `package:html` Element has no `matches()`: a bare tag name
          // compares against `localName`; anything richer is resolved
          // via querySelectorAll on the ancestor's parent scope.
          final bareTag = RegExp(r'^[a-zA-Z][\w-]*$').hasMatch(groupSelector)
              ? groupSelector.toLowerCase()
              : null;
          dom.Element? cursor = el;
          while (cursor != null && groupLabel == null) {
            final prev = cursor.previousElementSibling;
            if (prev != null) {
              final scope = cursor.parent;
              bool? isMatch;
              if (bareTag != null) {
                isMatch = prev.localName == bareTag;
              } else if (scope is dom.Element) {
                try {
                  isMatch = scope
                      .querySelectorAll(groupSelector)
                      .contains(prev);
                } catch (_) {
                  // Invalid CSS selector in config: no match, never crash
                  // detail parsing.
                  isMatch = null;
                }
              }
              if (isMatch == true) {
                final text = prev.text
                    .replaceAll(RegExp(r'\s+'), ' ')
                    .trim()
                    .toLowerCase();
                if (text.isNotEmpty) groupLabel = text;
              }
            }
            cursor = cursor.parent;
          }
        }

        // Type precedence: explicit tagType > groupSelector label >
        // tagTypeMap > tagTypeRegex > legacy segment normalization >
        // raw URL segment > 'tag'.
        String type = 'tag';
        final explicitType = defMap['tagType']?.toString().trim();
        final typeMap = defMap['tagTypeMap'];
        final typeRegex = defMap['tagTypeRegex']?.toString();
        if (explicitType != null && explicitType.isNotEmpty) {
          type = explicitType;
        } else if (groupLabel != null) {
          type = (typeMap is Map && typeMap[groupLabel] != null)
              ? typeMap[groupLabel].toString()
              : groupLabel;
        } else if (typeMap is Map && typeMap[segmentType] != null) {
          type = typeMap[segmentType].toString();
        } else if (typeRegex != null && typeRegex.isNotEmpty) {
          final m = RegExp(typeRegex).firstMatch(segmentType);
          final g = m == null
              ? null
              : (m.groupCount > 0 ? m.group(1) : m.group(0));
          if (g != null && g.trim().isNotEmpty) type = g.trim();
        } else if (segmentType == 'circle') {
          type = 'publisher';
        } else if (segmentType.isNotEmpty) {
          type = segmentType;
        }

        int count = 0;
        if (countSpan != null) {
          final countText = countSpan.text
              .replaceAll(RegExp(r'[()]'), '')
              .trim()
              .toLowerCase();
          if (countText.isNotEmpty) {
            count = _parseTagCount(countText);
          }
        } else if (spans.length > 1) {
          final countText = spans[1].text.trim().toLowerCase();
          if (countText.isNotEmpty) {
            count = _parseTagCount(countText);
          }
        } else {
          // Fallback for elements without separate spans for count:
          // trailing number like "Shiro Marimo 1" -> name + count 1.
          final match = RegExp(r'^(.+?)\s+(\d+[.0-9]*[kKmM]?)$')
              .firstMatch(name);
          if (match != null) {
            name = match.group(1)!.trim();
            count = _parseTagCount(match.group(2)!.trim().toLowerCase());
          }
        }

        tagRows.add(<String, dynamic>{
          'id': 0,
          'name': name,
          'type': type,
          'slug': slug,
          'count': count,
          'url': href,
        });
      }

      final seenValues = <String>{};
      final uniqueRows = tagRows
          .where((t) => seenValues.add('${t['type']}:${t['name']}'))
          .toList();

      allTagObjectMaps.addAll(uniqueRows);
      result[entry.key] = uniqueRows;
      tagMapKeys.add(entry.key);
      continue;
    }

    if (multi) {
      var values = parser.extractList(doc, sel);
      if (transform == 'slug' || transform == 'cleanText') {
        values = values
            .map((v) => applyFieldTransform(v, transform))
            .where((v) => v.isNotEmpty)
            .toList();
      } else if (transform == 'base64') {
        values = values
            .map((v) => decodeBase64Value(v) ?? v)
            .where((v) => v.isNotEmpty)
            .toList();
      }

      final seenValues = <String>{};
      values = values.where((v) => seenValues.add(v)).toList();
      values = _applySplitDelimiter(values, defMap);

      // parseTagNamespace: split "namespace:name" strings into typed Tags.
      // Used by sources like E-Hentai where tag title attributes carry the
      // full "namespace:tagname" string.
      final parseNamespace = defMap['parseTagNamespace'] as bool? ?? false;
      if (parseNamespace && entry.key == 'tags') {
        final tagRows = <Map<String, dynamic>>[];
        for (final raw in values) {
          final colonIdx = raw.indexOf(':');
          if (colonIdx > 0 && colonIdx < raw.length - 1) {
            final ns = raw.substring(0, colonIdx).trim().toLowerCase();
            final tagName = raw.substring(colonIdx + 1).trim();
            if (ns.isNotEmpty && tagName.isNotEmpty) {
              tagRows.add(<String, dynamic>{
                'id': 0,
                'name': tagName,
                'type': ns,
                'slug': '',
                'count': 0,
                'url': '',
              });
              continue;
            }
          }
          tagRows.add(<String, dynamic>{
            'id': 0,
            'name': raw,
            'type': 'tag',
            'slug': '',
            'count': 0,
            'url': '',
          });
        }
        result[entry.key] = tagRows;
        tagMapKeys.add(entry.key);
      } else {
        result[entry.key] = values;
      }
    } else {
      var value = parser.extractString(doc, sel) ?? '';
      if (transform == 'slug' && value.isNotEmpty) {
        value = extractSlugFromUrl(value);
      } else if (transform == 'cleanText' && value.isNotEmpty) {
        value = normalizeWhitespace(value);
      } else if (transform == 'base64' && value.isNotEmpty) {
        value = decodeBase64Value(value) ?? value;
      }
      if (entry.key == 'coverUrl' && value.isNotEmpty) {
        value = sanitizeImageUrl(value, baseUrl);
      }
      final delimiter = defMap['splitDelimiter']?.toString() ?? '';
      result[entry.key] = delimiter.isNotEmpty
          ? _applySplitDelimiter([value], defMap)
          : value;
    }
  }
  // Detail taxonomy fallback (Madara/mangadistrict shape): when the
  // configured selectors produced no tag/genre/category rows at all — but
  // the config declares a taxonomy field — recover them from JSON-LD
  // `genre` metadata and main-content taxonomy links instead of leaving
  // the detail tagless.
  final hasTaxonomyRows = allTagObjectMaps.any(
    (row) => const {
      'tag',
      'genre',
      'category',
    }.contains((row['type']?.toString() ?? '').toLowerCase()),
  );
  final declaresTaxonomy =
      fieldsConfig.containsKey('tags') ||
      fieldsConfig.containsKey('genres') ||
      fieldsConfig.containsKey('genre');
  if (!hasTaxonomyRows && declaresTaxonomy) {
    final fallback = extractFallbackTagRows(
      doc,
      genrePrefixes: genrePrefixes == null
          ? defaultGenrePrefixes
          : <String>{...genrePrefixes, ...defaultGenrePrefixes}.toList(),
      tagPrefixes: tagPrefixes == null
          ? defaultTagPrefixes
          : <String>{...tagPrefixes, ...defaultTagPrefixes}.toList(),
    );
    if (fallback.isNotEmpty) {
      allTagObjectMaps.addAll(fallback);
      tagMapKeys.add('tagObjects');
      // Mirror the rows under the declared taxonomy key as well:
      // `_materializeTagRows` rebuilds marker-listed maps into `Tag`
      // entities, and the mapper's `tagObjects` fast path only accepts raw
      // maps — so rows living ONLY under `tagObjects` would be dropped
      // after materialization. The per-taxonomy pass keeps each row's own
      // type/slug/url.
      const mirrorPreference = ['tags', 'genres', 'genre'];
      final mirrorKey = mirrorPreference.firstWhere(
        fieldsConfig.containsKey,
        orElse: () => 'tags',
      );
      final existing = result[mirrorKey];
      if (existing is List) {
        result[mirrorKey] = [...existing, ...fallback];
        // Register for entity rebuild only when no plain strings would be
        // lost by the map-only conversion (`whereType` in materialize);
        // mixed lists are still mapped correctly from their raw form.
        if (existing.every((e) => e is Map<String, dynamic>) &&
            !tagMapKeys.contains(mirrorKey)) {
          tagMapKeys.add(mirrorKey);
        }
      }
    }
  }
  if (allTagObjectMaps.isNotEmpty) {
    result['tagObjects'] = allTagObjectMaps;
  }
  if (tagMapKeys.isNotEmpty) {
    result[tagMapKeysMarker] = tagMapKeys;
  }
  return result;
}

/// Default URL-path prefixes identifying genre taxonomy links.
const List<String> defaultGenrePrefixes = [
  '/genre/',
  '/genres/',
  '/publication-genre/',
  '/manga-genre/',
  '/series-genre/',
  '/comic-genre/',
  '/the-loai/',
  '/category/',
  '/categories/',
];

/// Default URL-path prefixes identifying tag taxonomy links.
const List<String> defaultTagPrefixes = [
  '/tag/',
  '/tags/',
  '/publication-tag/',
  '/manga-tag/',
];

/// Main-content containers scanned by [extractFallbackTagRows].
const String fallbackScopeSelector =
    'main, article, section, .profile-manga, .post-body, #content, '
    '.genres-content, .tags-content, .summary-content, .summary_content, '
    '.tab-summary, .mgen, .seriestugenre, div.gnr, .infotable, .tsinfo, '
    '.fmed, .manga-info-top, .tags-list, .manga-term-content, '
    '.detail_listInfo, .hx-pills, .hx-genres';

/// Recovers detail taxonomy rows when the configured selectors matched
/// nothing (Madara/mangadistrict shape: `.genres-content` absent from the
/// markup, genres only present as JSON-LD `genre` metadata or bare
/// taxonomy links).
///
/// Sources, in priority order:
/// 1. Main-content `<a>` links whose path starts with one of
///    [genrePrefixes] (`type: 'genre'`) or [tagPrefixes] (`type: 'tag'`) —
///    these carry real URLs/slugs. Only anchors inside
///    [fallbackScopeSelector] are considered, and any anchor with an
///    ancestor matching `header, nav, footer, .menu, .sidebar, .related`
///    is skipped. Leading `#` is trimmed from tag display names.
/// 2. JSON-LD `<script type="application/ld+json">` `genre` metadata
///    (`Map`, `List`, `@graph`, `genre` as `List` or comma-separated
///    `String`), emitted as
///    `{'id': 0, 'name': name, 'type': 'genre', 'slug': slug, 'url': ''}`.
///
/// Scoped `href` rows win on name conflicts: JSON-LD genres whose name is
/// already present are dropped so the merged list has no duplicate `name`.
/// Rows dedupe by `'${type}:${name.toLowerCase()}'`.
List<Map<String, dynamic>> extractFallbackTagRows(
  dom.Document doc, {
  List<String> genrePrefixes = defaultGenrePrefixes,
  List<String> tagPrefixes = defaultTagPrefixes,
}) {
  final hrefRows = _scopedTaxonomyLinkRows(doc, genrePrefixes, tagPrefixes);
  final jsonLdRows = _jsonLdGenreRows(doc);

  if (hrefRows.isEmpty) return jsonLdRows;
  if (jsonLdRows.isEmpty) return hrefRows;
  final seenNames = <String>{
    for (final row in hrefRows) (row['name'] as String).toLowerCase(),
  };
  final merged = [...hrefRows];
  for (final row in jsonLdRows) {
    if (seenNames.add((row['name'] as String).toLowerCase())) {
      merged.add(row);
    }
  }
  return merged;
}

/// Derives a taxonomy path prefix (e.g. `/publication-genre/`) from a
/// `urlPatterns` entry — either a plain URL `String` or a `Map` carrying a
/// `url` key — by cutting the template at the first `{placeholder}` and
/// normalizing to a leading/trailing-slash path. Returns null when no
/// usable static path prefix exists. Pure/isolate-safe.
String? taxonomyPrefixFromPattern(dynamic pattern) {
  String? template;
  if (pattern is String) {
    template = pattern;
  } else if (pattern is Map) {
    final url = pattern['url'];
    if (url is String) template = url;
  }
  if (template == null || template.isEmpty) return null;
  var path = template.split('?').first.trim();
  final brace = path.indexOf('{');
  if (brace != -1) path = path.substring(0, brace);
  path = path.trim();
  if (path.isEmpty || path == '/') return null;
  if (!path.startsWith('/')) path = '/$path';
  if (!path.endsWith('/')) path = '$path/';
  return path;
}

/// Scoped `<a>` half of [extractFallbackTagRows] (see its docs for the
/// scope/exclusion rules).
List<Map<String, dynamic>> _scopedTaxonomyLinkRows(
  dom.Document doc,
  List<String> genrePrefixes,
  List<String> tagPrefixes,
) {
  final genreLower = [for (final p in genrePrefixes) p.toLowerCase()];
  final tagLower = [for (final p in tagPrefixes) p.toLowerCase()];

  final rows = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final scope in doc.querySelectorAll(fallbackScopeSelector)) {
    for (final anchor in scope.querySelectorAll('a[href]')) {
      if (_hasExcludedAncestor(anchor)) continue;
      final href = (anchor.attributes['href'] ?? '').trim();
      if (href.isEmpty) continue;
      final path = _hrefPath(href).toLowerCase();

      String? type;
      for (final prefix in genreLower) {
        if (_matchesTaxonomyPrefix(path, prefix)) {
          type = 'genre';
          break;
        }
      }
      if (type == null) {
        for (final prefix in tagLower) {
          if (_matchesTaxonomyPrefix(path, prefix)) {
            type = 'tag';
            break;
          }
        }
      }
      // Madara/multi-source taxonomy variants (e.g. /doujin-genre/<slug>,
      // /webtoon-genre/<slug>, /obra-genre/<slug>): first segment ends with
      // `-genre` or `-tag` and has a non-empty slug segment after it.
      type ??= _matchTaxonomySuffixSegment(path);
      if (type == null) continue;

      var name = anchor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (name.isEmpty) continue;
      if (type == 'tag') {
        name = name.replaceAll(RegExp(r'^#+'), '').trim();
        if (name.isEmpty) continue;
      }
      if (!seen.add('$type:${name.toLowerCase()}')) continue;
      rows.add(<String, dynamic>{
        'id': 0,
        'name': name,
        'type': type,
        'slug': _slugFromHrefPath(path),
        'count': 0,
        'url': href,
      });
    }
  }
  return rows;
}

/// True when [el] sits inside site chrome rather than main content.
bool _hasExcludedAncestor(dom.Element el) {
  dom.Node? node = el.parent;
  while (node != null) {
    if (node is dom.Element) {
      final tag = node.localName?.toLowerCase() ?? '';
      if (tag == 'header' || tag == 'nav' || tag == 'footer') return true;
      final classes = node.classes;
      if (classes.contains('menu') ||
          classes.contains('sidebar') ||
          classes.contains('related')) {
        return true;
      }
    }
    node = node.parent;
  }
  return false;
}

/// Path portion of [href] (absolute or relative URL).
String _hrefPath(String href) {
  final uri = Uri.tryParse(href);
  if (uri != null && uri.path.isNotEmpty) return uri.path;
  return href;
}

/// True when taxonomy [path] carries a real slug under [prefix] — a bare
/// prefix link (e.g. `/genre/` with no slug) is the archive index, not a
/// tag.
bool _matchesTaxonomyPrefix(String path, String prefix) {
  if (!path.startsWith(prefix)) return false;
  final rest = path.substring(prefix.length).replaceAll('/', '').trim();
  return rest.isNotEmpty;
}

String? _matchTaxonomySuffixSegment(String path) {
  final segments = path.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.length < 2) return null;
  final first = segments.first;
  if (first.endsWith('-genre')) return 'genre';
  if (first.endsWith('-tag')) return 'tag';
  return null;
}

/// Last path segment of a (lowercased) taxonomy [path], percent-decoded.
String _slugFromHrefPath(String path) {
  final segments = path.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return '';
  return decodeSlugComponent(segments.last).toLowerCase();
}

/// JSON-LD `genre` half of [extractFallbackTagRows].
List<Map<String, dynamic>> _jsonLdGenreRows(dom.Document doc) {
  final rows = <Map<String, dynamic>>[];
  final seen = <String>{};

  void addName(String raw) {
    final name = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (name.isEmpty) return;
    if (!seen.add(name.toLowerCase())) return;
    rows.add(<String, dynamic>{
      'id': 0,
      'name': name,
      'type': 'genre',
      'slug': _kebabSlug(name),
      'url': '',
    });
  }

  void collectGenres(dynamic node) {
    if (node is Map) {
      final graph = node['@graph'];
      if (graph is List) {
        for (final item in graph) {
          collectGenres(item);
        }
      }
      final genre = node['genre'];
      if (genre is List) {
        for (final entry in genre) {
          if (entry != null) addName(entry.toString());
        }
      } else if (genre is String) {
        for (final part in genre.split(',')) {
          addName(part);
        }
      }
    } else if (node is List) {
      for (final item in node) {
        collectGenres(item);
      }
    }
  }

  for (final script in doc.querySelectorAll(
    'script[type="application/ld+json"]',
  )) {
    final raw = script.text.trim();
    if (raw.isEmpty) continue;
    try {
      collectGenres(json.decode(raw));
    } catch (_) {
      // Invalid JSON-LD must never fail field extraction.
    }
  }
  return rows;
}

/// `kebab-case` slug from a display name (mirrors the adapter's default
/// `{tag}` transform: lowercase, whitespace → `-`, trim edge dashes).
String _kebabSlug(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'\s+'), '-')
    .replaceAll(RegExp(r'^-|-$'), '');

// ── List-page + pagination signals ───────────────────────────────────────────

/// True when [selector] matches a non-disabled link in [doc].
bool hasEnabledLink(dom.Document doc, String selector) {
  final link = doc.querySelector(selector);
  if (link == null) return false;

  final href = (link.attributes['href'] ?? '').trim();
  final hxGet = (link.attributes['hx-get'] ?? '').trim();
  if ((href.isEmpty || href == '#') && hxGet.isEmpty) return false;

  final parentClass = link.parent?.attributes['class'] ?? '';
  if (parentClass.contains('disabled')) return false;

  return true;
}

/// Resolves the enabled pagination link for [selector] against [baseUrl].
String? extractEnabledLinkUrl(
  dom.Document doc,
  String? selector, {
  required String baseUrl,
}) {
  if (selector == null || selector.trim().isEmpty) return null;

  final link = doc.querySelector(selector);
  if (link == null) return null;

  final href = (link.attributes['href'] ?? '').trim();
  final hxGet = (link.attributes['hx-get'] ?? '').trim();
  if ((href.isEmpty || href == '#') && hxGet.isEmpty) return null;

  final parentClass = link.parent?.attributes['class'] ?? '';
  if (parentClass.contains('disabled')) return null;

  // A fragment-only href (`#search`) is an in-page anchor, not a next-page
  // URL: resolving it against the current page would re-fetch this page.
  // Prefer a real `hx-get` target; otherwise return null so callers fall
  // through to their explicit `{page}` template (`hasEnabledLink` still
  // reports the enabled Next element, preserving `hasNext`).
  final candidate = href.isNotEmpty && href != '#' && !href.startsWith('#')
      ? href
      : hxGet;
  if (candidate.isEmpty || candidate.startsWith('#')) return null;
  final baseUri = Uri.tryParse(baseUrl);
  if (baseUri == null || !baseUri.hasScheme || baseUri.host.isEmpty) {
    return null;
  }
  final candidateUri = Uri.tryParse(candidate);
  if (candidateUri == null) return null;
  // Plain RFC resolution: a confirmed directory base (trailing `/`)
  // resolves relative hrefs as appends, while a slash-less page route
  // (`…/list/page/2` + `3`) resolves as a sibling (`…/list/page/3`).
  // Appending `/` to every slash-less base would break the sibling case.
  return baseUri.resolveUri(candidateUri).toString();
}

/// Input bundle for [extractListPage] — plain JSON-safe values only.
class ListPageJob {
  final String container;
  final Map<String, dynamic> fields;
  final bool sectionFilterEnabled;
  final List<String> allowedSectionTitles;
  final List<String> idFallbackSelectors;
  final String? nextSelector;
  final String? altSelector;
  final String? linksSelector;
  final String? lastSelector;
  final bool pagedMode;

  /// Optional list-level cover fallback (e.g. `'tanstackVideo'` fills empty
  /// `coverUrl` values from the page's TanStack Start hydration script).
  /// Plain nullable string so the job stays JSON-safe across isolates.
  final String? coverFallback;

  const ListPageJob({
    required this.container,
    required this.fields,
    this.sectionFilterEnabled = false,
    this.allowedSectionTitles = const [],
    this.idFallbackSelectors = const [],
    this.nextSelector,
    this.altSelector,
    this.linksSelector,
    this.lastSelector,
    this.pagedMode = false,
    this.coverFallback,
  });

  Map<String, dynamic> toMap() => {
    'container': container,
    'fields': fields,
    'sectionFilterEnabled': sectionFilterEnabled,
    'allowedSectionTitles': allowedSectionTitles,
    'idFallbackSelectors': idFallbackSelectors,
    'nextSelector': nextSelector,
    'altSelector': altSelector,
    'linksSelector': linksSelector,
    'lastSelector': lastSelector,
    'pagedMode': pagedMode,
    'coverFallback': coverFallback,
  };

  factory ListPageJob.fromMap(Map<String, dynamic> map) => ListPageJob(
    container: map['container'] as String,
    fields: (map['fields'] as Map).cast<String, dynamic>(),
    sectionFilterEnabled: map['sectionFilterEnabled'] as bool? ?? false,
    allowedSectionTitles: ((map['allowedSectionTitles'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList(),
    idFallbackSelectors: ((map['idFallbackSelectors'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList(),
    nextSelector: map['nextSelector'] as String?,
    altSelector: map['altSelector'] as String?,
    linksSelector: map['linksSelector'] as String?,
    lastSelector: map['lastSelector'] as String?,
    pagedMode: map['pagedMode'] as bool? ?? false,
    coverFallback: map['coverFallback'] as String?,
  );
}

/// Builds the TanStack Start video hydration index for
/// `coverFallback: 'tanstackVideo'` (HentaiWorld): slug → record props.
///
/// Only scans inline scripts carrying the `$_TSR.router` assignment marker
/// and reads flat `$R[n]={...}` records, decoding just the escaped string
/// props that are needed. No JavaScript is executed and no detail page is
/// fetched; malformed records are ignored.
Map<String, Map<String, String>> buildTanstackVideoIndex(dom.Document doc) {
  final index = <String, Map<String, String>>{};
  for (final script in doc.querySelectorAll('script')) {
    if (script.attributes.containsKey('src')) continue;
    final text = script.text;
    if (text.isEmpty || !text.contains(r'$_TSR.router')) continue;
    for (final record in RegExp(r'\$R\[\d+\]=\{([^}]*)\}').allMatches(text)) {
      final props = <String, String>{};
      for (final prop in RegExp(
        r'([A-Za-z_$][\w$]*)\s*:\s*"((?:[^"\\]|\\.)*)"',
      ).allMatches(record.group(1)!)) {
        props[prop.group(1)!] = _unescapeTanstackString(prop.group(2)!);
      }
      final slug = props['slug'];
      if (slug != null && slug.isNotEmpty && !index.containsKey(slug)) {
        index[slug] = props;
      }
    }
  }
  return index;
}

/// Decodes the JS string escapes found in TanStack hydration records
/// (`\/`, `\"`, `\\`, `\n`, `\uXXXX`, …). Unknown escapes keep their char.
String _unescapeTanstackString(String value) {
  final out = StringBuffer();
  var i = 0;
  while (i < value.length) {
    if (value[i] != r'\') {
      out.write(value[i]);
      i++;
      continue;
    }
    i++;
    if (i >= value.length) break;
    switch (value[i]) {
      case 'n':
        out.write('\n');
      case 'r':
        out.write('\r');
      case 't':
        out.write('\t');
      case 'b':
        out.write('\b');
      case 'f':
        out.write('\f');
      case '/':
        out.write('/');
      case '"':
        out.write('"');
      case "'":
        out.write("'");
      case r'\':
        out.write(r'\');
      case 'u':
        if (i + 4 < value.length) {
          final codePoint = int.tryParse(
            value.substring(i + 1, i + 5),
            radix: 16,
          );
          if (codePoint != null) {
            out.writeCharCode(codePoint);
            i += 4;
            break;
          }
        }
        out.write('u');
      default:
        out.write(value[i]);
    }
    i++;
  }
  return out.toString();
}

/// Accepts only absolute HTTPS covers from the HentaiWorld CDN without
/// userinfo for the `tanstackVideo` fallback.
bool _isAllowedTanstackCover(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  if (uri.scheme != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  return uri.host.toLowerCase() == 'cdn.hentaiworld.tv';
}

/// Fills an empty `coverUrl` from the TanStack video index keyed by
/// `fields['id']` slug. Prefers `coverUrl`, then `thumbUrl`; a DOM cover
/// always wins because non-empty covers return early.
void _applyTanstackVideoCover(
  Map<String, dynamic> fields,
  Map<String, Map<String, String>> index,
) {
  final existing = (fields['coverUrl'] as String?) ?? '';
  if (existing.trim().isNotEmpty) return;
  final slug = (fields['id'] as String?) ?? '';
  if (slug.isEmpty) return;
  final props = index[slug];
  if (props == null) return;
  final cover = props['coverUrl']?.trim() ?? '';
  final thumb = props['thumbUrl']?.trim() ?? '';
  final chosen = cover.isNotEmpty ? cover : thumb;
  if (chosen.isNotEmpty && _isAllowedTanstackCover(chosen)) {
    fields['coverUrl'] = chosen;
  }
}

/// Parses a pager number, tolerating thousand separators (`"1,327"`).
int? _parsePagerNumber(String raw) {
  final cleaned = raw.replaceAll(',', '').trim();
  if (cleaned.isEmpty) return null;
  return int.tryParse(cleaned);
}

/// Extracts a page number from a pagination URL. Supports `/page/(\d+)`
/// (absolute and relative `page/(\d+)/` on underhentai, MacCMS
/// `/page/(\d+).html`), and query params `[?&]page=(\d+)` (hentaiworld,
/// aidorama).
int? _pageNumFromUrl(String href, {bool allowBareNumeric = false}) {
  var match = RegExp(r'page/(\d+)(?:/|\.html)?').firstMatch(href);
  if (match != null) return int.tryParse(match.group(1) ?? '');
  match = RegExp(r'[?&]page=(\d+)').firstMatch(href);
  if (match != null) return int.tryParse(match.group(1) ?? '');
  // Bare numeric pager hrefs (zinmanga Last: `"8158"`, `"1974"`, or
  // `"25?post_type=wp-manga&s=…"`) are only trusted from configured pager
  // links and explicit Last anchors — never from the generic all-anchor
  // fallback scan, where content links (`href="123"`) would masquerade
  // as page numbers.
  if (!allowBareNumeric) return null;
  match = RegExp(r'^\s*(\d[\d,]*)\s*(?:[?#].*)?$').firstMatch(href);
  if (match != null) return _parsePagerNumber(match.group(1) ?? '');
  return null;
}

/// Current page from the list URL itself (rule34video/hentaitube trailing
/// numeric path, `?page=` query). Factual lower bound, never a total.
int? _pageNumFromListUrl(String pageUrl) {
  final fromParam = RegExp(r'[?&]page=(\d+)').firstMatch(pageUrl)?.group(1);
  final parsedParam = int.tryParse(fromParam ?? '');
  if (parsedParam != null) return parsedParam;
  final path = Uri.tryParse(pageUrl)?.path ?? '';
  final trailing = RegExp(r'/(\d+)/?$').firstMatch(path)?.group(1);
  return int.tryParse(trailing ?? '');
}

/// Livewire pager target: `wire:click="gotoPage(72)"` (hstream stops at 72).
/// Non-numeric targets (`gotoPage('next')`) yield null.
int? _gotoPageNumber(String wireClick) {
  if (wireClick.isEmpty) return null;
  final match = RegExp(r'gotoPage\(\s*(\d+)').firstMatch(wireClick);
  return int.tryParse(match?.group(1) ?? '');
}

/// Number of the currently active page rendered as a non-link
/// (`<span class="current">`, `[aria-current="page"]`, …).
int? _activePageNumber(dom.Document doc) {
  const selectors = [
    '[aria-current="page"]',
    '.page-numbers.current',
    '.pagination .current',
    '.pages .current',
    '.pager .current',
    'span.current',
  ];
  for (final selector in selectors) {
    for (final el in doc.querySelectorAll(selector)) {
      final num = _parsePagerNumber(el.text);
      if (num != null) return num;
    }
  }
  return null;
}

/// True when the document shows last-page evidence: an explicitly configured
/// `last` selector, `rel="last"`, or a Last («/»/») pager link. Without it
/// the pager may hold only Next / neighbor links whose highest number is
/// not the total (javtiful, animexin `/anime/`, hentaitube).
bool _hasLastPageSignal(dom.Document doc, ListPageJob job) {
  if (job.lastSelector != null && job.lastSelector!.trim().isNotEmpty) {
    return true;
  }
  if (doc.querySelector('a[rel="last"]') != null) return true;
  const lastLabels = {'last', 'terakhir', 'akhir', '»', '>>', 'last »'};
  for (final link in doc.querySelectorAll('a')) {
    if (lastLabels.contains(link.text.trim().toLowerCase())) return true;
  }
  return false;
}

/// Parses a list/search page: item field maps plus pagination signals.
///
/// Returns an isolate-safe map:
/// - `items`: `List<Map<String, dynamic>>` raw field maps (`String` /
///   `List<String>` values, fallback-id fixup already applied).
/// - `nextPageUrl`: resolved `String?`.
/// - `hasNextByLink`: `bool` — forced-paged with items, a next URL, or an
///   enabled next/alt link (the overlap guard still runs on the caller).
/// - `totalPages`: `int?`.
Map<String, dynamic> extractListPage(
  GenericHtmlParser parser,
  dom.Document doc,
  ListPageJob job,
  String pageUrl,
  String baseUrl,
) {
  final items = <Map<String, dynamic>>[];
  final elements = parser.selectAll(doc, job.container);

  // `coverFallback: 'tanstackVideo'`: one hydration-script scan per page,
  // applied only to cards whose DOM cover is empty.
  final tanstackIndex = job.coverFallback == 'tanstackVideo'
      ? buildTanstackVideoIndex(doc)
      : null;

  for (final el in elements) {
    if (job.sectionFilterEnabled && job.allowedSectionTitles.isNotEmpty) {
      final sectionTitle =
          el.parent?.parent?.previousElementSibling?.text
              .trim()
              .toLowerCase() ??
          '';
      final isAllowed = job.allowedSectionTitles.any(
        (needle) => sectionTitle.contains(needle),
      );
      if (sectionTitle.isNotEmpty && !isAllowed) {
        continue;
      }
    }

    final fields = extractElementFields(parser, el, job.fields, baseUrl);
    var id = (fields['id'] as String?) ?? '';
    if (id.isEmpty && job.idFallbackSelectors.isNotEmpty) {
      String fallbackHref = '';
      for (final selector in job.idFallbackSelectors) {
        final href = (el.querySelector(selector)?.attributes['href'] ?? '')
            .trim();
        if (href.isNotEmpty) {
          fallbackHref = href;
          break;
        }
      }
      final fallbackId = extractSlugFromUrl(fallbackHref);
      if (fallbackId.isNotEmpty) {
        fields['id'] = fallbackId;
        id = fallbackId;
      }
    }
    if (tanstackIndex != null) {
      _applyTanstackVideoCover(fields, tanstackIndex);
    }
    if (id.isNotEmpty) {
      items.add(fields);
    }
  }

  final nextPageUrl =
      extractEnabledLinkUrl(doc, job.nextSelector, baseUrl: pageUrl) ??
      extractEnabledLinkUrl(doc, job.altSelector, baseUrl: pageUrl);
  final forcedPaged = job.pagedMode && items.isNotEmpty;
  final hasNextByLink =
      forcedPaged ||
      nextPageUrl != null ||
      (job.nextSelector != null && hasEnabledLink(doc, job.nextSelector!)) ||
      (job.altSelector != null && hasEnabledLink(doc, job.altSelector!));

  int? observedMax;
  void notePageNum(int? pageNum) {
    // Zero/negative page numbers are never evidence (common recording
    // point for every total/gap signal below).
    if (pageNum != null &&
        pageNum > 0 &&
        (observedMax == null || pageNum > observedMax!)) {
      observedMax = pageNum;
    }
  }

  // Pager-link numbers (the site's own pagination block when `links` is
  // configured, else every page-pattern anchor). Thousand separators
  // ("1,327" on dutamovie21) are stripped before parsing, and Livewire
  // pagers (`a[wire:click^="gotoPage"]` on hstream) plus `data-page`
  // anchors (rule34video) contribute their target numbers too.
  final pagerNumbers = <int>[];
  void notePagerNum(int? pageNum) {
    if (pageNum == null || pageNum <= 0) return;
    pagerNumbers.add(pageNum);
    notePageNum(pageNum);
  }

  if (job.linksSelector != null) {
    final pageLinks = parser.selectAll(doc, job.linksSelector!);
    for (final link in pageLinks) {
      notePagerNum(_parsePagerNumber(link.text));
      final href = (link.attributes['href'] ?? '').trim();
      if (href.isNotEmpty) {
        notePagerNum(_pageNumFromUrl(href, allowBareNumeric: true));
      }
      notePagerNum(_gotoPageNumber(link.attributes['wire:click'] ?? ''));
      notePagerNum(_parsePagerNumber(link.attributes['data-page'] ?? ''));
    }
  }

  // The configured Last selector is evaluated independently: visible
  // neighbor links (1, 2) must not suppress an explicit Last href (8158).
  if (job.lastSelector != null && job.lastSelector!.isNotEmpty) {
    var lastResolved = false;
    final lastHref = parser.extractString(
      doc,
      FieldSelector(selector: job.lastSelector!, attribute: 'href'),
    );
    if (lastHref != null && lastHref.isNotEmpty && lastHref != '#') {
      final lastNum = _pageNumFromUrl(lastHref, allowBareNumeric: true);
      if (lastNum != null && lastNum > 0) {
        notePagerNum(lastNum);
        lastResolved = true;
      }
    }
    // Unusable href (`#`, no page pattern, zero/negative): fall through
    // to the link text, which itself often carries the total (`1974`,
    // `1 / 86`) — even when neighbor links already set an observed max.
    if (!lastResolved) {
      final lastText = parser.extractString(
        doc,
        FieldSelector(selector: job.lastSelector!),
      );
      if (lastText != null && lastText.isNotEmpty) {
        final slashMatch = RegExp(r'/\s*(\d[\d,]*)').firstMatch(lastText);
        notePagerNum(
          slashMatch != null
              ? _parsePagerNumber(slashMatch.group(1) ?? '')
              : _parsePagerNumber(lastText),
        );
      }
    }
  }

  if (observedMax == null) {
    final pageLinks = parser.selectAll(doc, 'a[href]');
    for (final link in pageLinks) {
      final href = (link.attributes['href'] ?? '').trim();
      if (href.isNotEmpty) notePagerNum(_pageNumFromUrl(href));
      notePagerNum(_gotoPageNumber(link.attributes['wire:click'] ?? ''));
      notePagerNum(_parsePagerNumber(link.attributes['data-page'] ?? ''));
    }
  }

  // The current page is factual evidence: on the last page the pager often
  // renders it as a non-link (`<span class="current">`), so a links-only
  // scan under-reports (ngefilm tag pages, dutamovie21).
  final activeNum = _activePageNumber(doc);
  final listUrlNum = _pageNumFromListUrl(pageUrl);
  notePageNum(activeNum);
  notePageNum(listUrlNum);

  // Sources without a real last page (javtiful, animexin `/anime/`,
  // hentaitube: Next / neighbor links only) must report `totalPages: null`
  // (unknown) instead of mistaking the highest visible neighbor for the
  // total. The observed max is accepted with last-page evidence, or when
  // the pager numbers are gap-truncated (`1 2 .. 417` on mangago proves
  // 417 is a last-page shortcut, not a neighbor). A dangling active page
  // with no Next link anywhere is the last page itself (ngefilm tag
  // pages), so it resolves the total on its own.
  final union = <int>{...pagerNumbers};
  if (activeNum != null && activeNum > 0) union.add(activeNum);
  if (listUrlNum != null && listUrlNum > 0) union.add(listUrlNum);
  final sortedUnion = union.toList()..sort();
  var hasGap = false;
  for (var i = 1; i < sortedUnion.length; i++) {
    if (sortedUnion[i] - sortedUnion[i - 1] > 1) {
      hasGap = true;
      break;
    }
  }
  final hasNextSignal =
      forcedPaged ||
      nextPageUrl != null ||
      (job.nextSelector != null && hasEnabledLink(doc, job.nextSelector!)) ||
      (job.altSelector != null && hasEnabledLink(doc, job.altSelector!));
  int? totalPages;
  if (observedMax != null && (_hasLastPageSignal(doc, job) || hasGap)) {
    totalPages = observedMax;
  } else if (!hasNextSignal && activeNum != null && activeNum > 0) {
    totalPages = activeNum;
  }

  return {
    'items': items,
    'nextPageUrl': nextPageUrl,
    'hasNextByLink': hasNextByLink,
    'totalPages': totalPages,
  };
}
