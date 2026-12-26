import 'dart:convert';
import 'dart:typed_data';

import 'bounded_inflate.dart';

/// Material backing Comix `SiteKey` request signing and `x-enc: 3` response
/// decoding (32-byte inner IV + 32-byte outer IV + 1024-byte rotating mask).
class ComixSiteKeyMaterial {
  const ComixSiteKeyMaterial({
    required this.kid,
    required this.material,
    this.buildId,
  });

  static const int headerLength = 64;
  static const int maskLength = 1024;
  static const int expectedMaterialLength = headerLength + maskLength; // 1088

  final String kid;
  final Uint8List material;
  final String? buildId;

  bool get isValid =>
      kid.isNotEmpty && material.length == expectedMaterialLength;

  factory ComixSiteKeyMaterial.fromJson(Map<String, dynamic> json) {
    final rawMaterial = json['material'];
    final bytes = switch (rawMaterial) {
      String encoded => Uint8List.fromList(base64Decode(encoded)),
      List<dynamic> ints => Uint8List.fromList(
        ints.map((v) => (v as num).toInt() & 0xff).toList(),
      ),
      _ => Uint8List(0),
    };
    return ComixSiteKeyMaterial(
      kid: json['kid']?.toString() ?? '',
      material: bytes,
      buildId: json['buildId'] as String? ?? json['build_id'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'kid': kid,
    'material': base64Encode(material),
    if (buildId != null) 'buildId': buildId,
  };
}

/// Exact Dart port of Keiyoushi `SiteKey.kt`: two-pass SHA-256 compression
/// with custom inner/outer IVs (`_=<kid>~<16-char-b64url>`) and `x-enc: 3`
/// rotating-XOR + bounded raw-DEFLATE response decoder.
class ComixSiteKey {
  ComixSiteKey(this.material)
    : _inner = _readWords(material.material, 0),
      _outer = _readWords(material.material, 32),
      _mask = material.material.sublist(
        ComixSiteKeyMaterial.headerLength,
        ComixSiteKeyMaterial.expectedMaterialLength,
      ) {
    if (!material.isValid) {
      throw ArgumentError(
        'Invalid ComixSiteKeyMaterial: expected non-empty kid and '
        '${ComixSiteKeyMaterial.expectedMaterialLength}-byte material',
      );
    }
  }

  final ComixSiteKeyMaterial material;
  final Uint32List _inner;
  final Uint32List _outer;
  final Uint8List _mask;

  static const String _signedPrefix = 'z|';

  static const List<int> _k = [
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  static int _readIntBE(Uint8List data, int offset) =>
      ((data[offset] & 0xff) << 24) |
      ((data[offset + 1] & 0xff) << 16) |
      ((data[offset + 2] & 0xff) << 8) |
      (data[offset + 3] & 0xff);

  static Uint32List _readWords(Uint8List bytes, int from) {
    final words = Uint32List(8);
    if (bytes.length < from + 32) return words;
    for (var i = 0; i < 8; i++) {
      words[i] = _readIntBE(bytes, from + i * 4);
    }
    return words;
  }

  static int _rotr32(int value, int shift) {
    final v = value & 0xffffffff;
    return ((v >> shift) | (v << (32 - shift))) & 0xffffffff;
  }

  /// Canonical query entries matching `SiteKey.kt`: excludes `_`, strips `[]`
  /// into indexed `base[index]`, preserves nested brackets, and sorts by
  /// `(base, nested, index)`.
  static List<MapEntry<String, String>> canonicalEntries(
    Map<String, List<String>> params,
  ) {
    final indexed = <_CanonicalParam>[];
    for (final entry in params.entries) {
      final name = entry.key;
      if (name == '_') continue;
      final bracketIdx = name.indexOf('[');
      final base = bracketIdx == -1 ? name : name.substring(0, bracketIdx);
      final values = entry.value;
      if (name.endsWith('[]')) {
        for (var i = 0; i < values.length; i++) {
          indexed.add(_CanonicalParam(base, '', i, '$base[$i]', values[i]));
        }
      } else {
        final nested = name.substring(base.length);
        for (final value in values) {
          indexed.add(_CanonicalParam(base, nested, 0, name, value));
        }
      }
    }
    indexed.sort((a, b) {
      final byBase = a.base.compareTo(b.base);
      if (byBase != 0) return byBase;
      final byNested = a.nested.compareTo(b.nested);
      if (byNested != 0) return byNested;
      return a.index.compareTo(b.index);
    });
    return indexed.map((p) => MapEntry(p.key, p.value)).toList();
  }

  /// Produces `<kid>~<16-char-unpadded-b64url>` matching `SiteKey.kt`'s
  /// two-pass SHA-256 compression over `"z|<canonical>"`.
  String sign(String path, Map<String, List<String>> params) {
    final strippedPath = path.startsWith('/api/v1')
        ? path.substring('/api/v1'.length)
        : path;
    final entries = canonicalEntries(params);
    final query = entries.map((e) => '${e.key}=${e.value}').join('&');
    final canonical = query.isEmpty ? strippedPath : '$strippedPath?$query';
    final innerDigest = _compress(
      _inner,
      Uint8List.fromList(utf8.encode('$_signedPrefix$canonical')),
    );
    final digest = _compress(_outer, innerDigest);
    final encoded = base64Url.encode(digest.sublist(0, 12)).replaceAll('=', '');
    return '${material.kid}~$encoded';
  }

  static Uint8List _compress(Uint32List iv, Uint8List message) {
    final blocks = (message.length + 8) ~/ 64 + 1;
    final padded = Uint8List(blocks * 64);
    padded.setRange(0, message.length, message);
    padded[message.length] = 0x80;
    final bitLength = (message.length + 64) * 8;
    for (var i = 0; i < 8; i++) {
      padded[padded.length - 1 - i] = (bitLength >> (8 * i)) & 0xff;
    }

    final h = Uint32List.fromList(iv);
    final w = Uint32List(64);
    for (var block = 0; block < blocks; block++) {
      final offset = block * 64;
      for (var i = 0; i < 16; i++) {
        w[i] = _readIntBE(padded, offset + i * 4);
      }
      for (var i = 16; i < 64; i++) {
        final s0 =
            _rotr32(w[i - 15], 7) ^ _rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        final s1 =
            _rotr32(w[i - 2], 17) ^ _rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }

      var a = h[0];
      var b = h[1];
      var c = h[2];
      var d = h[3];
      var e = h[4];
      var f = h[5];
      var g = h[6];
      var hh = h[7];
      for (var i = 0; i < 64; i++) {
        final s1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
        final ch = (e & f) ^ ((~e & 0xffffffff) & g);
        final t1 = (hh + s1 + ch + _k[i] + w[i]) & 0xffffffff;
        final s0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final t2 = (s0 + maj) & 0xffffffff;
        hh = g;
        g = f;
        f = e;
        e = (d + t1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (t1 + t2) & 0xffffffff;
      }
      h[0] = (h[0] + a) & 0xffffffff;
      h[1] = (h[1] + b) & 0xffffffff;
      h[2] = (h[2] + c) & 0xffffffff;
      h[3] = (h[3] + d) & 0xffffffff;
      h[4] = (h[4] + e) & 0xffffffff;
      h[5] = (h[5] + f) & 0xffffffff;
      h[6] = (h[6] + g) & 0xffffffff;
      h[7] = (h[7] + hh) & 0xffffffff;
    }

    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = (h[i ~/ 4] >> (24 - 8 * (i % 4))) & 0xff;
    }
    return out;
  }

  /// Decodes an `x-enc: 3` binary body: 2-byte big-endian offset (`% 1024`),
  /// rotating 1024-byte XOR mask (`material[64..]`), then bounded raw DEFLATE
  /// inflate to UTF-8 JSON.
  String decryptXEnc3(
    Uint8List body, {
    int maxOutputBytes = BoundedInflate.defaultMaxOutputBytes,
  }) {
    if (body.length < 2) {
      throw const FormatException(
        'Truncated x-enc: 3 payload (expected at least 2-byte offset header)',
      );
    }
    final offset = ((body[0] << 8) | body[1]) % ComixSiteKeyMaterial.maskLength;
    final deflated = Uint8List(body.length - 2);
    for (var i = 0; i < deflated.length; i++) {
      deflated[i] =
          body[2 + i] ^ _mask[(offset + i) % ComixSiteKeyMaterial.maskLength];
    }
    final inflated = BoundedInflate.inflateRawBounded(
      deflated,
      maxOutputBytes: maxOutputBytes,
    );
    return utf8.decode(inflated);
  }

  /// Compares base-36 build IDs and returns `true` only when [responseBuildId]
  /// parses strictly greater than [material.buildId].
  bool isStaleForBuildId(String? responseBuildId) {
    final localRaw = material.buildId?.trim();
    final remoteRaw = responseBuildId?.trim();
    if (localRaw == null ||
        localRaw.isEmpty ||
        remoteRaw == null ||
        remoteRaw.isEmpty) {
      return false;
    }
    final local = int.tryParse(localRaw, radix: 36);
    final remote = int.tryParse(remoteRaw, radix: 36);
    if (local == null || remote == null) return false;
    return remote > local;
  }
}

class _CanonicalParam {
  const _CanonicalParam(
    this.base,
    this.nested,
    this.index,
    this.key,
    this.value,
  );

  final String base;
  final String nested;
  final int index;
  final String key;
  final String value;
}
