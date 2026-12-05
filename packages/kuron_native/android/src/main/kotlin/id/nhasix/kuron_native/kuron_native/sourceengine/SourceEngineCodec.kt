package id.nhasix.kuron_native.kuron_native.sourceengine

import java.util.Collections

/**
 * Thrown when transport-level method arguments cannot be correlated or decoded
 * (e.g. invalid configureSource/cancel payloads, or execute without a valid requestId).
 */
class InvalidTransportArgsException(
    val code: String = SourceEngineErrorCode.INVALID_REQUEST,
    override val message: String,
) : IllegalArgumentException(message)

sealed class ExecuteParseResult {
    data class Valid(val request: SourceEngineRequest) : ExecuteParseResult()
    data class InvalidReply(val reply: SourceEngineReply) : ExecuteParseResult()
}

/**
 * Validates and defensively copies `StandardMethodCodec` wire payloads for `kuron_native/source_engine`.
 */
object SourceEngineCodec {

    private const val MAX_DIAGNOSTICS_LENGTH = 200
    private val CRT_QUERY_REGEX = Regex("""([?&]crt=)[^&\s]+""", RegexOption.IGNORE_CASE)
    private val BEARER_TOKEN_REGEX = Regex("""\bBearer\s+\S+""", RegexOption.IGNORE_CASE)

    fun parseConfigureArgs(arguments: Any?): SourceConfigSnapshot {
        val map = requireTopLevelMap(arguments, "configureSource")
        val version = parseExactInt(map["version"])
            ?: throw InvalidTransportArgsException(message = "configureSource requires integer version")
        if (version != SourceEngineConstants.PROTOCOL_VERSION) {
            throw InvalidTransportArgsException(
                message = "Unsupported protocol version: $version",
            )
        }
        val sourceId = requireNonBlankString(map["sourceId"], "sourceId")
        val configRevision = requireNonBlankString(map["configRevision"], "configRevision")
        val rawConfig = map["config"] as? Map<*, *>
            ?: throw InvalidTransportArgsException(message = "configureSource requires map config")
        val config = try {
            copyWireMap(rawConfig)
        } catch (e: IllegalArgumentException) {
            throw InvalidTransportArgsException(
                message = "configureSource contains invalid config payload",
            )
        }
        return SourceConfigSnapshot(
            sourceId = sourceId,
            configRevision = configRevision,
            config = config,
        )
    }

    fun parseCancelArgs(arguments: Any?): String {
        val map = requireTopLevelMap(arguments, "cancel")
        return requireNonBlankString(map["requestId"], "requestId")
    }

    fun parseExecuteArgs(arguments: Any?): ExecuteParseResult {
        val map = requireTopLevelMap(arguments, "execute")
        val requestId = requireNonBlankString(map["requestId"], "requestId")

        val version = parseExactInt(map["version"])
        if (version == null || version != SourceEngineConstants.PROTOCOL_VERSION) {
            return ExecuteParseResult.InvalidReply(
                SourceEngineReply.error(
                    requestId = requestId,
                    code = SourceEngineErrorCode.INVALID_REQUEST,
                    retryable = false,
                    diagnostics = "Unsupported protocol version",
                ),
            )
        }

        val sourceId = (map["sourceId"] as? String)?.takeIf { it.isNotBlank() }
            ?: return invalidExecuteReply(requestId, "Missing or blank sourceId")
        val configRevision = (map["configRevision"] as? String)?.takeIf { it.isNotBlank() }
            ?: return invalidExecuteReply(requestId, "Missing or blank configRevision")
        val operation = (map["operation"] as? String)?.takeIf { it.isNotBlank() }
            ?: return invalidExecuteReply(requestId, "Missing or blank operation")

        val rawParams = map["params"]
        val params: Map<String, Any?> = when (rawParams) {
            null -> emptyMap()
            is Map<*, *> -> {
                try {
                    copyWireMap(rawParams)
                } catch (_: IllegalArgumentException) {
                    return invalidExecuteReply(requestId, "Invalid params wire payload")
                }
            }
            else -> return invalidExecuteReply(requestId, "params must be a map")
        }

        return ExecuteParseResult.Valid(
            SourceEngineRequest(
                version = version,
                requestId = requestId,
                sourceId = sourceId,
                configRevision = configRevision,
                operation = operation,
                params = params,
            ),
        )
    }

    fun safeDiagnostics(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val singleLine = raw
            .replace('\n', ' ')
            .replace('\r', ' ')
            .replace(CRT_QUERY_REGEX, "$1[REDACTED]")
            .replace(BEARER_TOKEN_REGEX, "Bearer [REDACTED]")
            .trim()
        return if (singleLine.length <= MAX_DIAGNOSTICS_LENGTH) {
            singleLine
        } else {
            singleLine.substring(0, MAX_DIAGNOSTICS_LENGTH)
        }
    }

    private fun invalidExecuteReply(requestId: String, diagnostics: String): ExecuteParseResult.InvalidReply {
        return ExecuteParseResult.InvalidReply(
            SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = diagnostics,
            ),
        )
    }

    private fun requireTopLevelMap(arguments: Any?, method: String): Map<*, *> {
        return arguments as? Map<*, *>
            ?: throw InvalidTransportArgsException(message = "$method requires map arguments")
    }

    private fun requireNonBlankString(value: Any?, field: String): String {
        val str = value as? String
        if (str.isNullOrBlank()) {
            throw InvalidTransportArgsException(message = "Missing or blank $field")
        }
        return str
    }

    private fun parseExactInt(value: Any?): Int? {
        return when (value) {
            is Int -> value
            is Long -> if (value in Int.MIN_VALUE..Int.MAX_VALUE) value.toInt() else null
            else -> null
        }
    }

    private fun copyWireMap(raw: Map<*, *>): Map<String, Any?> {
        val copy = LinkedHashMap<String, Any?>(raw.size)
        for ((key, value) in raw) {
            if (key !is String) {
                throw IllegalArgumentException("Map keys must be strings")
            }
            copy[key] = validateAndCopyWireValue(value)
        }
        return Collections.unmodifiableMap(copy)
    }

    private fun copyWireList(raw: List<*>): List<Any?> {
        val copy = ArrayList<Any?>(raw.size)
        for (item in raw) {
            copy.add(validateAndCopyWireValue(item))
        }
        return Collections.unmodifiableList(copy)
    }

    private fun validateAndCopyWireValue(value: Any?): Any? {
        return when (value) {
            null, is Boolean, is String, is Int, is Long -> value
            is Float -> {
                if (!value.isFinite()) throw IllegalArgumentException("Non-finite float")
                value
            }
            is Double -> {
                if (!value.isFinite()) throw IllegalArgumentException("Non-finite double")
                value
            }
            is ByteArray -> value.copyOf()
            is Map<*, *> -> copyWireMap(value)
            is List<*> -> copyWireList(value)
            else -> throw IllegalArgumentException("Unsupported wire type: ${value::class.java.simpleName}")
        }
    }
}
