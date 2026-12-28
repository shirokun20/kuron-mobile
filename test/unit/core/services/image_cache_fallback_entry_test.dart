// Real-entry-point coverage for the static image fallback:
// ImageCacheService.getOrProcessStaticImage -> Dio fetch, with a
// fake adapter. Pins (a) bounded sanitized failure diagnostics and
// (b) per-request-scope cache partitioning end to end.
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/services/image_cache_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CaptureOutput extends LogOutput {
  final List<String> lines = <String>[];

  @override
  void output(OutputEvent event) {
    lines.addAll(event.lines);
  }
}

class _FakeAdapter implements HttpClientAdapter {
  int calls = 0;
  bool fail403 = true;
  late Uint8List pngBytes;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    if (fail403) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.badResponse,
        response: Response<void>(
          requestOptions: options,
          statusCode: 403,
          headers: Headers.fromMap({
            'cf-mitigated': ['challenge'],
          }),
        ),
      );
    }
    return ResponseBody.fromBytes(pngBytes, 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory tempDir;
  late _CaptureOutput capture;
  late _FakeAdapter adapter;
  late ImageCacheService service;

  Uint8List testPng() {
    final image = img.Image(width: 16, height: 16);
    img.fill(image, color: img.ColorRgb8(10, 120, 200));
    return Uint8List.fromList(img.encodePng(image));
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('image_cache_fallback');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          if (call.method == 'getApplicationCacheDirectory') {
            return tempDir.path;
          }
          return null;
        });
    SharedPreferences.setMockInitialValues({});

    capture = _CaptureOutput();
    final logger = Logger(
      level: Level.all,
      printer: SimplePrinter(printTime: false),
      output: capture,
    );
    adapter = _FakeAdapter()..pngBytes = testPng();
    final dio = Dio(
      BaseOptions(
        responseType: ResponseType.bytes,
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
      ),
    )..httpClientAdapter = adapter;

    await getIt.reset();
    getIt.registerSingleton<Logger>(logger);
    getIt.registerSingleton<Dio>(dio);
    service = ImageCacheService();
  });

  tearDown(() async {
    await getIt.reset();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('403s log sanitized and bounded; cache partitions by scope', () async {
    const url = 'https://cdn.mitaku.net/cover.jpg?token=SECRET';
    const cookieHeaders = <String, String>{
      'Cookie': 'cf_clearance=SUPERSECRET',
      'User-Agent': 'UA-scope-a',
    };

    // Two failing premium-scope fetches: one bounded line each kind.
    expect(
      await service.getOrProcessStaticImage(url, headers: cookieHeaders),
      isNull,
    );
    expect(
      await service.getOrProcessStaticImage(url, headers: cookieHeaders),
      isNull,
    );
    expect(adapter.calls, 2);

    final fetchLines = capture.lines
        .where((l) => l.contains('image fetch failed'))
        .toList();
    expect(fetchLines, hasLength(1));
    expect(fetchLines.single, contains('host=cdn.mitaku.net'));
    expect(fetchLines.single, contains('status=403'));
    expect(fetchLines.single, contains('cfMitigated=true'));

    final processLines = capture.lines
        .where((l) => l.contains('image process failed'))
        .toList();
    expect(processLines, hasLength(1));

    for (final line in capture.lines) {
      expect(line, isNot(contains('SECRET')));
      expect(line, isNot(contains('SUPERSECRET')));
      expect(line, isNot(contains('token')));
      expect(line, isNot(contains('cover.jpg')));
    }

    // Success under cookie scope: fetched once, then auth-cache hit.
    adapter.fail403 = false;
    expect(
      await service.getOrProcessStaticImage(url, headers: cookieHeaders),
      isNotNull,
    );
    expect(adapter.calls, 3);
    expect(
      await service.getOrProcessStaticImage(url, headers: cookieHeaders),
      isNotNull,
    );
    expect(adapter.calls, 3);

    // Anonymous request must NOT reuse the clearance-fetched entry.
    expect(await service.getOrProcessStaticImage(url), isNotNull);
    expect(adapter.calls, 4);
    // Anonymous entry then hits its own namespace.
    expect(await service.getOrProcessStaticImage(url), isNotNull);
    expect(adapter.calls, 4);

    // A different clearance value is a different request scope.
    expect(
      await service.getOrProcessStaticImage(
        url,
        headers: const {
          'Cookie': 'cf_clearance=OTHERSECRET',
          'User-Agent': 'UA-scope-a',
        },
      ),
      isNotNull,
    );
    expect(adapter.calls, 5);

    // Serialization-collision pair: `Cookie: a=1&X=y` must NOT share a
    // scope with `Cookie: a=1` + separate `X: y` header (the old plain
    // `k=v&...` join serialized both identically).
    expect(
      await service.getOrProcessStaticImage(
        url,
        headers: const {'Cookie': 'a=1&X=y'},
      ),
      isNotNull,
    );
    expect(adapter.calls, 6);
    expect(
      await service.getOrProcessStaticImage(
        url,
        headers: const {'Cookie': 'a=1&X=y'},
      ),
      isNotNull,
    );
    expect(adapter.calls, 6);
    expect(
      await service.getOrProcessStaticImage(
        url,
        headers: const {'Cookie': 'a=1', 'X': 'y'},
      ),
      isNotNull,
    );
    expect(adapter.calls, 7);
  });
}
