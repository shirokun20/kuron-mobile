import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native_platform_interface.dart';
import 'package:kuron_native/widgets/animated_webp_view.dart';
import 'package:material_ui/material_ui.dart';

class _FakeThumbnailPlatform extends KuronNativePlatform {
  _FakeThumbnailPlatform({this.respond, this.error, this.hold});

  /// Settled value per request id.
  final Object? Function(String requestId)? respond;

  /// Platform error to raise per request id (e.g. LIMIT_EXCEEDED).
  final PlatformException? Function(String requestId)? error;

  /// When true, the request stays in-flight until [completeAll].
  final bool Function(String requestId)? hold;

  final Map<String, Completer<Object?>> pending = {};
  final List<String> cancels = [];
  final List<String> seenTargetWidths = [];

  @override
  Future<Object?> getThumbnailForWebP({
    required String url,
    String? filePath,
    Map<String, String> headers = const {},
    String? requestId,
    int? targetWidth,
    Function(int receivedBytes, int? totalBytes)? onProgress,
  }) {
    final id = requestId ?? 'unknown';
    if (targetWidth != null) seenTargetWidths.add('$id:$targetWidth');
    final raised = error?.call(id);
    if (raised != null) return Future<Object?>.error(raised);
    if (hold?.call(id) == true) {
      final completer = Completer<Object?>();
      pending[id] = completer;
      return completer.future;
    }
    return Future<Object?>.value(respond?.call(id));
  }

  @override
  Future<void> cancelWebPThumbnail(String requestId) async {
    cancels.add(requestId);
  }

  void completeAll(Object? value) {
    for (final completer in pending.values) {
      if (!completer.isCompleted) completer.complete(value);
    }
    pending.clear();
  }
}

Widget _app(String url, {int? targetWidth, bool autoPlay = false}) {
  return MaterialApp(
    home: Scaffold(
      body: AnimatedWebPView(
        key: ValueKey(url),
        url: url,
        targetWidth: targetWidth,
        autoPlay: autoPlay,
        fallback: const Text('fallback'),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late KuronNativePlatform previousPlatform;

  setUp(() {
    previousPlatform = KuronNativePlatform.instance;
  });

  tearDown(() {
    KuronNativePlatform.instance = previousPlatform;
  });

  testWidgets('1000 create/dispose cycles including cache hits retain 0 IDs', (
    tester,
  ) async {
    final fake = _FakeThumbnailPlatform(
      // Even generations settle synchronously (cache hit / completed);
      // odd generations stay in-flight until dispose cancels them.
      hold: (id) => int.parse(id.split('_').last).isOdd,
      respond: (id) => {
        'thumbnailPath': null,
        'webpPath': '/tmp/cache_${id.split('_').last}.webp',
      },
    );
    KuronNativePlatform.instance = fake;

    const cycles = 1000;
    for (var i = 0; i < cycles; i++) {
      // Pumping the next widget disposes the previous one.
      await tester.pumpWidget(_app('https://example.com/$i.webp'));
    }
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    fake.completeAll(null);
    await tester.pumpAndSettle();

    expect(
      AnimatedWebPView.inflightRequestCountForTesting,
      0,
      reason: 'no request IDs may be retained after dispose',
    );
    // Only the in-flight (odd) generations were cancelled; completed and
    // cache-hit IDs are safe no-ops with no platform call.
    expect(fake.cancels, hasLength(cycles ~/ 2));
    final cancelledGenerations = fake.cancels
        .map((id) => int.parse(id.split('_').last))
        .toSet();
    expect(
      cancelledGenerations.every((n) => n.isOdd),
      isTrue,
      reason: 'completed/cache-hit IDs must never be cancelled',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('legacy String return still plays without crashing', (
    tester,
  ) async {
    final pngPath = '${Directory.systemTemp.path}/awpv_legacy.png';
    File(pngPath).writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      ),
    );
    final fake = _FakeThumbnailPlatform(respond: (_) => pngPath);
    KuronNativePlatform.instance = fake;

    await tester.pumpWidget(_app('https://example.com/legacy.webp'));
    await tester.pumpAndSettle();

    expect(find.byType(AnimatedWebPView), findsOneWidget);
    expect(AnimatedWebPView.inflightRequestCountForTesting, 0);
    expect(fake.cancels, isEmpty);

    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    expect(
      fake.cancels,
      isEmpty,
      reason: 'cancel after completion is a safe no-op',
    );
  });

  testWidgets('null return falls back and disposes cleanly', (tester) async {
    final fake = _FakeThumbnailPlatform(respond: (_) => null);
    KuronNativePlatform.instance = fake;

    await tester.pumpWidget(_app('https://example.com/missing.webp'));
    await tester.pumpAndSettle();

    expect(find.text('fallback'), findsOneWidget);
    expect(AnimatedWebPView.inflightRequestCountForTesting, 0);

    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    expect(AnimatedWebPView.inflightRequestCountForTesting, 0);
  });

  testWidgets('limit-exceeded error does not fall back to native playback', (
    tester,
  ) async {
    final fake = _FakeThumbnailPlatform(
      error: (_) => PlatformException(
        code: 'LIMIT_EXCEEDED',
        message: 'WebP preview exceeds 32 MiB byte cap',
      ),
    );
    KuronNativePlatform.instance = fake;

    // autoPlay makes _shouldAutoPlay true — the exact condition under which
    // an ordinary native error would mount the unbounded AndroidView playback.
    await tester.pumpWidget(
      _app('https://example.com/huge.webp', autoPlay: true),
    );
    await tester.pumpAndSettle();

    expect(
      find.byType(AndroidView),
      findsNothing,
      reason: 'oversized preview must not trigger unbounded native playback',
    );
    expect(find.text('fallback'), findsOneWidget);
    expect(AnimatedWebPView.inflightRequestCountForTesting, 0);

    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    expect(AnimatedWebPView.inflightRequestCountForTesting, 0);
  });

  testWidgets('targetWidth is threaded to the native thumbnail call', (
    tester,
  ) async {
    final fake = _FakeThumbnailPlatform(
      respond: (_) => {'thumbnailPath': null, 'webpPath': '/tmp/w.webp'},
    );
    KuronNativePlatform.instance = fake;

    await tester.pumpWidget(
      _app('https://example.com/sized.webp', targetWidth: 480),
    );
    await tester.pumpAndSettle();

    expect(fake.seenTargetWidths, hasLength(1));
    expect(fake.seenTargetWidths.single.endsWith(':480'), isTrue);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
  });
}
