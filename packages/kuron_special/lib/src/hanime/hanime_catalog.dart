// Hanime.tv discovery catalog — bounded in-memory snapshot of search_hvs.
//
// The guest catalog endpoint returns the whole index (~3.5k records, ~1 MB
// gzipped, `max-age=3600`, weak ETag). This cache keeps one decoded snapshot
// in memory, revalidates with `If-None-Match` after the TTL lapses, and runs
// JSON decode plus filter/sort/slice inside `Isolate.run` so the UI isolate
// never parses the multi-megabyte payload.
library;

import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';

/// Paginated slice produced by [HanimeCatalogCache.queryCatalog].
class HanimeCatalogPage {
  const HanimeCatalogPage({
    required this.items,
    required this.page,
    required this.totalPages,
    required this.totalItems,
  });

  /// Normalized record maps for this page (see [_normalizeRecord]).
  final List<Map<String, Object?>> items;
  final int page;
  final int totalPages;
  final int totalItems;

  bool get hasNextPage => page < totalPages;
}

/// In-memory snapshot of `GET .../api/v11/search_hvs` with TTL + ETag
/// (`If-None-Match` / 304) revalidation.
class HanimeCatalogCache {
  static const String catalogUrl =
      'https://guest.freeanimehentai.net/api/v11/search_hvs';

  /// Server-advertised freshness (`max-age=3600`).
  static const Duration defaultTtl = Duration(seconds: 3600);

  /// One-based page size used by the site's own search worker.
  static const int pageSize = 24;

  final Dio _dio;
  final Logger _logger;
  final Duration _ttl;

  List<Map<String, Object?>>? _entries;
  String? _etag;
  DateTime? _fetchedAt;
  Future<List<Map<String, Object?>>>? _inflight;

  HanimeCatalogCache({required this._dio, required this._logger, Duration? ttl})
    : _ttl = ttl ?? defaultTtl;

  /// Decoded catalog records, fetching + decoding off the UI isolate when
  /// the snapshot is missing or stale. Concurrent callers share one fetch.
  Future<List<Map<String, Object?>>> entries({CancelToken? cancelToken}) async {
    final now = DateTime.now();
    final cached = _entries;
    if (cached != null &&
        _fetchedAt != null &&
        now.difference(_fetchedAt!) < _ttl) {
      return cached;
    }
    final inflight = _inflight;
    if (inflight != null) {
      return inflight;
    }
    final future = _refresh(cancelToken: cancelToken);
    _inflight = future;
    try {
      return await future;
    } finally {
      _inflight = null;
    }
  }

  /// Filter/sort/slice the snapshot inside an isolate; returns one page.
  ///
  /// Contract (mirrors the site's search worker): [query] matches case
  /// insensitively against name + search_titles + description (every term must
  /// appear); [includeBrands]/[excludeBrands] compare against the record
  /// brand; [includeTags] must ALL be present, [excludeTags] must ALL be
  /// absent; [sort] is a [SortOption] apiValue (`recent` = newest first,
  /// `popular*`/`rating` = favorites first, anything else keeps catalog
  /// order); [page] is one-based.
  Future<HanimeCatalogPage> queryCatalog({
    String query = '',
    List<String> includeTags = const [],
    List<String> excludeTags = const [],
    List<String> includeBrands = const [],
    List<String> excludeBrands = const [],
    String sort = 'recent',
    int page = 1,
    CancelToken? cancelToken,
  }) async {
    final all = await entries(cancelToken: cancelToken);
    final message = <String, Object?>{
      'entries': all,
      'query': query,
      'includeTags': includeTags,
      'excludeTags': excludeTags,
      'includeBrands': includeBrands,
      'excludeBrands': excludeBrands,
      'sort': sort,
      'page': page,
    };
    final result = await Isolate.run(() => _queryCatalog(message));
    final items = (result['items'] as List).cast<Map<String, Object?>>();
    return HanimeCatalogPage(
      items: items,
      page: result['page'] as int,
      totalPages: result['totalPages'] as int,
      totalItems: result['totalItems'] as int,
    );
  }

  /// Drops the freshness timestamp while keeping records + ETag, so the next
  /// access revalidates with `If-None-Match` instead of a cold fetch.
  void invalidate() {
    _fetchedAt = null;
  }

  Future<List<Map<String, Object?>>> _refresh({
    CancelToken? cancelToken,
  }) async {
    final now = DateTime.now();
    try {
      final response = await _dio.get<String>(
        catalogUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 400,
          headers: {if (_etag != null) 'If-None-Match': _etag},
        ),
      );
      if (response.statusCode == 304 && _entries != null) {
        _logger.d('hanime: catalog revalidated (304), keeping snapshot');
        _fetchedAt = now;
        return _entries!;
      }
      final body = response.data ?? '';
      final decoded = await Isolate.run(() => _decodeCatalog(body));
      _entries = decoded;
      _etag = response.headers.value('etag');
      _fetchedAt = now;
      _logger.d('hanime: catalog refreshed (${decoded.length} records)');
      return decoded;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      // Offline reopen: serve the stale snapshot rather than failing.
      if (_entries != null) {
        _logger.w('hanime: catalog refresh failed, serving stale snapshot');
        return _entries!;
      }
      rethrow;
    }
  }
}

/// Parses the search_hvs envelope; runs inside `Isolate.run`.
///
/// The envelope is `{data: [...], ads: {...}}` — ad slots are dropped by
/// reading only `data`, and records without a slug are skipped.
List<Map<String, Object?>> _decodeCatalog(String body) {
  final decoded = jsonDecode(body);
  final data = decoded is Map<String, dynamic> ? decoded['data'] : null;
  if (data is! List) return const [];
  final records = <Map<String, Object?>>[];
  for (final entry in data) {
    if (entry is! Map) continue;
    final record = _normalizeRecord(entry);
    if ((record['slug'] as String).isEmpty) continue;
    records.add(record);
  }
  return records;
}

/// Trims a raw record to plain-data fields (isolate-safe, smaller snapshot).
Map<String, Object?> _normalizeRecord(Map entry) {
  final tags = <String>[];
  final rawTags = entry['tags'];
  if (rawTags is List) {
    for (final tag in rawTags) {
      final name = tag?.toString().trim() ?? '';
      if (name.isNotEmpty) tags.add(name);
    }
  }
  return <String, Object?>{
    'id': (entry['id'] as num?)?.toInt() ?? 0,
    'slug': (entry['slug'] ?? '').toString(),
    'name': (entry['name'] ?? '').toString(),
    'search_titles': (entry['search_titles'] ?? '').toString(),
    'description': (entry['description'] ?? '').toString(),
    'cover_url': (entry['cover_url'] ?? '').toString(),
    'poster_url': (entry['poster_url'] ?? '').toString(),
    'brand': (entry['brand'] ?? '').toString(),
    'tags': tags,
    'created': _createdSeconds(entry),
    'favorites': _firstNum(entry, const [
      'favorites',
      'likes',
      'views',
      'total_views',
    ]),
  };
}

/// Release/upload epoch seconds for a raw record.
///
/// Live records carry `released_at_unix` + `created_at_unix` (seconds)
/// alongside ISO `released_at`/`created_at` strings — the previous
/// numeric-only read of the ISO fields always yielded 0. Unix fields
/// win; ISO strings are parsed next; numeric legacy fields (`created_at`
/// as an int in fixtures, `created`) remain accepted.
int _createdSeconds(Map entry) {
  for (final key in const ['released_at_unix', 'created_at_unix']) {
    final seconds = _epochSeconds(entry[key]);
    if (seconds != null) return seconds;
  }
  for (final key in const ['released_at', 'created_at', 'updated_at']) {
    final seconds = _epochSeconds(entry[key]);
    if (seconds != null) return seconds;
  }
  return _firstNum(entry, const ['created']);
}

int? _epochSeconds(Object? value) {
  if (value is num) {
    final seconds = value.toInt();
    return seconds > 0 ? seconds : null;
  }
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final numeric = int.tryParse(trimmed);
    if (numeric != null) return numeric > 0 ? numeric : null;
    final parsed = DateTime.tryParse(trimmed);
    if (parsed == null) return null;
    final seconds = parsed.toUtc().millisecondsSinceEpoch ~/ 1000;
    return seconds > 0 ? seconds : null;
  }
  return null;
}

int _firstNum(Map entry, List<String> keys) {
  for (final key in keys) {
    final value = entry[key];
    if (value is num) return value.toInt();
    if (value is String) {
      final parsed = int.tryParse(value);
      if (parsed != null) return parsed;
    }
  }
  return 0;
}

/// Filters, sorts and slices one catalog snapshot; runs inside `Isolate.run`.
/// Input and output are plain data (lists/maps/strings) so the message
/// crosses the isolate boundary.
Map<String, Object?> _queryCatalog(Map<String, Object?> message) {
  final entries = (message['entries'] as List).cast<Map<String, Object?>>();
  final terms = (message['query'] as String)
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((term) => term.isNotEmpty)
      .toList(growable: false);
  final includeTags = (message['includeTags'] as List)
      .map((e) => e.toString().toLowerCase())
      .toSet();
  final excludeTags = (message['excludeTags'] as List)
      .map((e) => e.toString().toLowerCase())
      .toSet();
  final includeBrands = (message['includeBrands'] as List)
      .map((e) => e.toString().toLowerCase())
      .toSet();
  final excludeBrands = (message['excludeBrands'] as List)
      .map((e) => e.toString().toLowerCase())
      .toSet();
  final sort = (message['sort'] as String).toLowerCase();
  final requestedPage = message['page'] as int;

  final matched = <Map<String, Object?>>[];
  for (final record in entries) {
    if (terms.isNotEmpty) {
      final haystack =
          '${record['name']}\n${record['search_titles']}\n${record['description']}'
              .toLowerCase();
      var hit = true;
      for (final term in terms) {
        if (!haystack.contains(term)) {
          hit = false;
          break;
        }
      }
      if (!hit) continue;
    }
    final brand = (record['brand'] as String).toLowerCase();
    if (includeBrands.isNotEmpty && !includeBrands.contains(brand)) continue;
    if (excludeBrands.isNotEmpty && excludeBrands.contains(brand)) continue;
    if (includeTags.isNotEmpty || excludeTags.isNotEmpty) {
      final recordTags = (record['tags'] as List)
          .map((e) => e.toString().toLowerCase())
          .toSet();
      if (!recordTags.containsAll(includeTags)) continue;
      if (recordTags.intersection(excludeTags).isNotEmpty) continue;
    }
    matched.add(record);
  }

  if (sort == 'recent') {
    matched.sort(_byNewest);
  } else if (sort.startsWith('popular') || sort == 'rating') {
    matched.sort(_byPopular);
  }

  final totalItems = matched.length;
  final totalPages = (totalItems / HanimeCatalogCache.pageSize).ceil();
  final page = requestedPage < 1 ? 1 : requestedPage;
  final start = (page - 1) * HanimeCatalogCache.pageSize;
  final items = start >= totalItems
      ? const <Map<String, Object?>>[]
      : matched
            .skip(start)
            .take(HanimeCatalogCache.pageSize)
            .toList(growable: false);
  return <String, Object?>{
    'items': items,
    'page': page,
    'totalPages': totalPages,
    'totalItems': totalItems,
  };
}

int _byNewest(Map<String, Object?> a, Map<String, Object?> b) {
  final created = (b['created'] as int).compareTo(a['created'] as int);
  if (created != 0) return created;
  return (b['id'] as int).compareTo(a['id'] as int);
}

int _byPopular(Map<String, Object?> a, Map<String, Object?> b) {
  final favorites = (b['favorites'] as int).compareTo(a['favorites'] as int);
  if (favorites != 0) return favorites;
  return (b['id'] as int).compareTo(a['id'] as int);
}
