// Opt-in Fase 0 runtime smoke for the JNIgen migration.
//
// Calls the generated `JniBridge.ping()` binding once and returns the native
// string. Single JNI call, single owner: the returned `JString` is converted
// with `releaseOriginal: true`, so no global reference leaks. No loops, no
// caching of JNI references (never share them across isolates).
//
// Throws (never returns a fallback) when JNI is unavailable — e.g. on host
// unit tests or before the Flutter engine attaches — so a passing smoke
// genuinely proves the R8-kept lookup works in the minified release build.

import 'package:jni/jni.dart';

import 'kuron_jni_bindings.dart';

/// Returns the `JniBridge.ping()` result (expected: `'ok'`).
String runJniPing() {
  return using((Arena arena) {
    final result = (JniBridge.ping()..releasedBy(arena));
    return result.toDartString(releaseOriginal: true);
  });
}
