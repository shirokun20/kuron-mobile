import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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

  group('KuronMascotNotificationHandler.showDownloadCompleted', () {
    test('forwards actionType and actionLabel for batch summary', () async {
      final handler = KuronMascotNotificationHandler();
      await handler.showDownloadCompleted(
        notificationId: 777778,
        title: '4 downloads completed',
        speechText: '🐾 Kuron: All 4 downloads packed and ready! 🎉',
        metaText: 'Ch. 4, Ch. 3 +2 more',
        actionType: 'view_queue',
        actionLabel: 'View Downloads',
      );

      expect(calls, hasLength(1));
      expect(calls.single.method, 'showCompleteNotification');
      final args = Map<String, dynamic>.from(calls.single.arguments as Map);
      expect(args['notificationId'], 777778);
      expect(args['title'], '4 downloads completed');
      expect(args['contentId'], isNull);
      expect(args['meta'], 'Ch. 4, Ch. 3 +2 more');
      expect(args['actionType'], 'view_queue');
      expect(args['actionLabel'], 'View Downloads');
    });

    test('omits actionType/actionLabel for single completion by default',
        () async {
      final handler = KuronMascotNotificationHandler();
      await handler.showDownloadCompleted(
        notificationId: 12345,
        title: 'Tsuma no Imouto',
        contentId: '12345',
      );

      expect(calls, hasLength(1));
      final args = Map<String, dynamic>.from(calls.single.arguments as Map);
      expect(args['contentId'], '12345');
      expect(args.containsKey('actionType'), isFalse);
      expect(args.containsKey('actionLabel'), isFalse);
    });
  });
}
