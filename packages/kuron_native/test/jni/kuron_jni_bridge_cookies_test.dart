import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native_method_channel.dart';
import 'package:kuron_native/src/jni/kuron_jni_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('cookie envelopes', () {
    test('setCookies ok envelope returns true', () {
      expect(
        KuronJniBridge.parseSetCookiesEnvelope(
          jsonEncode({'ok': true, 'data': true}),
        ),
        isTrue,
      );
    });

    test('setCookies error envelope throws SET_COOKIES_FAILED', () {
      expect(
        () => KuronJniBridge.parseSetCookiesEnvelope(
          jsonEncode({
            'ok': false,
            'code': 'SET_COOKIES_FAILED',
            'message': 'boom',
          }),
        ),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'SET_COOKIES_FAILED',
          ),
        ),
      );
    });

    test('getCookies ok envelope returns jar (empty string preserved)', () {
      expect(
        KuronJniBridge.parseGetCookiesEnvelope(
          jsonEncode({'ok': true, 'data': ''}),
        ),
        '',
      );
      expect(
        KuronJniBridge.parseGetCookiesEnvelope(
          jsonEncode({'ok': true, 'data': 'a=1; b=2'}),
        ),
        'a=1; b=2',
      );
    });

    test('getCookies error envelope throws GET_COOKIES_FAILED', () {
      expect(
        () => KuronJniBridge.parseGetCookiesEnvelope(
          jsonEncode({
            'ok': false,
            'code': 'GET_COOKIES_FAILED',
            'message': 'boom',
          }),
        ),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'GET_COOKIES_FAILED',
          ),
        ),
      );
    });
  });

  group('cookies useJni seam', () {
    const channel = MethodChannel('kuron_native');
    late MethodChannelKuronNative platform;

    setUp(() {
      KuronJniBridge.useJni = false;
      platform = MethodChannelKuronNative();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'setCookies') return true;
            if (call.method == 'getCookies') return 'a=1';
            return null;
          });
    });

    tearDown(() {
      KuronJniBridge.useJni = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('useJni=false routes set/getCookies through MethodChannel', () async {
      expect(
        await platform.setCookies(url: 'https://x.com', cookies: 'a=1'),
        isTrue,
      );
      expect(await platform.getCookies(url: 'https://x.com'), 'a=1');
    });

    test('useJni=true on host falls back to MethodChannel', () async {
      KuronJniBridge.useJni = true;
      expect(
        await platform.setCookies(url: 'https://x.com', cookies: 'a=1'),
        isTrue,
      );
      expect(await platform.getCookies(url: 'https://x.com'), 'a=1');
    });
  });
}
