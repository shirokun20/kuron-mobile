import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native_method_channel.dart';
import 'package:kuron_native/src/jni/kuron_jni_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('KuronJniBridge.parseDetectBubblesEnvelope', () {
    test('null data preserves null (vs empty list)', () {
      expect(
        KuronJniBridge.parseDetectBubblesEnvelope(
          jsonEncode({'ok': true, 'data': null}),
        ),
        isNull,
      );
    });

    test('empty list stays empty', () {
      expect(
        KuronJniBridge.parseDetectBubblesEnvelope(
          jsonEncode({'ok': true, 'data': []}),
        ),
        isEmpty,
      );
    });

    test('boxes keep int coordinates, confidence, kind and shape', () {
      final parsed = KuronJniBridge.parseDetectBubblesEnvelope(
        jsonEncode({
          'ok': true,
          'data': [
            {
              'x': 10,
              'y': 20,
              'w': 100,
              'h': 50,
              'confidence': 0.87,
              'kind': 'balloon',
              'shape': [
                [10, 20],
                [110, 20],
                [110, 70],
              ],
            },
            {'x': 200, 'y': 300, 'w': 80, 'h': 60, 'confidence': 0.31},
          ],
        }),
      );
      expect(parsed, isNotNull);
      expect(parsed!.length, 2);
      final first = parsed.first;
      expect(first['x'], 10);
      expect(first['x'], isA<int>());
      expect(first['confidence'], 0.87);
      expect(first['kind'], 'balloon');
      expect(first['shape'], [
        [10, 20],
        [110, 20],
        [110, 70],
      ]);
      expect(parsed[1].containsKey('shape'), isFalse);
    });

    test('MODEL_NOT_DOWNLOADED maps to PlatformException', () {
      expect(
        () => KuronJniBridge.parseDetectBubblesEnvelope(
          jsonEncode({
            'ok': false,
            'code': 'MODEL_NOT_DOWNLOADED',
            'message': 'not downloaded',
          }),
        ),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'MODEL_NOT_DOWNLOADED',
          ),
        ),
      );
    });

    test('DETECTION_FAILED and INVALID_ARGS map through', () {
      for (final code in ['DETECTION_FAILED', 'INVALID_ARGS']) {
        expect(
          () => KuronJniBridge.parseDetectBubblesEnvelope(
            jsonEncode({'ok': false, 'code': code, 'message': 'm'}),
          ),
          throwsA(isA<PlatformException>().having((e) => e.code, 'code', code)),
        );
      }
    });
  });

  group('detectBubbles useJni seam', () {
    const channel = MethodChannel('kuron_native');
    late MethodChannelKuronNative platform;

    setUp(() {
      KuronJniBridge.useJni = false;
      platform = MethodChannelKuronNative();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'detectBubbles') {
              return [
                {'x': 1, 'y': 2, 'w': 3, 'h': 4, 'confidence': 0.5},
              ];
            }
            return null;
          });
    });

    tearDown(() {
      KuronJniBridge.useJni = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('useJni=false returns channel list', () async {
      final result = await platform.detectBubbles(
        imageBytes: Uint8List.fromList([1, 2, 3]),
        imageWidth: 100,
        imageHeight: 100,
      );
      expect(result?.length, 1);
    });

    test('useJni=true on host falls back to MethodChannel', () async {
      KuronJniBridge.useJni = true;
      final result = await platform.detectBubbles(
        imageBytes: Uint8List.fromList([1, 2, 3]),
        imageWidth: 100,
        imageHeight: 100,
      );
      expect(result?.length, 1);
    });

    test('channel null response preserves null', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => null);
      final result = await platform.detectBubbles(
        imageBytes: Uint8List.fromList([1]),
        imageWidth: 1,
        imageHeight: 1,
      );
      expect(result, isNull);
    });
  });
}
