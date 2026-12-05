import 'dart:convert';

import 'package:logger/logger.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:kuron_core/kuron_core.dart';

import '../../data/models/content_model.dart';

// Service for caching content detail data to improve performance
// Reduces loading times from ~3-4 seconds to target <1.5 seconds
class DetailCacheService {
  static const String _cacheKeyPrefix = 'detail_cache_';
  static const String _scopedKeyPrefix = 'detail_cache_v2:';
  static const String _metadataKey = 'detail_cache_metadata';
  static const Duration _defaultCacheDuration = Duration(
    hours: 24,
  ); // 24 hours cache
  static const int _maxCacheEntries = 50; // Limit cache size

  final Logger _logger = getIt<Logger>();

  String? _normalizeSourceId(String? sourceId) {
    final trimmed = sourceId?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  String _encodeKeyPart(String value) => Uri.encodeComponent(value);

  String _getScopedCacheKey(String sourceId, String contentId) =>
      '$_scopedKeyPrefix${_encodeKeyPart(sourceId)}:${_encodeKeyPart(contentId)}';

  String _getLegacyCacheKey(String contentId) => '$_cacheKeyPrefix$contentId';

  String _resolveMetadataCacheKey(String entry) =>
      entry.startsWith(_scopedKeyPrefix) ? entry : _getLegacyCacheKey(entry);

  // Get cached content detail by ID (and optional sourceId)
  Future<Content?> getCachedDetail(String contentId, {String? sourceId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final normalizedSourceId = _normalizeSourceId(sourceId);

      if (normalizedSourceId != null) {
        final scopedKey = _getScopedCacheKey(normalizedSourceId, contentId);
        final scopedJson = prefs.getString(scopedKey);
        if (scopedJson != null) {
          return await _readCachedEntry(
            prefs: prefs,
            cacheKey: scopedKey,
            metadataEntry: scopedKey,
            cachedJson: scopedJson,
            contentId: contentId,
            expectedSourceId: normalizedSourceId,
            requireExplicitIdentity: false,
          );
        }
      }

      final legacyKey = _getLegacyCacheKey(contentId);
      final legacyJson = prefs.getString(legacyKey);
      if (legacyJson == null) {
        return null;
      }

      return await _readCachedEntry(
        prefs: prefs,
        cacheKey: legacyKey,
        metadataEntry: contentId,
        cachedJson: legacyJson,
        contentId: contentId,
        expectedSourceId: normalizedSourceId,
        requireExplicitIdentity: true,
      );
    } catch (e) {
      _logger.w('Error retrieving cached detail for $contentId: $e');
      return null;
    }
  }

  Future<Content?> _readCachedEntry({
    required SharedPreferences prefs,
    required String cacheKey,
    required String metadataEntry,
    required String cachedJson,
    required String contentId,
    required String? expectedSourceId,
    required bool requireExplicitIdentity,
  }) async {
    final cachedData = json.decode(cachedJson) as Map<String, dynamic>;

    // Check if cache is expired
    final cachedAt = DateTime.parse(cachedData['cachedAt'] as String);
    final isExpired =
        DateTime.now().difference(cachedAt) > _defaultCacheDuration;

    if (isExpired) {
      _logger.d('Detail cache expired for content: $contentId');
      await _removeByCacheKey(
        cacheKey,
        metadataEntry: metadataEntry,
        prefs: prefs,
      );
      return null;
    }

    final rawContent = cachedData['content'];
    if (rawContent is! Map<String, dynamic>) {
      return null;
    }

    if (requireExplicitIdentity) {
      final rawSourceId =
          rawContent['source_id'] ??
          rawContent['sourceId'] ??
          cachedData['sourceId'];
      final rawContentId = rawContent['id'] ?? cachedData['contentId'];

      if (rawSourceId is! String || rawSourceId.trim().isEmpty) {
        return null;
      }
      if (rawContentId == null || rawContentId.toString() != contentId) {
        return null;
      }
      if (expectedSourceId != null && rawSourceId.trim() != expectedSourceId) {
        return null;
      }
    }

    // Parse content from cache using ContentModel
    final tags = _parseTagsFromCache(
      rawContent['tags'] as List<dynamic>? ?? [],
    );
    final contentModel = ContentModel.fromMap(rawContent, tags);

    _logger.d('Retrieved cached detail for content: $contentId');
    return contentModel.toEntity();
  }

  // Cache content detail
  Future<void> cacheDetail(Content content) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final normalizedSourceId = _normalizeSourceId(content.sourceId);
      final cacheKey = normalizedSourceId != null
          ? _getScopedCacheKey(normalizedSourceId, content.id)
          : _getLegacyCacheKey(content.id);
      final metadataEntry = normalizedSourceId != null ? cacheKey : content.id;

      // Convert to ContentModel for serialization
      final contentModel = ContentModel.fromEntity(content);
      final contentMap = contentModel.toJson();

      // Add tags to the map for caching
      contentMap['tags'] = _tagsToCacheFormat(content.tags);

      final cacheData = {
        'content': contentMap,
        'cachedAt': DateTime.now().toIso8601String(),
        'contentId': content.id,
        'sourceId': content.sourceId,
      };

      final jsonData = json.encode(cacheData);
      await prefs.setString(cacheKey, jsonData);

      // Update metadata
      await _updateCacheMetadata(metadataEntry);

      // Clean up old entries if needed
      await _cleanupOldEntries();

      _logger.d('Cached detail for content: ${content.id}');
    } catch (e) {
      _logger.w('Error caching detail for ${content.id}: $e');
    }
  }

  // Parse tags from cached data
  List<Tag> _parseTagsFromCache(List<dynamic> tagsData) {
    return tagsData.map((tagData) {
      final map = tagData as Map<String, dynamic>?;
      if (map == null) return const Tag(id: 0, name: '', type: '', count: 0);
      return Tag(
        id: map['id'] as int? ?? 0,
        name: (map['name'] as String?) ?? '',
        type: (map['type'] as String?) ?? '',
        count: map['count'] as int? ?? 0,
        url: (map['url'] as String?) ?? '',
        slug: map['slug'] as String?,
      );
    }).toList();
  }

  // Convert tags to cache format
  List<Map<String, dynamic>> _tagsToCacheFormat(List<Tag> tags) {
    return tags
        .map(
          (tag) => {
            'id': tag.id,
            'name': tag.name,
            'type': tag.type,
            'count': tag.count,
            'url': tag.url,
            'slug': tag.slug,
          },
        )
        .toList();
  }

  // Update cache metadata
  Future<void> _updateCacheMetadata(String metadataEntry) async {
    final prefs = await SharedPreferences.getInstance();
    final metadata = prefs.getString(_metadataKey);
    final metadataList = metadata != null
        ? (json.decode(metadata) as List<dynamic>).cast<String>()
        : <String>[];

    // Remove if already exists, then add to front (most recent)
    metadataList.remove(metadataEntry);
    metadataList.insert(0, metadataEntry);

    await prefs.setString(_metadataKey, json.encode(metadataList));
  }

  // Clean up old cache entries to maintain size limit
  Future<void> _cleanupOldEntries() async {
    final prefs = await SharedPreferences.getInstance();
    final metadata = prefs.getString(_metadataKey);

    if (metadata == null) return;

    final metadataList = (json.decode(metadata) as List<dynamic>)
        .cast<String>();

    // Remove entries beyond the limit
    if (metadataList.length > _maxCacheEntries) {
      final entriesToRemove = metadataList.sublist(_maxCacheEntries);

      for (final entry in entriesToRemove) {
        await prefs.remove(_resolveMetadataCacheKey(entry));
      }

      // Update metadata
      final updatedList = metadataList.sublist(0, _maxCacheEntries);
      await prefs.setString(_metadataKey, json.encode(updatedList));
    }
  }

  // Remove entry from cache by key
  Future<void> _removeByCacheKey(
    String cacheKey, {
    required String metadataEntry,
    SharedPreferences? prefs,
  }) async {
    final resolvedPrefs = prefs ?? await SharedPreferences.getInstance();
    await resolvedPrefs.remove(cacheKey);

    // Update metadata
    final metadata = resolvedPrefs.getString(_metadataKey);
    if (metadata != null) {
      final metadataList = (json.decode(metadata) as List<dynamic>)
          .cast<String>();
      metadataList.remove(metadataEntry);
      await resolvedPrefs.setString(_metadataKey, json.encode(metadataList));
    }
  }

  // Clear all cached details
  Future<void> clearAllCache() async {
    final prefs = await SharedPreferences.getInstance();
    final metadata = prefs.getString(_metadataKey);

    if (metadata != null) {
      final metadataList = (json.decode(metadata) as List<dynamic>)
          .cast<String>();
      for (final entry in metadataList) {
        await prefs.remove(_resolveMetadataCacheKey(entry));
      }
    }

    for (final key in prefs.getKeys().toList()) {
      if (key != _metadataKey &&
          (key.startsWith(_cacheKeyPrefix) ||
              key.startsWith(_scopedKeyPrefix))) {
        await prefs.remove(key);
      }
    }

    await prefs.remove(_metadataKey);
    _logger.d('Cleared all detail cache');
  }

  // Get cache statistics
  Future<Map<String, dynamic>> getCacheStats() async {
    final prefs = await SharedPreferences.getInstance();
    final metadata = prefs.getString(_metadataKey);

    if (metadata == null) {
      return {'totalEntries': 0, 'cacheSize': 0};
    }

    final metadataList = (json.decode(metadata) as List<dynamic>)
        .cast<String>();
    int totalSize = 0;

    for (final entry in metadataList) {
      final cacheKey = _resolveMetadataCacheKey(entry);
      final data = prefs.getString(cacheKey);
      if (data != null) {
        totalSize += data.length;
      }
    }

    return {
      'totalEntries': metadataList.length,
      'cacheSize': totalSize,
      'cacheSizeKB': (totalSize / 1024).round(),
    };
  }
}
