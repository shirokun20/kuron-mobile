-keep class com.antonkarpenko.ffmpegkit.** { *; }
-keep class com.arthenica.ffmpegkit.** { *; }
-keepclasseswithmembernames class * {
    native <methods>;
}
-keepclassmembers class * {
    native <methods>;
}
-dontwarn com.antonkarpenko.ffmpegkit.**
-dontwarn com.arthenica.ffmpegkit.**

# ONNX Runtime — native lib resolves ai.onnxruntime.* classes via JNI at runtime.
# R8 strip/obfuscation → "java_class == null in GetMethodID" crash (release-only).
# consumerProguardFiles merge these into the app release build automatically.
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**

# JNIgen Fase 0 — facade looked up by generated Dart bindings via JNI at
# runtime (Class.forName/GetStaticMethodID). R8 must not strip, rename, or
# inline these entry points in minified release builds.
-keep class id.nhasix.kuron_native.kuron_native.jni.** { *; }
