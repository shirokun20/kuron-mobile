// Inert decoder for Yeshex-style base64 HTML shell pages.
//
// Some hosts serve their whole document as a base64 (or gzip+base64) blob
// embedded in a fixed wrapper, e.g. `<script>var a="<base64>";...</script>`
// or `<script>(function(){var s=atob("H4sI...");...pako.inflate(...)})();</script>`,
// which a normal browser turns back into HTML. This helper recognizes those
// wrappers and returns the decoded UTF-8 HTML so the scraper can parse it as
// usual.
//
// The decode is inert: no JavaScript ever runs. Anything that is not exactly
// the known shell — plain HTML, malformed base64/gzip, an oversized payload,
// or a Cloudflare challenge page — is returned untouched.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Default ceiling for compressed shell payloads before gzip inflation.
/// Observed Yeshex gzip payloads are ~50 KB, so 2 MiB leaves ample headroom
/// while bounding memory use on hostile responses.
const int defaultShellMaxCompressedBytes = 2 * 1024 * 1024;

/// Optional callback invoked with a sanitized failure reason when a shell
/// cannot be decoded. Never receives raw HTML, base64, or URL query data.
typedef Base64HtmlShellFailureCallback = void Function(
  String reason, {
  int? compressedBytes,
  int? decodedBytes,
});

// Matches `var a="<base64>";` or `var a="<base64>",` at the start of a
// `<script>` body found via linear tag scanning (no length caps or
// backtracking).
final RegExp _legacyVarAPattern = RegExp(
  r'^\s*var\s+a\s*=\s*"([A-Za-z0-9+/=]+)"\s*[;,]',
  caseSensitive: false,
);

// Matches `atob("<base64>")` or `atob('<base64>')` inside a verified
// script-only wrapper block.
final RegExp _atobCallPattern = RegExp(
  r'''\batob\s*\(\s*(["'])([A-Za-z0-9+/=]+)\1\s*\)''',
  caseSensitive: false,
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

class _GzipSizeLimitExceededException implements Exception {
  _GzipSizeLimitExceededException(this.bytesSeen);

  final int bytesSeen;
}

class _BoundedBytesSink implements Sink<List<int>> {
  _BoundedBytesSink(this.maxBytes);

  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int totalBytes = 0;

  @override
  void add(List<int> data) {
    totalBytes += data.length;
    if (totalBytes > maxBytes) {
      _builder.clear();
      throw _GzipSizeLimitExceededException(totalBytes);
    }
    _builder.add(data);
  }

  @override
  void close() {}

  List<int> takeBytes() => _builder.takeBytes();
}

int _crc32(List<int> data) {
  var crc = 0xffffffff;
  for (var i = 0; i < data.length; i++) {
    crc ^= data[i];
    for (var bit = 0; bit < 8; bit++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xedb88320;
      } else {
        crc >>>= 1;
      }
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

int _readUint32Le(List<int> data, int offset) =>
    (data[offset] & 0xff) |
    ((data[offset + 1] & 0xff) << 8) |
    ((data[offset + 2] & 0xff) << 16) |
    ((data[offset + 3] & 0xff) << 24);

bool _hasValidGzipTrailer(List<int> rawBytes, List<int> decodedBytes) {
  final expectedCrc = _readUint32Le(rawBytes, rawBytes.length - 8);
  final expectedIsize = _readUint32Le(rawBytes, rawBytes.length - 4);
  if (expectedIsize != (decodedBytes.length & 0xffffffff)) return false;
  return expectedCrc == _crc32(decodedBytes);
}

bool _isAsciiWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0a ||
    codeUnit == 0x0d ||
    codeUnit == 0x0c;

/// Linearly scans `<script ...>...</script>` blocks for a legacy
/// `var a="<base64>";` / `var a="<base64>",` shell without attribute or
/// suffix length caps.
String? _extractLegacyVarAPayload(String raw, String lowered) {
  var pos = 0;
  final len = raw.length;
  while (pos < len) {
    final start = lowered.indexOf('<script', pos);
    if (start == -1) return null;
    final afterName = start + 7;
    if (afterName >= len) return null;
    final nextCode = raw.codeUnitAt(afterName);
    if (nextCode != 0x3e && !_isAsciiWhitespace(nextCode)) {
      pos = afterName;
      continue;
    }
    final openEnd = raw.indexOf('>', afterName);
    if (openEnd == -1) return null;
    final bodyStart = openEnd + 1;
    final closeStart = lowered.indexOf('</script>', bodyStart);
    if (closeStart == -1) return null;
    final match = _legacyVarAPattern.firstMatch(
      raw.substring(bodyStart, closeStart),
    );
    if (match != null) return match.group(1);
    pos = closeStart + 9;
  }
  return null;
}

/// Linearly parses [raw] into `<script ...>...</script>` body slices.
/// Returns `null` if any non-whitespace content or non-script markup exists
/// outside those blocks (so ordinary HTML pages are never misclassified).
List<String>? _extractScriptOnlyBodies(String raw, String lowered) {
  final bodies = <String>[];
  var pos = 0;
  final len = raw.length;
  while (pos < len) {
    while (pos < len && _isAsciiWhitespace(raw.codeUnitAt(pos))) {
      pos++;
    }
    if (pos >= len) break;
    if (!lowered.startsWith('<script', pos)) return null;
    final afterName = pos + 7;
    if (afterName >= len) return null;
    final nextCode = raw.codeUnitAt(afterName);
    if (nextCode != 0x3e && !_isAsciiWhitespace(nextCode)) return null;
    final openEnd = raw.indexOf('>', afterName);
    if (openEnd == -1) return null;
    final bodyStart = openEnd + 1;
    final closeStart = lowered.indexOf('</script>', bodyStart);
    if (closeStart == -1) return null;
    bodies.add(raw.substring(bodyStart, closeStart));
    pos = closeStart + 9;
  }
  return bodies.isEmpty ? null : bodies;
}

/// Decodes a Yeshex-style base64 (or gzip+base64) HTML shell into its UTF-8
/// HTML document.
///
/// [raw] is returned unchanged when:
/// - it carries no recognized `<script>` shell wrapper,
/// - the embedded payload is not valid base64 or valid gzip,
/// - the compressed byte length exceeds [maxCompressedBytes],
/// - the decoded byte length exceeds [maxDecodedBytes] (enforced during
///   streaming gzip inflation so zip-bombs never materialize),
/// - the decoded bytes are not valid UTF-8, or do not look like an HTML
///   document (must start with `<`),
/// - the page looks like a Cloudflare challenge page.
///
/// [maxDecodedBytes] is required so callers size the guard themselves.
String decodeBase64HtmlShell(
  String raw, {
  required int maxDecodedBytes,
  int maxCompressedBytes = defaultShellMaxCompressedBytes,
  Base64HtmlShellFailureCallback? onFailure,
}) {
  if (raw.isEmpty) return raw;
  final lowered = raw.toLowerCase();
  for (final marker in _challengeMarkers) {
    if (lowered.contains(marker)) {
      onFailure?.call('challenge');
      return raw;
    }
  }
  String? encoded = _extractLegacyVarAPayload(raw, lowered);
  if (encoded == null) {
    // Only treat `atob(...)` as a document shell when the entire response
    // consists solely of `<script>...</script>` wrapper blocks with no
    // trailing document markup.
    final scriptBodies = _extractScriptOnlyBodies(raw, lowered);
    if (scriptBodies != null) {
      for (final body in scriptBodies) {
        final atobMatch = _atobCallPattern.firstMatch(body);
        if (atobMatch != null) {
          encoded = atobMatch.group(2);
          break;
        }
      }
    }
  }
  if (encoded == null || encoded.isEmpty) {
    onFailure?.call('no_match');
    return raw;
  }

  // Base64 inflates by 4/3 minus trailing `=` padding: reject before decoding
  // when the exact decoded length cannot fit the applicable budget. Gzip
  // payloads (magic bytes 0x1F 0x8B -> "H4") are bounded against
  // [maxCompressedBytes] first, then inflated with a streaming cap of
  // [maxDecodedBytes].
  final padding = encoded.endsWith('==') ? 2 : (encoded.endsWith('=') ? 1 : 0);
  final estimatedBytes = ((encoded.length * 3) ~/ 4) - padding;
  if (estimatedBytes <= 0) {
    onFailure?.call('bad_base64');
    return raw;
  }
  final looksGzip = encoded.startsWith('H4');
  final preDecodeLimit = looksGzip ? maxCompressedBytes : maxDecodedBytes;
  if (estimatedBytes > preDecodeLimit) {
    onFailure?.call(
      looksGzip ? 'compressed_size_limit' : 'size_limit',
      compressedBytes: looksGzip ? estimatedBytes : null,
      decodedBytes: looksGzip ? null : estimatedBytes,
    );
    return raw;
  }

  late List<int> rawBytes;
  try {
    rawBytes = base64.decode(encoded);
  } on FormatException {
    onFailure?.call('bad_base64', compressedBytes: estimatedBytes);
    return raw;
  }
  if (rawBytes.isEmpty) {
    onFailure?.call('empty_payload');
    return raw;
  }

  final isGzip =
      rawBytes.length >= 2 && rawBytes[0] == 0x1f && rawBytes[1] == 0x8b;
  late List<int> bytes;
  int? compressedBytes;
  if (isGzip) {
    compressedBytes = rawBytes.length;
    if (rawBytes.length > maxCompressedBytes) {
      onFailure?.call(
        'compressed_size_limit',
        compressedBytes: compressedBytes,
      );
      return raw;
    }
    if (rawBytes.length < 18) {
      onFailure?.call('bad_gzip', compressedBytes: compressedBytes);
      return raw;
    }
    final sink = _BoundedBytesSink(maxDecodedBytes);
    final inputSink = gzip.decoder.startChunkedConversion(sink);
    try {
      inputSink.add(rawBytes);
      inputSink.close();
    } on _GzipSizeLimitExceededException catch (e) {
      onFailure?.call(
        'decompressed_size_limit',
        compressedBytes: compressedBytes,
        decodedBytes: e.bytesSeen,
      );
      return raw;
    } on FormatException {
      onFailure?.call('bad_gzip', compressedBytes: compressedBytes);
      return raw;
    } on IOException {
      onFailure?.call('bad_gzip', compressedBytes: compressedBytes);
      return raw;
    }
    bytes = sink.takeBytes();
    if (bytes.isEmpty || !_hasValidGzipTrailer(rawBytes, bytes)) {
      onFailure?.call('bad_gzip', compressedBytes: compressedBytes);
      return raw;
    }
  } else {
    if (rawBytes.length > maxDecodedBytes) {
      onFailure?.call('size_limit', decodedBytes: rawBytes.length);
      return raw;
    }
    bytes = rawBytes;
  }

  late String decoded;
  try {
    decoded = utf8.decode(bytes);
  } on FormatException {
    onFailure?.call(
      'bad_utf8',
      compressedBytes: compressedBytes,
      decodedBytes: bytes.length,
    );
    return raw;
  }
  if (!decoded.trimLeft().startsWith('<')) {
    onFailure?.call(
      'not_html',
      compressedBytes: compressedBytes,
      decodedBytes: bytes.length,
    );
    return raw;
  }
  return decoded;
}
