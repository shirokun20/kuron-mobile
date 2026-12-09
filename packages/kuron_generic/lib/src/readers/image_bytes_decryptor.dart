import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Config-driven AES-CBC image byte decryptor for sources that serve
/// encrypted cover/thumbnail payloads (e.g., `network.imageDecryption`).
class ImageBytesDecryptionSpec {
  const ImageBytesDecryptionSpec({
    required this.algorithm,
    required this.key,
    required this.iv,
    this.hosts = const <String>[],
  });

  final String algorithm;
  final Uint8List key;
  final Uint8List iv;
  final List<String> hosts;

  static ImageBytesDecryptionSpec? tryParse(Map<String, dynamic>? rawConfig) {
    final network = rawConfig?['network'];
    if (network is! Map) return null;
    final raw = network['imageDecryption'];
    if (raw is! Map) return null;

    final algorithm = (raw['algorithm'] as String? ?? '').trim().toLowerCase();
    final keyStr = (raw['key'] as String? ?? '').trim();
    final ivStr = (raw['iv'] as String? ?? '').trim();
    if (algorithm != 'aes-128-cbc' || keyStr.isEmpty || ivStr.isEmpty) {
      return null;
    }

    final keyBytes = Uint8List.fromList(utf8.encode(keyStr));
    final ivBytes = Uint8List.fromList(utf8.encode(ivStr));
    if (keyBytes.length != 16 || ivBytes.length != 16) {
      return null;
    }

    final hosts = (raw['hosts'] as List<dynamic>? ?? const <dynamic>[])
        .map((e) => e.toString().trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);

    return ImageBytesDecryptionSpec(
      algorithm: algorithm,
      key: keyBytes,
      iv: ivBytes,
      hosts: hosts,
    );
  }

  bool matchesUrl(String url) {
    if (hosts.isEmpty) return true;
    final host = Uri.tryParse(url)?.host.trim().toLowerCase() ?? '';
    if (host.isEmpty) return false;
    return hosts.any((h) => host == h || host.endsWith('.$h'));
  }

  /// Decrypts [cipherBytes] with AES-128-CBC + PKCS7 padding.
  ///
  /// Returns [cipherBytes] unchanged if it already starts with a standard
  /// image magic header (JPEG, PNG, GIF, WebP) or if decryption fails.
  Uint8List decrypt(Uint8List cipherBytes) {
    if (cipherBytes.isEmpty || _looksLikePlainImage(cipherBytes)) {
      return cipherBytes;
    }
    if (cipherBytes.length < 16 || cipherBytes.length % 16 != 0) {
      return cipherBytes;
    }
    try {
      final cipher = PaddedBlockCipherImpl(
        PKCS7Padding(),
        CBCBlockCipher(AESEngine()),
      );
      cipher.init(
        false,
        PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
          ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
          null,
        ),
      );
      return cipher.process(cipherBytes);
    } catch (_) {
      return cipherBytes;
    }
  }

  static bool _looksLikePlainImage(Uint8List bytes) {
    if (bytes.length < 4) return false;
    // JPEG: FF D8 FF
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return true;
    // PNG: 89 50 4E 47
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true;
    }
    // GIF: 47 49 46 38
    if (bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return true;
    }
    // WebP: RIFF....WEBP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }
}
