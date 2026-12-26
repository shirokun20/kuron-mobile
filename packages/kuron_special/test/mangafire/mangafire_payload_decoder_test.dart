import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/mangafire/mangafire_payload_decoder.dart';
import 'package:pointycastle/export.dart';

Uint8List _encryptXEnc1(
  String jsonText,
  Uint8List keyBytes,
  Uint8List ivBytes,
) {
  final compressed = Uint8List.fromList(
    ZLibCodec(raw: true).encode(utf8.encode(jsonText)),
  );
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      true,
      AEADParameters(KeyParameter(keyBytes), 128, ivBytes, Uint8List(0)),
    );
  final cipherTextWithTag = cipher.process(compressed);
  final out = Uint8List(ivBytes.length + cipherTextWithTag.length);
  out.setRange(0, ivBytes.length, ivBytes);
  out.setRange(ivBytes.length, out.length, cipherTextWithTag);
  return out;
}

void main() {
  final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
  final wrongKey = Uint8List.fromList(List<int>.generate(32, (i) => i + 2));
  final iv = Uint8List.fromList(List<int>.generate(12, (i) => 0xa0 + i));

  group('MangafirePayloadDecoder.decryptXEnc1', () {
    test(
      'decrypts 12-byte IV + AES-GCM ciphertext+tag of raw DEFLATE JSON',
      () {
        const payload = '{"data":[{"hid":"abc123","title":"Test Manga"}]}';
        final encrypted = _encryptXEnc1(payload, key, iv);

        final decoded = MangafirePayloadDecoder.decryptXEnc1(encrypted, key);
        expect(decoded, payload);
      },
    );

    test('throws FormatException when body is shorter than 28 bytes', () {
      expect(
        () => MangafirePayloadDecoder.decryptXEnc1(Uint8List(27), key),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => MangafirePayloadDecoder.decryptXEnc1(Uint8List(0), key),
        throwsA(isA<FormatException>()),
      );
    });

    test('throws FormatException on tampered ciphertext or auth tag', () {
      final encrypted = _encryptXEnc1('{"ok":true}', key, iv);
      final tamperedCipher = Uint8List.fromList(encrypted);
      tamperedCipher[12] ^= 0xff;
      expect(
        () => MangafirePayloadDecoder.decryptXEnc1(tamperedCipher, key),
        throwsA(isA<FormatException>()),
      );

      final tamperedTag = Uint8List.fromList(encrypted);
      tamperedTag[tamperedTag.length - 1] ^= 0x01;
      expect(
        () => MangafirePayloadDecoder.decryptXEnc1(tamperedTag, key),
        throwsA(isA<FormatException>()),
      );
    });

    test('throws FormatException when key is wrong', () {
      final encrypted = _encryptXEnc1('{"ok":true}', key, iv);
      expect(
        () => MangafirePayloadDecoder.decryptXEnc1(encrypted, wrongKey),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'throws FormatException when inflated JSON exceeds maxOutputBytes',
      () {
        final bigJson = '{"data":"${'A' * 4096}"}';
        final encrypted = _encryptXEnc1(bigJson, key, iv);
        expect(
          () => MangafirePayloadDecoder.decryptXEnc1(
            encrypted,
            key,
            maxOutputBytes: 128,
          ),
          throwsA(isA<FormatException>()),
        );
      },
    );
  });
}
