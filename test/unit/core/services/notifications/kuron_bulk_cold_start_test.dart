import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/notifications/kuron_mascot_notification_handler.dart';

/// Cold-start delivery: bulk taps carry a UUID token so the same intent
/// arriving via both the live fast path and the durable drain executes once.
/// These tests pin token dedupe, tap ordering, ack emission, and drain
/// parsing at the handler/service layer (native queue itself is covered by
/// Robolectric tests in `android/app/src/test`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = 'id.nhasix.app/kuron_notification';
  const channel = MethodChannel(channelName);

  final outgoing = <MethodCall>[];
  Object? drainValue;

  Future<void> sendIncoming(String action, {String? token}) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final args = <String, dynamic>{'action': action};
    if (token != null) args['token'] = token;
    final data = channel.codec.encodeMethodCall(
      MethodCall('onNotificationAction', args),
    );
    await messenger.handlePlatformMessage(channelName, data, (_) {});
  }

  setUp(() {
    outgoing.clear();
    drainValue = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          outgoing.add(call);
          if (call.method == 'drainPendingBulkActions') {
            return drainValue;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('token dedupe and ordering', () {
    test('dispatch never acks: ack waits for completed work', () async {
      String? seenToken;
      // ignore: unused_local_variable
      final handler = KuronMascotNotificationHandler(
        onPauseAll: (token) => seenToken = token,
      );

      await sendIncoming(
        'id.nhasix.app.ACTION_KURON_PAUSE_ALL',
        token: 'tok-1',
      );

      // Callback fired, token claimed in-flight, but nothing acknowledged:
      // dispatch only queues the bloc event.
      expect(seenToken, 'tok-1');
      expect(outgoing.where((c) => c.method == 'ackBulkAction'), isEmpty);
      expect(handler.processedTokens, contains('tok-1'));

      // The owner resolves the token after the work completes.
      await handler.acknowledgeBulkAction('tok-1');
      final acks = outgoing.where((c) => c.method == 'ackBulkAction').toList();
      expect(acks, hasLength(1));
      expect((acks.single.arguments as Map)['token'], 'tok-1');
      expect(handler.processedTokens, isNot(contains('tok-1')));
    });

    test(
      'same token delivered twice executes once and never acks itself',
      () async {
        var pauseCount = 0;
        // ignore: unused_local_variable
        final handler = KuronMascotNotificationHandler(
          onPauseAll: (_) => pauseCount++,
        );

        await sendIncoming(
          'id.nhasix.app.ACTION_KURON_PAUSE_ALL',
          token: 'tok-1',
        );
        await sendIncoming(
          'id.nhasix.app.ACTION_KURON_PAUSE_ALL',
          token: 'tok-1',
        );

        expect(pauseCount, 1);
        // Neither dispatch acks: the in-flight owner resolves the entry on
        // completion, so a kill before that still redelivers.
        expect(outgoing.where((c) => c.method == 'ackBulkAction'), isEmpty);
        expect(handler.processedTokens, contains('tok-1'));
      },
    );

    test('distinct tokens execute in tap order', () async {
      final order = <String>[];
      // ignore: unused_local_variable
      final handler = KuronMascotNotificationHandler(
        onPauseAll: (_) => order.add('pause'),
        onCancelAll: (_) => order.add('cancel'),
      );

      await sendIncoming(
        'id.nhasix.app.ACTION_KURON_PAUSE_ALL',
        token: 'tok-pause',
      );
      await sendIncoming(
        'id.nhasix.app.ACTION_KURON_CANCEL_ALL',
        token: 'tok-cancel',
      );

      expect(order, ['pause', 'cancel']);
    });

    test('resume_all with token routes without dispatch-time ack', () async {
      var resumeCount = 0;
      // ignore: unused_local_variable
      final handler = KuronMascotNotificationHandler(
        onResumeAll: (_) => resumeCount++,
      );

      await sendIncoming(
        'id.nhasix.app.ACTION_KURON_RESUME_ALL',
        token: 'tok-r',
      );
      await sendIncoming(
        'id.nhasix.app.ACTION_KURON_RESUME_ALL',
        token: 'tok-r',
      );

      expect(resumeCount, 1);
      expect(outgoing.where((c) => c.method == 'ackBulkAction'), isEmpty);
      expect(handler.processedTokens, contains('tok-r'));
    });

    test('untokened actions execute with no ack and no dedupe', () async {
      var pauseCount = 0;
      // ignore: unused_local_variable
      final handler = KuronMascotNotificationHandler(
        onPauseAll: (_) => pauseCount++,
      );

      await sendIncoming('id.nhasix.app.ACTION_KURON_PAUSE_ALL');
      await sendIncoming('id.nhasix.app.ACTION_KURON_PAUSE_ALL');

      expect(pauseCount, 2);
      expect(outgoing.where((c) => c.method == 'ackBulkAction'), isEmpty);
      expect(handler.processedTokens, isEmpty);
    });

    test('release drops the claim without acking', () async {
      // ignore: unused_local_variable
      final handler = KuronMascotNotificationHandler(onPauseAll: (_) {});

      await sendIncoming(
        'id.nhasix.app.ACTION_KURON_PAUSE_ALL',
        token: 'tok-1',
      );
      expect(handler.processedTokens, contains('tok-1'));

      handler.releaseBulkActionToken('tok-1');

      expect(handler.processedTokens, isNot(contains('tok-1')));
      expect(outgoing.where((c) => c.method == 'ackBulkAction'), isEmpty);
    });
  });

  group('drainPendingBulkActions', () {
    test('parses native FIFO entries', () async {
      final handler = KuronMascotNotificationHandler();
      drainValue = [
        {
          'token': 'tok-1',
          'action': 'id.nhasix.app.ACTION_KURON_PAUSE_ALL',
          'contentId': null,
          'notificationId': 7,
          'timestamp': 1000,
        },
        {
          'token': 'tok-2',
          'action': 'id.nhasix.app.ACTION_KURON_CANCEL_ALL',
          'contentId': 'ch-9',
          'notificationId': 7,
          'timestamp': 2000,
        },
      ];

      final intents = await handler.drainPendingBulkActions();

      expect(intents, hasLength(2));
      expect(intents[0]['token'], 'tok-1');
      expect(intents[1]['action'], 'id.nhasix.app.ACTION_KURON_CANCEL_ALL');
      expect(intents[1]['contentId'], 'ch-9');
    });

    test('drain claims tokens so live duplicates are dropped', () async {
      final order = <String>[];
      // ignore: unused_local_variable
      final handler = KuronMascotNotificationHandler(
        onPauseAll: (token) => order.add('pause:$token'),
      );
      drainValue = [
        {'token': 'tok-1', 'action': 'pause_all', 'timestamp': 1},
      ];

      final intents = await handler.drainPendingBulkActions();
      expect(intents.map((m) => m['token']), ['tok-1']);

      // The same tap arriving live afterwards belongs to the drain owner.
      await sendIncoming(
        'id.nhasix.app.ACTION_KURON_PAUSE_ALL',
        token: 'tok-1',
      );
      expect(order, isEmpty);

      // A second drain sees nothing new: claimed tokens are filtered.
      expect(await handler.drainPendingBulkActions(), isEmpty);
    });

    test('returns empty when the plugin throws', () async {
      final handler = KuronMascotNotificationHandler();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            throw PlatformException(code: 'missing');
          });

      expect(await handler.drainPendingBulkActions(), isEmpty);
      // acknowledgeBulkAction must never throw either.
      await handler.acknowledgeBulkAction('tok-x');
    });
  });

  group('NotificationService bulk drain passthrough', () {
    test('drains and acks through the injected mascot handler', () async {
      final mascot = KuronMascotNotificationHandler();
      final service = NotificationService(
        logger: Logger(),
        mascotHandler: mascot,
      );
      drainValue = [
        {'token': 'tok-9', 'action': 'pause_all', 'timestamp': 5},
      ];

      final intents = await service.drainPendingBulkActions();
      expect(intents, hasLength(1));
      expect(intents.single['token'], 'tok-9');

      await service.acknowledgeBulkAction('tok-9');
      final acks = outgoing.where((c) => c.method == 'ackBulkAction').toList();
      expect(acks, hasLength(1));
      expect((acks.single.arguments as Map)['token'], 'tok-9');
    });

    test('drain is empty without a mascot handler', () async {
      final service = NotificationService(logger: Logger());
      expect(await service.drainPendingBulkActions(), isEmpty);
    });
  });
}
