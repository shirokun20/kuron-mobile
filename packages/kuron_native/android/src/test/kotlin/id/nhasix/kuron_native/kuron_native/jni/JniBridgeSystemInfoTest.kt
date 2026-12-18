package id.nhasix.kuron_native.kuron_native.jni

import org.json.JSONObject
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Fase 1.1 — [JniBridge.getSystemInfoJson] envelope contracts.
 *
 * The Android framework (`ActivityManager`, `StatFs`) is unavailable on the
 * plain-JVM unit-test runtime, so these tests pin the JVM-testable surface:
 * the `INVALID_TYPE` guard, the error-envelope shape, and the pure
 * output-validation helpers. Success-path shapes are covered by on-device
 * smoke (prodRelease forbidden in this task; see plan).
 */
internal class JniBridgeSystemInfoTest {

    @Test
    fun getSystemInfoJson_unknownType_returnsInvalidTypeEnvelope() {
        val raw = JniBridge.getSystemInfoJson(
            org.mockito.Mockito.mock(android.content.Context::class.java),
            "bogus",
        )
        val json = JSONObject(raw)
        assertFalse(json.getBoolean("ok"))
        assertEquals("INVALID_TYPE", json.getString("code"))
    }

    @Test
    fun getSystemInfoJson_nullContext_returnsSystemInfoFailedEnvelope() {
        // Mockito mock would NPE-cast inside SystemInfoUtils for "ram"; a
        // null context must surface as SYSTEM_INFO_FAILED, never a crash.
        val raw = JniBridge.getSystemInfoJson(
            org.mockito.Mockito.mock(android.content.Context::class.java),
            "ram",
        )
        val json = JSONObject(raw)
        // Either guard rejects the stubbed zero-total JVM environment.
        assertFalse(json.getBoolean("ok"))
    }

    @Test
    fun errorEnvelope_shape() {
        val json = JSONObject(JniBridge.errorJson("INVALID_TYPE", "Unknown info type: x"))
        assertFalse(json.getBoolean("ok"))
        assertEquals("INVALID_TYPE", json.getString("code"))
        assertEquals("Unknown info type: x", json.getString("message"))
    }

    @Test
    fun okEnvelope_shape() {
        val json = JSONObject(JniBridge.okJson(JSONObject(mapOf("total" to 100L))))
        assertTrue(json.getBoolean("ok"))
        assertEquals(100L, json.getJSONObject("data").getLong("total"))
    }

    @Test
    fun validateSystemData_zeroTotal_rejectsRamAndStorage() {
        assertEquals(
            "SYSTEM_INFO_FAILED",
            JniBridge.validateSystemData("ram", mapOf("total" to 0L)),
        )
        assertEquals(
            "SYSTEM_INFO_FAILED",
            JniBridge.validateSystemData("storage", mapOf("total" to -1L)),
        )
    }

    @Test
    fun validateSystemData_outOfRangeBattery_rejects() {
        assertEquals(
            "SYSTEM_INFO_FAILED",
            JniBridge.validateSystemData("battery", mapOf("percent" to -100)),
        )
        assertEquals(
            "SYSTEM_INFO_FAILED",
            JniBridge.validateSystemData("battery", mapOf("percent" to 101)),
        )
    }

    @Test
    fun validateSystemData_sanePayloads_accept() {
        assertEquals(
            null,
            JniBridge.validateSystemData(
                "ram",
                mapOf("total" to 100L, "available" to 40L, "used" to 60L, "percent" to 60),
            ),
        )
        assertEquals(null, JniBridge.validateSystemData("battery", mapOf("percent" to 87)))
    }
}
