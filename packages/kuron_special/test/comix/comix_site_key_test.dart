import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/comix/comix_site_key.dart';

Uint8List _syntheticMaterial({int seed = 1}) {
  final bytes = Uint8List(ComixSiteKeyMaterial.expectedMaterialLength);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = (i * 31 + seed * 17) & 0xff;
  }
  return bytes;
}

Uint8List _encodeXEnc3(
  String jsonPayload,
  Uint8List material, {
  int offset = 0,
}) {
  final mask = material.sublist(64);
  final rawDeflate = Uint8List.fromList(
    ZLibCodec(raw: true).encode(utf8.encode(jsonPayload)),
  );
  final out = Uint8List(2 + rawDeflate.length);
  out[0] = (offset >> 8) & 0xff;
  out[1] = offset & 0xff;
  final start = offset % 1024;
  for (var i = 0; i < rawDeflate.length; i++) {
    out[2 + i] = rawDeflate[i] ^ mask[(start + i) % 1024];
  }
  return out;
}

void main() {
  group('ComixSiteKeyMaterial', () {
    test('accepts exact 1088-byte material and round-trips JSON', () {
      final raw = _syntheticMaterial(seed: 3);
      final material = ComixSiteKeyMaterial(
        kid: 'k1',
        material: raw,
        buildId: '1a2b',
      );

      expect(material.isValid, isTrue);
      final decoded = ComixSiteKeyMaterial.fromJson(material.toJson());
      expect(decoded.kid, 'k1');
      expect(decoded.buildId, '1a2b');
      expect(decoded.material, raw);
    });

    test('rejects material whose length is not 1088 bytes', () {
      final bad = ComixSiteKeyMaterial(kid: 'k1', material: Uint8List(1087));

      expect(bad.isValid, isFalse);
      expect(() => ComixSiteKey(bad), throwsA(isA<ArgumentError>()));
    });
  });

  group('ComixSiteKey', () {
    test('canonicalEntries sorts keys, strips [], expands lists, drops _', () {
      final entries = ComixSiteKey.canonicalEntries({
        '_': ['ignore-me'],
        'page': ['2'],
        'genres_in[]': ['10', '23'],
        'a': ['x'],
      });

      expect(entries.map((e) => '${e.key}=${e.value}').toList(), [
        'a=x',
        'genres_in[0]=10',
        'genres_in[1]=23',
        'page=2',
      ]);
    });

    test('sign outputs deterministic "<kid>~<16-char-unpadded-b64url>"', () {
      final key = ComixSiteKey(
        ComixSiteKeyMaterial(kid: 'kid42', material: _syntheticMaterial()),
      );

      final sig1 = key.sign('/api/v1/manga', {
        'page': ['1'],
        'genres_in[]': ['5', '9'],
        '_': ['old-token'],
      });
      final sig2 = key.sign('/api/v1/manga', {
        'genres_in[]': ['5', '9'],
        'page': ['1'],
      });

      expect(sig1, sig2);
      expect(sig1, matches(RegExp(r'^kid42~[A-Za-z0-9\-_]{16}$')));
      expect(sig1, isNot(contains('=')));
    });

    test(
      'sign matches independent HMAC-SHA256 midstate vector (SiteKey.kt)',
      () {
        final innerIv = base64Decode(
          'QcduXOzPhgS5xwbBplDofhBHa6mSvzhq8VLep5c+iQA=',
        );
        final outerIv = base64Decode(
          'l8YFSxvP8KtHZis4Ojd3KXQAPMRqw0MwKWcSNzUC6UA=',
        );
        final material = Uint8List(ComixSiteKeyMaterial.expectedMaterialLength);
        material.setRange(0, 32, innerIv);
        material.setRange(32, 64, outerIv);

        final key = ComixSiteKey(
          ComixSiteKeyMaterial(kid: 'kid42', material: material),
        );
        final sig = key.sign('/api/v1/manga', {
          'page': ['1'],
          'genres_in[]': ['5', '9'],
          '_': ['ignored'],
        });

        expect(sig, 'kid42~bqBmmaohfXmn6le3');
      },
    );

    test(
      'canonicalEntries preserves nested bracket sorting matching SiteKey.kt',
      () {
        final entries = ComixSiteKey.canonicalEntries({
          'order[score]': ['desc'],
          'order[chapter_updated_at]': ['asc'],
          'genres_in[]': ['1', '2'],
          'page': ['1'],
          '_': ['drop'],
        });

        expect(entries.map((e) => '${e.key}=${e.value}').toList(), [
          'genres_in[0]=1',
          'genres_in[1]=2',
          'order[chapter_updated_at]=asc',
          'order[score]=desc',
          'page=1',
        ]);
      },
    );

    test('decryptXEnc3 decodes offset + rotating XOR mask + raw DEFLATE', () {
      final raw = _syntheticMaterial(seed: 7);
      final key = ComixSiteKey(
        ComixSiteKeyMaterial(kid: 'kid1', material: raw),
      );
      const expected = '{"result":{"items":[{"hid":"abc","title":"Test"}]}}';
      final body = _encodeXEnc3(expected, raw, offset: 1539);

      expect(key.decryptXEnc3(body), expected);
    });

    test('decryptXEnc3 throws FormatException when body length < 2', () {
      final key = ComixSiteKey(
        ComixSiteKeyMaterial(kid: 'kid1', material: _syntheticMaterial()),
      );

      expect(
        () => key.decryptXEnc3(Uint8List.fromList([0x01])),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'decryptXEnc3 throws FormatException when inflated payload exceeds cap',
      () {
        final raw = _syntheticMaterial(seed: 9);
        final key = ComixSiteKey(
          ComixSiteKeyMaterial(kid: 'kid1', material: raw),
        );
        final large = '{"data":"${'A' * 4096}"}';
        final body = _encodeXEnc3(large, raw, offset: 12);

        expect(
          () => key.decryptXEnc3(body, maxOutputBytes: 128),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test('isStaleForBuildId compares base-36 build IDs strictly', () {
      final key = ComixSiteKey(
        ComixSiteKeyMaterial(
          kid: 'kid1',
          material: _syntheticMaterial(),
          buildId: '10', // 36 in base 10
        ),
      );

      expect(key.isStaleForBuildId('11'), isTrue);
      expect(key.isStaleForBuildId('10'), isFalse);
      expect(key.isStaleForBuildId('z'), isFalse); // 35 < 36
      expect(key.isStaleForBuildId(null), isFalse);
      expect(key.isStaleForBuildId(''), isFalse);
      expect(key.isStaleForBuildId('not-a-build!'), isFalse);
    });
  });
}
