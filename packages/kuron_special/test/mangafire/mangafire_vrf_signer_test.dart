import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/mangafire/mangafire_vrf_signer.dart';

Uint8List _hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

void main() {
  const testSignKeyHex =
      '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
  const testDataKeyHex =
      'ffeeddccbbaa99887766554433221100ffeeddccbbaa99887766554433221100';

  group('MangafireKeys', () {
    test(
      'isValid accepts well-formed keys with 16/24/32-byte AES data key',
      () {
        const k32 = MangafireKeys(
          prefix: 'v1',
          signKeyHex: testSignKeyHex,
          dataKeyHex: testDataKeyHex,
        );
        expect(k32.isValid, isTrue);

        final k16 = MangafireKeys(
          prefix: 'v1',
          signKeyHex: testSignKeyHex,
          dataKeyHex: testDataKeyHex.substring(0, 32),
        );
        expect(k16.isValid, isTrue);

        final k24 = MangafireKeys(
          prefix: 'v1',
          signKeyHex: testSignKeyHex,
          dataKeyHex: testDataKeyHex.substring(0, 48),
        );
        expect(k24.isValid, isTrue);
      },
    );

    test(
      'isValid rejects empty prefix, odd/invalid hex, or invalid dataKey size',
      () {
        expect(
          const MangafireKeys(
            prefix: '',
            signKeyHex: testSignKeyHex,
            dataKeyHex: testDataKeyHex,
          ).isValid,
          isFalse,
        );
        expect(
          const MangafireKeys(
            prefix: 'v1',
            signKeyHex: 'abc',
            dataKeyHex: testDataKeyHex,
          ).isValid,
          isFalse,
        );
        expect(
          const MangafireKeys(
            prefix: 'v1',
            signKeyHex: 'zz11',
            dataKeyHex: testDataKeyHex,
          ).isValid,
          isFalse,
        );
        expect(
          const MangafireKeys(
            prefix: 'v1',
            signKeyHex: '',
            dataKeyHex: testDataKeyHex,
          ).isValid,
          isFalse,
        );
        expect(
          const MangafireKeys(
            prefix: 'v1',
            signKeyHex: testSignKeyHex,
            dataKeyHex: '0011223344556677',
          ).isValid,
          isFalse,
        );
      },
    );

    test('fromJson parses upstream {prefix, sign, data} payload', () {
      final keys = MangafireKeys.fromJson({
        'prefix': 'mf2',
        'sign': testSignKeyHex,
        'data': testDataKeyHex,
      });
      expect(keys.prefix, 'mf2');
      expect(keys.signKeyHex, testSignKeyHex);
      expect(keys.dataKeyHex, testDataKeyHex);
      expect(keys.isValid, isTrue);
    });
  });

  group('MangafireClockSync', () {
    test('computes exact offset from RFC 1123 Date header', () {
      final sync = MangafireClockSync();
      final localNow = DateTime.utc(2026, 12, 26, 12, 0, 0);
      sync.updateFromDateHeader(
        'Sat, 26 Dec 2026 12:15:00 GMT',
        localNow: localNow,
      );
      expect(sync.serverTimeOffset, const Duration(minutes: 15));
    });

    test(
      'leaves offset unchanged for null, empty, or malformed Date header',
      () {
        final sync = MangafireClockSync();
        final localNow = DateTime.utc(2026, 12, 26, 12, 0, 0);
        sync.updateFromDateHeader(
          'Sat, 26 Dec 2026 12:05:00 GMT',
          localNow: localNow,
        );
        expect(sync.serverTimeOffset, const Duration(minutes: 5));

        sync.updateFromDateHeader(null, localNow: localNow);
        expect(sync.serverTimeOffset, const Duration(minutes: 5));

        sync.updateFromDateHeader('', localNow: localNow);
        expect(sync.serverTimeOffset, const Duration(minutes: 5));

        sync.updateFromDateHeader('not-a-date', localNow: localNow);
        expect(sync.serverTimeOffset, const Duration(minutes: 5));
      },
    );

    test(
      'currentPeriod returns base-36 of floor((nowMs + offsetMs) / 600000)',
      () {
        final sync = MangafireClockSync();
        final localNow = DateTime.utc(2026, 12, 26, 12, 0, 0);
        sync.updateFromDateHeader(
          'Sat, 26 Dec 2026 12:20:00 GMT',
          localNow: localNow,
        );
        final expectedMs =
            localNow.millisecondsSinceEpoch +
            const Duration(minutes: 20).inMilliseconds;
        final expectedPeriod = (expectedMs ~/ 600000).toRadixString(36);
        expect(sync.currentPeriod(localNow: localNow), expectedPeriod);
      },
    );
  });

  group('MangafireVrfSigner', () {
    test('signs path and query matching independent HMAC-SHA256 vector', () {
      final sync = MangafireClockSync();
      final localNow = DateTime.utc(2026, 12, 26, 12, 0, 0);
      sync.updateFromDateHeader(
        'Sat, 26 Dec 2026 12:10:00 GMT',
        localNow: localNow,
      );

      const keys = MangafireKeys(
        prefix: 'mf2',
        signKeyHex: testSignKeyHex,
        dataKeyHex: testDataKeyHex,
      );
      final signer = MangafireVrfSigner(keys, clockSync: sync);

      const path = '/api/v2/titles';
      const query = 'languages%5B%5D=en&page=1&limit=50';
      final period = sync.currentPeriod(localNow: localNow);
      final mac = Hmac(
        sha256,
        _hexToBytes(testSignKeyHex),
      ).convert(utf8.encode('$period\n$path?$query')).bytes;
      final expectedSig = base64Url
          .encode(mac)
          .replaceAll('=', '')
          .substring(0, 16);

      final vrf = signer.sign(path, query, localNow: localNow);
      expect(vrf, 'mf2.$period.$expectedSig');
    });

    test('omits trailing question mark when query is empty', () {
      final sync = MangafireClockSync();
      final localNow = DateTime.utc(2026, 12, 26, 12, 0, 0);
      const keys = MangafireKeys(
        prefix: 'mf2',
        signKeyHex: testSignKeyHex,
        dataKeyHex: testDataKeyHex,
      );
      final signer = MangafireVrfSigner(keys, clockSync: sync);

      const path = '/api/v2/filter-options';
      final period = sync.currentPeriod(localNow: localNow);
      final mac = Hmac(
        sha256,
        _hexToBytes(testSignKeyHex),
      ).convert(utf8.encode('$period\n$path')).bytes;
      final expectedSig = base64Url
          .encode(mac)
          .replaceAll('=', '')
          .substring(0, 16);

      expect(
        signer.sign(path, '', localNow: localNow),
        'mf2.$period.$expectedSig',
      );
    });

    test('throws ArgumentError when constructed with invalid keys', () {
      expect(
        () => MangafireVrfSigner(
          const MangafireKeys(
            prefix: '',
            signKeyHex: testSignKeyHex,
            dataKeyHex: testDataKeyHex,
          ),
        ),
        throwsArgumentError,
      );
    });
  });
}
