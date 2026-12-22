import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/presentation/cubits/ai_model/ai_model_cubit.dart';
import 'package:nhasixapp/presentation/cubits/ai_model/ai_model_state.dart';

class _FakeBundle extends AssetBundle {
  static const _pin = {
    'file': 'bubble_detector.onnx',
    'version': '1',
    'url': 'https://example.com/model.onnx',
    'sha256':
        '4f5fa56ff1c84527ad8417e1c02b0862392f6f259acc95ed97813861cd50a034',
  };

  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(Uint8List.fromList(utf8.encode(jsonEncode(_pin))));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('kuron_native');
  final quiet = Logger(level: Level.off);

  late int statusCalls;
  late Completer<void> statusGate;
  late Completer<bool> startGate;
  late Completer<bool> cancelGate;
  late String gatedModelState;

  void installHandler() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'getModelStatus':
              statusCalls++;
              await statusGate.future;
              return <String, dynamic>{
                'state': gatedModelState,
                'bytesReceived': 10,
                'totalBytes': 100,
                'version': '1',
                'fileName': 'bubble_detector.onnx',
                'errorCode': null,
                'errorMessage': null,
              };
            case 'startModelDownload':
              return startGate.future;
            case 'deleteModel':
              return true;
            case 'cancelModelDownload':
              return cancelGate.future;
            default:
              return null;
          }
        });
  }

  setUp(() {
    statusCalls = 0;
    statusGate = Completer<void>()..complete();
    startGate = Completer<bool>();
    cancelGate = Completer<bool>()..complete(true);
    gatedModelState = 'downloading';
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  AiModelCubit makeCubit() => AiModelCubit(
    logger: quiet,
    assetBundle: _FakeBundle(),
    notificationService: null,
  );

  test('poll ticks do not invalidate an in-flight startDownload', () async {
    installHandler();
    final cubit = makeCubit();
    addTearDown(cubit.close);

    // Manual refresh lands in `downloading` and starts the 1s poll timer.
    await cubit.refresh();
    expect(cubit.state.modelState, 'downloading');

    // Poll reads now hang; an op starts and must survive poll ticks.
    statusGate = Completer<void>();
    final started = cubit.startDownload();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    // Let at least one poll tick fire while startModelDownload is gated.
    await Future<void>.delayed(const Duration(milliseconds: 1200));

    statusGate = Completer<void>()..complete();
    gatedModelState = 'ready';
    startGate.complete(true);
    await started;

    expect(
      cubit.state.status,
      AiModelStatus.loaded,
      reason: 'startDownload must reach its refresh, not be starved by polls',
    );
    expect(cubit.state.modelState, 'ready');
  });

  test(
    'overlapping poll ticks are skipped while a poll read is in flight',
    () async {
      installHandler();
      final cubit = makeCubit();
      addTearDown(cubit.close);

      await cubit.refresh();
      expect(cubit.state.modelState, 'downloading');
      final afterManual = statusCalls;

      // Next poll read hangs; subsequent 1s ticks must be skipped, so the
      // status channel sees at most one extra (in-flight) call.
      statusGate = Completer<void>();
      await Future<void>.delayed(const Duration(milliseconds: 2600));

      expect(
        statusCalls - afterManual,
        lessThanOrEqualTo(1),
        reason: 'slow status reads must not pile up overlapping polls',
      );

      statusGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    },
  );

  test('late poll result never supersedes a newer manual result', () async {
    installHandler();
    final cubit = makeCubit();
    addTearDown(cubit.close);

    // Manual refresh lands in `downloading`, starting the poll timer.
    await cubit.refresh();
    expect(cubit.state.modelState, 'downloading');

    // Poll tick hangs in flight on this exact completer instance.
    final pollGate = Completer<void>();
    statusGate = pollGate;
    gatedModelState = 'downloading';
    await Future<void>.delayed(const Duration(milliseconds: 1200));

    // A newer manual refresh completes with fresh state while the poll
    // read is still outstanding.
    statusGate = Completer<void>()..complete();
    gatedModelState = 'ready';
    await cubit.refresh();
    expect(cubit.state.modelState, 'ready');

    // The late poll now lands with its stale payload: dropped by the
    // captured op-generation check, manual result stands.
    gatedModelState = 'downloading';
    pollGate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(cubit.state.modelState, 'ready');
  });

  test(
    'poll during a failing manual op never overwrites its failure',
    () async {
      installHandler();
      final cubit = makeCubit();
      addTearDown(cubit.close);

      await cubit.refresh();
      expect(cubit.state.modelState, 'downloading');

      // Manual op starts (polls now suppressed) and will FAIL via ack=false.
      final pollGate = Completer<void>();
      statusGate = pollGate;
      gatedModelState = 'downloading';
      final started = cubit.startDownload();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // A poll tick fires while the op is in flight: suppressed, and even
      // its late gated result (released below) must not overwrite failure.
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      startGate.complete(false);
      await started;
      expect(cubit.state.status, AiModelStatus.error);
      expect(cubit.state.errorScreenMessage, contains('Could not start'));

      pollGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        cubit.state.status,
        AiModelStatus.error,
        reason: 'late poll must never overwrite the manual op failure',
      );
      expect(cubit.state.errorScreenMessage, contains('Could not start'));
    },
  );

  test('cancel refresh never supersedes a newer manual result', () async {
    installHandler();
    final cubit = makeCubit();
    addTearDown(cubit.close);

    await cubit.refresh();
    expect(cubit.state.modelState, 'downloading');

    // Cancel hangs in native; meanwhile a manual refresh lands `ready`.
    cancelGate = Completer<bool>();
    final cancelling = cubit.cancelDownload();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    statusGate = Completer<void>()..complete();
    gatedModelState = 'ready';
    await cubit.refresh();
    expect(cubit.state.modelState, 'ready');

    // Cancel finally-refresh would read stale `downloading`; with the
    // captured op generation it must be dropped entirely.
    gatedModelState = 'downloading';
    cancelGate.complete(true);
    await cancelling;
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(cubit.state.modelState, 'ready');
  });
}
