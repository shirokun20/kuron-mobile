import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/services/image_cache_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const kuronChannel = MethodChannel('kuron_native');
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  Uint8List testPng() {
    final image = img.Image(width: 16, height: 16);
    img.fill(image, color: img.ColorRgb8(10, 120, 200));
    return Uint8List.fromList(img.encodePng(image));
  }

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('image_cache_svc');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          if (call.method == 'getApplicationCacheDirectory') {
            return tempDir.path;
          }
          return null;
        });
    SharedPreferences.setMockInitialValues({});
    if (!getIt.isRegistered<Logger>()) {
      getIt.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kuronChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<String> writeLocalPage(String name) async {
    final file = File('${tempDir.path}/$name');
    await file.writeAsBytes(testPng());
    return file.path;
  }

  int previewTempCount() {
    return Directory.systemTemp
        .listSync()
        .where((e) => e.path.contains('kuron_preview_'))
        .length;
  }

  void mockDecodeSuccess(Uint8List nativePreview, {String? captureInput}) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kuronChannel, (call) async {
          if (call.method == 'decodeStaticPreviewFile') {
            final args = Map<String, dynamic>.from(call.arguments as Map);
            if (captureInput != null) {
              expect(args['inputPath'], captureInput);
            }
            await File(args['outputPath'] as String)
                .writeAsBytes(nativePreview);
            return true;
          }
          return null;
        });
  }

  group('getOrProcessStaticImage native fast-path', () {
    test(
      'native success caches native bytes with consistent metadata',
      () async {
        final source = await writeLocalPage('native_ok.png');
        final nativePreview = Uint8List.fromList(
          img.encodeJpg(img.Image(width: 4, height: 4), quality: 85),
        );
        mockDecodeSuccess(nativePreview, captureInput: source);

        final before = previewTempCount();
        final service = ImageCacheService(isAndroid: () => true);
        final file = await service.getOrProcessStaticImage(
          source,
          isLocalFile: true,
        );

        expect(file, isNotNull);
        expect(await file!.readAsBytes(), nativePreview);
        expect(previewTempCount(), before);

        // Metadata/cache behavior matches the Dart path: a fresh service
        // instance resolves the same entry from disk + metadata (no memory).
        final fresh = ImageCacheService(isAndroid: () => true);
        final cached = await fresh.getCachedImage(source, isStaticGif: true);
        expect(cached, isNotNull);
        expect(cached!.path, file.path);

        final stats = await fresh.getCacheStats();
        expect(stats['totalFiles'], 1);
      },
    );

    test('native false falls back to the compute isolate path', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kuronChannel, (call) async {
            if (call.method == 'decodeStaticPreviewFile') return false;
            return null;
          });

      final source = await writeLocalPage('native_false.png');
      final service = ImageCacheService(isAndroid: () => true);
      final file = await service.getOrProcessStaticImage(
        source,
        isLocalFile: true,
      );

      expect(file, isNotNull);
      expect(img.decodeImage(await file!.readAsBytes()), isNotNull);
    });

    test(
      'MissingPluginException falls back to the compute isolate path',
      () async {
        // No mock handler → MethodChannel throws MissingPluginException.
        final source = await writeLocalPage('native_missing.png');
        final service = ImageCacheService(isAndroid: () => true);
        final file = await service.getOrProcessStaticImage(
          source,
          isLocalFile: true,
        );

        expect(file, isNotNull);
        expect(img.decodeImage(await file!.readAsBytes()), isNotNull);
      },
    );

    test('non-Android never touches the channel', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kuronChannel, (call) async {
            throw StateError(
              'native channel must not be called off-Android: ${call.method}',
            );
          });

      final source = await writeLocalPage('dart_only.png');
      final service = ImageCacheService();
      final file = await service.getOrProcessStaticImage(
        source,
        isLocalFile: true,
      );

      expect(file, isNotNull);
      expect(img.decodeImage(await file!.readAsBytes()), isNotNull);
    });
  });
}
