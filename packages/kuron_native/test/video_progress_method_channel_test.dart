import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native_method_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final platform = MethodChannelKuronNative();
  const channel = MethodChannel('kuron_native');
  const progressChannelName = 'kuron_native/video_progress';

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
      const EventChannel(progressChannelName),
      null,
    );
  });

  test('openTrackedVideoPlaylist forwards sessionId, clamped initialPositionMs, and decodes terminal result', () async {
    MethodCall? captured;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      captured = call;
      return <String, dynamic>{
        'sessionId': 'sess-1',
        'sequence': 4,
        'positionMs': 734000,
        'durationMs': 1440000,
        'completed': false,
      };
    });

    final result = await platform.openTrackedVideoPlaylist(
      sessionId: 'sess-1',
      sources: const <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 's1',
          'label': 'Server 1',
          'url': 'https://cdn.example/video.m3u8',
          'kind': 'hls',
        },
      ],
      initialPositionMs: -50,
      selectedSourceId: 's1',
      fallbackPageUrl: 'https://example.com/watch',
      fallbackReferer: 'https://example.com/watch/1',
      webHeaders: const {'User-Agent': 'DesktopUA/1.0'},
      webBaseHost: 'example.com',
      webBaseOrigin: 'https://example.com',
      title: 'Episode 1',
    );

    expect(captured?.method, 'openTrackedVideoPlaylist');
    final args = captured?.arguments as Map;
    expect(args['sessionId'], 'sess-1');
    expect(args['initialPositionMs'], 0);
    expect(args['selectedSourceId'], 's1');
    expect(args['fallbackReferer'], 'https://example.com/watch/1');
    expect(args['webHeaders'], {'User-Agent': 'DesktopUA/1.0'});
    expect(args['webBaseHost'], 'example.com');
    expect(args['webBaseOrigin'], 'https://example.com');
    expect(result?['positionMs'], 734000);
    expect(result?['durationMs'], 1440000);
    expect(result?['completed'], false);
  });

  test('videoProgressEvents decodes map events from EventChannel', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
      const EventChannel(progressChannelName),
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.success(<String, dynamic>{
            'sessionId': 'sess-2',
            'sequence': 1,
            'positionMs': 15000,
            'durationMs': null,
            'completed': false,
          });
          events.success('ignored-non-map');
          events.endOfStream();
        },
      ),
    );

    final events = await platform.videoProgressEvents.toList();
    expect(events.length, 1);
    expect(events.single['sessionId'], 'sess-2');
    expect(events.single['positionMs'], 15000);
    expect(events.single['durationMs'], isNull);
  });
}
