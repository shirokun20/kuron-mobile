import '../entities/global_search_models.dart';

/// Repository contract for bounded, progressive multi-source global search.
abstract class GlobalSearchRepository {
  /// Default number of sources executed per wave (kept <= 15).
  static const int defaultWaveSize = 12;

  /// Hard cap for concurrent network search calls across sources.
  static const int defaultMaxConcurrency = 3;

  /// Hard per-source timeout for global search page 1.
  static const Duration defaultTimeout = Duration(seconds: 8);

  /// Starts a new global search session for [query] with [filter].
  ///
  /// Immediately filters out ineligible sources (disabled, maintenance,
  /// search-disabled, access-denied, bypass-opt-out, mode/safety mismatch)
  /// BEFORE firing any network call, ranks remaining candidates, and begins
  /// the first wave (up to [waveSize] sources).
  GlobalSearchHandle search({
    required String query,
    GlobalSearchFilter filter = const GlobalSearchFilter(),
    int waveSize = defaultWaveSize,
  });

  /// Clears any in-memory cached search results (e.g. after source install or
  /// enable/disable toggle).
  void clearCache();
}
