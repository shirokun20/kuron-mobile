import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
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

  group('ImageCacheService.buildSanitizedFetchFailureMessage', () {
    test('carries host/status/cf-mitigated only, never url secrets', () {
      final message = ImageCacheService.buildSanitizedFetchFailureMessage(
        url: 'https://cdn.mitaku.net/cover.jpg?token=SECRET&v=2',
        statusCode: 403,
        cfMitigated: true,
      );
      expect(message, contains('host=cdn.mitaku.net'));
      expect(message, contains('status=403'));
      expect(message, contains('cfMitigated=true'));
      expect(message, isNot(contains('SECRET')));
      expect(message, isNot(contains('token')));
      expect(message, isNot(contains('cover.jpg')));
      expect(message, isNot(contains('?')));
    });

    test('missing/invalid status and host degrade safely', () {
      final message = ImageCacheService.buildSanitizedFetchFailureMessage(
        url: 'not a valid url',
        statusCode: null,
        cfMitigated: false,
      );
      expect(message, contains('host=unknown'));
      expect(message, contains('status=none'));
      expect(message, contains('cfMitigated=false'));
      expect(message, isNot(contains('not a valid')));
    });

    test('credentialed static entries are partitioned by auth scope', () async {
      final service = ImageCacheService();
      const url = 'https://cdn.example.com/cover.jpg?token=SECRET';
      const scopeA = 'aaaa1111bbbb2222';
      const scopeB = 'cccc3333dddd4444';

      await service.cacheImage(
        url,
        testPng(),
        isStaticGif: true,
        authScope: scopeA,
      );
      // Anonymous and differently-scoped lookups must miss...
      expect(await service.getCachedImage(url, isStaticGif: true), isNull);
      expect(
        await service.getCachedImage(url, isStaticGif: true, authScope: scopeB),
        isNull,
      );
      // ...while the matching scope hits.
      expect(
        await service.getCachedImage(url, isStaticGif: true, authScope: scopeA),
        isNotNull,
      );

      // Anonymous entry is independent in the other direction too.
      await service.cacheImage(url, testPng(), isStaticGif: true);
      expect(await service.getCachedImage(url, isStaticGif: true), isNotNull);
    });

    test('static entries use versioned _static2 keys, never legacy', () async {
      final service = ImageCacheService();
      const url = 'https://cdn.example.com/versioned.jpg?token=SECRET';
      await service.cacheImage(url, testPng(), isStaticGif: true);

      final hash = sha256.convert(utf8.encode(url)).toString();
      final imagesDir = Directory('${tempDir.path}/images');
      expect(await File('${imagesDir.path}/${hash}_static2').exists(), isTrue);
      // Legacy URL-only key (may hold clearance-fetched bytes) is
      // orphaned unread.
      expect(await File('${imagesDir.path}/${hash}_static').exists(), isFalse);
    });

    test('out-of-range status is dropped, never echoed', () {
      final message = ImageCacheService.buildSanitizedFetchFailureMessage(
        url: 'https://cdn.example.com/a.jpg?x=SECRET',
        statusCode: 9999,
        cfMitigated: false,
      );
      expect(message, contains('status=none'));
      expect(message, isNot(contains('9999')));
      expect(message, isNot(contains('SECRET')));
    });
  });
}
