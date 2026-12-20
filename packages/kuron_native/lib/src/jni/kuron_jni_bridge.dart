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
/// every acquired wrapper (`androidApplicationContext`, each `JString` /
/// `JByteArray` arg, and the returned string) is registered with an [Arena]
/// immediately, so `using` releases everything even when argument conversion,
/// the native call, or Dart-string conversion throws. No `await` inside the
/// JNI section (fully synchronous get-and-use).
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
      return using((Arena arena) {
        final ctx = (androidApplicationContext..releasedBy(arena)) as Context;
        final typeArg = (type.toJString()..releasedBy(arena));
        final raw = (JniBridge.getSystemInfoJson(ctx, typeArg)
          ..releasedBy(arena));
        return raw.toDartString(releaseOriginal: true);
      });
    });
    return parseSystemInfoEnvelope(jsonString);
  }

  // ── Fase 1.2: CookieManager ──

  static Future<bool> setCookies({
    required String url,
    required String cookies,
  }) async {
    final jsonString = await Isolate.run(() {
      return using((Arena arena) {
        // Acquired+released only to fail fast where JNI is unavailable.
        (androidApplicationContext..releasedBy(arena));
        final urlArg = (url.toJString()..releasedBy(arena));
        final cookiesArg = (cookies.toJString()..releasedBy(arena));
        // setCookiesJson needs no Context; ctx is acquired+released only to
        // fail fast with the same JNI-unavailable signal on hosts.
        final raw = (JniBridge.setCookiesJson(urlArg, cookiesArg)
          ..releasedBy(arena));
        return raw.toDartString(releaseOriginal: true);
      });
    });
    return parseSetCookiesEnvelope(jsonString);
  }

  static Future<String> getCookies({required String url}) async {
    final jsonString = await Isolate.run(() {
      return using((Arena arena) {
        // Acquired+released only to fail fast where JNI is unavailable.
        (androidApplicationContext..releasedBy(arena));
        final urlArg = (url.toJString()..releasedBy(arena));
        final raw = (JniBridge.getCookiesJson(urlArg)..releasedBy(arena));
        return raw.toDartString(releaseOriginal: true);
      });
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
      return using((Arena arena) {
        final ctx = (androidApplicationContext..releasedBy(arena)) as Context;
        final bytesArg = (JByteArray.of(imageBytes)..releasedBy(arena));
        final raw = (JniBridge.detectBubblesJson(
          ctx,
          bytesArg,
          imageWidth,
          imageHeight,
        )..releasedBy(arena));
        return raw.toDartString(releaseOriginal: true);
      });
    });
    return parseDetectBubblesEnvelope(jsonString);
  }
}
