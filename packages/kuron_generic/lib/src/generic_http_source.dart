// Config-driven [ContentSource] implementation.
///
// [GenericHttpSource] delegates all HTTP operations to either a
// [GenericRestAdapter] (JSON API) or a [GenericScraperAdapter] (HTML scraping)
// based on which block is present in the raw config JSON.
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

import 'adapters/generic_adapter.dart';
import 'cancel_token_bridge.dart';
import 'adapters/generic_rest_adapter.dart';
import 'adapters/generic_scraper_adapter.dart';
import 'filters/generic_filter_transformer.dart';
import 'mappers/generic_content_mapper.dart';
import 'models/source_config_runtime.dart';
import 'network/rate_limit_retry.dart';
import 'parsers/generic_html_parser.dart';
import 'parsers/generic_json_parser.dart';
import 'plugins/source_plugin.dart';
import 'url_builder/generic_url_builder.dart';

// A [ContentSource] that is entirely driven by a JSON config map.
///
// No Dart code changes are required to add a new provider — only a new JSON
// config file is needed. The config must contain either an `api` block
// (REST/JSON) or a `scraper` block (HTML scraping).
typedef BypassCookieProvider = String? Function(String url);
typedef BypassUaProvider = String? Function(String url);

class GenericHttpSource implements ContentSource {
  final Map<String, dynamic> _rawConfig;
  final Dio _dio;
  final HeadersGenerator? _headersGenerator;
  final DelayApplier? _delayApplier;
  final RateLimiter? _rateLimiter;

  /// Test-only view of the wired limiter (factory wiring coverage).
  RateLimiter? get debugRateLimiter => _rateLimiter;
  final GenericAdapter _adapter;
  final GenericFilterTransformer filterTransformer;
  final Logger _logger;
  final BypassCookieProvider? _bypassCookieProvider;
  final BypassUaProvider? _bypassUaProvider;
  // Hosts already warned about for a bypass-cookie miss in
  // getImageDownloadHeaders (bounded: cleared when full). Sanitized
  // diagnostics only — host + presence booleans, never URLs/values.
  final Set<String> _bypassMissLoggedHosts = <String>{};
  late final GenericAdapter _detailAdapter;

  // Cached values from config
  final String _id;
  final String _displayName;
  final String _baseUrl;
  final String _iconPath;
  final bool _requiresBypass;
  final Map<String, String> _defaultHeaders;
  final int? _brandColorValue;

  GenericHttpSource({
    required Map<String, dynamic> rawConfig,
    required Dio dio,
    required Logger logger,
    HeadersGenerator? headersGenerator,
    DelayApplier? delayApplier,
    RateLimiter? rateLimiter,
    GenericAdapter? adapterOverride,
    VideoStreamSniffer? videoStreamSniffer,
    WebViewDomPageExtractor? webViewDomPageExtractor,
    this._bypassCookieProvider,
    this._bypassUaProvider,
  }) : _rawConfig = rawConfig,
       _dio = dio,
       _headersGenerator = headersGenerator,
       _delayApplier = delayApplier,
       _rateLimiter = rateLimiter,
       _logger = logger,
       filterTransformer = const GenericFilterTransformer(),
       _id = rawConfig['source'] as String? ?? 'unknown',
       _displayName = _resolveDisplayName(rawConfig),
       _baseUrl = rawConfig['baseUrl'] as String? ?? '',
       _iconPath =
           rawConfig['iconPath'] as String? ??
           (rawConfig['ui'] as Map<String, dynamic>?)?['iconPath'] as String? ??
           'assets/images/sources/generic.png',
       _requiresBypass = _networkValue(rawConfig, 'requiresBypass') == true,
       _defaultHeaders = _resolveHeaders(rawConfig),
       _brandColorValue = _resolveBrandColor(rawConfig),
       _adapter =
           adapterOverride ??
           _buildAdapter(
             rawConfig,
             dio,
             logger,
             headersGenerator,
             delayApplier,
             rateLimiter,
             videoStreamSniffer,
             webViewDomPageExtractor,
           ) {
    _detailAdapter =
        adapterOverride ??
        _buildDetailAdapter(
          rawConfig,
          dio,
          logger,
          _adapter,
          delayApplier,
          rateLimiter,
          videoStreamSniffer,
          webViewDomPageExtractor,
        );
  }

  // ── ContentSource identity ─────────────────────────────────────────────────

  @override
  String get id => _id;

  @override
  String get displayName => _displayName;

  @override
  String get baseUrl => _baseUrl;

  @override
  String get iconPath => _iconPath;

  @override
  bool get requiresBypass => _requiresBypass;

  @override
  int? get brandColor => _brandColorValue;

  @override
  String get refererHeader => '$_baseUrl/';

  // ── Search capabilities ────────────────────────────────────────────────────

  @override
  SearchCapabilities get searchCapabilities {
    final search = _rawConfig['searchConfig'] as Map<String, dynamic>?;
    final supportsExclude = search?['supportsTagExclusion'] as bool? ?? false;
    return SearchCapabilities(
      supportsTagExclusion: supportsExclude,
      supportsAdvancedSyntax: false,
      availableFilters: const [FilterType.tag],
      availableSorts: SortOption.values,
      contentIdPattern: r'.*',
      searchHelpText: 'Enter keywords to search...',
    );
  }

  // ── Filter list ────────────────────────────────────────────────────────────

  @override
  FilterList get filterList {
    // Filters can be declared in config; for now return empty.
    // Future: parse config `filters` array into SourceFilter instances.
    return const [];
  }

  // ── Core operations ────────────────────────────────────────────────────────

  @override
  Future<ContentListResult> search(
    SearchFilter filter, {
    OnCancelRegister? onCancel,
  }) async {
    final result = await _adapter.search(
      filter,
      _rawConfig,
      cancelToken: bridgeOnCancel(onCancel),
    );
    return ContentListResult(
      contents: result.items,
      currentPage: filter.page,
      totalPages:
          result.totalPages ??
          (result.hasNextPage ? filter.page + 1 : filter.page),
      totalCount: result.totalItems ?? result.items.length,
      hasNext: result.hasNextPage,
      hasPrevious: filter.page > 1,
    );
  }

  @override
  Future<Content> getDetail(
    String contentId, {
    OnCancelRegister? onCancel,
  }) async {
    final cancelToken = bridgeOnCancel(onCancel);
    final result = await _detailAdapter.fetchDetail(
      contentId,
      _rawConfig,
      cancelToken: cancelToken,
    );
    final base = result.content.copyWith(imageUrls: result.imageUrls);
    return _applyDetailEnrichment(base, contentId, cancelToken: cancelToken);
  }

  /// Optional config-driven REST metadata enrichment over the adapter
  /// detail (`api.detailEnrichment`): one best-effort JSON GET whose
  /// `fields` (same fieldMap shape as `api.detail.fields`) fill title,
  /// cover, description, tags and uploader/author/artists on top of the
  /// adapter result. Chapters, image URLs and the reader path are
  /// never touched — this block deliberately does NOT register
  /// `api.endpoints.detail`, so `_buildDetailAdapter` keeps scraper
  /// detail/reader for hybrid sources. Any failure (HTTP, timeout,
  /// malformed JSON) degrades to [base]; caller cancellation rethrows.
  /// Single attempt, no retry: enrichment must not bottleneck detail.
  Future<Content> _applyDetailEnrichment(
    Content base,
    String contentId, {
    CancelToken? cancelToken,
  }) async {
    final api = _rawConfig['api'];
    if (api is! Map) return base;
    final enrichment = api['detailEnrichment'];
    if (enrichment is! Map) return base;
    final rawEndpoint = enrichment['endpoint'];
    if (rawEndpoint is! String) return base;
    final endpoint = rawEndpoint.trim();
    if (endpoint.isEmpty) return base;
    final fieldsConfig = enrichment['fields'];
    if (fieldsConfig is! Map || fieldsConfig.isEmpty) return base;

    if (!_isValidEnrichmentEndpoint(endpoint)) {
      _logger.w(
        '$_id: detail enrichment endpoint rejected for $contentId; '
        'keeping adapter detail',
      );
      return base;
    }
    final timeout = _enrichmentTimeout(enrichment['timeoutSeconds']);
    final apiBase = (api['url'] ?? api['apiBase'] ?? _baseUrl)
        .toString()
        .trim();
    if (apiBase.isEmpty) return base;
    final endpointPath = _enrichmentEndpointPath(endpoint, contentId);
    // Dot segments can also arrive via substitution (a content-id
    // segment of "." or ".." survives URL encoding), which the
    // template-only check cannot see.
    if (_hasDotSegment(endpointPath)) {
      _logger.w(
        '$_id: detail enrichment dot segment for $contentId; '
        'keeping adapter detail',
      );
      return base;
    }
    if (RegExp(r'\{[^}]*\}').hasMatch(endpointPath)) {
      _logger.w(
        '$_id: detail enrichment unresolved placeholder for $contentId; '
        'keeping adapter detail',
      );
      return base;
    }
    final url = GenericUrlBuilder(
      baseUrl: apiBase.replaceFirst(RegExp(r'/+$'), ''),
    ).resolve(endpointPath, const {});
    final apiBaseUri = Uri.tryParse(apiBase);
    final urlUri = Uri.tryParse(url);
    if (apiBaseUri == null ||
        urlUri == null ||
        apiBaseUri.host.isEmpty ||
        urlUri.host.isEmpty ||
        (apiBaseUri.scheme != 'http' && apiBaseUri.scheme != 'https') ||
        (urlUri.scheme != 'http' && urlUri.scheme != 'https') ||
        urlUri.origin != apiBaseUri.origin) {
      _logger.w(
        '$_id: detail enrichment origin mismatch for $contentId; '
        'keeping adapter detail',
      );
      return base;
    }

    // Linked token: caller cancellation forwards into the enrichment
    // request (preserving the caller cancel classification), while
    // our own timer bounds the wait and actually aborts the GET.
    // (Future.timeout alone would orphan the request and could
    // surface its late error as unhandled.)
    final enrichmentToken = CancelToken();
    var timedOut = false;
    var bodyTooLarge = false;
    final timer = Timer(timeout, () {
      timedOut = true;
      if (!enrichmentToken.isCancelled) {
        enrichmentToken.cancel('detail enrichment timeout');
      }
    });
    cancelToken?.whenCancel.then((error) {
      if (!enrichmentToken.isCancelled) enrichmentToken.cancel(error);
    });

    // Per-hop tokens: discarding a hop (redirect or error body)
    // cancels that hop's token so the transport actually aborts —
    // cancelling a streamed subscription alone only stops local
    // delivery while the adapter keeps producing.
    CancelToken? activeHopToken;
    try {
      // Redirects are followed manually (bounded, same-origin only):
      // Dio's automatic following would resend default headers to a
      // foreign Location without an origin check. Some metadata
      // endpoints canonicalize via a same-origin 301, hence the hop.
      var currentUrl = url;
      List<int> bytes = const [];
      for (var redirects = 0; ; redirects++) {
        final hopToken = CancelToken();
        activeHopToken = hopToken;
        enrichmentToken.whenCancel.then((error) {
          if (!hopToken.isCancelled) hopToken.cancel(error);
        });
        final response = await _dio.get<ResponseBody>(
          currentUrl,
          cancelToken: hopToken,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: false,
            headers: _mergeHeaders(_defaultHeaders, {
              if (!_hasHeaderCaseInsensitive(_defaultHeaders, 'Accept'))
                'Accept': 'application/json',
              if (!_hasHeaderCaseInsensitive(_defaultHeaders, 'Referer'))
                'Referer': refererHeader,
            }),
            connectTimeout: timeout,
            sendTimeout: timeout,
            receiveTimeout: timeout,
            validateStatus: (status) =>
                status != null &&
                ((status >= 200 && status < 300) ||
                    (status >= 300 && status < 400)),
          ),
        );
        final status = response.statusCode ?? 0;
        if (status >= 300) {
          if (!hopToken.isCancelled) {
            hopToken.cancel('detail enrichment redirect discarded');
          }
          _cancelResponseBody(response.data);
          final location = response.headers.value('location')?.trim() ?? '';
          // Traversal is checked on the raw Location path (query and
          // fragment stripped) BEFORE resolve() normalizes it away.
          final resolved = (location.isEmpty || _hasDotSegment(location))
              ? null
              : Uri.tryParse(currentUrl)?.resolve(location);
          if (redirects >= 2 ||
              resolved == null ||
              (resolved.scheme != 'http' && resolved.scheme != 'https') ||
              (apiBaseUri.host.isNotEmpty &&
                  resolved.origin != apiBaseUri.origin) ||
              resolved.pathSegments.contains('..')) {
            _logger.w(
              '$_id: detail enrichment redirect rejected for $contentId; '
              'keeping adapter detail',
            );
            return base;
          }
          currentUrl = resolved.toString();
          continue;
        }
        // Streamed read with a hard 1 MiB cap (checked before each
        // chunk is copied): a metadata endpoint must never be able
        // to OOM the detail load.
        const maxBodyBytes = 1048576;
        final collected = <int>[];
        await for (final chunk in response.data!.stream) {
          if (collected.length + chunk.length > maxBodyBytes) {
            bodyTooLarge = true;
            if (!hopToken.isCancelled) {
              hopToken.cancel('detail enrichment body too large');
            }
            break;
          }
          collected.addAll(chunk);
        }
        bytes = collected;
        break;
      }
      if (bodyTooLarge) {
        _logger.w(
          '$_id: detail enrichment body too large for $contentId; '
          'keeping adapter detail',
        );
        return base;
      }
      if (timedOut) {
        _logger.w(
          '$_id: detail enrichment timed out for $contentId; '
          'keeping adapter detail',
        );
        return base;
      }
      final data = decodeRestJsonBody(utf8.decode(bytes));
      if (data is! Map && data is! List) {
        _logger.w(
          '$_id: detail enrichment malformed body for $contentId; '
          'keeping adapter detail',
        );
        return base;
      }
      final fields = _extractEnrichmentFields(data, fieldsConfig);
      if (fields.isEmpty) return base;
      final enriched = GenericContentMapper.toDetail(
        contentId,
        fields,
        sourceId: _id,
        imageUrls: base.imageUrls,
        chapters: base.chapters,
      );
      return _mergeEnrichedDetail(base, enriched, fields.keys.toSet());
    } on DioException catch (e) {
      final hopToken = activeHopToken;
      if (hopToken != null && !hopToken.isCancelled) {
        hopToken.cancel('detail enrichment error body discarded');
      }
      _cancelResponseBody(e.response?.data);
      // Caller cancellation propagates as the caller's own cancel
      // error (never masked by a racing transport error); our own
      // timeout/body-cap aborts degrade to the adapter detail.
      if (cancelToken?.isCancelled ?? false) {
        throw cancelToken!.cancelError ?? e;
      }
      _logger.w(
        '$_id: detail enrichment failed for $contentId '
        '(${e.response?.statusCode ?? e.type}); keeping adapter detail',
      );
      return base;
    } catch (e) {
      if (cancelToken?.isCancelled ?? false) {
        throw cancelToken!.cancelError ??
            DioException(
              requestOptions: RequestOptions(path: url),
              type: DioExceptionType.cancel,
              error: e,
            );
      }
      _logger.w(
        '$_id: detail enrichment failed for $contentId: $e; '
        'keeping adapter detail',
      );
      return base;
    } finally {
      timer.cancel();
    }
  }

  /// Enrichment endpoints must be same-origin relative paths: no
  /// scheme/authority (absolute or `//host`), no whitespace/control,
  /// no backslashes, no `..` segments. Absolute templates are
  /// rejected so default headers (cookies/auth) can never leak to a
  /// foreign origin through a malformed config.
  static bool _isValidEnrichmentEndpoint(String template) {
    if (template.isEmpty) return false;
    for (final unit in template.codeUnits) {
      if (unit <= 0x20 || unit == 0x7f) return false;
    }
    if (template.contains('\\') || template.contains('://')) return false;
    if (template.startsWith('//')) return false;
    if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*:').hasMatch(template)) {
      return false;
    }
    for (final segment in template.split('/')) {
      if (segment == '..') return false;
    }
    return true;
  }

  /// True when the raw path portion of [rawPath] (query and fragment
  /// stripped, no normalization) contains a `.` or `..` segment.
  /// Checked before any URI resolution, which would normalize dot
  /// segments away and hide the traversal.
  static bool _hasDotSegment(String rawPath) {
    final pathOnly = rawPath.split('#').first.split('?').first;
    return pathOnly.split('/').any((segment) {
      // Decode once so %2e%2e / .%2e spellings are caught too; a
      // doubly-encoded %252e%252e decodes to %2e%2e and stays legal.
      var decoded = segment;
      try {
        decoded = Uri.decodeComponent(segment);
      } catch (_) {
        // Malformed percent-encoding: keep the raw segment.
      }
      return decoded == '.' || decoded == '..';
    });
  }

  /// Cancels a streamed response-body subscription without reading
  /// it (discarded redirect/error bodies): cancelling — unlike
  /// draining — cannot outlive the enrichment timer on a slow body.
  /// Callers also cancel the hop token so the transport aborts.
  static void _cancelResponseBody(dynamic data) {
    if (data is ResponseBody) {
      unawaited(
        data.stream
            .listen((_) {}, onError: (_, _) {}, cancelOnError: true)
            .cancel(),
      );
    }
  }

  static bool _hasHeaderCaseInsensitive(
    Map<String, String> headers,
    String name,
  ) {
    final lowered = name.toLowerCase();
    return headers.keys.any((key) => key.toLowerCase() == lowered);
  }

  /// Enrichment wait budget: config `timeoutSeconds` clamped to
  /// 1..15s, default 10s. Bounded so a hung metadata endpoint can
  /// never stall the whole detail load.
  static Duration _enrichmentTimeout(Object? raw) {
    final seconds = raw is num
        ? raw.toDouble()
        : double.tryParse(raw?.toString() ?? '') ?? 10;
    if (!seconds.isFinite) return const Duration(seconds: 10);
    return Duration(milliseconds: (seconds.clamp(1, 15) * 1000).round());
  }

  /// Substitutes id placeholders in an enrichment endpoint template.
  /// `{id}`/`{contentId}` keep the full (possibly composite) id;
  /// `{numericId}`, `{idPrefix}` and `{id0}` address its first
  /// slash segment (e.g. the numeric video id of `{id}/{dir}`), `{id1}`
  /// the second. Each segment is URL-encoded; slashes survive.
  static String _enrichmentEndpointPath(String template, String contentId) {
    final parts = contentId
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    String encodeSegment(String segment) => Uri.encodeComponent(segment);
    final full = parts.map(encodeSegment).join('/');
    var path = template;
    final replacements = <String, String>{
      '{numericId}': parts.isEmpty ? '' : encodeSegment(parts.first),
      '{idPrefix}': parts.isEmpty ? '' : encodeSegment(parts.first),
      '{id0}': parts.isEmpty ? '' : encodeSegment(parts.first),
      '{id1}': parts.length > 1 ? encodeSegment(parts[1]) : '',
      '{contentId}': full,
      '{id}': full,
    };
    replacements.forEach((placeholder, value) {
      path = path.replaceAll(placeholder, value);
    });
    return path;
  }

  /// Extracts the configured enrichment fields from decoded JSON with
  /// typed validation: scalars accept only string/number (or a
  /// language-map/username-map with a string value) — lists and
  /// arbitrary objects are rejected instead of being stringified
  /// into bogus titles/covers. Tag-like lists keep object entries as
  /// normalized tag-row maps so id/type/slug/url navigation identity
  /// survives into `GenericContentMapper`; name lists keep labels.
  Map<String, dynamic> _extractEnrichmentFields(
    dynamic data,
    Map<dynamic, dynamic> fieldsConfig,
  ) {
    const typedListKeys = {
      'tags',
      'tag',
      'genre',
      'genres',
      'category',
      'categories',
    };
    const nameListKeys = {
      'artists',
      'artist',
      'characters',
      'character',
      'parodies',
      'parody',
      'groups',
      'group',
    };
    final parser = GenericJsonParser(logger: _logger);
    final fields = <String, dynamic>{};
    for (final entry in fieldsConfig.entries) {
      final key = entry.key.toString();
      final def = entry.value;
      final selector = _enrichmentSelector(def);
      if (selector == null) continue;
      if (typedListKeys.contains(key)) {
        final values = _extractEnrichmentTypedList(parser, data, selector);
        if (values.isNotEmpty) fields[key] = values;
      } else if (nameListKeys.contains(key)) {
        final values = _extractEnrichmentStringList(parser, data, selector);
        if (values.isNotEmpty) fields[key] = values;
      } else {
        final value = _enrichmentScalar(parser, data, selector);
        if (value != null) fields[key] = value;
      }
    }
    return fields;
  }

  /// Validated scalar extraction. Selector prefix/suffix are stripped
  /// for the raw read (the parser would stringify map/list values to
  /// apply them) and reapplied manually after validation, together
  /// with the regex capture step.
  static String? _enrichmentScalar(
    GenericJsonParser parser,
    dynamic data,
    FieldSelector selector,
  ) {
    final effective = FieldSelector(
      selector: selector.selector,
      type: selector.type,
      attribute: selector.attribute,
      attributes: selector.attributes,
      regex: selector.regex,
      fallback: selector.fallback,
    );
    dynamic raw;
    try {
      raw = parser.extractRaw(data, effective);
    } catch (_) {
      return null;
    }
    String? value;
    if (raw is String) {
      value = raw;
    } else if (raw is num) {
      value = raw.toString();
    } else if (raw is Map) {
      for (final key in const ['en', 'username', 'name', 'title']) {
        final candidate = raw[key];
        if (candidate is String && candidate.trim().isNotEmpty) {
          value = candidate;
          break;
        }
      }
    }
    if (value == null) return null;
    value = value.trim();
    if (value.isEmpty) return null;
    final regex = selector.regex;
    if (regex != null) {
      final match = RegExp(regex).firstMatch(value);
      if (match == null) return null;
      value = (match.groupCount > 0 ? match.group(1) : match.group(0)) ?? '';
      value = value.trim();
      if (value.isEmpty) return null;
    }
    if (selector.prefix != null) value = '${selector.prefix}$value';
    if (selector.suffix != null) value = '$value${selector.suffix}';
    return value;
  }

  /// Raw entries for a list selector from true JSONPath matches
  /// (`extractAllRaw`): `[*]` wildcards yield every match without
  /// stringification, so object entries keep their identity.
  /// A single match that is itself a list is unwrapped; non-JSONPath
  /// selectors fall back to one raw read.
  static List<dynamic> _enrichmentRawEntries(
    GenericJsonParser parser,
    dynamic data,
    FieldSelector selector,
  ) {
    if (selector.type == 'jsonpath') {
      final matches = parser.extractAllRaw(data, selector);
      if (matches.isNotEmpty) {
        if (matches.length == 1 && matches.single is List) {
          return matches.single as List;
        }
        return matches;
      }
      return const [];
    }
    dynamic raw;
    try {
      raw = parser.extractRaw(data, selector);
    } catch (_) {
      return const [];
    }
    if (raw is List) return raw;
    return [raw];
  }

  /// Tag-like list extraction preserving navigation identity: object
  /// entries become tag-row maps (`id`/`name`/`type`/`slug`/`url`/
  /// `count`, present keys only) for the mapper's typed-tag path;
  /// scalar entries stay plain strings.
  static List<dynamic> _extractEnrichmentTypedList(
    GenericJsonParser parser,
    dynamic data,
    FieldSelector selector,
  ) {
    final entries = _enrichmentRawEntries(parser, data, selector);
    final values = <dynamic>[];
    for (final entry in entries) {
      final label = _enrichmentNodeLabel(entry);
      if (label == null || label.trim().isEmpty) continue;
      if (entry is Map) {
        final row = <String, dynamic>{'name': label.trim()};
        final id = entry['id'];
        if (id is num) row['id'] = id;
        for (final key in const ['type', 'slug', 'url']) {
          final text = entry[key];
          if (text is String && text.trim().isNotEmpty) {
            row[key] = text.trim();
          }
        }
        final count = entry['count'];
        if (count is num) row['count'] = count;
        values.add(row);
      } else {
        values.add(label.trim());
      }
    }
    return values;
  }

  static FieldSelector? _enrichmentSelector(Object? def) {
    if (def is String) {
      final trimmed = def.trim();
      return trimmed.isEmpty ? null : FieldSelector(selector: trimmed);
    }
    if (def is Map) {
      final selector = FieldSelector.fromMap(
        def.map((key, value) => MapEntry(key.toString(), value)),
      );
      return selector.selector.trim().isEmpty ? null : selector;
    }
    return null;
  }

  static List<String> _extractEnrichmentStringList(
    GenericJsonParser parser,
    dynamic data,
    FieldSelector selector,
  ) {
    final entries = _enrichmentRawEntries(parser, data, selector);
    return entries
        .map(_enrichmentNodeLabel)
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  /// Name-ish label of one list entry: a string/number scalar, or for
  /// object entries the first present string/number of
  /// name/title/username/label. Complex nodes yield null, never a
  /// stringified map/list.
  static String? _enrichmentNodeLabel(Object? node) {
    if (node is Map) {
      for (final key in const ['name', 'title', 'username', 'label']) {
        final value = node[key];
        if (value is String && value.trim().isNotEmpty) return value;
        if (value is num) return value.toString();
      }
      return null;
    }
    if (node is String) return node;
    if (node is num) return node.toString();
    return null;
  }

  /// Merges enriched metadata onto the adapter detail. Only fields
  /// actually extracted from the enrichment payload ([extractedKeys])
  /// may override: title/cover/description win when usable (title
  /// not the "Unknown" placeholder); tags and name lists union with
  /// the adapter values first. Mapper fallbacks (cover from first
  /// image, pageCount from chapters) never leak in. Id, chapters,
  /// image URLs, dates and favorites stay with the adapter result.
  static Content _mergeEnrichedDetail(
    Content base,
    Content enriched,
    Set<String> extractedKeys,
  ) {
    bool usableTitle(String title) {
      final trimmed = title.trim();
      return trimmed.isNotEmpty && trimmed.toLowerCase() != 'unknown';
    }

    List<Tag> mergeTags(List<Tag> first, List<Tag> second) {
      // Duplicates merge per field in place so navigation identity
      // (id/slug/url/count) from either side is never discarded.
      final result = [...first];
      final indexByKey = <String, int>{
        for (var i = 0; i < result.length; i++)
          '${result[i].type.toLowerCase()}:${result[i].name.toLowerCase()}': i,
      };
      for (final tag in second) {
        final key = '${tag.type.toLowerCase()}:${tag.name.toLowerCase()}';
        final existingIndex = indexByKey[key];
        if (existingIndex == null) {
          indexByKey[key] = result.length;
          result.add(tag);
          continue;
        }
        final existing = result[existingIndex];
        // Existing (scraper) values win per field; the enriched
        // duplicate only fills gaps — id, slug, url and count from
        // either side survive, whichever side happens to carry them.
        result[existingIndex] = existing.copyWith(
          id: existing.id != 0 ? existing.id : tag.id,
          slug: existing.slug ?? tag.slug,
          url: existing.url.isNotEmpty ? existing.url : tag.url,
          count: existing.count != 0 ? existing.count : tag.count,
        );
      }
      return result;
    }

    List<String> mergeNames(List<String> first, List<String> second) {
      final seen = <String>{
        for (final name in first) name.trim().toLowerCase(),
      };
      return [
        ...first,
        for (final name in second)
          if (name.trim().isNotEmpty && seen.add(name.trim().toLowerCase()))
            name,
      ];
    }

    final enrichedSubTitle = enriched.subTitle?.trim();
    final hasDescription =
        extractedKeys.contains('description') ||
        extractedKeys.contains('subTitle');
    return base.copyWith(
      title: extractedKeys.contains('title') && usableTitle(enriched.title)
          ? enriched.title
          : base.title,
      coverUrl:
          extractedKeys.contains('coverUrl') &&
              enriched.coverUrl.trim().isNotEmpty
          ? enriched.coverUrl
          : base.coverUrl,
      subTitle:
          hasDescription &&
              enrichedSubTitle != null &&
              enrichedSubTitle.isNotEmpty
          ? enriched.subTitle
          : base.subTitle,
      tags: mergeTags(base.tags, enriched.tags),
      artists: mergeNames(base.artists, enriched.artists),
      characters: mergeNames(base.characters, enriched.characters),
      parodies: mergeNames(base.parodies, enriched.parodies),
      groups: mergeNames(base.groups, enriched.groups),
      pageCount: base.pageCount > 0 || !extractedKeys.contains('pageCount')
          ? base.pageCount
          : enriched.pageCount,
    );
  }

  /// Detail wall-clock budget requested by the underlying adapter
  /// (default 30s), extended by the enrichment budget when
  /// `api.detailEnrichment` is configured so the repository
  /// deduplication deadline covers scrape + enrichment instead of
  /// discarding a valid detail at the adapter-only bound.
  /// Repositories should pass this to deduplication so
  /// slow-but-healthy sources (headless WebView) are not killed early.
  Duration get detailTimeout => _adapter.detailTimeout + _enrichmentBudget();

  /// Enrichment budget for [detailTimeout]: zero unless a valid
  /// enrichment block (endpoint + non-empty fields map) is present.
  Duration _enrichmentBudget() {
    final api = _rawConfig['api'];
    if (api is! Map) return Duration.zero;
    final enrichment = api['detailEnrichment'];
    if (enrichment is! Map) return Duration.zero;
    final rawEndpoint = enrichment['endpoint'];
    if (rawEndpoint is! String) return Duration.zero;
    final endpoint = rawEndpoint.trim();
    if (!_isValidEnrichmentEndpoint(endpoint)) return Duration.zero;
    final fields = enrichment['fields'];
    if (fields is! Map || fields.isEmpty) return Duration.zero;
    return _enrichmentTimeout(enrichment['timeoutSeconds']);
  }

  @override
  Future<ContentListResult> getList({
    int page = 1,
    SortOption sort = SortOption.newest,
    OnCancelRegister? onCancel,
  }) async {
    final filter = SearchFilter(query: '', page: page, sort: sort);
    return search(filter, onCancel: onCancel);
  }

  @override
  Future<ContentListResult> getPopular({
    PopularTimeframe timeframe = PopularTimeframe.allTime,
    int page = 1,
    OnCancelRegister? onCancel,
  }) async {
    final sort = _timeframeToSort(timeframe);
    return getList(page: page, sort: sort, onCancel: onCancel);
  }

  @override
  Future<List<Content>> getRandom({int count = 1}) async {
    try {
      final api = _rawConfig['api'] as Map<String, dynamic>?;
      final scraper = _rawConfig['scraper'] as Map<String, dynamic>?;
      final endpoints =
          (api?['endpoints'] as Map<String, dynamic>?) ?? const {};
      final configuredRandomEndpoint =
          endpoints['random']?.toString().trim() ?? '';
      final scraperRandomEndpoint =
          ((scraper?['endpoints'] as Map<String, dynamic>?)?['random']
              ?.toString()
              .trim() ??
          scraper?['randomUrl']?.toString().trim() ??
          '');

      final useApiRandomEndpoint = configuredRandomEndpoint.isNotEmpty;
      final randomEndpoint = useApiRandomEndpoint
          ? configuredRandomEndpoint
          : scraperRandomEndpoint;
      final apiBase = api?['apiBase']?.toString() ?? _baseUrl;
      final requestBaseUrl = useApiRandomEndpoint ? apiBase : _baseUrl;

      if (randomEndpoint.isEmpty) {
        if (api != null) {
          _logger.d(
            '$_id: getRandom not supported — missing api.endpoints.random in config',
          );
        } else if (scraper != null) {
          _logger.d(
            '$_id: getRandom not supported for scraper source — random scraping endpoint not implemented (config value: "$scraperRandomEndpoint")',
          );
        } else {
          _logger.d('$_id: getRandom not supported — no api/scraper block');
        }
        return const [];
      }

      _logger.i('$_id: Fetching random galleries (count: $count)');
      final results = <Content>[];

      for (var index = 0; index < count; index++) {
        try {
          final url = Uri.parse(requestBaseUrl)
              .resolve(randomEndpoint)
              .toString();
          _logger.d('$_id: Random request #${index + 1}: GET $url');

          await _prepareRandomRequest(referer: _baseUrl);
          final response = await _executeRequest<dynamic>(
            () => _dio.get<dynamic>(
              url,
              options: Options(
                headers: _mergeHeaders(_dio.options.headers, {
                  if (useApiRandomEndpoint &&
                      !_defaultHeaders.containsKey('Accept'))
                    'Accept': 'application/json',
                  if (!_defaultHeaders.containsKey('Referer'))
                    'Referer': refererHeader,
                }),
              ),
            ),
          );

          final contentId = _extractRandomContentId(response.data, response);
          if (contentId == null || contentId.isEmpty) {
            _logger.w(
              '$_id: Failed to extract content ID from random response',
            );
            continue;
          }

          _logger.d('$_id: Extracted content ID: $contentId from random');
          final detail = await getDetail(contentId);
          results.add(detail);
        } catch (e) {
          _logger.w('$_id: Failed to fetch random gallery ${index + 1}: $e');
        }
      }

      _logger.i(
        '$_id: Successfully fetched ${results.length}/$count random galleries',
      );
      return results;
    } catch (e, stackTrace) {
      _logger.e(
        '$_id: Failed to get random galleries',
        error: e,
        stackTrace: stackTrace,
      );
      return const [];
    }
  }

  Future<void> _prepareRandomRequest({String? referer}) async {
    if (_delayApplier != null) {
      await _delayApplier();
    }

    if (_headersGenerator != null) {
      final generatedHeaders = _headersGenerator(referer: referer);
      _dio.options.headers = _mergeHeaders(
        _dio.options.headers,
        generatedHeaders,
      );
      return;
    }

    if (_defaultHeaders.isNotEmpty) {
      _dio.options.headers = _mergeHeaders(
        _dio.options.headers,
        _defaultHeaders,
      );
    }
  }

  Map<String, dynamic> _mergeHeaders(
    Map<String, dynamic>? base,
    Map<String, dynamic> extra,
  ) {
    final merged = <String, dynamic>{...?base, ...extra};
    return merged;
  }

  // Extract content ID from a random API response.
  String? _extractRandomContentId(dynamic data, Response<dynamic> response) {
    try {
      final candidateUrls = <String>{
        response.realUri.toString(),
        response.requestOptions.uri.toString(),
        ...response.redirects.map((redirect) => redirect.location.toString()),
      };
      for (final candidateUrl in candidateUrls) {
        final contentIdFromUrl = parseContentIdFromUrl(candidateUrl);
        if (contentIdFromUrl != null && contentIdFromUrl.isNotEmpty) {
          return contentIdFromUrl;
        }
      }

      if (data is Map<String, dynamic>) {
        final id = data['id'];
        if (id != null) {
          return id.toString();
        }

        final result = data['result'];
        if (result is Map<String, dynamic> && result['id'] != null) {
          return result['id'].toString();
        }

        if (result is List && result.isNotEmpty) {
          final first = result.first;
          if (first is Map<String, dynamic> && first['id'] != null) {
            return first['id'].toString();
          }
        }
      }

      if (data is List && data.isNotEmpty) {
        final first = data.first;
        if (first is Map<String, dynamic> && first['id'] != null) {
          return first['id'].toString();
        }
      }

      if (data is String) {
        final contentIdFromHtml = _extractContentIdFromHtml(data);
        if (contentIdFromHtml != null && contentIdFromHtml.isNotEmpty) {
          return contentIdFromHtml;
        }

        final idMatch = RegExp(r'"id"\s*:\s*(\d+)').firstMatch(data);
        if (idMatch != null) {
          return idMatch.group(1);
        }
      }

      final pathMatch = RegExp(r'/g/(\d+)/').firstMatch(response.realUri.path);
      if (pathMatch != null) {
        return pathMatch.group(1);
      }

      return null;
    } catch (e) {
      _logger.w('$_id: Failed to extract content ID from random response: $e');
      return null;
    }
  }

  @override
  Future<List<Content>> getRelated(
    String contentId, {
    OnCancelRegister? onCancel,
  }) async {
    // Hybrid REST-primary sources (REST list/search + scraper detail)
    // keep their detail adapter separate: a `selectors.related` rail on
    // the detail page is scraped by the detail adapter, while the REST
    // adapter returns [] immediately when no REST related route is
    // configured. Route to the detail adapter only in that case; a
    // configured REST related route (endpoint or `api.related`) wins.
    final adapter =
        (!identical(_adapter, _detailAdapter) && !_hasRestRelatedConfig())
        ? _detailAdapter
        : _adapter;
    return adapter.fetchRelated(
      contentId,
      _rawConfig,
      cancelToken: bridgeOnCancel(onCancel),
    );
  }

  bool _hasRestRelatedConfig() {
    final api = _rawConfig['api'];
    if (api is! Map) return false;
    if (api['related'] is Map) return true;
    final endpoints = api['endpoints'];
    if (endpoints is! Map) return false;
    final related = endpoints['related'];
    if (related is String) return related.trim().isNotEmpty;
    if (related is Map) {
      return (related['path']?.toString().trim() ?? '').isNotEmpty;
    }
    return false;
  }

  @override
  Future<List<Comment>> getComments(String contentId) async {
    return _adapter.fetchComments(contentId, _rawConfig);
  }

  @override
  Future<ChapterData?> getChapterImages(
    String chapterId, {
    OnCancelRegister? onCancel,
  }) async {
    final data = await _detailAdapter.fetchChapterImages(
      chapterId,
      _rawConfig,
      cancelToken: bridgeOnCancel(onCancel),
    );
    if (data == null) return null;
    // Plugin seam (conformance-loop 4.2): a registered
    // ImageUrlTransformPlugin for this source post-processes raw image
    // URLs (e.g. HentaiNexus decryption). Absent = pass-through.
    final plugin = SourcePluginRegistry.instance.getAs<ImageUrlTransformPlugin>(
      'plugin.$_id.imageTransform',
    );
    if (plugin == null || data.images.isEmpty) return data;
    final transformed = await plugin.transformImageUrls(
      rawUrls: data.images,
      rawConfig: _rawConfig.cast<String, Object?>(),
      sessionHeaders: _defaultHeaders,
    );
    return ChapterData(
      images: transformed,
      videoUrls: data.videoUrls,
      videoIndex: data.videoIndex,
      videoReferer: data.videoReferer,
      prevChapterId: data.prevChapterId,
      nextChapterId: data.nextChapterId,
      prevChapterTitle: data.prevChapterTitle,
      nextChapterTitle: data.nextChapterTitle,
    );
  }

  @override
  Future<List<Chapter>> getChapters(
    String contentId, {
    String? language,
    List<String>? languages,
    String? scanGroup,
    int? page,
    int? offset,
    int? limit,
  }) async {
    return _adapter.fetchChapters(
      contentId,
      _rawConfig,
      language: language,
      languages: languages,
      scanGroup: scanGroup,
      page: page,
      offset: offset,
      limit: limit,
    );
  }

  // Build the web-facing content URL from the `contentUrl` endpoint
  // template in config (e.g. `"/g/{id}/"`). Returns empty string if
  // the template is not defined in the config.
  String buildContentUrl(String contentId) {
    final api = _rawConfig['api'] as Map<String, dynamic>?;
    final endpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? {};
    final template = endpoints['contentUrl'] as String? ?? '';
    if (template.isEmpty) return '';
    return GenericUrlBuilder(baseUrl: _baseUrl)
        .buildDetailUrl(template, contentId);
  }

  @override
  bool get participatesInGlobalSearch {
    final features = _rawConfig['features'];
    if (features is Map && features['search'] == false) {
      return false;
    }
    return true;
  }

  @override
  int get globalSearchPriority => 100;

  @override
  int get globalSearchMaxResults => 5;

  @override
  bool canHandleGlobalQuery(String query) => true;

  @override
  Future<List<AutocompleteSuggestion>> getAutocompleteSuggestions(
    String query,
  ) async => const [];

  @override
  bool get supportsAuthentication {
    final auth = _rawConfig['auth'] as Map<String, dynamic>?;
    final features = _rawConfig['features'] as Map<String, dynamic>?;
    return (auth?['enabled'] == true) || (features?['auth'] == true);
  }

  @override
  bool get supportsBookmarks {
    final features = _rawConfig['features'] as Map<String, dynamic>?;
    return features?['bookmark'] == true || features?['favorite'] == true;
  }

  @override
  bool get supportsRelated {
    final related = _rawConfig['related'] as Map<String, dynamic>?;
    if (related != null && related['enabled'] == true) return true;
    // Legacy: features.related flag (nhentai config)
    final features = _rawConfig['features'] as Map<String, dynamic>?;
    return features?['related'] == true;
  }

  @override
  bool get showsPageCountInList => true;

  // ── URL building ───────────────────────────────────────────────────────────

  @override
  String buildImageUrl({
    required String contentId,
    required String mediaId,
    required int page,
    required String extension,
    bool thumbnail = false,
  }) {
    final tmpl = _rawConfig['imageUrlTemplate'] as String?;
    if (tmpl == null) return '';
    return tmpl
        .replaceAll('{contentId}', contentId)
        .replaceAll('{mediaId}', mediaId)
        .replaceAll('{page}', page.toString())
        .replaceAll('{ext}', extension)
        .replaceAll('{type}', thumbnail ? 'thumb' : 'image');
  }

  @override
  String buildThumbnailUrl({
    required String contentId,
    required String mediaId,
  }) => buildImageUrl(
    contentId: contentId,
    mediaId: mediaId,
    page: 1,
    extension: 'jpg',
    thumbnail: true,
  );

  @override
  String? parseContentIdFromUrl(String url) {
    if (url.isEmpty) return null;

    final pattern = _rawConfig['contentIdPattern'] as String?;
    if (pattern != null && pattern.isNotEmpty) {
      final match = RegExp(pattern).firstMatch(url);
      final captured = match?.group(1);
      if (captured != null && captured.isNotEmpty) {
        return captured;
      }
    }

    final detailTemplate = _resolveDetailTemplate();
    final fromTemplate = _extractContentIdFromDetailTemplate(
      url,
      detailTemplate,
    );
    if (fromTemplate != null &&
        fromTemplate.isNotEmpty &&
        _matchesDeclaredPattern(fromTemplate)) {
      return fromTemplate;
    }

    final parsed = Uri.tryParse(url);
    if (parsed == null) return null;

    final segments = parsed.pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return null;
    final last = segments.last;
    return _matchesDeclaredPattern(last) ? last : null;
  }

  /// Whether [candidate] satisfies the declared `contentIdPattern`
  /// (same match as [isValidContentId]). Pattern-less configs stay
  /// lenient; patterned configs never fall back to a bare/slug-only id.
  bool _matchesDeclaredPattern(String candidate) {
    final pattern = _rawConfig['contentIdPattern'] as String?;
    if (pattern == null || pattern.isEmpty) return true;
    return RegExp(pattern).hasMatch(candidate);
  }

  @override
  bool isValidContentId(String contentId) {
    final pattern = _rawConfig['contentIdPattern'] as String?;
    if (pattern == null) return true;
    return RegExp(pattern).hasMatch(contentId);
  }

  String? _resolveDetailTemplate() {
    final scraper = _rawConfig['scraper'] as Map<String, dynamic>?;
    final scraperPatterns = scraper?['urlPatterns'];
    if (scraperPatterns is Map) {
      final detail = scraperPatterns['detail'];
      if (detail is String && detail.isNotEmpty) {
        return detail;
      }
      if (detail is Map) {
        final url = detail['url']?.toString();
        if (url != null && url.isNotEmpty) {
          return url;
        }
      }
    }

    final api = _rawConfig['api'] as Map<String, dynamic>?;
    final endpoints = api?['endpoints'];
    if (endpoints is Map) {
      final detail = endpoints['detail'];
      if (detail is String && detail.isNotEmpty) {
        return detail;
      }
      if (detail is Map) {
        final url = detail['url']?.toString();
        if (url != null && url.isNotEmpty) {
          return url;
        }
      }
    }

    return null;
  }

  String? _extractContentIdFromDetailTemplate(
    String url,
    String? detailTemplate,
  ) {
    if (detailTemplate == null ||
        detailTemplate.isEmpty ||
        !detailTemplate.contains('{id}')) {
      return null;
    }

    // Component-wise matching: split the template at the first '?'
    // and match path and query against the parsed URI components
    // separately, so query text never leaks into path captures and
    // fixed query literals (`/manga/{id}?includes[]=...`) still match.
    // Path `{id}` captures across `/` (composite AniPorn ids):
    // non-greedy `(.+?)` when a literal follows `{id}`, greedy `(.+)`
    // otherwise; a trailing path `/` becomes optional. Query `{id}`
    // captures `[^&#]+`, with a terminal-id allowance for extra
    // params the template does not model.
    final queryIndex = detailTemplate.indexOf('?');
    final pathTemplate = queryIndex >= 0
        ? detailTemplate.substring(0, queryIndex)
        : detailTemplate;
    final queryTemplate = queryIndex >= 0
        ? detailTemplate.substring(queryIndex + 1)
        : null;
    final parsed = Uri.tryParse(url);
    if (parsed == null) return null;

    RegExpMatch? matchComponent(
      String template,
      String candidate, {
      required bool isQuery,
    }) {
      final parts = template.split('{id}');
      final hasFollowingLiteral = parts.last.isNotEmpty || parts.length > 2;
      final capture = isQuery
          ? '([^&#]+)'
          : hasFollowingLiteral
          ? '(.+?)'
          : '(.+)';
      var body = parts.map(RegExp.escape).join(capture);
      if (!isQuery && template.endsWith('/') && body.endsWith('/')) {
        body = '${body.substring(0, body.length - 1)}/?';
      }
      final tail = (isQuery && parts.last.isEmpty) ? '(?:&.*)?' : '';
      return RegExp('^$body$tail\$').firstMatch(candidate);
    }

    final isAbsoluteTemplate =
        pathTemplate.startsWith('http://') ||
        pathTemplate.startsWith('https://');
    final pathCandidate = isAbsoluteTemplate
        ? '${parsed.scheme}://${parsed.authority}${parsed.path}'
        : parsed.path;
    final pathMatch = matchComponent(
      pathTemplate,
      pathCandidate,
      isQuery: false,
    );
    if (pathMatch == null) return null;

    RegExpMatch? queryMatch;
    if (queryTemplate != null) {
      queryMatch = matchComponent(queryTemplate, parsed.query, isQuery: true);
      if (queryMatch == null) return null;
    }

    final captured = pathTemplate.contains('{id}')
        ? pathMatch.group(1)
        : queryMatch?.group(1);
    return (captured != null && captured.isNotEmpty) ? captured : null;
  }

  String? _extractContentIdFromHtml(String html) {
    final patterns = <RegExp>[
      RegExp(
        r'''<link[^>]+rel=["']canonical["'][^>]+href=["']([^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''<meta[^>]+property=["']og:url["'][^>]+content=["']([^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:url["']''',
        caseSensitive: false,
      ),
      RegExp(r'''href=["']([^"']*/manhwa/[^"']+)["']''', caseSensitive: false),
      RegExp(r'''href=["']([^"']*/hentai/[^"']+)["']''', caseSensitive: false),
    ];

    for (final pattern in patterns) {
      for (final match in pattern.allMatches(html)) {
        final candidate = match.group(1);
        if (candidate == null || candidate.isEmpty) continue;
        final contentId = parseContentIdFromUrl(candidate);
        if (contentId != null && contentId.isNotEmpty) {
          return contentId;
        }
      }
    }

    return null;
  }

  // ── Download headers ───────────────────────────────────────────────────────

  @override
  bool get omitImageReferer => _id == 'comix';

  @override
  Map<String, String> getImageDownloadHeaders({
    required String imageUrl,
    Map<String, String>? cookies,
  }) {
    final headers = Map<String, String>.from(_defaultHeaders);
    headers['Referer'] = refererHeader;

    // 🔥 HOTFIX: mangaforfree images are CF-protected and need full browser headers + bypass cookie/UA
    if (_id == 'mangaforfree') {
      headers['Accept'] =
          'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8';
      headers['Accept-Language'] = 'en-US,en;q=0.9';
      headers['Sec-Fetch-Dest'] = 'image';
      headers['Sec-Fetch-Mode'] = 'no-cors';
      headers['Sec-Fetch-Site'] = 'same-origin';
      // Referer already set above
    }

    // 🔥 HOTFIX: HentaiNexus throttles requests with minimal headers
    // Add full browser headers to bypass server-side rate limiting
    if (_id == 'hentainexus') {
      headers['Accept'] =
          'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8';
      headers['Accept-Encoding'] = 'gzip, deflate, br';
      headers['Accept-Language'] = 'en-US,en;q=0.9';
      headers['DNT'] = '1';
      headers['Sec-Fetch-Dest'] = 'image';
      headers['Sec-Fetch-Mode'] = 'no-cors';
      headers['Sec-Fetch-Site'] = 'cross-site';
      // Already have Referer, don't override

      // Enhance User-Agent to look more like Chrome
      if (!headers.containsKey('User-Agent') ||
          headers['User-Agent']?.isEmpty == true) {
        headers['User-Agent'] = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36';
      }
    }

    // Image CDN needs cross-site Sec-Fetch hints — config-driven via
    // `network.imageHeaders` (HentaiRead/ManhwaRead).
    final imageHeaders = _networkStringMap(_rawConfig, 'imageHeaders');
    if (imageHeaders != null && imageHeaders.isNotEmpty) {
      for (final entry in imageHeaders.entries) {
        headers[entry.key] = entry.value.toString();
      }
    }

    if (_id == 'comix') {
      // Comix image CDNs (`rxn.*`) reject requests containing a Referer
      // header with HTTP 403 (live-proven). Remove Referer and cross-host
      // Origin to match ComixImageHeaderInterceptor behavior used by
      // reader/download clients. NOTE: mangafire is deliberately NOT listed
      // here — its CDN (`mfcdn1.xyz`) REQUIRES a mangafire.to Referer.
      headers.remove('Referer');
      headers.remove('Origin');
      headers.remove('referer');
      headers.remove('origin');
    }

    if (_id == 'schale-network' || _id == 'hdoujin') {
      // CDN (erocdn.net) needs the source's main domain, not the API URL.
      // refererHeader above used _baseUrl (API), so restore from config.
      final origin = _defaultHeaders['Origin'];
      final referer = _defaultHeaders['Referer'];
      if (origin != null) headers['Origin'] = origin;
      if (referer != null) headers['Referer'] = referer;
      //  fallback omitted intentionally — if config lacks these headers
      // the CDN request would fail, which is safer than silently sending wrong domain.
    }

    if (cookies != null && cookies.isNotEmpty) {
      headers['Cookie'] = cookies.entries
          .map((e) => '${e.key}=${e.value}')
          .join('; ');
    }

    // Cloudflare bypass cookie for generic bypass sources (mangaforfree, beauty, etc.)
    final imageHost = Uri.tryParse(imageUrl)?.host ?? '';
    String? resolvedBypassCookie;
    if (_bypassCookieProvider != null) {
      final bypassCookie = _bypassCookieProvider.call(imageUrl);
      resolvedBypassCookie = bypassCookie;
      if (bypassCookie != null && bypassCookie.isNotEmpty) {
        final existing = headers['Cookie'];
        if (existing == null || existing.isEmpty) {
          headers['Cookie'] = bypassCookie;
        } else if (!existing.contains(bypassCookie.split('=').first)) {
          headers['Cookie'] = '$existing; $bypassCookie';
        }
        _logger.d('$_id: added bypass Cookie header for host=$imageHost');
      }
    }
    // Bypass UA must WIN over any config/default UA — cf_clearance is
    // UA-bound (clearance + mismatched UA = 403, live-proven on
    // mangaforfree). Only a caller-supplied exact WebView UA could override,
    // and none exists on the image path.
    String? resolvedBypassUa;
    if (_bypassUaProvider != null) {
      final bypassUa = _bypassUaProvider.call(imageUrl);
      resolvedBypassUa = bypassUa;
      if (bypassUa != null && bypassUa.isNotEmpty) {
        headers['User-Agent'] = bypassUa;
        _logger.d('$_id: using bypass User-Agent for host=$imageHost');
      }
    }
    // Sanitized miss diagnostic: a bypass-wired source resolving image
    // headers WITHOUT the clearance cookie is the Mitaku broken-cover
    // signature (seed never populated / HTML never challenged). Warn
    // once per host per source instance; host + booleans only.
    // Bounded without cycling: at capacity, stop warning (never
    // clear-and-rewarn in a loop).
    if (_bypassCookieProvider != null &&
        (resolvedBypassCookie == null || resolvedBypassCookie.isEmpty) &&
        !headers.containsKey('Cookie') &&
        imageHost.isNotEmpty &&
        !_bypassMissLoggedHosts.contains(imageHost) &&
        _bypassMissLoggedHosts.length < 32) {
      _bypassMissLoggedHosts.add(imageHost);
      _logger.w(
        '$_id: image bypass cookie miss host=$imageHost '
        'hasBypassUa=${resolvedBypassUa != null && resolvedBypassUa.isNotEmpty} '
        'headerKeys=${headers.keys.join(',')}',
      );
    }

    if (_id == 'hitomi') {
      _logger.i(
        'hitomi download headers: imageUrl=$imageUrl, referer=${headers['Referer']}, headerKeys=${headers.keys.join(", ")}',
      );
    }
    return headers;
  }

  // ── Private helpers ────────────────────────────────────────────────────────

  static String _resolveDisplayName(Map<String, dynamic> config) {
    final ui = config['ui'] as Map<String, dynamic>?;
    return (ui?['displayName'] as String?) ??
        (config['source'] as String? ?? 'Unknown Source');
  }

  static Map<String, String> _resolveHeaders(Map<String, dynamic> config) {
    return _networkStringMap(config, 'headers') ?? const {};
  }

  /// Malformed-shape-safe `network[key]` read: non-Map network blocks
  /// degrade to null instead of throwing during source creation.
  static Object? _networkValue(Map<String, dynamic> config, String key) {
    final network = config['network'];
    return network is Map ? network[key] : null;
  }

  /// String-keyed `network[key]` sub-map copy, or null when absent or
  /// malformed. Never throws on non-String keys/values.
  static Map<String, String>? _networkStringMap(
    Map<String, dynamic> config,
    String key,
  ) {
    final raw = _networkValue(config, key);
    if (raw is! Map) return null;
    return <String, String>{
      for (final entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value.toString(),
    };
  }

  static int? _resolveBrandColor(Map<String, dynamic> config) {
    final ui = config['ui'] as Map<String, dynamic>?;
    final colorStr = ui?['brandColor'] as String?;
    if (colorStr == null) return null;
    final hex = colorStr.replaceFirst('#', '');
    return int.tryParse('FF$hex', radix: 16);
  }

  static GenericAdapter _buildAdapter(
    Map<String, dynamic> rawConfig,
    Dio dio,
    Logger logger,
    HeadersGenerator? headersGenerator,
    DelayApplier? delayApplier,
    RateLimiter? rateLimiter,
    VideoStreamSniffer? videoStreamSniffer,
    WebViewDomPageExtractor? webViewDomPageExtractor,
  ) {
    final sourceId = rawConfig['source'] as String? ?? 'unknown';
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final baseUrl =
        (api?['url'] ?? api?['apiBase'] ?? rawConfig['baseUrl'] ?? '')
            as String;
    logger.d('[$sourceId] Adapter baseUrl: "$baseUrl"');

    final urlBuilder = GenericUrlBuilder(baseUrl: baseUrl);

    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    final scraperPatterns =
        (scraper?['urlPatterns'] as Map<String, dynamic>?) ?? const {};
    final useRestPrimary =
        api != null &&
        api['enabled'] == true &&
        !scraperPatterns.containsKey('home');

    if (!useRestPrimary && rawConfig.containsKey('scraper')) {
      // HTML scraping path — uses CSS selectors from config's `scraper` block.
      logger.d(
        '[$sourceId] Using GenericScraperAdapter (scraper block detected)',
      );
      final htmlParser = GenericHtmlParser(logger: logger);
      return GenericScraperAdapter(
        dio: dio,
        urlBuilder: urlBuilder,
        parser: htmlParser,
        logger: logger,
        sourceId: sourceId,
        delayApplier: delayApplier,
        rateLimiter: rateLimiter,
        videoStreamSniffer: videoStreamSniffer,
        webViewDomPageExtractor: webViewDomPageExtractor,
      );
    } else {
      // REST / JSON API path — uses JSONPath selectors from config's `api` block.
      logger.d('[$sourceId] Using GenericRestAdapter (api block detected)');
      final jsonParser = GenericJsonParser(logger: logger);
      return GenericRestAdapter(
        dio: dio,
        urlBuilder: urlBuilder,
        parser: jsonParser,
        logger: logger,
        sourceId: sourceId,
        headersGenerator: headersGenerator,
        delayApplier: delayApplier,
        rateLimiter: rateLimiter,
      );
    }
  }

  static GenericAdapter _buildDetailAdapter(
    Map<String, dynamic> rawConfig,
    Dio dio,
    Logger logger,
    GenericAdapter primaryAdapter,
    DelayApplier? delayApplier,
    RateLimiter? rateLimiter,
    VideoStreamSniffer? videoStreamSniffer,
    WebViewDomPageExtractor? webViewDomPageExtractor,
  ) {
    if (primaryAdapter is! GenericRestAdapter) return primaryAdapter;
    final api = rawConfig['api'] as Map<String, dynamic>?;
    final endpoints = (api?['endpoints'] as Map<String, dynamic>?) ?? const {};
    final apiDetail = (endpoints['detail'] ?? '').toString().trim();
    final scraper = rawConfig['scraper'] as Map<String, dynamic>?;
    final scraperPatterns =
        (scraper?['urlPatterns'] as Map<String, dynamic>?) ?? const {};
    final scraperDetail = (scraperPatterns['detail'] ?? '').toString().trim();
    if (apiDetail.isEmpty && scraperDetail.isNotEmpty) {
      final sourceId = rawConfig['source'] as String? ?? 'unknown';
      final baseUrl = (rawConfig['baseUrl'] as String? ?? '');
      return GenericScraperAdapter(
        dio: dio,
        urlBuilder: GenericUrlBuilder(baseUrl: baseUrl),
        parser: GenericHtmlParser(logger: logger),
        logger: logger,
        sourceId: sourceId,
        delayApplier: delayApplier,
        rateLimiter: rateLimiter,
        videoStreamSniffer: videoStreamSniffer,
        webViewDomPageExtractor: webViewDomPageExtractor,
      );
    }
    return primaryAdapter;
  }

  Future<T> _executeRequest<T>(Future<T> Function() request) {
    return executeWithRateLimitRetry<T>(() {
      if (_rateLimiter == null) {
        return request();
      }
      return _rateLimiter.execute(request);
    }, logger: _logger);
  }

  SortOption _timeframeToSort(PopularTimeframe timeframe) {
    switch (timeframe) {
      case PopularTimeframe.today:
        return SortOption.popularToday;
      case PopularTimeframe.week:
        return SortOption.popularWeek;
      case PopularTimeframe.allTime:
        return SortOption.popular;
    }
  }
}
