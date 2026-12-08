/// Watch catalog classification for pure-watching sources.
///
/// Three independent concepts — never conflate them:
/// * [SourceVideoLayout] (presentation): card aspect ratio (`none/poster/tube`).
/// * [WatchRole] (this file): catalog domain for pure-watching sources only.
/// * [WatchExposure] (this file): independent age-rating / SFW safety boundary.
///
/// Mixed image/video hybrids (`mangadistrict`, `cosplaytele`, `mitaku`) and
/// non-streaming torrent indexes (`sukebei`) are NOT pure-watching sources and
/// must never receive a [WatchRole].
enum WatchRole {
  anime,
  movie,
  adult;

  /// Parses [value] case-insensitively, returning `null` for absent,
  /// non-string, or unknown values so callers can fall back safely.
  static WatchRole? tryParse(Object? value) {
    if (value is! String) return null;
    switch (value.trim().toLowerCase()) {
      case 'anime':
        return WatchRole.anime;
      case 'movie':
        return WatchRole.movie;
      case 'adult':
        return WatchRole.adult;
      default:
        return null;
    }
  }
}

/// Independent age-rating / SFW safety boundary for watch catalogs.
///
/// Conservative rule: anything unverified or adult-exposing defaults to
/// [mixedAdult] (gated behind the adult unlock), never [sfw].
enum WatchExposure {
  sfw,
  mixedAdult,
  adult;

  /// Parses [value] case-insensitively, returning `null` for absent,
  /// non-string, or unknown values so callers can fall back safely.
  static WatchExposure? tryParse(Object? value) {
    if (value is! String) return null;
    switch (value.trim().toLowerCase()) {
      case 'sfw':
        return WatchExposure.sfw;
      case 'mixedadult':
      case 'mixed_adult':
      case 'mixed-adult':
        return WatchExposure.mixedAdult;
      case 'adult':
        return WatchExposure.adult;
      default:
        return null;
    }
  }

  /// Whether this exposure requires the adult session unlock.
  bool get requiresAdultUnlock => this != WatchExposure.sfw;
}
