import '../entities/recommendation.dart';

// Local content-based recommendation source. All data comes from the
// on-device database and download library — zero network requests.
abstract class RecommendationRepository {
  /// Top-N ranked recommendations, excluding [excludeIds].
  /// When [sourceId] is non-null, seeds, candidates, and cache are scoped to
  /// that active source.
  Future<List<Recommendation>> getRecommendations({
    int limit = 20,
    Set<String> excludeIds = const {},
    String? sourceId,
    bool forceRefresh = false,
  });

  /// Content most similar to the given one (detail-screen fallback and
  /// reorder source). Empty list when the content has no stored tags.
  Future<List<Recommendation>> getSimilarContent({
    required String contentId,
    String? sourceId,
    int limit = 6,
  });

  /// True when a non-forced [getRecommendations] would serve the in-memory
  /// cache without recompute. Lets callers skip reload churn on resume /
  /// rebuild while the cache window is still valid.
  bool get isCacheValid;

  /// Per-source variant of [isCacheValid].
  bool isCacheValidFor(String? sourceId);

  /// Dedup bookkeeping: shown (24h window), tapped, dismissed (30 days).
  Future<void> recordShown(String contentId, {String? sourceId});
  Future<void> recordTapped(String contentId, {String? sourceId});
  Future<void> recordDismissed(String contentId, {String? sourceId});
}
