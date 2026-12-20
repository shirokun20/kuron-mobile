package id.nhasix.kuron_native.kuron_native.jni

import android.content.Context
import android.webkit.CookieManager
import id.nhasix.kuron_native.kuron_native.SystemInfoUtils
import id.nhasix.kuron_native.kuron_native.BubbleDetector
import id.nhasix.kuron_native.kuron_native.bubble.BubbleDetectorManager
import id.nhasix.kuron_native.kuron_native.bubble.DetectionFailedException
import id.nhasix.kuron_native.kuron_native.bubble.ModelNotDownloadedException
import org.json.JSONObject

/**
 * JNI facade for the JNIgen migration (Fase 1+2).
 *
 * Only classes in this package are bound via generated Dart code
 * (`lib/src/jni/kuron_jni_bindings.dart`); everything else stays on the
 * MethodChannel. Kept verbatim by R8 (see `proguard-rules.pro`) because the
 * generated bindings resolve these entry points by name at runtime.
 *
 * Every method returns a JSON envelope:
 * `{"ok":true,"data":...}` or `{"ok":false,"code":"...","message":"..."}`.
 * The Dart bridge (`kuron_jni_bridge.dart`) maps `ok == false` to a
 * `PlatformException` with the same codes the MethodChannel handlers emit.
 */
object JniBridge {
    /** End-to-end lookup smoke: must return `"ok"` in minified release. */
    @JvmStatic
    fun ping(): String = "ok"

    // ── Envelope helpers (internal so JVM unit tests can pin the shape) ──

    internal fun okJson(data: Any?): String =
        JSONObject().put("ok", true).put("data", data).toString()

    internal fun errorJson(code: String, message: String): String =
        JSONObject().put("ok", false).put("code", code).put("message", message).toString()

    /**
     * Output guards mirror the channel contract: ram/storage payloads with a
     * zero (or missing) total are unusable, and a battery percent outside
     * 0..100 means the scale/level read was invalid.
     *
     * @return the error code, or null when [data] is sane.
     */
    internal fun validateSystemData(type: String, data: Map<String, Any?>): String? {
        when (type) {
            "ram", "storage" -> {
                val total = (data["total"] as? Number)?.toLong() ?: 0L
                if (total <= 0L) return "SYSTEM_INFO_FAILED"
            }
            "battery" -> {
                val percent = (data["percent"] as? Number)?.toInt() ?: -1
                if (percent < 0 || percent > 100) return "SYSTEM_INFO_FAILED"
            }
        }
        return null
    }

    // ── Fase 1.1: SystemInfoUtils ──

    @JvmStatic
    fun getSystemInfoJson(context: Context, type: String): String {
        return try {
            val data: Map<String, Any?> = when (type) {
                "ram" -> SystemInfoUtils.getMemoryInfo(context)
                "storage" -> SystemInfoUtils.getStorageInfo()
                "battery" -> SystemInfoUtils.getBatteryInfo(context)
                else -> return errorJson("INVALID_TYPE", "Unknown info type: $type")
            }
            val guard = validateSystemData(type, data)
            if (guard != null) return errorJson(guard, "Invalid $type payload")
            okJson(JSONObject(data as Map<String, Any?>))
        } catch (e: Exception) {
            errorJson("SYSTEM_INFO_FAILED", e.message ?: "failed")
        }
    }

    // ── Fase 1.2: CookieManager ──

    /**
     * Channel parity: `;` split, trim, drop empties and pairs without `=`.
     */
    internal fun parseSetCookiePairs(cookies: String): List<String> =
        cookies.split(";").map { it.trim() }.filter { it.isNotEmpty() && it.contains("=") }

    @JvmStatic
    fun setCookiesJson(url: String, cookies: String): String {
        return try {
            if (url.isBlank()) return errorJson("INVALID_ARGS", "url is required")
            val manager: CookieManager =
                CookieManager.getInstance() ?: return errorJson("SET_COOKIES_FAILED", "CookieManager unavailable")
            manager.setAcceptCookie(true)
            parseSetCookiePairs(cookies).forEach { manager.setCookie(url, it) }
            // Non-blocking flush: persists without stalling the caller.
            manager.flush()
            okJson(true)
        } catch (e: Exception) {
            errorJson("SET_COOKIES_FAILED", e.message ?: "failed")
        }
    }

    @JvmStatic
    fun getCookiesJson(url: String): String {
        return try {
            if (url.isBlank()) return errorJson("INVALID_ARGS", "url is required")
            val manager: CookieManager =
                CookieManager.getInstance() ?: return errorJson("GET_COOKIES_FAILED", "CookieManager unavailable")
            okJson(manager.getCookie(url) ?: "")
        } catch (e: Exception) {
            errorJson("GET_COOKIES_FAILED", e.message ?: "failed")
        }
    }

    // ── Fase 2.1: BubbleDetector (shared owner) ──

    @JvmStatic
    fun detectBubblesJson(
        context: Context,
        imageBytes: ByteArray,
        origWidth: Int,
        origHeight: Int,
    ): String {
        return try {
            if (imageBytes.isEmpty() || origWidth <= 0 || origHeight <= 0) {
                return errorJson("INVALID_ARGS", "imageBytes, origWidth, origHeight required")
            }
            val dir = BubbleDetector.modelFile(context).parentFile ?: context.filesDir
            // The JNI path has no Flutter engine lifecycle, so it brackets
            // itself as a transient engine: without this the manager's
            // no-engine admission guard would reject the call, and without
            // the matching detach the session would never be closed.
            val manager = BubbleDetectorManager.shared(dir)
            manager.onEngineAttached()
            val detections = try {
                manager.detect(context, imageBytes, origWidth, origHeight)
            } finally {
                manager.onEngineDetached()
            }
            okJson(detections)
        } catch (e: ModelNotDownloadedException) {
            errorJson("MODEL_NOT_DOWNLOADED", e.message ?: "model not downloaded")
        } catch (e: IllegalArgumentException) {
            errorJson("INVALID_ARGS", e.message ?: "invalid args")
        } catch (e: Exception) {
            errorJson("DETECTION_FAILED", e.message ?: "failed")
        }
    }
}
