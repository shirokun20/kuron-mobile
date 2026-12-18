import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/notifications/kuron_mascot_notification_handler.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('id.nhasix.app/kuron_notification');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  NotificationService makeService() {
    final service = NotificationService(
      mascotHandler: KuronMascotNotificationHandler(),
    );
    service.markEnabledForTesting();
    return service;
  }

  Map<String, dynamic> completionArgs() {
    final call = calls.lastWhere((c) => c.method == 'showCompleteNotification');
    return Map<String, dynamic>.from(call.arguments as Map);
  }

  test('video completion posts Watch Now video copy', () async {
    final service = makeService();
    await service.showDownloadCompleted(
      contentId: 'video_open|file:///dl/ep1.mp4|Episode 1',
      title: 'Episode 1',
      downloadPath: 'file:///dl/ep1.mp4',
      isVideo: true,
    );

    final args = completionArgs();
    expect(args['speech'], contains('watch'));
    expect(args['meta'], contains('Video saved'));
    expect(args['actionLabel'], 'Watch Now');
  });

  test('manga completion keeps manga copy and default action', () async {
    final service = makeService();
    await service.showDownloadCompleted(
      contentId: '177013',
      title: 'Chapter 1',
      downloadPath: '/storage/nhasix/nhentai/177013',
    );

    final args = completionArgs();
    expect(args['speech'], contains('read'));
    expect(args['meta'], contains('All pages packed!'));
    expect(args.containsKey('actionLabel'), isFalse);
  });

  test('explicit speech/meta/actionLabel override video defaults', () async {
    final service = makeService();
    await service.showDownloadCompleted(
      contentId: 'video_open|file:///dl/ep2.mp4|Episode 2',
      title: 'Episode 2',
      downloadPath: 'file:///dl/ep2.mp4',
      isVideo: true,
      speechText: 'Custom speech',
      metaText: 'Custom meta',
      actionLabel: 'Custom action',
    );

    final args = completionArgs();
    expect(args['speech'], 'Custom speech');
    expect(args['meta'], 'Custom meta');
    expect(args['actionLabel'], 'Custom action');
  });
}
