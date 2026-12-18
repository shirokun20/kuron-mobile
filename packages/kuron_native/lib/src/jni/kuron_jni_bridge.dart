import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:jni/jni.dart';
import 'package:jni_flutter/jni_flutter.dart';

import 'kuron_jni_bindings.dart';

/// JNI bridge for the JNIgen migration (Fase 1+2).
///
/// Every call runs inside [Isolate.run] with sendable args only
/// (`String`/`Uint8List`/`int` — never a `JObject` across isolates) and
/// releases `androidApplicationContext` plus every `JString`/`JByteArray`
/// wrapper in `finally`, including error envelopes and native throws.
/// No `await` inside the JNI section (fully synchronous get-and-use).
///
/// [useJni] is the test seam: `MethodChannelKuronNative` evaluates it BEFORE
/// touching `androidApplicationContext` or any native JNI symbol, so host
/// `flutter test` (no JVM) falls back to the `MethodChannel` path instead of
/// crashing. On-device failures that are NOT `PlatformException`s also fall
/// back to the channel; `PlatformException`s (same codes as the channel
/// handlers) are rethrown for error-code parity.
class KuronJniBridge {
  KuronJniBridge._();

  /// Test seam / rollout switch. Defaults to on; host tests set `false`.
  static bool useJni = true;

  // ── Envelope parsing (pure Dart, host-testable) ──

  /// Returns `data` when `ok == true`, else throws `PlatformException(code)`.
  static dynamic parseEnvelope(
    String jsonString, {
    required String fallbackCode,
  }) {
    final decoded = jsonDecode(jsonString);
    if (decoded is! Map) {
      throw PlatformException(code: fallbackCode, message: 'Bad JNI envelope');
    }
    final map = decoded.cast<String, dynamic>();
    if (map['ok'] == true) return map['data'];
    throw PlatformException(
      code: map['code']?.toString() ?? fallbackCode,
      message: map['message']?.toString(),
    );
  }

  /// `{"ok":true,"data":{...}}` → `Map<String, dynamic>`.
  static Map<String, dynamic> parseSystemInfoEnvelope(String jsonString) {
    final data = parseEnvelope(jsonString, fallbackCode: 'SYSTEM_INFO_FAILED');
    return Map<String, dynamic>.from(data as Map);
  }

  /// `{"ok":true,"data":true}}` → `bool`.
  static bool parseSetCookiesEnvelope(String jsonString) {
    final data = parseEnvelope(jsonString, fallbackCode: 'SET_COOKIES_FAILED');
    return data == true;
  }

  /// `{"ok":true,"data":"a=1"}}` → jar string (`""` when empty).
  static String parseGetCookiesEnvelope(String jsonString) {
    final data = parseEnvelope(jsonString, fallbackCode: 'GET_COOKIES_FAILED');
    return data?.toString() ?? '';
  }

  /// `{"ok":true,"data":null|[...]}` → nullable list, `shape` and `int`
  /// coordinates preserved exactly as the channel returns them.
  static List<Map<String, dynamic>>? parseDetectBubblesEnvelope(
    String jsonString,
  ) {
    final data = parseEnvelope(jsonString, fallbackCode: 'DETECTION_FAILED');
    if (data == null) return null;
    return (data as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  // ── Fase 1.1: SystemInfoUtils ──

  static Future<Map<String, dynamic>> getSystemInfo(String type) async {
    final jsonString = await Isolate.run(() {
      final ctx = androidApplicationContext;
      final typeArg = type.toJString();
      try {
        final raw = JniBridge.getSystemInfoJson(ctx as Context, typeArg);
        try {
          return raw.toDartString(releaseOriginal: true);
        } catch (_) {
          raw.release();
          rethrow;
        }
      } finally {
        typeArg.release();
        ctx.release();
      }
    });
    return parseSystemInfoEnvelope(jsonString);
  }

  // ── Fase 1.2: CookieManager ──

  static Future<bool> setCookies({
    required String url,
    required String cookies,
  }) async {
    final jsonString = await Isolate.run(() {
      // Acquired+released only to fail fast where JNI is unavailable.
      final ctx = androidApplicationContext;
      final urlArg = url.toJString();
      final cookiesArg = cookies.toJString();
      try {
        // setCookiesJson needs no Context; ctx is acquired+released only to
        // fail fast with the same JNI-unavailable signal on hosts.
        final raw = JniBridge.setCookiesJson(urlArg, cookiesArg);
        try {
          return raw.toDartString(releaseOriginal: true);
        } catch (_) {
          raw.release();
          rethrow;
        }
      } finally {
        cookiesArg.release();
        urlArg.release();
        ctx.release();
      }
    });
    return parseSetCookiesEnvelope(jsonString);
  }

  static Future<String> getCookies({required String url}) async {
    final jsonString = await Isolate.run(() {
      // Acquired+released only to fail fast where JNI is unavailable.
      final ctx = androidApplicationContext;
      final urlArg = url.toJString();
      try {
        final raw = JniBridge.getCookiesJson(urlArg);
        try {
          return raw.toDartString(releaseOriginal: true);
        } catch (_) {
          raw.release();
          rethrow;
        }
      } finally {
        urlArg.release();
        ctx.release();
      }
    });
    return parseGetCookiesEnvelope(jsonString);
  }

  // ── Fase 2.2: BubbleDetector ──

  static Future<List<Map<String, dynamic>>?> detectBubbles({
    required Uint8List imageBytes,
    required int imageWidth,
    required int imageHeight,
  }) async {
    final jsonString = await Isolate.run(() {
      final ctx = androidApplicationContext;
      final bytesArg = JByteArray.of(imageBytes);
      try {
        final raw = JniBridge.detectBubblesJson(
          ctx as Context,
          bytesArg,
          imageWidth,
          imageHeight,
        );
        try {
          return raw.toDartString(releaseOriginal: true);
        } catch (_) {
          raw.release();
          rethrow;
        }
      } finally {
        bytesArg.release();
        ctx.release();
      }
    });
    return parseDetectBubblesEnvelope(jsonString);
  }
}
