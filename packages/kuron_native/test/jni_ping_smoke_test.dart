import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/src/jni/jni_ping_smoke.dart';

void main() {
  test('runJniPing throws (never silent-fallback) without Android JNI', () {
    // Host has no JVM/JNI: the smoke must surface the error so Fase 1+
    // forced-JNI paths can never mistake "unavailable" for success.
    // Bounded: single JNI lookup attempt, no retry loop.
    expect(() => runJniPing(), throwsA(anything));
  });
}
