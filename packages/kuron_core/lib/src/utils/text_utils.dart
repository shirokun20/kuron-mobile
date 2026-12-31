// Shared text normalization for content titles and other user-facing strings.
//
// `library;` keeps this a pure-Dart utility (no Flutter, no codegen). The
// regex is hoisted because title normalization runs on every list row.

/// Collapses every run of whitespace (including `\n`, `\t` and non-breaking
/// spaces) into a single space, then trims the edges.
///
/// HTML/CSS extraction (`element.text`) and JSON APIs both commonly carry
/// newlines and repeated spaces from the source markup. A title normalized
/// here renders on one line in Detail and in the Reader app bar regardless
/// of which source produced it.
String normalizeWhitespace(String value) {
  if (value.isEmpty) return value;
  return value.replaceAll(_whitespaceRegExp, ' ').trim();
}

final RegExp _whitespaceRegExp = RegExp(r'\s+');

// Exact Extended_Pictographic ranges (Unicode data from Dart 3.14.0) plus
// Regional_Indicator, ZWJ (U+200D), and VS-16 (U+FE0F). Replaces
// `\p{Extended_Pictographic}`, which Dart's `valid_regexps` analyzer lint
// rejects despite runtime `unicode: true` support.
final RegExp _leadingDecorativeEmojiRegExp = RegExp(
  r'^[\p{Regional_Indicator}'
  r'\u{00A9}\u{00AE}\u{200D}\u{203C}\u{2049}\u{2122}\u{2139}'
  r'\u{2194}-\u{2199}\u{21A9}-\u{21AA}\u{231A}-\u{231B}\u{2328}\u{23CF}'
  r'\u{23E9}-\u{23F3}\u{23F8}-\u{23FA}\u{24C2}\u{25AA}-\u{25AB}\u{25B6}'
  r'\u{25C0}\u{25FB}-\u{25FE}\u{2600}-\u{2604}\u{260E}\u{2611}'
  r'\u{2614}-\u{2615}\u{2618}\u{261D}\u{2620}\u{2622}-\u{2623}\u{2626}'
  r'\u{262A}\u{262E}-\u{262F}\u{2638}-\u{263A}\u{2640}\u{2642}'
  r'\u{2648}-\u{2653}\u{265F}-\u{2660}\u{2663}\u{2665}-\u{2666}\u{2668}'
  r'\u{267B}\u{267E}-\u{267F}\u{2692}-\u{2697}\u{2699}\u{269B}-\u{269C}'
  r'\u{26A0}-\u{26A1}\u{26A7}\u{26AA}-\u{26AB}\u{26B0}-\u{26B1}'
  r'\u{26BD}-\u{26BE}\u{26C4}-\u{26C5}\u{26C8}\u{26CE}-\u{26CF}\u{26D1}'
  r'\u{26D3}-\u{26D4}\u{26E9}-\u{26EA}\u{26F0}-\u{26F5}\u{26F7}-\u{26FA}'
  r'\u{26FD}\u{2702}\u{2705}\u{2708}-\u{270D}\u{270F}\u{2712}\u{2714}'
  r'\u{2716}\u{271D}\u{2721}\u{2728}\u{2733}-\u{2734}\u{2744}\u{2747}'
  r'\u{274C}\u{274E}\u{2753}-\u{2755}\u{2757}\u{2763}-\u{2764}'
  r'\u{2795}-\u{2797}\u{27A1}\u{27B0}\u{27BF}\u{2934}-\u{2935}'
  r'\u{2B05}-\u{2B07}\u{2B1B}-\u{2B1C}\u{2B50}\u{2B55}\u{3030}\u{303D}'
  r'\u{3297}\u{3299}\u{FE0F}\u{1F004}\u{1F02C}-\u{1F02F}\u{1F094}-\u{1F09F}'
  r'\u{1F0AF}-\u{1F0B0}\u{1F0C0}\u{1F0CF}-\u{1F0D0}\u{1F0F6}-\u{1F0FF}'
  r'\u{1F170}-\u{1F171}\u{1F17E}-\u{1F17F}\u{1F18E}\u{1F191}-\u{1F19A}'
  r'\u{1F1AE}-\u{1F1E5}\u{1F201}-\u{1F20F}\u{1F21A}\u{1F22F}'
  r'\u{1F232}-\u{1F23A}\u{1F23C}-\u{1F23F}\u{1F249}-\u{1F25F}'
  r'\u{1F266}-\u{1F321}\u{1F324}-\u{1F393}\u{1F396}-\u{1F397}'
  r'\u{1F399}-\u{1F39B}\u{1F39E}-\u{1F3F0}\u{1F3F3}-\u{1F3F5}'
  r'\u{1F3F7}-\u{1F3FA}\u{1F400}-\u{1F4FD}\u{1F4FF}-\u{1F53D}'
  r'\u{1F549}-\u{1F54E}\u{1F550}-\u{1F567}\u{1F56F}-\u{1F570}'
  r'\u{1F573}-\u{1F57A}\u{1F587}\u{1F58A}-\u{1F58D}\u{1F590}'
  r'\u{1F595}-\u{1F596}\u{1F5A4}-\u{1F5A5}\u{1F5A8}\u{1F5B1}-\u{1F5B2}'
  r'\u{1F5BC}\u{1F5C2}-\u{1F5C4}\u{1F5D1}-\u{1F5D3}\u{1F5DC}-\u{1F5DE}'
  r'\u{1F5E1}\u{1F5E3}\u{1F5E8}\u{1F5EF}\u{1F5F3}\u{1F5FA}-\u{1F64F}'
  r'\u{1F680}-\u{1F6C5}\u{1F6CB}-\u{1F6D2}\u{1F6D5}-\u{1F6E5}\u{1F6E9}'
  r'\u{1F6EB}-\u{1F6F0}\u{1F6F3}-\u{1F6FF}\u{1F7DA}-\u{1F7FF}'
  r'\u{1F80C}-\u{1F80F}\u{1F848}-\u{1F84F}\u{1F85A}-\u{1F85F}'
  r'\u{1F888}-\u{1F88F}\u{1F8AE}-\u{1F8AF}\u{1F8BC}-\u{1F8BF}'
  r'\u{1F8C2}-\u{1F8CF}\u{1F8D9}-\u{1F8FF}\u{1F90C}-\u{1F93A}'
  r'\u{1F93C}-\u{1F945}\u{1F947}-\u{1F9FF}\u{1FA58}-\u{1FA5F}'
  r'\u{1FA6E}-\u{1FAFF}\u{1FC00}-\u{1FFFD}]+',
  unicode: true,
);

/// Strips leading decorative emoji (with following spaces and at most
/// one separator) from scraped titles; a display-level safety net for
/// cached rows, applied beside whitespace normalization. Returns the
/// input unchanged when nothing would remain.
String stripLeadingDecorativeEmoji(String value) {
  var result = value;
  while (true) {
    final match = _leadingDecorativeEmojiRegExp.firstMatch(result);
    if (match == null) break;
    var rest = result.substring(match.end).trimLeft();
    if (rest.isNotEmpty && '·•|:-–—'.contains(rest[0])) {
      rest = rest.substring(1).trimLeft();
    }
    if (rest == result) break;
    result = rest;
  }
  if (result.trim().isEmpty) return value;
  return result;
}

/// Formats a raw content duration for display, or returns null when the
/// value carries no usable positive runtime.
///
/// Accepted shapes (all config-driven, from a mapped `duration` field):
/// colon strings (`12:40`, `01:02:15`) and numeric seconds (`754`,
/// `754.5`, or a JSON number). Colon parts are validated (`mm`/`ss`
/// below 60 in the 3-part form) and re-rendered without leading-zero
/// hours. Anything else — empty, non-numeric, non-positive, absurd
/// (>100h) — is null so badges/chips simply do not render.
String? formatContentDuration(Object? raw) {
  if (raw == null) return null;
  int totalSeconds;
  if (raw is num) {
    if (!raw.isFinite || raw <= 0) return null;
    totalSeconds = raw.round();
  } else {
    final value = raw.toString().trim();
    if (value.isEmpty || value.length > 32) return null;
    if (value.contains(':')) {
      final parts = value.split(':');
      if (parts.length != 2 && parts.length != 3) return null;
      final numbers = <int>[];
      for (final part in parts) {
        // Length cap first: int.parse on a huge digit run throws, and
        // unchecked multiplication wraps — both must degrade to null.
        if (part.isEmpty ||
            part.length > 6 ||
            !RegExp(r'^\d+$').hasMatch(part)) {
          return null;
        }
        final parsed = int.tryParse(part);
        if (parsed == null) return null;
        numbers.add(parsed);
      }
      if (parts.length == 2) {
        if (numbers[0] > 6000 || numbers[1] >= 60) return null;
        totalSeconds = numbers[0] * 60 + numbers[1];
      } else {
        if (numbers[0] > 100 || numbers[1] >= 60 || numbers[2] >= 60) {
          return null;
        }
        totalSeconds = numbers[0] * 3600 + numbers[1] * 60 + numbers[2];
      }
    } else {
      if (!RegExp(r'^\d+(\.\d+)?$').hasMatch(value)) return null;
      final seconds = double.tryParse(value);
      if (seconds == null || !seconds.isFinite || seconds <= 0) return null;
      totalSeconds = seconds.round();
    }
  }
  if (totalSeconds <= 0 || totalSeconds > 360000) {
    return null;
  }
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final mm = minutes.toString().padLeft(2, '0');
    return '$hours:$mm:$ss';
  }
  return '$minutes:$ss';
}
