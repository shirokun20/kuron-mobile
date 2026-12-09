import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:pointycastle/export.dart';

Uint8List _encryptAes128Cbc(Uint8List plain, String key, String iv) {
  final cipher = PaddedBlockCipherImpl(
    PKCS7Padding(),
    CBCBlockCipher(AESEngine()),
  );
  cipher.init(
    true,
    PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
      ParametersWithIV<KeyParameter>(
        KeyParameter(Uint8List.fromList(utf8.encode(key))),
        Uint8List.fromList(utf8.encode(iv)),
      ),
      null,
    ),
  );
  return cipher.process(plain);
}

void main() {
  group('ImageBytesDecryptionSpec', () {
    const rawConfig = <String, dynamic>{
      'network': {
        'imageDecryption': {
          'algorithm': 'aes-128-cbc',
          'key': 'f5d965df75336270',
          'iv': '97b60394abc2fbe1',
          'hosts': ['pic.jshdwz.cn'],
        },
      },
    };

    test('parses aes-128-cbc config and matches configured hosts', () {
      final spec = ImageBytesDecryptionSpec.tryParse(rawConfig);
      expect(spec, isNotNull);
      expect(
        spec!.matchesUrl('https://pic.jshdwz.cn/upload_01/cover.jpeg'),
        isTrue,
      );
      expect(spec.matchesUrl('https://other.example/cover.jpeg'), isFalse);
    });

    test('decrypts AES-128-CBC bytes back to JPEG payload', () {
      final spec = ImageBytesDecryptionSpec.tryParse(rawConfig)!;
      final plainJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
      final encrypted = _encryptAes128Cbc(
        plainJpeg,
        'f5d965df75336270',
        '97b60394abc2fbe1',
      );
      expect(encrypted, isNot(equals(plainJpeg)));

      final decrypted = spec.decrypt(encrypted);
      expect(decrypted, equals(plainJpeg));
    });

    test('passes through already-valid plain JPEG without modification', () {
      final spec = ImageBytesDecryptionSpec.tryParse(rawConfig)!;
      final plainJpeg = Uint8List.fromList([
        0xFF,
        0xD8,
        0xFF,
        0xDB,
        0x00,
        0x84,
      ]);
      expect(spec.decrypt(plainJpeg), equals(plainJpeg));
    });
  });
}
