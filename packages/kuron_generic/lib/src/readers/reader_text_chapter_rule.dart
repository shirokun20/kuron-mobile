import 'package:html/dom.dart' as dom;

/// Declarative, fail-closed per-chapter marker for text-only chapters.
///
/// Configured under `scraper.selectors.reader.textChapter`:
/// ```json
/// {
///   "selector": "#readerarea.novel-reader",
///   "tsReaderFlag": "is_novel"
/// }
/// ```
///
/// Validation is strictly bounded and opt-in: missing, empty, mistyped, or
/// oversized definitions return null (rule disabled, original empty/error
/// behavior unchanged). Never guesses from empty images, title, source ID,
/// or domain name.
class ReaderTextChapterRule {
  const ReaderTextChapterRule({this.selectors = const [], this.tsReaderFlag});

  /// Maximum CSS selectors allowed per source rule.
  static const int maxSelectors = 4;

  /// Maximum characters allowed per selector.
  static const int maxSelectorLength = 128;

  /// Maximum characters allowed for [tsReaderFlag].
  static const int maxFlagLength = 64;

  /// Safe top-level JSON flag key grammar (`is_novel`, `isNovel`, etc.).
  static final RegExp flagGrammar = RegExp(r'^[A-Za-z][A-Za-z0-9_]*$');

  final List<String> selectors;
  final String? tsReaderFlag;

  /// Parses `scraper.selectors.reader.textChapter` fail-closed.
  static ReaderTextChapterRule? tryParse(dynamic raw) {
    if (raw is! Map || raw.isEmpty) return null;

    final parsedSelectors = <String>[];
    if (raw.containsKey('selector') && raw['selector'] != null) {
      final rawSelector = raw['selector'];
      if (rawSelector is String) {
        final trimmed = rawSelector.trim();
        if (trimmed.isEmpty || trimmed.length > maxSelectorLength) {
          return null;
        }
        parsedSelectors.add(trimmed);
      } else if (rawSelector is List) {
        if (rawSelector.isEmpty || rawSelector.length > maxSelectors) {
          return null;
        }
        for (final entry in rawSelector) {
          if (entry is! String) return null;
          final trimmed = entry.trim();
          if (trimmed.isEmpty || trimmed.length > maxSelectorLength) {
            return null;
          }
          parsedSelectors.add(trimmed);
        }
      } else {
        return null;
      }
    }

    String? parsedFlag;
    if (raw.containsKey('tsReaderFlag') && raw['tsReaderFlag'] != null) {
      final rawFlag = raw['tsReaderFlag'];
      if (rawFlag is! String) return null;
      final trimmed = rawFlag.trim();
      if (trimmed.isEmpty ||
          trimmed.length > maxFlagLength ||
          !flagGrammar.hasMatch(trimmed)) {
        return null;
      }
      parsedFlag = trimmed;
    }

    if (parsedSelectors.isEmpty && parsedFlag == null) {
      return null;
    }

    return ReaderTextChapterRule(
      selectors: List.unmodifiable(parsedSelectors),
      tsReaderFlag: parsedFlag,
    );
  }

  /// Returns true only when an explicitly configured structured flag is
  /// strictly boolean `true` or a configured selector matches non-empty prose
  /// text inside [doc].
  bool matches({
    required dom.Document doc,
    Map<String, dynamic>? tsReaderData,
  }) {
    if (tsReaderFlag != null && tsReaderData != null) {
      if (tsReaderData[tsReaderFlag] == true) {
        return true;
      }
    }

    for (final selector in selectors) {
      try {
        final elements = doc.querySelectorAll(selector);
        for (final element in elements) {
          if (element.text.trim().isNotEmpty) {
            return true;
          }
        }
      } catch (_) {
        // Invalid CSS selector in HTML parser fails closed.
        return false;
      }
    }

    return false;
  }
}
