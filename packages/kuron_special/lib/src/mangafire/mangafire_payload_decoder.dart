import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import '../comix/bounded_inflate.dart';

/// Decodes MangaFire `x-enc: 1` binary API responses:
/// 12-byte IV followed by AES-GCM ciphertext + 16-byte authentication tag over
/// a raw DEFLATE stream.
class MangafirePayloadDecoder {
  const MangafirePayloadDecoder._();

  static const int ivLengthBytes = 12;
  static const int tagLengthBytes = 16;
  static const int _tagLengthBits = tagLengthBytes * 8;
  static const int minBodyLengthBytes = ivLengthBytes + tagLengthBytes;

  static String decryptXEnc1(
    Uint8List body,
    Uint8List aesKeyBytes, {
    int maxOutputBytes = BoundedInflate.defaultMaxOutputBytes,
  }) {
    if (aesKeyBytes.length != 16 &&
        aesKeyBytes.length != 24 &&
        aesKeyBytes.length != 32) {
      throw ArgumentError.value(
        aesKeyBytes.length,
        'aesKeyBytes.length',
        'must be 16, 24, or 32 bytes for AES',
      );
    }
    if (body.length < minBodyLengthBytes) {
      throw FormatException(
        'Truncated x-enc: 1 payload (${body.length} bytes, '
        'minimum $minBodyLengthBytes)',
      );
    }

    final iv = Uint8List.sublistView(body, 0, ivLengthBytes);
    final cipherTextWithTag = Uint8List.sublistView(body, ivLengthBytes);

    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        false,
        AEADParameters(
          KeyParameter(aesKeyBytes),
          _tagLengthBits,
          iv,
          Uint8List(0),
        ),
      );

    final Uint8List compressed;
    try {
      compressed = cipher.process(cipherTextWithTag);
    } on InvalidCipherTextException {
      throw const FormatException('x-enc: 1 AES-GCM authentication failed');
    } catch (e) {
      throw FormatException('x-enc: 1 AES-GCM decryption failed: $e');
    }

    final inflated = BoundedInflate.inflateRawBounded(
      compressed,
      maxOutputBytes: maxOutputBytes,
    );
    return utf8.decode(inflated);
  }
}
