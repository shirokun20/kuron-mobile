import 'package:kuron_core/kuron_core.dart' show Chapter;
import 'package:nhasixapp/presentation/utils/chapter_language_presenter.dart';

enum ChapterGroupKind { chapter, volume }

class ChapterGroup {
  const ChapterGroup({
    required this.key,
    required this.kind,
    required this.label,
    required this.variants,
    required this.languageCodes,
    this.number,
    this.numberLabel,
  });

  final String key;
  final ChapterGroupKind kind;
  final String label;
  final List<Chapter> variants;
  final List<String> languageCodes;
  final double? number;
  final String? numberLabel;

  bool get isMultiVariant => variants.length > 1;
}

class ChapterLanguageVariantGroup {
  const ChapterLanguageVariantGroup({
    required this.languageKey,
    required this.languageCode,
    required this.variants,
  });

  final String languageKey;
  final String? languageCode;
  final List<Chapter> variants;
}

class ChapterGroupPresenter {
  const ChapterGroupPresenter._();

  static final RegExp _volChPattern = RegExp(
    r'\b(?:vol(?:ume)?\.?\s*\d+)\b.*?\b(?:ch(?:ap(?:ter)?)?\.?)\s*(\d+(?:\.\d+)?)',
    caseSensitive: false,
  );
  static final RegExp _chapterPrefixPattern = RegExp(
    r'\b(?:ch(?:ap(?:ter)?)?\.?|ep(?:s|isode)?\.?|part|#)\s*(\d+(?:\.\d+)?)',
    caseSensitive: false,
  );
  static final RegExp _volumePrefixPattern = RegExp(
    r'\bvol(?:ume)?\.?\s*(\d+(?:\.\d+)?)',
    caseSensitive: false,
  );
  static final RegExp _bareNumberPattern = RegExp(r'^(\d+(?:\.\d+)?)$');
  static final RegExp _rawMarkerInTitlePattern = RegExp(
    r'(?:[\[(]\s*raws?\s*[\])])|(?:(?:^|[\-–—|:•/])\s*raws?$)|(?:^(?:(?:vol(?:ume)?|ch(?:ap(?:ter)?)|ep(?:s|isode)?|part|#)\.?\s*)?\d+(?:\.\d+)?\s+raws?$)',
    caseSensitive: false,
  );
  static final RegExp _rawTokenPattern = RegExp(
    r'\braws?\b',
    caseSensitive: false,
  );

  static const Set<String> _internalScanGroups = {
    'chapter',
    'chapters',
    'volume',
    'volumes',
  };

  /// Groups chapters sharing the same normalized chapter/volume number while
  /// preserving Chapters vs Volumes separation and natural numeric ordering.
  static List<ChapterGroup> groupByNumber(List<Chapter> chapters) {
    if (chapters.isEmpty) return const [];

    final buckets = <String, _MutableChapterGroup>{};
    final orderedKeys = <String>[];
    final seenChapterIds = <String>{};
    final chapterSamplesByLang = <String, List<double>>{};
    final volumeSamplesByLang = <String, List<double>>{};

    for (final chapter in chapters) {
      final parsed = _classifyChapter(chapter);
      final dedupeKey = '${parsed.kind.name}:${chapter.id}';
      if (chapter.id.isNotEmpty && !seenChapterIds.add(dedupeKey)) {
        continue;
      }
      final langKey = ChapterLanguagePresenter.normalize(chapter.language);
      if (parsed.number != null) {
        final laneMap = parsed.kind == ChapterGroupKind.volume
            ? volumeSamplesByLang
            : chapterSamplesByLang;
        laneMap.putIfAbsent(langKey, () => []).add(parsed.number!);
      }
      final existing = buckets[parsed.key];
      if (existing != null) {
        existing.variants.add(chapter);
        final code = shortLanguageBadge(chapter.language);
        if (code != null && !existing.languageCodes.contains(code)) {
          existing.languageCodes.add(code);
        }
        continue;
      }

      final code = shortLanguageBadge(chapter.language);
      buckets[parsed.key] = _MutableChapterGroup(
        key: parsed.key,
        kind: parsed.kind,
        label: parsed.label,
        number: parsed.number,
        numberLabel: parsed.numberLabel,
        variants: [chapter],
        languageCodes: code == null ? [] : [code],
        firstIndex: orderedKeys.length,
      );
      orderedKeys.add(parsed.key);
    }

    final chaptersDescending = _inferDescendingOrder(
      chapterSamplesByLang.values,
    );
    final volumesDescending = _inferDescendingOrder(volumeSamplesByLang.values);

    final groups = [for (final key in orderedKeys) buckets[key]!];
    groups.sort((a, b) {
      if (a.kind != b.kind) {
        return a.kind == ChapterGroupKind.chapter ? -1 : 1;
      }
      final aNum = a.number;
      final bNum = b.number;
      if (aNum != null && bNum != null) {
        final descending = a.kind == ChapterGroupKind.volume
            ? volumesDescending
            : chaptersDescending;
        final cmp = descending ? bNum.compareTo(aNum) : aNum.compareTo(bNum);
        if (cmp != 0) return cmp;
      } else if (aNum != null) {
        return -1;
      } else if (bNum != null) {
        return 1;
      }
      return a.firstIndex.compareTo(b.firstIndex);
    });

    return [
      for (final group in groups)
        ChapterGroup(
          key: group.key,
          kind: group.kind,
          label: group.label,
          variants: List.unmodifiable(group.variants),
          languageCodes: List.unmodifiable(group.languageCodes),
          number: group.number,
          numberLabel: group.numberLabel,
        ),
    ];
  }

  /// Groups a chapter group's variants by normalized language key while
  /// preserving first-seen language order (with unknown language placed last).
  static List<ChapterLanguageVariantGroup> groupVariantsByLanguage(
    List<Chapter> variants,
  ) {
    if (variants.isEmpty) return const [];

    final grouped = <String, List<Chapter>>{};
    final orderedKeys = <String>[];
    for (final chapter in variants) {
      final key = ChapterLanguagePresenter.normalize(chapter.language);
      final bucket = grouped[key];
      if (bucket != null) {
        bucket.add(chapter);
      } else {
        grouped[key] = [chapter];
        orderedKeys.add(key);
      }
    }

    if (orderedKeys.length > 1 &&
        orderedKeys.contains(unknownChapterLanguageKey)) {
      orderedKeys.remove(unknownChapterLanguageKey);
      orderedKeys.add(unknownChapterLanguageKey);
    }

    return [
      for (final key in orderedKeys)
        ChapterLanguageVariantGroup(
          languageKey: key,
          languageCode: key == unknownChapterLanguageKey
              ? null
              : key.toUpperCase(),
          variants: List.unmodifiable(grouped[key]!),
        ),
    ];
  }

  /// Returns an uppercase short language badge code (e.g. `EN`, `ID`, `ES-LA`),
  /// or `null` when language is missing or unknown.
  static String? shortLanguageBadge(String? language) {
    final normalized = ChapterLanguagePresenter.normalize(language);
    if (normalized == unknownChapterLanguageKey) return null;
    return normalized.toUpperCase();
  }

  /// Returns a meaningful uploader / scanlation group name, skipping internal
  /// MangaFire discriminators like `"Chapter"` or `"Volume"`.
  static String? meaningfulScanGroup(Chapter chapter) {
    final raw = chapter.scanGroup?.trim() ?? '';
    if (raw.isEmpty) return null;
    if (_internalScanGroups.contains(raw.toLowerCase())) return null;
    return raw;
  }

  /// True only when existing title has an explicit RAW marker (`(RAW)`,
  /// `[raw]`, `- RAW`) or scanGroup metadata marks it as RAW.
  /// Avoids matching narrative prose such as "Raw Emotions" or "Draw".
  static bool isRawChapter(Chapter chapter) {
    if (_rawMarkerInTitlePattern.hasMatch(chapter.title.trim())) return true;
    final scanGroup = meaningfulScanGroup(chapter);
    if (scanGroup != null && _rawTokenPattern.hasMatch(scanGroup)) return true;
    return false;
  }

  /// Infers ascending vs descending order from adjacent numbered transitions
  /// strictly within each language lane so cross-language boundaries never
  /// falsely flip the sort direction.
  static bool _inferDescendingOrder(Iterable<List<double>> laneSamples) {
    var ascSteps = 0;
    var descSteps = 0;
    for (final samples in laneSamples) {
      for (var i = 1; i < samples.length; i++) {
        final diff = samples[i] - samples[i - 1];
        if (diff > 0) {
          ascSteps += 1;
        } else if (diff < 0) {
          descSteps += 1;
        }
      }
    }
    return descSteps > ascSteps;
  }

  /// Returns the chapter's real title when non-empty, otherwise [fallbackLabel]
  /// (never leaks raw slug IDs).
  static String displayTitle(Chapter chapter, {required String fallbackLabel}) {
    final title = chapter.title.trim();
    if (title.isNotEmpty) return title;
    return fallbackLabel;
  }

  /// Normalizes numeric text like `062.0` -> `62` and `62.50` -> `62.5`.
  static String normalizeNumberString(String raw) {
    final trimmed = raw.trim();
    final parts = trimmed.split('.');
    final intPart = parts.first.replaceFirst(RegExp(r'^0+(?=\d)'), '');
    if (parts.length == 1) {
      return intPart.isEmpty ? '0' : intPart;
    }
    final fracPart = parts[1].replaceFirst(RegExp(r'0+$'), '');
    if (fracPart.isEmpty) {
      return intPart.isEmpty ? '0' : intPart;
    }
    return '${intPart.isEmpty ? '0' : intPart}.$fracPart';
  }

  static _ParsedChapterKey _classifyChapter(Chapter chapter) {
    final trimmedTitle = chapter.title.trim();
    final scanLower = chapter.scanGroup?.trim().toLowerCase() ?? '';
    final isVolumeScanGroup = scanLower == 'volume' || scanLower == 'volumes';

    if (isVolumeScanGroup) {
      final volMatch = _volumePrefixPattern.firstMatch(trimmedTitle);
      final rawNum =
          volMatch?.group(1) ??
          _chapterPrefixPattern.firstMatch(trimmedTitle)?.group(1) ??
          _bareNumberPattern.firstMatch(trimmedTitle)?.group(1);
      if (rawNum != null) {
        final norm = normalizeNumberString(rawNum);
        return _ParsedChapterKey(
          key: 'volume:$norm',
          kind: ChapterGroupKind.volume,
          label: 'Volume $norm',
          number: double.tryParse(norm),
          numberLabel: norm,
        );
      }
      final fallback = trimmedTitle.isEmpty
          ? 'volume-id:${chapter.id}'
          : 'volume-title:${trimmedTitle.toLowerCase()}';
      return _ParsedChapterKey(
        key: fallback,
        kind: ChapterGroupKind.volume,
        label: trimmedTitle.isEmpty ? 'Volume' : trimmedTitle,
      );
    }

    final volChMatch = _volChPattern.firstMatch(trimmedTitle);
    if (volChMatch != null) {
      final norm = normalizeNumberString(volChMatch.group(1)!);
      return _ParsedChapterKey(
        key: 'chapter:$norm',
        kind: ChapterGroupKind.chapter,
        label: 'Chapter $norm',
        number: double.tryParse(norm),
        numberLabel: norm,
      );
    }

    final chapterMatch = _chapterPrefixPattern.firstMatch(trimmedTitle);
    if (chapterMatch != null) {
      final norm = normalizeNumberString(chapterMatch.group(1)!);
      return _ParsedChapterKey(
        key: 'chapter:$norm',
        kind: ChapterGroupKind.chapter,
        label: 'Chapter $norm',
        number: double.tryParse(norm),
        numberLabel: norm,
      );
    }

    final bareMatch = _bareNumberPattern.firstMatch(trimmedTitle);
    if (bareMatch != null) {
      final norm = normalizeNumberString(bareMatch.group(1)!);
      return _ParsedChapterKey(
        key: 'chapter:$norm',
        kind: ChapterGroupKind.chapter,
        label: 'Chapter $norm',
        number: double.tryParse(norm),
        numberLabel: norm,
      );
    }

    final volOnlyMatch = _volumePrefixPattern.firstMatch(trimmedTitle);
    if (volOnlyMatch != null) {
      final norm = normalizeNumberString(volOnlyMatch.group(1)!);
      return _ParsedChapterKey(
        key: 'volume:$norm',
        kind: ChapterGroupKind.volume,
        label: 'Volume $norm',
        number: double.tryParse(norm),
        numberLabel: norm,
      );
    }

    if (trimmedTitle.isEmpty) {
      return _ParsedChapterKey(
        key: 'chapter-id:${chapter.id}',
        kind: ChapterGroupKind.chapter,
        label: 'Chapter',
      );
    }

    return _ParsedChapterKey(
      key: 'title:${trimmedTitle.toLowerCase()}',
      kind: ChapterGroupKind.chapter,
      label: trimmedTitle,
    );
  }
}

class _ParsedChapterKey {
  const _ParsedChapterKey({
    required this.key,
    required this.kind,
    required this.label,
    this.number,
    this.numberLabel,
  });

  final String key;
  final ChapterGroupKind kind;
  final String label;
  final double? number;
  final String? numberLabel;
}

class _MutableChapterGroup {
  _MutableChapterGroup({
    required this.key,
    required this.kind,
    required this.label,
    required this.number,
    required this.numberLabel,
    required this.variants,
    required this.languageCodes,
    required this.firstIndex,
  });

  final String key;
  final ChapterGroupKind kind;
  final String label;
  final double? number;
  final String? numberLabel;
  final List<Chapter> variants;
  final List<String> languageCodes;
  final int firstIndex;
}
