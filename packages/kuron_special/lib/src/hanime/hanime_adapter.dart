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
import 'hanime_playback_extractor.dart';

class HanimeAdapter implements GenericAdapter {
  static const String sourceId = 'hanime';
  static const String pageBaseUrl = 'https://hanime.tv';
  static const String videoReferer = 'https://hanime.tv/';

  static String episodeUrl(String slug) => '$pageBaseUrl/videos/hentai/$slug';

  /// Brand tag type the UI sends for studio filtering (see `queryCatalog`
  /// contract in `hanime_catalog.dart`).
  static const String brandFilterType = 'brand';

  @override
  Duration get detailTimeout => const Duration(seconds: 30);

  final HanimeCatalogCache catalog;
  final Logger _logger;
  final HanimePlaybackExtractor? playbackExtractor;

  HanimeAdapter({
    required Dio dio,
    required Logger logger,
    HanimePlaybackExtractor? playbackExtractor,
  }) : this.withCatalog(
         catalog: HanimeCatalogCache(dio: dio, logger: logger),
         logger: logger,
         playbackExtractor: playbackExtractor,
       );

  HanimeAdapter.withCatalog({
    required this.catalog,
    required this._logger,
    this.playbackExtractor,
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
      } else if (lower.startsWith('brand:') || lower.startsWith('group:')) {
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
    final content = _toContent(record);
    return AdapterDetailResult(content: content, imageUrls: const []);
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
    final name = (record['name'] as String).trim();
    return [
      Chapter(
        id: slug,
        title: name.isEmpty ? slug : name,
        url: episodeUrl(slug),
      ),
    ];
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

  static List<String> _tagNames(List<FilterItem> tags) => [
    for (final tag in tags)
      if (tag.type.toLowerCase() != brandFilterType) tag.name,
  ];

  static List<String> _brandNames(List<FilterItem> tags) => [
    for (final tag in tags)
      if (tag.type.toLowerCase() == brandFilterType) tag.name,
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
      tags: [
        for (var i = 0; i < tags.length; i++)
          Tag(id: i, name: tags[i], type: TagType.tag, count: 0),
      ],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: [if (brand.isNotEmpty) brand],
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
