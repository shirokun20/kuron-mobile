import '../services/language_service.dart';

const Map<String, String> _languageCodeAliases = <String, String>{
  'ch': 'zh',
  'cn': 'zh',
  'zh-cn': 'zh',
  'zh-hans': 'zh',
  'zh-tw': 'zh',
  'zh-hant': 'zh',
  'chinese': 'zh',
  'indonesian': 'id',
  'indo': 'id',
  'id-id': 'id',
  'english': 'en',
  'en-us': 'en',
  'en-gb': 'en',
  'japanese': 'ja',
  'jp': 'ja',
  'korean': 'ko',
  'kr': 'ko',
  'vietnamese': 'vi',
  'vn': 'vi',
  'spanish': 'es',
  'portuguese': 'pt',
  'french': 'fr',
  'german': 'de',
  'russian': 'ru',
  'arabic': 'ar',
  'thai': 'th',
  'malay': 'ms',
  'italian': 'it',
  'turkish': 'tr',
  'polish': 'pl',
};

const Map<String, String> _defaultFlags = <String, String>{
  'id': '🇮🇩',
  'en': '🇬🇧',
  'zh': '🇨🇳',
  'ja': '🇯🇵',
  'ko': '🇰🇷',
  'vi': '🇻🇳',
  'es': '🇪🇸',
  'pt': '🇵🇹',
  'pt-br': '🇧🇷',
  'es-la': '🌎',
  'fr': '🇫🇷',
  'de': '🇩🇪',
  'ru': '🇷🇺',
  'ar': '🇸🇦',
  'th': '🇹🇭',
  'ms': '🇲🇾',
  'it': '🇮🇹',
  'tr': '🇹🇷',
  'pl': '🇵🇱',
  'global': '🌐',
  'all': '🌐',
};

/// Normalizes a source/manifest language code or name (e.g. `'ch'` -> `'zh'`,
/// `'indonesian'` -> `'id'`). Returns `null` for empty or `'unknown'`.
String? normalizeSourceLanguageCode(String? raw) {
  final cleaned = raw?.trim().toLowerCase();
  if (cleaned == null || cleaned.isEmpty || cleaned == 'unknown') {
    return null;
  }
  return _languageCodeAliases[cleaned] ?? cleaned;
}

/// Normalizes and deduplicates a language list, falling back to
/// [fallbackLanguage] when [languages] yields no valid codes.
List<String> normalizeSourceLanguages(
  Iterable<String>? languages, {
  String? fallbackLanguage,
}) {
  final result = <String>[];
  final seen = <String>{};

  void addRaw(String? raw) {
    final normalized = normalizeSourceLanguageCode(raw);
    if (normalized != null && seen.add(normalized)) {
      result.add(normalized);
    }
  }

  if (languages != null) {
    for (final lang in languages) {
      addRaw(lang);
    }
  }
  if (result.isEmpty && fallbackLanguage != null) {
    addRaw(fallbackLanguage);
  }
  return List<String>.unmodifiable(result);
}

/// Compact chip label for a normalized source language code.
/// Maps `'all'` / `'global'` to a distinct multi-language label so it never
/// collides with the leading `"All"` filter-clear chip.
String formatSourceLanguageChipLabel(
  String normalizedCode, {
  LanguageService? languageService,
}) {
  final code = normalizeSourceLanguageCode(normalizedCode) ?? normalizedCode;
  if (code == 'all' || code == 'global') {
    return '🌐 Multi';
  }
  final info = languageService?.resolve(code);
  final flag = info?.flagEmoji ?? _defaultFlags[code];
  final badge = code.toUpperCase();
  return flag != null && flag.isNotEmpty ? '$flag $badge' : badge;
}
