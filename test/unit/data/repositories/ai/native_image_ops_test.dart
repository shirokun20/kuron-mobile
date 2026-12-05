import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nhasixapp/data/repositories/ai/fallback_image_handler.dart';
import 'package:nhasixapp/data/repositories/ai/mosaic_builder.dart';
import 'package:nhasixapp/domain/entities/ai_translation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('kuron_native');

  Uint8List testJpg({int width = 200, int height = 120}) {
    final page = img.Image(width: width, height: height);
    img.fill(page, color: img.ColorRgb8(200, 220, 240));
    return Uint8List.fromList(img.encodeJpg(page, quality: 90));
  }

  int tempFileCount(String prefix) {
    return Directory.systemTemp
        .listSync()
        .where((e) => e.path.contains('kuron_$prefix'))
        .length;
  }

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('native_ops_test');
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('FallbackImageHandler.compressPageFile', () {
    test('native success returns native bytes with 1280/85 args', () async {
      final nativeBytes = Uint8List.fromList([10, 20, 30, 40]);
      Map<String, dynamic>? seenArgs;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'compressImageFile') {
              seenArgs = Map<String, dynamic>.from(call.arguments as Map);
              await File(seenArgs!['outputPath'] as String)
                  .writeAsBytes(nativeBytes);
              return true;
            }
            return null;
          });

      final before = tempFileCount('compress');
      final handler = FallbackImageHandler(isAndroid: () => true);
      final out = await handler.compressPageFile(
        '/nonexistent/in.jpg',
        fallbackBytes: testJpg(),
      );

      expect(out, nativeBytes);
      expect(seenArgs!['inputPath'], '/nonexistent/in.jpg');
      expect(seenArgs!['maxDimension'], FallbackImageHandler.maxDimension);
      expect(seenArgs!['maxDimension'], 1280);
      expect(seenArgs!['quality'], 85);
      expect(tempFileCount('compress'), before);
    });

    test('native false falls back to pure-Dart compressPage', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'compressImageFile') return false;
            return null;
          });

      final input = testJpg();
      final handler = FallbackImageHandler(isAndroid: () => true);
      final out = await handler.compressPageFile(
        '/nonexistent/in.jpg',
        fallbackBytes: input,
      );

      expect(out, FallbackImageHandler().compressPage(input));
    });

    test('MissingPluginException falls back to reading the file', () async {
      // No mock handler → MethodChannel throws MissingPluginException.
      final input = testJpg();
      final inputFile = File('${tempDir.path}/page.jpg');
      await inputFile.writeAsBytes(input);

      final handler = FallbackImageHandler(isAndroid: () => true);
      final out = await handler.compressPageFile(inputFile.path);

      expect(out, FallbackImageHandler().compressPage(input));
    });

    test('non-Android never touches the channel', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw StateError(
              'native channel must not be called off-Android: ${call.method}',
            );
          });

      final input = testJpg();
      final handler = FallbackImageHandler();
      final out = await handler.compressPageFile(
        '/nonexistent/in.jpg',
        fallbackBytes: input,
      );

      expect(out, handler.compressPage(input));
    });
  });

  group('MosaicBuilder.buildMosaicFromFile', () {
    const boxes = [BubbleBoxLike(10, 10, 30, 20)];

    test('native success maps high tier to 85%/2MB boxes', () async {
      final nativeBytes = Uint8List.fromList([7, 7, 7]);
      Map<String, dynamic>? seenArgs;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'buildBubbleMosaicFile') {
              seenArgs = Map<String, dynamic>.from(call.arguments as Map);
              await File(seenArgs!['outputPath'] as String)
                  .writeAsBytes(nativeBytes);
              return true;
            }
            return null;
          });

      final before = tempFileCount('mosaic');
      final builder = MosaicBuilder(isAndroid: () => true);
      final out = await builder.buildMosaicFromFile(
        '/nonexistent/in.jpg',
        boxes,
        fallbackBytes: testJpg(),
      );

      expect(out, nativeBytes);
      expect(seenArgs!['inputPath'], '/nonexistent/in.jpg');
      expect(seenArgs!['quality'], 85);
      expect(seenArgs!['capBytes'], 2 * 1024 * 1024);
      expect(
        seenArgs!['boxes'],
        equals([
          {'x': 10, 'y': 10, 'w': 30, 'h': 20},
        ]),
      );
      expect(tempFileCount('mosaic'), before);
    });

    test('native success maps low tier to 75%/1MB', () async {
      final nativeBytes = Uint8List.fromList([8, 8]);
      Map<String, dynamic>? seenArgs;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'buildBubbleMosaicFile') {
              seenArgs = Map<String, dynamic>.from(call.arguments as Map);
              await File(seenArgs!['outputPath'] as String)
                  .writeAsBytes(nativeBytes);
              return true;
            }
            return null;
          });

      final builder = MosaicBuilder(isAndroid: () => true);
      final out = await builder.buildMosaicFromFile(
        '/nonexistent/in.jpg',
        boxes,
        quality: MosaicQuality.low,
        fallbackBytes: testJpg(),
      );

      expect(out, nativeBytes);
      expect(seenArgs!['quality'], 75);
      expect(seenArgs!['capBytes'], 1 * 1024 * 1024);
    });

    test('native false falls back to pure-Dart buildMosaic', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'buildBubbleMosaicFile') return false;
            return null;
          });

      final input = testJpg();
      final builder = MosaicBuilder(isAndroid: () => true);
      final out = await builder.buildMosaicFromFile(
        '/nonexistent/in.jpg',
        boxes,
        quality: MosaicQuality.low,
        fallbackBytes: input,
      );

      expect(
        out,
        MosaicBuilder().buildMosaic(input, boxes, quality: MosaicQuality.low),
      );
    });

    test('MissingPluginException falls back to reading the file', () async {
      // No mock handler → MethodChannel throws MissingPluginException.
      final input = testJpg();
      final inputFile = File('${tempDir.path}/page.jpg');
      await inputFile.writeAsBytes(input);

      final builder = MosaicBuilder(isAndroid: () => true);
      final out = await builder.buildMosaicFromFile(inputFile.path, boxes);

      expect(out, MosaicBuilder().buildMosaic(input, boxes));
    });

    test('non-Android never touches the channel', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw StateError(
              'native channel must not be called off-Android: ${call.method}',
            );
          });

      final input = testJpg();
      final out = await MosaicBuilder().buildMosaicFromFile(
        '/nonexistent/in.jpg',
        boxes,
        fallbackBytes: input,
      );

      expect(out, MosaicBuilder().buildMosaic(input, boxes));
    });
  });
}
