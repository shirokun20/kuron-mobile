/// Declarative, config-driven ad-slot filter for the visible reader route.
///
/// Parsed from `scraper.selectors.reader.contentFilter`:
/// ```json
/// { "hideSelectors": [".chapter_top_adv", "ins.pubadx-slot"] }
/// ```
///
/// Validation is fail-closed and bounded: absent or malformed input yields
/// null (filter off, behavior unchanged); at most [maxSelectors] selectors
/// of at most [maxSelectorLength] chars; each entry must match the
/// exact-slot grammar below. A single invalid entry disables the whole
/// filter so a typo can never silently narrow filtering. No executable
/// content is ever read from config — the native side rebuilds a fixed
/// removal program from validated tokens only.
class ReaderContentFilter {
  const ReaderContentFilter({required this.hideSelectors});

  /// At most this many slot selectors per source (bounded loops, tiny IPC).
  static const int maxSelectors = 8;

  /// At most this many chars per selector (bounded IPC + script size).
  static const int maxSelectorLength = 64;

  /// Exact ad-slot grammar: a lone class (`.chapter_top_adv`) or a
  /// tag plus one class (`ins.pubadx-slot`). Ids, combinators,
  /// pseudo-classes, attribute selectors and bare tags are rejected.
  static final RegExp slotGrammar = RegExp(
    r'^(\.[A-Za-z][A-Za-z0-9_-]+|[A-Za-z][A-Za-z0-9_-]*\.[A-Za-z][A-Za-z0-9_-]+)$',
  );

  final List<String> hideSelectors;

  static ReaderContentFilter? parse(dynamic raw) {
    if (raw is! Map) return null;
    final list = raw['hideSelectors'];
    if (list is! List || list.isEmpty || list.length > maxSelectors) {
      return null;
    }
    final out = <String>[];
    for (final entry in list) {
      if (entry is! String ||
          entry.isEmpty ||
          entry.length > maxSelectorLength ||
          !slotGrammar.hasMatch(entry)) {
        return null;
      }
      out.add(entry);
    }
    return ReaderContentFilter(hideSelectors: List.unmodifiable(out));
  }
}
