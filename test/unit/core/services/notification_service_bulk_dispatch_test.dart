import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/services/notification_service.dart';
import 'package:nhasixapp/core/services/notifications/kuron_mascot_notification_handler.dart';

/// Focused dispatch tests: Android system notification group actions
/// (Pause All / Cancel All) must travel from the native MethodChannel through
/// [NotificationService] into the registered bulk callbacks.
///
/// The per-action routing inside [KuronMascotNotificationHandler] is covered
/// in `kuron_mascot_notification_test.dart`; these tests pin the service-level
/// forwarding so a missing `onPauseAll`/`onCancelAll` wire is caught here.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = 'id.nhasix.app/kuron_notification';
  const channel = MethodChannel(channelName);

  Future<void> sendNativeAction(String action) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final data = channel.codec.encodeMethodCall(
      MethodCall('onNotificationAction', {'action': action}),
    );
    await messenger.handlePlatformMessage(channelName, data, (_) {});
  }

  group('NotificationService bulk notification dispatch', () {
    test('PAUSE_ALL native action reaches onPauseAll', () async {
      var pausedAll = false;
      final mascot = KuronMascotNotificationHandler();
      final service = NotificationService(
        logger: Logger(),
        mascotHandler: mascot,
      );
      service.setCallbacks(onPauseAll: (_) => pausedAll = true);

      await sendNativeAction('id.nhasix.app.ACTION_KURON_PAUSE_ALL');

      expect(pausedAll, isTrue);
    });

    test('CANCEL_ALL native action reaches onCancelAll', () async {
      var cancelledAll = false;
      final mascot = KuronMascotNotificationHandler();
      final service = NotificationService(
        logger: Logger(),
        mascotHandler: mascot,
      );
      service.setCallbacks(onCancelAll: (_) => cancelledAll = true);

      await sendNativeAction('id.nhasix.app.ACTION_KURON_CANCEL_ALL');

      expect(cancelledAll, isTrue);
    });

    test(
      'bulk callbacks survive setCallbacks update after construction',
      () async {
        var pausedAll = false;
        var cancelledAll = false;
        final mascot = KuronMascotNotificationHandler();
        final service = NotificationService(
          logger: Logger(),
          mascotHandler: mascot,
        );

        // Production path: DownloadBloc constructs the service first, then
        // wires bulk handlers via setCallbacks.
        service.setCallbacks(
          onPauseAll: (_) => pausedAll = true,
          onCancelAll: (_) => cancelledAll = true,
        );

        await sendNativeAction('id.nhasix.app.ACTION_KURON_PAUSE_ALL');
        await sendNativeAction('id.nhasix.app.ACTION_KURON_CANCEL_ALL');

        expect(pausedAll, isTrue);
        expect(cancelledAll, isTrue);
      },
    );

    test('RESUME_ALL native action reaches onResumeAll', () async {
      var resumedAll = false;
      final mascot = KuronMascotNotificationHandler();
      final service = NotificationService(
        logger: Logger(),
        mascotHandler: mascot,
      );
      service.setCallbacks(onResumeAll: (_) => resumedAll = true);

      await sendNativeAction('id.nhasix.app.ACTION_KURON_RESUME_ALL');

      expect(resumedAll, isTrue);
    });
  });
}
