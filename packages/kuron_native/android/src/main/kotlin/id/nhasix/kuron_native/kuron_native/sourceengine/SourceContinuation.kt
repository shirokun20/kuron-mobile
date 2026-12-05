package id.nhasix.kuron_native.kuron_native.sourceengine

import java.nio.charset.StandardCharsets
import java.util.Base64
import org.json.JSONObject

data class ContinuationCursor(
    val sourceId: String,
    val configRevision: String,
    val operation: String,
    val page: Int,
    val queryFingerprint: String = "",
)

/**
 * Opaque continuation token bound to `(sourceId, configRevision, operation, queryFingerprint, page)`.
 */
object SourceContinuation {

    private const val TOKEN_VERSION = 1

    fun encode(
        sourceId: String,
        configRevision: String,
        operation: String,
        page: Int,
        queryFingerprint: String = "",
    ): String {
        val json = JSONObject().apply {
            put("v", TOKEN_VERSION)
            put("s", sourceId)
            put("r", configRevision)
            put("o", operation)
            put("p", page)
            if (queryFingerprint.isNotEmpty()) {
                put("q", queryFingerprint)
            }
        }
        val bytes = json.toString().toByteArray(StandardCharsets.UTF_8)
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }

    fun decodeAndValidate(
        token: String,
        expectedSourceId: String,
        expectedRevision: String,
        expectedOperation: String,
        expectedQueryFingerprint: String = "",
    ): ContinuationCursor? {
        if (token.isBlank()) return null
        return try {
            val decoded = Base64.getUrlDecoder().decode(token)
            val json = JSONObject(String(decoded, StandardCharsets.UTF_8))
            if (json.optInt("v", -1) != TOKEN_VERSION) return null
            val sourceId = json.optString("s", "")
            val revision = json.optString("r", "")
            val operation = json.optString("o", "")
            val page = json.optInt("p", -1)
            val queryFingerprint = json.optString("q", "")
            if (page < 1) return null
            if (sourceId != expectedSourceId ||
                revision != expectedRevision ||
                operation != expectedOperation ||
                queryFingerprint != expectedQueryFingerprint
            ) {
                return null
            }
            ContinuationCursor(
                sourceId = sourceId,
                configRevision = revision,
                operation = operation,
                page = page,
                queryFingerprint = queryFingerprint,
            )
        } catch (_: Exception) {
            null
        }
    }
}
