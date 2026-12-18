import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native_method_channel.dart';
import 'package:kuron_native/src/jni/kuron_jni_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('KuronJniBridge.parseSystemInfoEnvelope', () {
    test('ok envelope returns data map', () {
      final data = KuronJniBridge.parseSystemInfoEnvelope(
        jsonEncode({
          'ok': true,
          'data': {'total': 100, 'available': 40, 'used': 60, 'percent': 60},
        }),
      );
      expect(data['total'], 100);
      expect(data['percent'], 60);
    });

    test('error envelope throws PlatformException with code', () {
      expect(
        () => KuronJniBridge.parseSystemInfoEnvelope(
          jsonEncode({
            'ok': false,
            'code': 'INVALID_TYPE',
            'message': 'Unknown info type: bogus',
          }),
        ),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'INVALID_TYPE',
          ),
        ),
      );
    });

    test('SYSTEM_INFO_FAILED maps through', () {
      expect(
        () => KuronJniBridge.parseSystemInfoEnvelope(
          jsonEncode({
            'ok': false,
            'code': 'SYSTEM_INFO_FAILED',
            'message': 'boom',
          }),
        ),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'SYSTEM_INFO_FAILED',
          ),
        ),
      );
    });
  });

  group('getSystemInfo useJni seam', () {
    const channel = MethodChannel('kuron_native');
    late MethodChannelKuronNative platform;

    setUp(() {
      KuronJniBridge.useJni = false;
      platform = MethodChannelKuronNative();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getSystemInfo') {
              return {'total': 8, 'percent': 50};
            }
            return null;
          });
    });

    tearDown(() {
      KuronJniBridge.useJni = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('useJni=false falls back to MethodChannel on host', () async {
      final result = await platform.getSystemInfo('ram');
      expect(result?['total'], 8);
    });

    test(
      'useJni=true on host falls back to MethodChannel (no JNI crash)',
      () async {
        KuronJniBridge.useJni = true;
        final result = await platform.getSystemInfo('ram');
        expect(result?['total'], 8);
      },
    );
  });
}
