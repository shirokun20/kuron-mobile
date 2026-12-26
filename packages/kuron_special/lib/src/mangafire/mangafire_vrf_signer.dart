import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

final RegExp _hexRegex = RegExp(r'^[0-9a-fA-F]+$');

Uint8List _decodeHex(String hex) {
  final trimmed = hex.trim();
  if (trimmed.isEmpty || trimmed.length.isOdd || !_hexRegex.hasMatch(trimmed)) {
    throw const FormatException('Invalid hex key string');
  }
  final out = Uint8List(trimmed.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(trimmed.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

bool _isValidHex(String hex) {
  final trimmed = hex.trim();
  return trimmed.isNotEmpty &&
      trimmed.length.isEven &&
      _hexRegex.hasMatch(trimmed);
}

/// Key bundle extracted from MangaFire's frontend runtime for `/api/v2/`
/// request signing ([signKeyHex]) and `x-enc: 1` response decryption
/// ([dataKeyHex]).
class MangafireKeys {
  const MangafireKeys({
    required this.prefix,
    required this.signKeyHex,
    required this.dataKeyHex,
  });

  factory MangafireKeys.fromJson(Map<String, dynamic> json) {
    return MangafireKeys(
      prefix: (json['prefix'] ?? '').toString().trim(),
      signKeyHex: (json['sign'] ?? json['signKeyHex'] ?? '').toString().trim(),
      dataKeyHex: (json['data'] ?? json['dataKeyHex'] ?? '').toString().trim(),
    );
  }

  final String prefix;
  final String signKeyHex;
  final String dataKeyHex;

  Uint8List get signKeyBytes => _decodeHex(signKeyHex);
  Uint8List get dataKeyBytes => _decodeHex(dataKeyHex);

  bool get isValid {
    if (prefix.trim().isEmpty) return false;
    if (!_isValidHex(signKeyHex) || !_isValidHex(dataKeyHex)) return false;
    final dataByteLen = dataKeyHex.trim().length ~/ 2;
    return dataByteLen == 16 || dataByteLen == 24 || dataByteLen == 32;
  }

  Map<String, dynamic> toJson() => {
    'prefix': prefix,
    'sign': signKeyHex,
    'data': dataKeyHex,
  };
}

/// Synchronizes MangaFire's 10-minute base-36 signing period with the server's
/// HTTP `Date` response header.
class MangafireClockSync {
  static const int periodDurationMs = 10 * 60 * 1000; // 10 minutes

  Duration _serverTimeOffset = Duration.zero;

  Duration get serverTimeOffset => _serverTimeOffset;

  /// Updates [serverTimeOffset] from an RFC 1123 HTTP `Date` header.
  /// Leaves the existing offset unchanged if the header is missing or invalid.
  void updateFromDateHeader(String? dateHeader, {DateTime? localNow}) {
    final raw = dateHeader?.trim();
    if (raw == null || raw.isEmpty) return;
    try {
      final serverDate = HttpDate.parse(raw).toUtc();
      final nowUtc = (localNow ?? DateTime.now()).toUtc();
      _serverTimeOffset = serverDate.difference(nowUtc);
    } on FormatException {
      return;
    } on HttpException {
      return;
    }
  }

  /// Computes the current base-36 10-minute period since the Unix epoch,
  /// adjusted by [serverTimeOffset].
  String currentPeriod({DateTime? localNow}) {
    final nowMs = (localNow ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    final adjustedMs = nowMs + _serverTimeOffset.inMilliseconds;
    final period = adjustedMs <= 0 ? 0 : adjustedMs ~/ periodDurationMs;
    return period.toRadixString(36);
  }
}

/// Generates MangaFire `vrf=<prefix>.<period>.<16ch-b64url>` signatures using
/// `HMAC-SHA256("$period\n$target")`, matching upstream `VrfSigner.kt`.
class MangafireVrfSigner {
  MangafireVrfSigner(this.keys, {MangafireClockSync? clockSync})
    : _clockSync = clockSync ?? MangafireClockSync() {
    if (!keys.isValid) {
      throw ArgumentError('Invalid MangafireKeys bundle');
    }
    _hmac = Hmac(sha256, keys.signKeyBytes);
  }

  final MangafireKeys keys;
  final MangafireClockSync _clockSync;
  late final Hmac _hmac;

  /// Signs [path] and [query] (encoded query string without leading `?`).
  /// When [query] is empty, no trailing `?` is appended to the HMAC target.
  String sign(String path, String query, {DateTime? localNow}) {
    final period = _clockSync.currentPeriod(localNow: localNow);
    final target = query.isEmpty ? path : '$path?$query';
    final mac = _hmac.convert(utf8.encode('$period\n$target')).bytes;
    final encoded = base64Url.encode(mac).replaceAll('=', '').substring(0, 16);
    return '${keys.prefix}.$period.$encoded';
  }
}
