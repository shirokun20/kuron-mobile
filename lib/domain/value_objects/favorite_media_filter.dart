/// Scope filter for local favorites (Task 6: Bookmarks vs Watchlist).
///
/// `null` at call sites means "all" (existing callers/exports). Stored as
/// `favorites.media_kind` (`'reading'` / `'video'`); rows saved before v18
/// keep `NULL` and are classified on read via
/// `COALESCE(media_kind, source-based fallback)`.
enum FavoriteMediaFilter {
  reading,
  video;

  /// Value stored/compared in `favorites.media_kind`.
  String get dbValue => name;

  /// Parses a `media_kind` column value (or route tab), case-insensitively.
  static FavoriteMediaFilter? tryParse(Object? value) {
    if (value is! String) return null;
    switch (value.trim().toLowerCase()) {
      case 'reading':
      case 'bookmarks':
        return FavoriteMediaFilter.reading;
      case 'video':
      case 'watchlist':
      case 'watching':
        return FavoriteMediaFilter.video;
      default:
        return null;
    }
  }
}
