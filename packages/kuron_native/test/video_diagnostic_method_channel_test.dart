import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native_method_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('kuron_native');
  const diagnosticChannel = EventChannel('kuron_native/video_diagnostic');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(diagnosticChannel, null);
  });

  test('setVideoDiagnosticsEnabled forwards the opt-in flag', () async {
    final platform = MethodChannelKuronNative();
    MethodCall? captured;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          captured = call;
          return null;
        });

    await platform.setVideoDiagnosticsEnabled(true);
    expect(captured?.method, 'setVideoDiagnosticsEnabled');
    expect((captured?.arguments as Map)['enabled'], isTrue);

    await platform.setVideoDiagnosticsEnabled(false);
    expect((captured?.arguments as Map)['enabled'], isFalse);
  });

  test('videoDiagnosticEvents lifecycle: listen, cancel, re-listen', () async {
    final platform = MethodChannelKuronNative();
    var listenCount = 0;
    var cancelCount = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          diagnosticChannel,
          MockStreamHandler.inline(
            onListen: (arguments, events) {
              listenCount++;
              events.success(<String, dynamic>{
                'event': 'blocked-nav',
                'host': 'ads.example.com',
                'reason': 'outside-web-allowed-hosts',
              });
              events.success('ignored-non-map');
            },
            onCancel: (arguments) {
              cancelCount++;
            },
          ),
        );

    final first = <Map<String, dynamic>>[];
    final sub1 = platform.videoDiagnosticEvents.listen(first.add);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(listenCount, 1);
    expect(first, hasLength(1));
    expect(first.single['event'], 'blocked-nav');

    await sub1.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(cancelCount, 1);

    // Re-listen on the same broadcast stream: a fresh native listen.
    final second = <Map<String, dynamic>>[];
    final sub2 = platform.videoDiagnosticEvents.listen(second.add);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(listenCount, 2);
    expect(second, hasLength(1));
    await sub2.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(cancelCount, 2);
  });
}
