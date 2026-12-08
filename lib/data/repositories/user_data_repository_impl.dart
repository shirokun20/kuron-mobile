// ignore_for_file: prefer_initializing_formals
import 'dart:async';
import 'dart:convert';

import 'package:logger/logger.dart';

import '../../domain/entities/entities.dart';
import '../../domain/repositories/user_data_repository.dart';
import '../../domain/value_objects/favorite_key.dart';
import '../../domain/value_objects/favorite_media_filter.dart';
import '../../core/config/source_video_profile_resolver.dart';
import '../datasources/local/local_data_source.dart';
import '../models/download_status_model.dart';
import '../models/history_model.dart';
import '../models/watch_progress_model.dart';
import '../../core/utils/storage_settings.dart';
import '../../core/services/streak_widget_sync_service.dart';

// Implementation of UserDataRepository for local data management (simplified)
class UserDataRepositoryImpl implements UserDataRepository {
  UserDataRepositoryImpl({
    required this.localDataSource,
    Logger? logger,
    SourceVideoProfileResolver? videoProfileResolver,
  }) : _logger = logger ?? Logger(),
       _videoProfileResolver = videoProfileResolver;

  final LocalDataSource localDataSource;
  final Logger _logger;
  final SourceVideoProfileResolver? _videoProfileResolver;

  /// Resolves which of [sourceIds] are video sources for `media_kind`
  /// fallback classification of pre-v18/import/unknown rows.
  ///
  /// Explicitly classified rows are untouched by this. Falls back to the
  /// audited legacy list when no resolver is wired (e.g. unit tests).
  Set<String> _resolveVideoSourceIds(Set<String> sourceIds) {
    final resolver = _videoProfileResolver;
    if (resolver == null) {
      return sourceIds
          .where(SourceVideoProfileResolver.legacyAnimeSourceIds.contains)
          .toSet();
    }
    return sourceIds.where(resolver.isVideoSource).toSet();
  }

  /// Video source ids among rows with `media_kind IS NULL`, for fallback
  /// classification. Empty when no scope filter is applied.
  Future<Set<String>> _videoSourceIdsForScope(
    FavoriteMediaFilter? mediaFilter,
  ) async {
    if (mediaFilter == null) return const {};
    final nullKindSourceIds = await localDataSource.getNullMediaKindSourceIds();
    if (nullKindSourceIds.isEmpty) return const {};
    return _resolveVideoSourceIds(nullKindSourceIds);
  }

  static const _kStreakCount = 'reading_streak_count';
  static const _kStreakLastDate = 'reading_last_date';
  static const _kStreakReadDays = 'reading_read_days';
  static const _kStreakLastContentId = 'reading_last_content_id';
  static const _kMaxReadDays = 30;

  // ==================== FAVORITES ====================

  @override
  Future<void> addToFavorites({
    required String id,
    required String sourceId,
    required String coverUrl,
    String? title,
    String? mediaKind,
  }) async {
    try {
      _logger.i('Adding content $id to favorites');
      await localDataSource.addToFavorites(
        id: id,
        sourceId: sourceId,
        coverUrl: coverUrl,
        title: title,
        mediaKind: mediaKind,
      );
      _logger.d('Successfully added to favorites');
    } catch (e, stackTrace) {
      _logger.e('Failed to add to favorites', error: e, stackTrace: stackTrace);
      rethrow;
    }
  }

  @override
  Future<void> removeFromFavorites(String id, {String? sourceId}) async {
    try {
      _logger.i('Removing content $id from favorites');
      await localDataSource.removeFromFavorites(id, sourceId: sourceId);
      _logger.d('Successfully removed from favorites');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to remove from favorites',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getFavorites({
    int page = 1,
    int limit = 20,
    String? collectionId,
    bool uncategorizedOnly = false,
    FavoriteMediaFilter? mediaFilter,
  }) async {
    try {
      _logger.i('Getting favorites, page: $page, limit: $limit');
      final videoSourceIds = await _videoSourceIdsForScope(mediaFilter);
      final favorites = await localDataSource.getFavorites(
        page: page,
        limit: limit,
        collectionId: collectionId,
        uncategorizedOnly: uncategorizedOnly,
        mediaFilter: mediaFilter,
        videoSourceIds: videoSourceIds,
      );
      _logger.d('Retrieved ${favorites.length} favorites');
      return favorites;
    } catch (e, stackTrace) {
      _logger.e('Failed to get favorites', error: e, stackTrace: stackTrace);
      return [];
    }
  }

  @override
  Future<bool> isFavorite(String id, {String? sourceId}) async {
    try {
      return await localDataSource.isFavorited(id, sourceId: sourceId);
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to check if favorite',
        error: e,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  @override
  Future<int> getFavoritesCount({
    String? collectionId,
    bool uncategorizedOnly = false,
    FavoriteMediaFilter? mediaFilter,
  }) async {
    try {
      final videoSourceIds = await _videoSourceIdsForScope(mediaFilter);
      return await localDataSource.getFavoritesCount(
        collectionId: collectionId,
        uncategorizedOnly: uncategorizedOnly,
        mediaFilter: mediaFilter,
        videoSourceIds: videoSourceIds,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get favorites count',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getAllFavoritesForExport() async {
    try {
      _logger.i('Getting all favorites for export');
      // Query all favorites at once (no pagination for export)
      final favorites = await localDataSource.getAllFavorites();
      _logger.d('Retrieved ${favorites.length} favorites for export');
      return favorites;
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get all favorites for export',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<FavoriteCollection> createFavoriteCollection({
    required String name,
    String? collectionId,
  }) async {
    try {
      return await localDataSource.createFavoriteCollection(
        name: name,
        collectionId: collectionId,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to create favorite collection',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<void> renameFavoriteCollection({
    required String collectionId,
    required String name,
  }) async {
    try {
      await localDataSource.renameFavoriteCollection(
        collectionId: collectionId,
        name: name,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to rename favorite collection',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<void> deleteFavoriteCollection(String collectionId) async {
    try {
      await localDataSource.deleteFavoriteCollection(collectionId);
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to delete favorite collection',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<List<FavoriteCollection>> getFavoriteCollections({
    FavoriteMediaFilter? mediaFilter,
  }) async {
    try {
      final videoSourceIds = await _videoSourceIdsForScope(mediaFilter);
      return await localDataSource.getFavoriteCollections(
        mediaFilter: mediaFilter,
        videoSourceIds: videoSourceIds,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get favorite collections',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<List<String>> getFavoriteCollectionIds({
    required String favoriteId,
    required String sourceId,
  }) async {
    try {
      return await localDataSource.getFavoriteCollectionIds(
        favoriteId: favoriteId,
        sourceId: sourceId,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get favorite collection ids',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<void> setFavoriteCollectionIds({
    required String favoriteId,
    required String sourceId,
    required List<String> collectionIds,
  }) async {
    try {
      await localDataSource.setFavoriteCollectionIds(
        favoriteId: favoriteId,
        sourceId: sourceId,
        collectionIds: collectionIds,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to set favorite collection ids',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<List<FavoriteCollection>> getFavoriteCollectionsForExport() async {
    return getFavoriteCollections();
  }

  @override
  Future<List<Map<String, dynamic>>> getUncategorizedFavorites({
    int page = 1,
    int limit = 20,
    FavoriteMediaFilter? mediaFilter,
  }) async {
    try {
      final videoSourceIds = await _videoSourceIdsForScope(mediaFilter);
      return await localDataSource.getUncategorizedFavorites(
        page: page,
        limit: limit,
        mediaFilter: mediaFilter,
        videoSourceIds: videoSourceIds,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get uncategorized favorites',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<int> getUncategorizedCount({FavoriteMediaFilter? mediaFilter}) async {
    try {
      final videoSourceIds = await _videoSourceIdsForScope(mediaFilter);
      return await localDataSource.getUncategorizedCount(
        mediaFilter: mediaFilter,
        videoSourceIds: videoSourceIds,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get uncategorized count',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  @override
  Future<void> addFavoritesToCollections({
    required List<FavoriteKey> favorites,
    required List<String> collectionIds,
    String? removeFromCollectionId,
  }) async {
    try {
      await localDataSource.addFavoritesToCollections(
        favorites: favorites,
        collectionIds: collectionIds,
        removeFromCollectionId: removeFromCollectionId,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to batch-add favorites to collections',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<void> removeFavoritesFromCollection({
    required List<FavoriteKey> favorites,
    required String collectionId,
  }) async {
    try {
      await localDataSource.removeFavoritesFromCollection(
        favorites: favorites,
        collectionId: collectionId,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to batch-remove favorites from collection',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<List<Map<String, dynamic>>>
  getFavoriteCollectionMembershipsForExport() async {
    try {
      return await localDataSource.getFavoriteCollectionMembershipsForExport();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to export favorite collection memberships',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  // ==================== CONTENT TAGS (recommendation seeds) ====================

  @override
  Future<void> saveContentTags(List<ContentTag> tags) async {
    try {
      await localDataSource.saveContentTags(tags);
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save content tags',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<Set<String>> getTagNamesForContent(
    String contentId, {
    String? sourceId,
  }) async {
    return localDataSource.getTagNamesForContent(contentId, sourceId: sourceId);
  }

  // ==================== RECOMMENDATION HISTORY ====================

  @override
  Future<void> recordRecommendationShown(
    String contentId, {
    String? sourceId,
  }) async {
    await localDataSource.recordRecommendationShown(contentId, sourceId);
  }

  @override
  Future<void> recordRecommendationTapped(
    String contentId, {
    String? sourceId,
  }) async {
    await localDataSource.recordRecommendationTapped(contentId, sourceId);
  }

  @override
  Future<void> recordRecommendationDismissed(
    String contentId, {
    String? sourceId,
  }) async {
    await localDataSource.recordRecommendationDismissed(contentId, sourceId);
  }

  @override
  Future<List<Map<String, dynamic>>> getRecommendationHistoryRows() async {
    return localDataSource.getRecommendationHistoryRows();
  }

  // ==================== DOWNLOADS ====================

  @override
  Future<void> saveDownloadStatus(DownloadStatus status) async {
    try {
      _logger.d('Saving download status for: ${status.contentId}');

      // Create model with additional info if available
      final statusModel = DownloadStatusModel.fromEntity(status);
      await localDataSource.saveDownloadStatus(statusModel);
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save download status',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<DownloadStatus?> getDownloadStatus(String id) async {
    try {
      final statusModel = await localDataSource.getDownloadStatus(id);
      return statusModel?.toEntity();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get download status',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  @override
  Future<List<DownloadStatus>> getAllDownloads({
    DownloadState? state,
    String? sourceId,
    int limit = 20,
    int offset = 0,
    String orderBy = 'created_at',
    bool descending = true,
  }) async {
    try {
      // _logger.i('Getting all downloads - state: $state, limit: $limit, offset: $offset, orderBy: $orderBy');

      final statusModels = await localDataSource.getAllDownloads(
        state: state,
        sourceId: sourceId,
        limit: limit,
        offset: offset,
        orderBy: orderBy,
        descending: descending,
      );

      final downloads = statusModels.map((model) => model.toEntity()).toList();
      // _logger.d('Retrieved ${downloads.length} downloads');
      return downloads;
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get all downloads',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<void> deleteDownloadStatus(String id) async {
    try {
      _logger.i('Deleting download status: $id');
      await localDataSource.deleteDownloadStatus(id);
      _logger.d('Download status deleted');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to delete download status',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<int> getDownloadsCount({
    DownloadState? state,
    String? sourceId,
  }) async {
    try {
      return await localDataSource.getDownloadsCount(
        state: state,
        sourceId: sourceId,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get downloads count',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  @override
  Future<Map<String, int>> getDownloadCountsBySource() async {
    try {
      return await localDataSource.getDownloadCountsBySource();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get download counts by source',
        error: e,
        stackTrace: stackTrace,
      );
      return const {};
    }
  }

  @override
  Future<int> getTotalDownloadSize({
    DownloadState? state,
    String? sourceId,
  }) async {
    try {
      return await localDataSource.getTotalDownloadSize(
        state: state,
        sourceId: sourceId,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get total download size',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> searchDownloads({
    required String query,
    DownloadState? state,
    String? sourceId,
    int limit = 20,
    int offset = 0,
    String orderBy = 'created_at',
    bool descending = true,
  }) async {
    try {
      _logger.i(
        'Searching downloads for query: $query, limit: $limit, offset: $offset',
      );
      return await localDataSource.searchDownloads(
        query: query,
        state: state,
        sourceId: sourceId,
        limit: limit,
        offset: offset,
        orderBy: orderBy,
        descending: descending,
      );
    } catch (e, stackTrace) {
      _logger.e('Failed to search downloads', error: e, stackTrace: stackTrace);
      return [];
    }
  }

  @override
  Future<int> getSearchCount({
    required String query,
    DownloadState? state,
    String? sourceId,
  }) async {
    try {
      return await localDataSource.getSearchCount(
        query: query,
        state: state,
        sourceId: sourceId,
      );
    } catch (e, stackTrace) {
      _logger.e('Failed to get search count', error: e, stackTrace: stackTrace);
      return 0;
    }
  }

  @override
  Future<int> getSearchDownloadSize({
    required String query,
    DownloadState? state,
    String? sourceId,
  }) async {
    try {
      return await localDataSource.getSearchDownloadSize(
        query: query,
        state: state,
        sourceId: sourceId,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get search download size',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  // ==================== HISTORY ====================

  @override
  Future<void> saveHistory(History history) async {
    try {
      _logger.d('Saving history for: ${history.contentId}');

      // Create model with additional info if available
      final historyModel = HistoryModel.fromEntity(
        history,
        coverUrl: history.coverUrl,
        title: history.title,
      );
      await localDataSource.saveHistory(historyModel);
    } catch (e, stackTrace) {
      _logger.e('Failed to save history', error: e, stackTrace: stackTrace);
      rethrow;
    }
  }

  @override
  Future<List<History>> getHistory({int page = 1, int limit = 50}) async {
    try {
      _logger.i('Getting history - page: $page, limit: $limit');

      final historyModels = await localDataSource.getAllHistory(
        page: page,
        limit: limit,
      );

      final history = historyModels.map((model) => model.toEntity()).toList();
      _logger.d('Retrieved ${history.length} history entries');
      return history;
    } catch (e, stackTrace) {
      _logger.e('Failed to get history', error: e, stackTrace: stackTrace);
      return [];
    }
  }

  @override
  Future<History?> getHistoryEntry(String id) async {
    try {
      final historyModel = await localDataSource.getHistory(id);
      _logger.w(
        'isi file dari getHistoryEntry db: ${historyModel?.toEntity()}',
      );
      return historyModel?.toEntity();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get history entry',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  @override
  Future<History?> getChapterHistoryEntry(String id, String chapterId) async {
    try {
      final historyModel = await localDataSource.getChapterHistory(
        id,
        chapterId,
      );
      return historyModel?.toEntity();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get chapter history entry',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  @override
  Future<List<History>> getAllChapterHistory(String id) async {
    try {
      final historyModels = await localDataSource.getContentChaptersHistory(id);
      return historyModels.map((model) => model.toEntity()).toList();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get all chapter history',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<void> removeFromHistory(String id) async {
    try {
      _logger.i('Removing from history: $id');
      await localDataSource.deleteHistory(id);
      _logger.d('Removed from history');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to remove from history',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<void> clearHistory() async {
    try {
      _logger.i('Clearing all history');
      await localDataSource.clearHistory();
      _logger.d('History cleared');
    } catch (e, stackTrace) {
      _logger.e('Failed to clear history', error: e, stackTrace: stackTrace);
      rethrow;
    }
  }

  @override
  Future<int> getHistoryCount() async {
    try {
      return await localDataSource.getHistoryCount();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get history count',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  @override
  Future<int> getCompletedHistoryCount() async {
    try {
      return await localDataSource.getCompletedHistoryCount();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get completed history count',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  // ==================== WATCH HISTORY ====================

  @override
  Future<void> saveWatchProgress(
    WatchProgress progress, {
    bool overwriteIfEqualTimestamp = true,
  }) async {
    try {
      final model = WatchProgressModel.fromEntity(progress);
      await localDataSource.saveWatchProgress(
        model,
        overwriteIfEqualTimestamp: overwriteIfEqualTimestamp,
      );
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save watch progress',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<WatchProgress?> getWatchProgress(
    String sourceId,
    String contentId,
    String chapterId,
  ) async {
    try {
      final model = await localDataSource.getWatchProgress(
        sourceId,
        contentId,
        chapterId,
      );
      return model?.toEntity();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get watch progress',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<List<WatchProgress>> getWatchEpisodes(
    String sourceId,
    String contentId,
  ) async {
    try {
      final models = await localDataSource.getWatchEpisodes(
        sourceId,
        contentId,
      );
      return models.map((m) => m.toEntity()).toList();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get watch episodes',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<List<WatchProgress>> getWatchHistory({
    String? sourceId,
    bool inProgressSeriesOnly = false,
    int page = 1,
    int limit = 50,
  }) async {
    try {
      final models = await localDataSource.getWatchHistory(
        sourceId: sourceId,
        inProgressSeriesOnly: inProgressSeriesOnly,
        page: page,
        limit: limit,
      );
      return models.map((m) => m.toEntity()).toList();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get watch history',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<List<WatchProgress>> getWatchProgressForExport({
    required int page,
    required int limit,
  }) async {
    try {
      final models = await localDataSource.getWatchProgressForExport(
        page: page,
        limit: limit,
      );
      return models.map((m) => m.toEntity()).toList();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to export watch progress',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<void> removeWatchHistory(String sourceId, String contentId) async {
    try {
      await localDataSource.removeWatchHistory(sourceId, contentId);
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to remove watch history',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<void> clearWatchHistory() async {
    try {
      await localDataSource.clearWatchHistory();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to clear watch history',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<int> getWatchHistoryCount() async {
    try {
      return await localDataSource.getWatchHistoryCount();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get watch history count',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<void> clearAllHistoryAtomically() async {
    try {
      await localDataSource.clearAllHistoryAtomically();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to clear all history atomically',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<Map<String, int>> getReadCountsBySource() async {
    try {
      return await localDataSource.getReadCountsBySource();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get read counts by source',
        error: e,
        stackTrace: stackTrace,
      );
      return const {};
    }
  }

  @override
  Future<({String sourceId, int count})?> getTopDownloadSource() async {
    try {
      return await localDataSource.getTopDownloadSource();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get top download source',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  // ==================== PREFERENCES ====================

  @override
  Future<void> saveUserPreferences(UserPreferences preferences) async {
    try {
      _logger.i('Saving user preferences');
      await localDataSource.saveUserPreferences(preferences);
      _logger.d('User preferences saved');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save user preferences',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<UserPreferences> getUserPreferences() async {
    try {
      // Get preferences from local DB
      var userPrefs = await localDataSource.getUserPreferences();

      // Ensure customStorageRoot is synced with StorageSettings (Source of Truth)
      try {
        final customRoot = await StorageSettings.getCustomRootPath();
        if (customRoot != null && customRoot.isNotEmpty) {
          if (userPrefs.customStorageRoot != customRoot) {
            _logger.d(
              'Syncing customStorageRoot from StorageSettings: $customRoot',
            );
            userPrefs = userPrefs.copyWith(customStorageRoot: customRoot);

            // Optional: Sync back to DB if needed, but for now just returning correct value is enough
            // saveUserPreferences(userPrefs);
          }
        }
      } catch (e) {
        _logger.w('Failed to sync customStorageRoot from StorageSettings: $e');
      }

      return userPrefs;
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get user preferences',
        error: e,
        stackTrace: stackTrace,
      );
      return const UserPreferences(); // Return default preferences
    }
  }

  @override
  Future<void> savePreference(String key, String value) async {
    try {
      _logger.d('Saving preference: $key = $value');
      await localDataSource.savePreference(key, value);
    } catch (e, stackTrace) {
      _logger.e('Failed to save preference', error: e, stackTrace: stackTrace);
      rethrow;
    }
  }

  @override
  Future<String?> getPreference(String key) async {
    try {
      return await localDataSource.getPreference(key);
    } catch (e, stackTrace) {
      _logger.e('Failed to get preference', error: e, stackTrace: stackTrace);
      return null;
    }
  }

  // ==================== READING STREAK ====================

  @override
  Future<ReadingStatistics> getReadingStatistics({DateTime? now}) async {
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);

    final storedStreak =
        int.tryParse(
          await localDataSource.getPreference(_kStreakCount) ?? '',
        ) ??
        0;
    final last = _parseDay(
      await localDataSource.getPreference(_kStreakLastDate),
    );
    final readDays = _parseDays(
      await localDataSource.getPreference(_kStreakReadDays),
    );
    // Streak survives only when the last read is today or yesterday.
    final readingStreak = (last == null || _dayDiff(today, last) > 1)
        ? 0
        : storedStreak;

    final monday = DateTime(
      today.year,
      today.month,
      today.day - (today.weekday - 1),
    );
    final sunday = DateTime(monday.year, monday.month, monday.day + 6);
    final weekDays =
        readDays
            .where((d) => !d.isBefore(monday) && !d.isAfter(sunday))
            .toList()
          ..sort();

    final totalContentRead = await localDataSource.getHistoryCount();
    final completedContent = await localDataSource.getCompletedHistoryCount();

    return ReadingStatistics.streak(
      readingStreak: readingStreak,
      lastReadDate: last,
      readDays: weekDays,
      totalContentRead: totalContentRead,
      completedContent: completedContent,
    );
  }

  @override
  Future<ReadingStatistics> recordReadingDay({
    DateTime? date,
    String? contentId,
  }) async {
    final ref = date ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);

    final storedStreak =
        int.tryParse(
          await localDataSource.getPreference(_kStreakCount) ?? '',
        ) ??
        0;
    var lastReadDate = _parseDay(
      await localDataSource.getPreference(_kStreakLastDate),
    );
    var readDays = _parseDays(
      await localDataSource.getPreference(_kStreakReadDays),
    );

    // Drop future dates so a clock reset / backdated record recovers cleanly.
    readDays = readDays.where((d) => !d.isAfter(today)).toList();
    if (lastReadDate != null && lastReadDate.isAfter(today)) {
      lastReadDate = readDays.isEmpty
          ? null
          : readDays.reduce((a, b) => a.isAfter(b) ? a : b);
    }

    int newStreak;
    if (lastReadDate == null) {
      newStreak = 1;
    } else {
      final diffDays = _dayDiff(today, lastReadDate);
      if (diffDays == 0) {
        newStreak = storedStreak > 0 ? storedStreak : 1;
      } else if (diffDays == 1) {
        newStreak = storedStreak + 1;
      } else {
        newStreak = 1;
      }
    }

    readDays =
        readDays.where((d) => _formatDay(d) != _formatDay(today)).toList()
          ..add(today)
          ..sort();
    if (readDays.length > _kMaxReadDays) {
      readDays = readDays.sublist(readDays.length - _kMaxReadDays);
    }

    await localDataSource.savePreference(_kStreakCount, newStreak.toString());
    await localDataSource.savePreference(_kStreakLastDate, _formatDay(today));
    await localDataSource.savePreference(
      _kStreakReadDays,
      jsonEncode(readDays.map(_formatDay).toList()),
    );
    if (contentId != null && contentId.trim().isNotEmpty) {
      await localDataSource.savePreference(_kStreakLastContentId, contentId);
    }

    _logger.d('Recorded reading day: streak=$newStreak contentId=$contentId');
    final stats = await getReadingStatistics(now: today);
    // The launcher widget and the in-app card both read from this one write.
    StreakWidgetSyncService.notifyStreakChanged();
    unawaited(StreakWidgetSyncService.syncWidget(stats, now: today));
    return stats;
  }

  @override
  Future<String?> getLastReadContentId() async {
    try {
      final stored = await localDataSource.getPreference(_kStreakLastContentId);
      if (stored != null && stored.trim().isNotEmpty) return stored;
      return await localDataSource.getLatestHistoryContentId();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get last read content id',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  static int _dayDiff(DateTime a, DateTime b) => DateTime.utc(
    a.year,
    a.month,
    a.day,
  ).difference(DateTime.utc(b.year, b.month, b.day)).inDays;

  static DateTime? _parseDay(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final parts = value.trim().split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  static List<DateTime> _parseDays(String? value) {
    if (value == null || value.trim().isEmpty) return [];
    try {
      final decoded = jsonDecode(value);
      if (decoded is! List) return [];
      return decoded
          .whereType<String>()
          .map(_parseDay)
          .whereType<DateTime>()
          .toList();
    } catch (_) {
      return [];
    }
  }

  static String _formatDay(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  // ==================== SEARCH HISTORY ====================

  @override
  Future<void> addSearchHistory(String query) async {
    try {
      _logger.d('Adding search history: $query');
      await localDataSource.addSearchHistory(query);
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to add search history',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<List<String>> getSearchHistory({int limit = 20}) async {
    try {
      return await localDataSource.getSearchHistory(limit: limit);
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get search history',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<void> clearSearchHistory() async {
    try {
      _logger.i('Clearing search history');
      await localDataSource.clearSearchHistory();
      _logger.d('Search history cleared');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to clear search history',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> deleteSearchHistory(String query) async {
    try {
      _logger.d('Deleting search history: $query');
      await localDataSource.deleteSearchHistory(query);
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to delete search history',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  // ==================== UTILITIES ====================

  @override
  Future<Map<String, int>> getDatabaseStats() async {
    try {
      return await localDataSource.getDatabaseStats();
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get database stats',
        error: e,
        stackTrace: stackTrace,
      );
      return {};
    }
  }

  @override
  Future<void> cleanupOldData() async {
    try {
      _logger.i('Cleaning up old data');
      await localDataSource.cleanupOldData();
      _logger.d('Old data cleaned up');
    } catch (e, stackTrace) {
      _logger.e('Failed to cleanup old data', error: e, stackTrace: stackTrace);
    }
  }

  @override
  Future<void> clearAllData() async {
    try {
      _logger.i('Clearing all data');
      await localDataSource.clearAllData();
      _logger.d('All data cleared');
    } catch (e, stackTrace) {
      _logger.e('Failed to clear all data', error: e, stackTrace: stackTrace);
      rethrow;
    }
  }

  // ==================== SEARCH STATE PERSISTENCE ====================

  @override
  Future<void> saveSearchFilter(String sourceId, SearchFilter filter) async {
    try {
      _logger.d('Saving search filter state for $sourceId');
      await localDataSource.saveSearchFilter(sourceId, filter.toJson());
      _logger.d('Search filter state saved');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save search filter',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<SearchFilter?> getLastSearchFilter(String sourceId) async {
    try {
      final filterData = await localDataSource.getLastSearchFilter(sourceId);
      if (filterData != null) {
        return SearchFilter.fromJson(filterData);
      }
      return null;
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get last search filter',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  @override
  Future<void> clearSearchFilter(String sourceId) async {
    try {
      _logger.d('Clearing search filter state for $sourceId');
      await localDataSource.removeLastSearchFilter(sourceId);
      _logger.d('Search filter state cleared');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to clear search filter',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  // ==================== SORTING PREFERENCES ====================

  @override
  Future<void> saveSortingPreference(SortOption sortBy) async {
    try {
      _logger.d('Saving sorting preference: ${sortBy.name}');
      await localDataSource.savePreference('sorting_preference', sortBy.name);
      _logger.d('Sorting preference saved');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to save sorting preference',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<SortOption> getSortingPreference() async {
    try {
      final sortName = await localDataSource.getPreference(
        'sorting_preference',
      );
      if (sortName != null) {
        return SortOption.values.firstWhere(
          (e) => e.name == sortName,
          orElse: () => SortOption.newest,
        );
      }
      return SortOption.newest; // Default sort option
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get sorting preference',
        error: e,
        stackTrace: stackTrace,
      );
      return SortOption.newest; // Default sort option
    }
  }

  // ==================== OFFLINE SYNC ====================

  @override
  Future<void> syncOfflineData() async {
    try {
      _logger.i('Starting offline data sync');

      final pendingItems = await getPendingSyncItems();
      if (pendingItems.isEmpty) {
        _logger.d('No pending sync items found');
        return;
      }

      _logger.i('Found ${pendingItems.length} items to sync');

      // For now, just clear the sync queue since we don't have a remote server
      // In a real implementation, this would sync with a remote server
      await clearSyncQueue();

      _logger.i('Offline data sync completed');
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to sync offline data',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  @override
  Future<void> markForSync(
    String dataType,
    String operation,
    String contentId,
  ) async {
    try {
      _logger.d('Marking for sync: $dataType $operation $contentId');

      // Store sync operation in preferences for simplicity
      // In a real implementation, this would use a dedicated sync table
      final syncData = {
        'dataType': dataType,
        'operation': operation,
        'contentId': contentId,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      };

      await localDataSource.savePreference(
        'sync_${dataType}_${contentId}_$operation',
        syncData.toString(),
      );
    } catch (e, stackTrace) {
      _logger.e('Failed to mark for sync', error: e, stackTrace: stackTrace);
      // Don't rethrow - sync marking is not critical
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSyncItems() async {
    try {
      // For simplicity, return empty list
      // In a real implementation, this would query a sync table
      return [];
    } catch (e, stackTrace) {
      _logger.e(
        'Failed to get pending sync items',
        error: e,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  @override
  Future<void> clearSyncQueue() async {
    try {
      _logger.d('Clearing sync queue');
      // For simplicity, do nothing
      // In a real implementation, this would clear the sync table
    } catch (e, stackTrace) {
      _logger.e('Failed to clear sync queue', error: e, stackTrace: stackTrace);
    }
  }
}
