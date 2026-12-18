package id.nhasix.kuron_native.kuron_native.jni

/**
 * Minimal JNI facade for the JNIgen migration (Fase 0).
 *
 * Only classes in this package are bound via generated Dart code
 * (`lib/src/jni/kuron_jni_bindings.dart`); everything else stays on the
 * MethodChannel. Kept verbatim by R8 (see `proguard-rules.pro`) because the
 * generated bindings resolve these entry points by name at runtime.
 */
object JniBridge {
  /** End-to-end lookup smoke: must return `"ok"` in minified release. */
  @JvmStatic
  fun ping(): String = "ok"
}
