// Inert decoder for Yeshex-style base64 HTML shell pages.
//
// Some hosts serve their whole document as a base64 blob embedded in a fixed
// wrapper, e.g. `<script>var a="<base64>";...</script>`, which a normal
// browser turns back into HTML. This helper recognizes that wrapper and
// returns the decoded UTF-8 HTML so the scraper can parse it as usual.
//
// The decode is inert: no JavaScript ever runs. Anything that is not exactly
// the known shell — plain HTML, malformed base64, an oversized payload, or a
// Cloudflare challenge page — is returned untouched.
library;

import 'dart:convert';

// Matches `<script>var a="<base64>";...</script>` (attributes on the script
// tag are tolerated; anything may follow the assignment up to `</script>`).
final RegExp _shellPattern = RegExp(
  r'<script[^>]*>\s*var\s+a\s*=\s*"([A-Za-z0-9+/=]+)"\s*;.*?</script>',
  caseSensitive: false,
  dotAll: true,
);

// Markers of a Cloudflare challenge / managed-challenge page. Such pages
// must never be treated as catalogue documents, even if they happen to ship
// a matching-looking script block.
final List<String> _challengeMarkers = <String>[
  'challenge-platform',
  'cf-challenge',
  'cf_chl',
  '__cf_chl',
  'just a moment',
  'cf-turnstile',
];

/// Decodes a Yeshex-style base64 HTML shell into its UTF-8 HTML document.
///
/// [raw] is returned unchanged when:
/// - it carries no `<script>var a="…";…</script>` wrapper,
/// - the embedded payload is not valid base64,
/// - the decoded byte length exceeds [maxDecodedBytes] (checked first from
///   the encoded length, then exactly after decoding, so oversized payloads
///   never materialize),
/// - the decoded bytes are not valid UTF-8, or do not look like an HTML
///   document (must start with `<`),
/// - the page looks like a Cloudflare challenge page.
///
/// [maxDecodedBytes] is required so callers size the guard themselves.
String decodeBase64HtmlShell(String raw, {required int maxDecodedBytes}) {
  if (raw.isEmpty) return raw;
  final lowered = raw.toLowerCase();
  for (final marker in _challengeMarkers) {
    if (lowered.contains(marker)) return raw;
  }
  final match = _shellPattern.firstMatch(raw);
  if (match == null) return raw;
  final encoded = match.group(1)!;
  if (encoded.isEmpty) return raw;
  // Base64 inflates by 4/3: reject without allocating when the decoded
  // payload cannot fit the budget.
  if ((encoded.length * 3) ~/ 4 > maxDecodedBytes) return raw;
  late List<int> bytes;
  try {
    bytes = base64.decode(encoded);
  } on FormatException {
    return raw;
  }
  if (bytes.length > maxDecodedBytes || bytes.isEmpty) return raw;
  late String decoded;
  try {
    decoded = utf8.decode(bytes);
  } on FormatException {
    return raw;
  }
  if (!decoded.trimLeft().startsWith('<')) return raw;
  return decoded;
}
