package id.nhasix.kuron_native.kuron_native.sourceengine

/**
 * Wire contract constants and immutable value types for the `kuron_native/source_engine` channel.
 */
object SourceEngineConstants {
    const val CHANNEL_NAME = "kuron_native/source_engine"
    const val PROTOCOL_VERSION = 1
}

enum class SourceEngineStatus(val wireValue: String) {
    OK("ok"),
    PARTIAL("partial"),
    ERROR("error"),
}

object SourceEngineErrorCode {
    const val INVALID_REQUEST = "invalidRequest"
    const val UNSUPPORTED = "unsupported"
    const val NETWORK = "network"
    const val AUTH_REQUIRED = "authRequired"
    const val TIMEOUT = "timeout"
    const val CANCELLED = "cancelled"
    const val PARSE_FAILURE = "parseFailure"
    const val INVALID_CONTINUATION = "invalidContinuation"
}

data class SourceEngineError(
    val code: String,
    val retryable: Boolean,
    val diagnostics: String? = null,
    val recoveryUrl: String? = null,
) {
    fun toWireMap(): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>(4)
        map["code"] = code
        map["retryable"] = retryable
        val safeDiag = diagnostics?.takeIf { it.isNotBlank() }
        if (safeDiag != null) {
            map["diagnostics"] = safeDiag
        }
        recoveryUrl?.takeIf { it.isNotBlank() }?.let { map["recoveryUrl"] = it }
        return map
    }
}

data class SourceConfigSnapshot(
    val sourceId: String,
    val configRevision: String,
    val config: Map<String, Any?>,
)

data class SourceEngineRequest(
    val version: Int,
    val requestId: String,
    val sourceId: String,
    val configRevision: String,
    val operation: String,
    val params: Map<String, Any?>,
)

data class SourceEngineReply(
    val version: Int = SourceEngineConstants.PROTOCOL_VERSION,
    val requestId: String,
    val status: SourceEngineStatus,
    val data: Map<String, Any?>? = null,
    val error: SourceEngineError? = null,
) {
    init {
        when (status) {
            SourceEngineStatus.OK -> {
                require(data != null) { "OK reply requires non-null data" }
            }
            SourceEngineStatus.PARTIAL -> {
                require(data != null && error != null) {
                    "PARTIAL reply requires both usable data and an error reason"
                }
            }
            SourceEngineStatus.ERROR -> {
                require(error != null) { "ERROR reply requires non-null error" }
            }
        }
    }

    fun toWireMap(): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>(5)
        map["version"] = version
        map["requestId"] = requestId
        map["status"] = status.wireValue
        if (data != null) {
            map["data"] = data
        }
        if (error != null) {
            map["error"] = error.toWireMap()
        }
        return map
    }

    companion object {
        fun ok(
            requestId: String,
            data: Map<String, Any?>,
        ): SourceEngineReply = SourceEngineReply(
            version = SourceEngineConstants.PROTOCOL_VERSION,
            requestId = requestId,
            status = SourceEngineStatus.OK,
            data = data,
            error = null,
        )

        fun partial(
            requestId: String,
            data: Map<String, Any?>,
            error: SourceEngineError,
        ): SourceEngineReply = SourceEngineReply(
            version = SourceEngineConstants.PROTOCOL_VERSION,
            requestId = requestId,
            status = SourceEngineStatus.PARTIAL,
            data = data,
            error = error,
        )

        fun error(
            requestId: String,
            code: String,
            retryable: Boolean,
            diagnostics: String? = null,
            recoveryUrl: String? = null,
        ): SourceEngineReply = SourceEngineReply(
            version = SourceEngineConstants.PROTOCOL_VERSION,
            requestId = requestId,
            status = SourceEngineStatus.ERROR,
            data = null,
            error = SourceEngineError(
                code = code,
                retryable = retryable,
                diagnostics = diagnostics,
                recoveryUrl = recoveryUrl,
            ),
        )
    }
}
