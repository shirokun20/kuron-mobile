package id.nhasix.kuron_native.kuron_native.jni

import org.json.JSONObject
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Fase 1.2 — cookie parsing parity (`;` split, trim, `contains("=")`) plus
 * the `setCookiesJson` / `getCookiesJson` envelope contracts.
 *
 * `android.webkit.CookieManager` is a stub on the plain-JVM runtime, so the
 * native round-trip is covered on-device; here we pin the pure parsing and
 * the envelope shapes (including the unavailable-store error path).
 */
internal class JniBridgeCookiesTest {

    @Test
    fun parseSetCookiePairs_splitsTrimsAndDropsPairsWithoutEquals() {
        assertEquals(
            listOf("a=1", "b=2", "c=3"),
            JniBridge.parseSetCookiePairs("a=1; b=2;flag;c=3;  ;dangling"),
        )
        // Channel parity: a bare "=" satisfies contains("=") in the original
        // handler too, so it passes through unchanged (never silently fixed).
        assertEquals(
            listOf("="),
            JniBridge.parseSetCookiePairs("="),
        )
    }

    @Test
    fun parseSetCookiePairs_emptyYieldsEmpty() {
        assertEquals(emptyList(), JniBridge.parseSetCookiePairs(";;;  "))
    }

    @Test
    fun setCookiesJson_blankUrl_returnsInvalidArgs() {
        val json = JSONObject(JniBridge.setCookiesJson("  ", "a=1"))
        assertFalse(json.getBoolean("ok"))
        assertEquals("INVALID_ARGS", json.getString("code"))
    }

    @Test
    fun getCookiesJson_blankUrl_returnsInvalidArgs() {
        val json = JSONObject(JniBridge.getCookiesJson(""))
        assertFalse(json.getBoolean("ok"))
        assertEquals("INVALID_ARGS", json.getString("code"))
    }

    @Test
    fun setCookiesJson_withoutAndroidStore_returnsFailedEnvelopeNotCrash() {
        // On the JVM stub CookieManager.getInstance() is null/unusable: the
        // bridge must return a SET_COOKIES_FAILED envelope, never throw.
        val json = JSONObject(JniBridge.setCookiesJson("https://example.com", "a=1"))
        assertFalse(json.getBoolean("ok"))
        assertEquals("SET_COOKIES_FAILED", json.getString("code"))
    }

    @Test
    fun getCookiesJson_withoutAndroidStore_returnsFailedEnvelopeNotCrash() {
        val json = JSONObject(JniBridge.getCookiesJson("https://example.com"))
        assertFalse(json.getBoolean("ok"))
        assertEquals("GET_COOKIES_FAILED", json.getString("code"))
    }

    @Test
    fun onMethodCall_clearCookies_routesToHandler_neverNotImplemented() {
        // Regression: "clearCookies" had a handler but no onMethodCall case,
        // so it fell through to notImplemented. On the JVM stub there is no
        // CookieManager: the handler must answer CLEAR_COOKIES_FAILED, never
        // crash and never report notImplemented.
        val plugin = id.nhasix.kuron_native.kuron_native.KuronNativePlugin()
        val mockResult: io.flutter.plugin.common.MethodChannel.Result =
            org.mockito.Mockito.mock(io.flutter.plugin.common.MethodChannel.Result::class.java)
        plugin.onMethodCall(io.flutter.plugin.common.MethodCall("clearCookies", null), mockResult)
        org.mockito.Mockito.verify(mockResult, org.mockito.Mockito.never()).notImplemented()
        org.mockito.Mockito.verify(mockResult).error(
            org.mockito.Mockito.eq("CLEAR_COOKIES_FAILED"),
            org.mockito.Mockito.any(),
            org.mockito.Mockito.isNull(),
        )
    }

    @Test
    fun cookiesEnvelope_trueAndEmptyShapes() {
        val okTrue = JSONObject(JniBridge.okJson(true))
        assertTrue(okTrue.getBoolean("ok"))
        assertTrue(okTrue.getBoolean("data"))
        val okEmpty = JSONObject(JniBridge.okJson(""))
        assertTrue(okEmpty.getBoolean("ok"))
        assertEquals("", okEmpty.getString("data"))
    }
}
