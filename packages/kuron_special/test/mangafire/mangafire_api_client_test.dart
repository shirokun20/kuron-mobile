import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/mangafire/mangafire_api_client.dart';
import 'package:kuron_special/src/mangafire/mangafire_vrf_signer.dart';
import 'package:kuron_special/src/webview_proxy/webview_proxy_engine.dart';
import 'package:pointycastle/export.dart';

const _signKeyHex =
    '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
const _dataKeyHex =
    'ffeeddccbbaa99887766554433221100ffeeddccbbaa99887766554433221100';

const _keysV1 = MangafireKeys(
  prefix: 'v1',
  signKeyHex: _signKeyHex,
  dataKeyHex: _dataKeyHex,
);
const _keysV2 = MangafireKeys(
  prefix: 'v2',
  signKeyHex:
      '11223344556677889900aabbccddeeff11223344556677889900aabbccddeeff',
  dataKeyHex: _dataKeyHex,
);

Uint8List _encryptXEnc1(String jsonText, Uint8List keyBytes) {
  final iv = Uint8List.fromList(List<int>.generate(12, (i) => i + 10));
  final compressed = Uint8List.fromList(
    ZLibCodec(raw: true).encode(utf8.encode(jsonText)),
  );
  final cipher = GCMBlockCipher(AESEngine())
    ..init(true, AEADParameters(KeyParameter(keyBytes), 128, iv, Uint8List(0)));
  final cipherTextWithTag = cipher.process(compressed);
  final out = Uint8List(iv.length + cipherTextWithTag.length);
  out.setRange(0, iv.length, iv);
  out.setRange(iv.length, out.length, cipherTextWithTag);
  return out;
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._handler);

  final ResponseBody Function(RequestOptions options) _handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  Dio makeDio(_FakeAdapter adapter) {
    final dio = Dio();
    dio.httpClientAdapter = adapter;
    return dio;
  }

  group('MangafireApiClient', () {
    test(
      'returns null when getKeys returns null (graceful fallback)',
      () async {
        final adapter = _FakeAdapter(
          (_) => ResponseBody.fromBytes(utf8.encode('{}'), 200),
        );
        final client = MangafireApiClient(
          dio: makeDio(adapter),
          baseUrl: 'https://mangafire.to',
          clockSync: MangafireClockSync(),
          getKeys: () => null,
        );

        final result = await client.getJson('/api/v2/titles');
        expect(result, isNull);
        expect(adapter.requests, isEmpty);
      },
    );

    test('signs request with vrf, sends Accept: application/json, followRedirects: false, '
        'syncs Date header, and decrypts x-enc: 1 response', () async {
      final adapter = _FakeAdapter((options) {
        final bytes = _encryptXEnc1(
          '{"data":[{"hid":"abc","title":"One Piece"}]}',
          _keysV1.dataKeyBytes,
        );
        return ResponseBody.fromBytes(
          bytes,
          200,
          headers: {
            'content-type': ['application/octet-stream'],
            'x-enc': ['1'],
            'date': ['Sat, 26 Dec 2026 12:30:00 GMT'],
          },
        );
      });
      final clockSync = MangafireClockSync();
      final fixedNow = DateTime.utc(2026, 12, 26, 12, 0, 0);
      final client = MangafireApiClient(
        dio: makeDio(adapter),
        baseUrl: 'https://mangafire.to',
        clockSync: clockSync,
        getKeys: () => _keysV1,
        localNowProvider: () => fixedNow,
      );

      final res = await client.getJson(
        '/api/v2/titles',
        queryParameters: {'page': '1', 'limit': '50'},
      );

      expect(res?['data'], isA<List>());
      expect((res!['data'] as List).first['hid'], 'abc');
      expect(clockSync.serverTimeOffset, const Duration(minutes: 30));

      expect(adapter.requests, hasLength(1));
      final req = adapter.requests.single;
      expect(req.followRedirects, isFalse);
      expect(req.headers['Accept'], 'application/json');
      expect(req.uri.queryParameters['vrf'], startsWith('v1.'));
      final vrfParts = req.uri.queryParameters['vrf']!.split('.');
      expect(vrfParts, hasLength(3));
      expect(vrfParts[2], hasLength(16));
    });

    test(
      'retries exactly once on 403 key_retired with refreshed keys',
      () async {
        var calls = 0;
        var refreshCalls = 0;
        MangafireKeys currentKeys = _keysV1;

        final adapter = _FakeAdapter((options) {
          calls++;
          if (calls == 1) {
            return ResponseBody.fromBytes(
              utf8.encode('{"error":"key_retired"}'),
              403,
              headers: {
                'content-type': ['application/json'],
                'date': ['Sat, 26 Dec 2026 12:00:00 GMT'],
              },
            );
          }
          return ResponseBody.fromBytes(
            utf8.encode('{"data":{"ok":true}}'),
            200,
            headers: {
              'content-type': ['application/json'],
            },
          );
        });

        final client = MangafireApiClient(
          dio: makeDio(adapter),
          baseUrl: 'https://mangafire.to',
          clockSync: MangafireClockSync(),
          getKeys: () => currentKeys,
          refreshKeys: () async {
            refreshCalls++;
            currentKeys = _keysV2;
            return currentKeys;
          },
        );

        final res = await client.getJson('/api/v2/filter-options');
        expect(res?['data']?['ok'], isTrue);
        expect(calls, 2);
        expect(refreshCalls, 1);
        expect(
          adapter.requests[0].uri.queryParameters['vrf'],
          startsWith('v1.'),
        );
        expect(
          adapter.requests[1].uri.queryParameters['vrf'],
          startsWith('v2.'),
        );
      },
    );

    test('stops after 1 retry when 403 key_retired persists', () async {
      var calls = 0;
      var refreshCalls = 0;
      final adapter = _FakeAdapter((_) {
        calls++;
        return ResponseBody.fromBytes(
          utf8.encode('{"error":"key_retired"}'),
          403,
          headers: {
            'content-type': ['application/json'],
          },
        );
      });

      final client = MangafireApiClient(
        dio: makeDio(adapter),
        baseUrl: 'https://mangafire.to',
        clockSync: MangafireClockSync(),
        getKeys: () => _keysV1,
        refreshKeys: () async {
          refreshCalls++;
          return _keysV2;
        },
      );

      await expectLater(
        () => client.getJson('/api/v2/titles'),
        throwsA(isA<FormatException>()),
      );
      expect(calls, 2);
      expect(refreshCalls, 1);
    });

    test('throws WebViewChallengeException immediately (0 retries) on 403 CF HTML or captcha_required', () async {
      var refreshCalls = 0;
      final cfAdapter = _FakeAdapter(
        (_) => ResponseBody.fromBytes(
          utf8.encode(
            '<html><title>Just a moment...</title><div class="cf-turnstile"></div></html>',
          ),
          403,
          headers: {
            'content-type': ['text/html'],
          },
        ),
      );
      final cfClient = MangafireApiClient(
        dio: makeDio(cfAdapter),
        baseUrl: 'https://mangafire.to',
        clockSync: MangafireClockSync(),
        getKeys: () => _keysV1,
        refreshKeys: () async {
          refreshCalls++;
          return _keysV2;
        },
      );

      await expectLater(
        () => cfClient.getJson('/api/v2/titles'),
        throwsA(isA<WebViewChallengeException>()),
      );
      expect(cfAdapter.requests, hasLength(1));
      expect(refreshCalls, 0);

      final capAdapter = _FakeAdapter(
        (_) => ResponseBody.fromBytes(
          utf8.encode(
            '{"error":"captcha_required","challenge_path":"/@waf/challenge"}',
          ),
          403,
          headers: {
            'content-type': ['application/json'],
          },
        ),
      );
      final capClient = MangafireApiClient(
        dio: makeDio(capAdapter),
        baseUrl: 'https://mangafire.to',
        clockSync: MangafireClockSync(),
        getKeys: () => _keysV1,
        refreshKeys: () async {
          refreshCalls++;
          return _keysV2;
        },
      );

      await expectLater(
        () => capClient.getJson('/api/v2/titles'),
        throwsA(isA<WebViewChallengeException>()),
      );
      expect(capAdapter.requests, hasLength(1));
      expect(refreshCalls, 0);

      final rateLimitAdapter = _FakeAdapter(
        (_) => ResponseBody.fromBytes(
          utf8.encode(
            '{"error":"captcha_required","challenge_path":"/@waf/custom"}',
          ),
          429,
          headers: {
            'content-type': ['application/json'],
          },
        ),
      );
      final rateLimitClient = MangafireApiClient(
        dio: makeDio(rateLimitAdapter),
        baseUrl: 'https://mangafire.to',
        clockSync: MangafireClockSync(),
        getKeys: () => _keysV1,
        refreshKeys: () async {
          refreshCalls++;
          return _keysV2;
        },
      );

      await expectLater(
        () => rateLimitClient.getJson('/api/v2/titles'),
        throwsA(
          isA<WebViewChallengeException>().having(
            (e) => e.challengePath,
            'challengePath',
            '/@waf/custom',
          ),
        ),
      );
      expect(rateLimitAdapter.requests, hasLength(1));
      expect(refreshCalls, 0);

      final serviceUnavailableAdapter = _FakeAdapter(
        (_) => ResponseBody.fromBytes(
          utf8.encode(
            '{"error":"captcha_required","challenge_path":"/@waf/503"}',
          ),
          503,
          headers: {
            'content-type': ['application/json'],
          },
        ),
      );
      final serviceUnavailableClient = MangafireApiClient(
        dio: makeDio(serviceUnavailableAdapter),
        baseUrl: 'https://mangafire.to',
        clockSync: MangafireClockSync(),
        getKeys: () => _keysV1,
        refreshKeys: () async {
          refreshCalls++;
          return _keysV2;
        },
      );

      await expectLater(
        () => serviceUnavailableClient.getJson('/api/v2/titles'),
        throwsA(
          isA<WebViewChallengeException>().having(
            (e) => e.challengePath,
            'challengePath',
            '/@waf/503',
          ),
        ),
      );
      expect(serviceUnavailableAdapter.requests, hasLength(1));
      expect(refreshCalls, 0);
    });

    test('supports chapters, volumes, recommendations, filter-options, and bounded pagination', () async {
      final adapter = _FakeAdapter((options) {
        final path = options.uri.path;
        if (path == '/api/v2/titles/hid1/chapters') {
          final page = int.parse(options.uri.queryParameters['page'] ?? '1');
          return ResponseBody.fromBytes(
            utf8.encode(
              jsonEncode({
                'data': [
                  {'id': page * 10, 'number': page},
                ],
                'meta': {'current_page': page, 'last_page': 3},
              }),
            ),
            200,
            headers: {
              'content-type': ['application/json'],
            },
          );
        }
        return ResponseBody.fromBytes(
          utf8.encode(jsonEncode({'data': []})),
          200,
          headers: {
            'content-type': ['application/json'],
          },
        );
      });

      final client = MangafireApiClient(
        dio: makeDio(adapter),
        baseUrl: 'https://mangafire.to',
        clockSync: MangafireClockSync(),
        getKeys: () => _keysV1,
      );

      final chapters = await client.fetchAllChaptersOrVolumes(
        hid: 'hid1',
        isVolume: false,
        language: 'en',
        limit: 200,
        maxPages: 2,
      );
      expect(chapters, hasLength(2));
      expect(adapter.requests[0].uri.queryParameters['limit'], '200');
      expect(adapter.requests[0].uri.queryParameters['language'], 'en');
      expect(adapter.requests[0].uri.queryParameters['order'], 'desc');
      expect(adapter.requests[0].uri.queryParameters['with_total'], '1');
      expect(adapter.requests, hasLength(2)); // bounded by maxPages: 2

      await client.fetchRecommendations('hid1', language: 'en');
      await client.fetchFilterOptions();
      await client.fetchAllChaptersOrVolumes(
        hid: 'hid1',
        isVolume: true,
        language: 'en',
      );
      expect(
        adapter.requests.any(
          (r) => r.uri.path == '/api/v2/titles/hid1/recommendations',
        ),
        isTrue,
      );
      expect(
        adapter.requests.any((r) => r.uri.path == '/api/v2/filter-options'),
        isTrue,
      );
      expect(
        adapter.requests.any(
          (r) => r.uri.path == '/api/v2/titles/hid1/volumes',
        ),
        isTrue,
      );
    });
  });
}
