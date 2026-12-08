/// Presentation layout profile for a content source.
///
/// Determines whether a source renders with reading cards (`none`) or video
/// cards (`poster` 2:3 or `tube` 16:9). Pure presentation hint; does not gate
/// playback availability.
enum SourceVideoLayout {
  none,
  poster,
  tube;

  /// Whether this layout represents a video-focused source.
  bool get isVideo => this != SourceVideoLayout.none;

  /// Parses [value] case-insensitively, returning `null` for absent, non-string,
  /// or unknown values so callers can fall back safely.
  static SourceVideoLayout? tryParse(Object? value) {
    if (value is! String) return null;
    switch (value.trim().toLowerCase()) {
      case 'none':
        return SourceVideoLayout.none;
      case 'poster':
        return SourceVideoLayout.poster;
      case 'tube':
        return SourceVideoLayout.tube;
      default:
        return null;
    }
  }
}
