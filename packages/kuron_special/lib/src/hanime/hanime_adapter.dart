// Hanime.tv discovery adapter — pure-Dart JSON over the guest search_hvs
// catalog, paired with canonical page playback.
//
// Discovery never touches hanime.tv HTML: browse/search/filter run against
// the cached catalog snapshot. Playback stays on the canonical episode page
// (`https://hanime.tv/videos/hentai/<slug>`, referer `https://hanime.tv/`)
// so the site's own WASM handshake + AES-128 HLS player run in-origin inside
// `VideoPlayerActivity`. `ChapterData.videoUrls` therefore carries a page
// URL here, not a direct stream — the reader/player path already supports
// that (see `openChapterStream`).
library;

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';

import 'hanime_catalog.dart';
import 'hanime_duration.dart';
import 'hanime_playback_extractor.dart';

class HanimeAdapter implements GenericAdapter {
  static const String sourceId = 'hanime';
  static const String pageBaseUrl = 'https://hanime.tv';
  static const String videoReferer = 'https://hanime.tv/';

  static String episodeUrl(String slug) => '$pageBaseUrl/videos/hentai/$slug';

  /// Brand tag type the UI sends for studio filtering (see `queryCatalog`
  /// contract in `hanime_catalog.dart`).
  static const String brandFilterType = 'brand';

  /// Studio pill tag type rendered by `VideoDetailView`.
  static const String studioTagType = 'studio';

  @override
  Duration get detailTimeout => const Duration(seconds: 30);

  final HanimeCatalogCache catalog;
  final Logger _logger;
  final HanimePlaybackExtractor? playbackExtractor;
  final HanimeDurationCache? _durationCache;

  HanimeAdapter({
    required Dio dio,
    required Logger logger,
    HanimePlaybackExtractor? playbackExtractor,
    HanimeDurationCache? durationCache,
  }) : this.withCatalog(
         catalog: HanimeCatalogCache(dio: dio, logger: logger),
         logger: logger,
         playbackExtractor: playbackExtractor,
         durationCache:
             durationCache ?? HanimeDurationCache(dio: dio, logger: logger),
       );

  HanimeAdapter.withCatalog({
    required this.catalog,
    required this._logger,
    this.playbackExtractor,
    this._durationCache,
  });

  @override
  Future<AdapterSearchResult> search(
    SearchFilter filter,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    var effectiveQuery = filter.query;
    var effectiveSort = filter.sort.apiValue;
    final includeTags = _tagNames(filter.includeTags);
    final excludeTags = _tagNames(filter.excludeTags);
    final includeBrands = _brandNames(filter.includeTags);
    final excludeBrands = _brandNames(filter.excludeTags);

    final trimmed = effectiveQuery.trim();
    if (trimmed.startsWith('raw:')) {
      final params = Uri.splitQueryString(trimmed.substring(4));
      effectiveQuery = params['q'] ?? '';
      final rawSort = params['sort']?.trim() ?? '';
      if (rawSort.isNotEmpty) {
        effectiveSort = rawSort;
      }
    } else if (trimmed.isNotEmpty) {
      final lower = trimmed.toLowerCase();
      if (lower.startsWith('tag:') || lower.startsWith('genre:')) {
        final value = trimmed.substring(trimmed.indexOf(':') + 1).trim();
        if (value.isNotEmpty) {
          includeTags.add(value);
          effectiveQuery = '';
        }
      } else if (lower.startsWith('brand:') ||
          lower.startsWith('group:') ||
          lower.startsWith('studio:')) {
        final value = trimmed.substring(trimmed.indexOf(':') + 1).trim();
        if (value.isNotEmpty) {
          includeBrands.add(value);
          effectiveQuery = '';
        }
      } else if (includeTags.any((t) => t.toLowerCase() == lower) ||
          includeBrands.any((b) => b.toLowerCase() == lower)) {
        effectiveQuery = '';
      }
    }

    final pageResult = await catalog.queryCatalog(
      query: effectiveQuery,
      includeTags: includeTags,
      excludeTags: excludeTags,
      includeBrands: includeBrands,
      excludeBrands: excludeBrands,
      sort: effectiveSort,
      page: filter.page,
      cancelToken: cancelToken,
    );
    final items = pageResult.items.map(_toContent).toList(growable: false);
    _logger.d(
      'hanime: search page=${pageResult.page} '
      'items=${items.length} total=${pageResult.totalItems}',
    );
    return AdapterSearchResult(
      items: items,
      hasNextPage: pageResult.hasNextPage,
      totalPages: pageResult.totalPages,
      totalItems: pageResult.totalItems,
    );
  }

  @override
  Future<AdapterDetailResult> fetchDetail(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final slug = _normalizeSlug(contentId);
    final records = await catalog.entries(cancelToken: cancelToken);
    final record = _findBySlug(records, slug);
    if (record == null) {
      _logger.w('hanime: detail miss for "$contentId"');
      throw FormatException('Unknown hanime slug: $contentId');
    }
    var content = _toContent(record);
    content = await _withDuration(content, slug, cancelToken: cancelToken);
    return AdapterDetailResult(content: content, imageUrls: const []);
  }

  /// Best-effort duration enrichment: a failed/timed-out/blocked page
  /// fetch returns the catalog content unchanged (duration null).
  Future<Content> _withDuration(
    Content content,
    String slug, {
    CancelToken? cancelToken,
  }) async {
    final cache = _durationCache;
    if (cache == null) return content;
    final int? seconds;
    try {
      seconds = await cache.durationSeconds(slug, cancelToken: cancelToken);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return content;
    }
    if (seconds == null) return content;
    final formatted = formatContentDuration(seconds);
    if (formatted == null) return content;
    return content.copyWith(duration: formatted);
  }

  @override
  Future<List<Chapter>> fetchChapters(
    String contentId,
    Map<String, dynamic> rawConfig, {
    String? language,
    List<String>? languages,
    String? scanGroup,
    int? page,
    int? offset,
    int? limit,
    CancelToken? cancelToken,
  }) async {
    final slug = _normalizeSlug(contentId);
    final records = await catalog.entries(cancelToken: cancelToken);
    final record = _findBySlug(records, slug);
    if (record == null) return const [];
    return _franchiseChapters(records, record)
        .map((entry) {
          final entrySlug = entry['slug'] as String;
          final name = (entry['name'] as String).trim();
          return Chapter(
            id: entrySlug,
            title: name.isEmpty ? entrySlug : name,
            url: episodeUrl(entrySlug),
          );
        })
        .toList(growable: false);
  }

  /// Franchise siblings of [target]: same brand, same slug stem once the
  /// trailing episode number is removed, sorted by episode ascending.
  ///
  /// Brand is part of the key — live catalog data contains identical
  /// stems under different brands, which must never merge. A bare slug
  /// (no number) counts as episode 1 only when numbered siblings exist
  /// (11 live cases, all starting at `-2`). Trailing 4-digit suffixes
  /// (years, id suffixes like `-1-6439`) are not episode numbers.
  static List<Map<String, Object?>> _franchiseChapters(
    List<Map<String, Object?>> records,
    Map<String, Object?> target,
  ) {
    final targetSlug = (target['slug'] as String).toLowerCase();
    final targetBrand = (target['brand'] as String).trim().toLowerCase();
    final parsed = _episodeStem(targetSlug);
    final stem = parsed?.stem ?? targetSlug;

    final siblings = <({int episode, Map<String, Object?> record})>[];
    final seenSlugs = <String>{};
    for (final record in records) {
      final slug = (record['slug'] as String).toLowerCase();
      if (!seenSlugs.add(slug)) continue;
      if ((record['brand'] as String).trim().toLowerCase() != targetBrand) {
        continue;
      }
      final entry = _episodeStem(slug);
      if (entry != null && entry.stem == stem) {
        siblings.add((episode: entry.episode, record: record));
      } else if (entry == null && slug == stem) {
        // Bare slug: episode 1 when numbered siblings exist.
        siblings.add((episode: 1, record: record));
      }
    }
    if (siblings.length < 2) return [target];

    siblings.sort((a, b) {
      final byEpisode = a.episode.compareTo(b.episode);
      if (byEpisode != 0) return byEpisode;
      return (a.record['slug'] as String).compareTo(b.record['slug'] as String);
    });
    return [for (final sibling in siblings) sibling.record];
  }

  static final RegExp _episodeSuffix = RegExp(r'^(.+)-(\d{1,3})$');

  /// Splits `some-title-12` into stem + episode, or null when the slug
  /// has no trailing episode number (years and 4-digit id suffixes
  /// excluded by the 1–3 digit bound).
  static ({String stem, int episode})? _episodeStem(String slug) {
    final match = _episodeSuffix.firstMatch(slug);
    if (match == null) return null;
    final stem = match.group(1)!;
    if (stem.isEmpty || stem.endsWith('-')) return null;
    final episode = int.tryParse(match.group(2)!);
    if (episode == null) return null;
    return (stem: stem, episode: episode);
  }

  @override
  Future<List<Content>> fetchRelated(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final slug = _normalizeSlug(contentId);
    final records = await catalog.entries(cancelToken: cancelToken);
    final target = _findBySlug(records, slug);
    if (target == null) return const [];

    final targetSlug = (target['slug'] as String).toLowerCase();
    final targetBrand = (target['brand'] as String).trim().toLowerCase();
    final targetTags = (target['tags'] as List)
        .map((e) => e.toString().toLowerCase())
        .toSet();

    final scored =
        <({int score, int favorites, Map<String, Object?> record})>[];
    for (final record in records) {
      final candidateSlug = (record['slug'] as String).toLowerCase();
      if (candidateSlug == targetSlug) continue;

      var score = 0;
      final brand = (record['brand'] as String).trim().toLowerCase();
      if (targetBrand.isNotEmpty && brand == targetBrand) {
        score += 3;
      }
      if (targetTags.isNotEmpty) {
        for (final tag in (record['tags'] as List)) {
          if (targetTags.contains(tag.toString().toLowerCase())) {
            score += 2;
          }
        }
      }
      scored.add((
        score: score,
        favorites: record['favorites'] as int,
        record: record,
      ));
    }

    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return b.favorites.compareTo(a.favorites);
    });

    return scored
        .take(12)
        .map((entry) => _toContent(entry.record))
        .toList(growable: false);
  }

  @override
  Future<List<Comment>> fetchComments(
    String contentId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    return const [];
  }

  @override
  Future<ChapterData?> fetchChapterImages(
    String chapterId,
    Map<String, dynamic> rawConfig, {
    CancelToken? cancelToken,
  }) async {
    final slug = _normalizeSlug(chapterId);
    if (slug.isEmpty) return null;
    final pageUrl = episodeUrl(slug);

    if (playbackExtractor != null) {
      try {
        final extracted = await playbackExtractor!(
          episodeUrl: pageUrl,
          slug: slug,
          rawConfig: rawConfig,
          cancelToken: cancelToken,
        );
        if (extracted.isNotEmpty) {
          return ChapterData(
            images: const [],
            videoUrls: extracted.map((e) => e.url).toList(growable: false),
            videoSources: extracted,
            fallbackPageUrl: pageUrl,
            videoReferer: videoReferer,
          );
        }
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        _logger.w('hanime: playbackExtractor Dio error for "$slug": $e');
      } catch (e) {
        _logger.w('hanime: playbackExtractor failed for "$slug": $e');
      }
    }

    return ChapterData(
      images: const [],
      videoUrls: [pageUrl],
      fallbackPageUrl: pageUrl,
      videoReferer: videoReferer,
    );
  }

  static bool _isBrandType(String type) {
    final normalized = type.toLowerCase();
    return normalized == brandFilterType || normalized == studioTagType;
  }

  static List<String> _tagNames(List<FilterItem> tags) => [
    for (final tag in tags)
      if (!_isBrandType(tag.type)) tag.name,
  ];

  static List<String> _brandNames(List<FilterItem> tags) => [
    for (final tag in tags)
      if (_isBrandType(tag.type)) tag.name,
  ];

  /// Accepts a bare slug or a full/partial episode URL.
  static String _normalizeSlug(String id) {
    var slug = id.trim();
    const marker = '/videos/hentai/';
    final markerIndex = slug.indexOf(marker);
    if (markerIndex >= 0) {
      slug = slug.substring(markerIndex + marker.length);
    }
    final queryIndex = slug.indexOf('?');
    if (queryIndex >= 0) slug = slug.substring(0, queryIndex);
    if (slug.startsWith('/')) slug = slug.substring(1);
    if (slug.endsWith('/')) slug = slug.substring(0, slug.length - 1);
    return slug;
  }

  static Map<String, Object?>? _findBySlug(
    List<Map<String, Object?>> records,
    String slug,
  ) {
    for (final record in records) {
      if ((record['slug'] as String).toLowerCase() == slug.toLowerCase()) {
        return record;
      }
    }
    return null;
  }

  static final RegExp _tagPattern = RegExp(r'<[^>]*>');
  static final RegExp _entityPattern = RegExp(
    r'&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);',
  );
  static const Map<String, String> _namedEntities = {
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': ' ',
  };

  /// Plain-text synopsis from a catalog description: tags stripped,
  /// basic entities decoded (single pass, so `&lt;b&gt;` stays literal
  /// text), whitespace collapsed. Null/empty-safe; input and output
  /// are length-capped so a hostile record cannot grow unbounded text.
  static String? _stripHtml(String? raw) {
    if (raw == null) return null;
    final bounded = raw.length > 20000 ? raw.substring(0, 20000) : raw;
    final withoutTags = bounded.replaceAll(_tagPattern, ' ');
    final decoded = withoutTags.replaceAllMapped(_entityPattern, (match) {
      final body = match.group(1)!;
      if (body.startsWith('#')) {
        final code = body.length > 1 && (body[1] == 'x' || body[1] == 'X')
            ? int.tryParse(body.substring(2), radix: 16)
            : int.tryParse(body.substring(1));
        if (code == null || code < 0 || code > 0x10FFFF) return match.group(0)!;
        return String.fromCharCode(code);
      }
      return _namedEntities[body.toLowerCase()] ?? match.group(0)!;
    });
    final collapsed = decoded.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.isEmpty) return null;
    return collapsed.length > 4000
        ? collapsed.substring(0, 4000).trim()
        : collapsed;
  }

  static Content _toContent(Map<String, Object?> record) {
    final slug = record['slug'] as String;
    final name = (record['name'] as String).trim();
    final cover = (record['cover_url'] as String).trim();
    final poster = (record['poster_url'] as String).trim();
    final brand = (record['brand'] as String).trim();
    final tags = (record['tags'] as List)
        .map((e) => e.toString())
        .toList(growable: false);
    final created = record['created'] as int;
    return Content(
      id: slug,
      sourceId: sourceId,
      title: name.isEmpty ? slug : name,
      coverUrl: cover.isNotEmpty ? cover : poster,
      subTitle: _stripHtml(record['description'] as String?),
      tags: [
        for (var i = 0; i < tags.length; i++)
          Tag(id: i, name: tags[i], type: TagType.tag, count: 0),
        if (brand.isNotEmpty)
          Tag(id: tags.length, name: brand, type: studioTagType, count: 0),
      ],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: '',
      pageCount: 0,
      imageUrls: const [],
      uploadDate: created > 0
          ? DateTime.fromMillisecondsSinceEpoch(created * 1000, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      url: episodeUrl(slug),
      sourceUrl: episodeUrl(slug),
      favorites: record['favorites'] as int,
    );
  }
}
