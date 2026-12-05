package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class SourceEngineCodecTest {

    @Test
    fun `parseConfigureArgs accepts valid version 1 with mixed map payload`() {
        val args = mapOf(
            "version" to 1,
            "sourceId" to "nhentai",
            "configRevision" to "rev-42",
            "config" to mapOf(
                "baseUrl" to "https://example.org",
                "timeoutMs" to 5000,
                "enabled" to true,
                "rateLimit" to 1.5,
                "tags" to listOf("a", 2, null, mapOf("nested" to "ok")),
                "headers" to mapOf("Accept" to "text/html"),
                "optional" to null,
            ),
        )

        val snapshot = SourceEngineCodec.parseConfigureArgs(args)

        assertEquals("nhentai", snapshot.sourceId)
        assertEquals("rev-42", snapshot.configRevision)
        assertEquals("https://example.org", snapshot.config["baseUrl"])
        assertEquals(5000, snapshot.config["timeoutMs"])
        assertEquals(true, snapshot.config["enabled"])
        @Suppress("UNCHECKED_CAST")
        val tags = snapshot.config["tags"] as List<Any?>
        assertEquals(4, tags.size)
        @Suppress("UNCHECKED_CAST")
        val nested = tags[3] as Map<String, Any?>
        assertEquals("ok", nested["nested"])
    }

    @Test
    fun `parseConfigureArgs rejects invalid transport payloads`() {
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseConfigureArgs(null)
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseConfigureArgs("not-a-map")
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseConfigureArgs(
                mapOf(
                    "version" to 2,
                    "sourceId" to "s",
                    "configRevision" to "r",
                    "config" to emptyMap<String, Any?>(),
                ),
            )
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseConfigureArgs(
                mapOf(
                    "version" to 1,
                    "sourceId" to " ",
                    "configRevision" to "r",
                    "config" to emptyMap<String, Any?>(),
                ),
            )
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseConfigureArgs(
                mapOf(
                    "version" to 1,
                    "sourceId" to "s",
                    "configRevision" to "",
                    "config" to emptyMap<String, Any?>(),
                ),
            )
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseConfigureArgs(
                mapOf(
                    "version" to 1,
                    "sourceId" to "s",
                    "configRevision" to "r",
                    "config" to "not-a-map",
                ),
            )
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseConfigureArgs(
                mapOf(
                    "version" to 1,
                    "sourceId" to "s",
                    "configRevision" to "r",
                    "config" to mapOf(123 to "non-string-key"),
                ),
            )
        }
    }

    @Test
    fun `parseCancelArgs accepts valid requestId and rejects invalid`() {
        assertEquals("req-1", SourceEngineCodec.parseCancelArgs(mapOf("requestId" to "req-1")))

        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseCancelArgs(null)
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseCancelArgs(mapOf("requestId" to ""))
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseCancelArgs(mapOf("requestId" to 42))
        }
    }

    @Test
    fun `parseExecuteArgs accepts mixed map payload and isolates defensive copy`() {
        val mutableParams = mutableMapOf<String, Any?>(
            "page" to 1,
            "filters" to mutableListOf(mapOf("tag" to "comedy", "negate" to false)),
            "cursor" to null,
        )
        val args = mapOf(
            "version" to 1,
            "requestId" to "req-100",
            "sourceId" to "src-a",
            "configRevision" to "rev-1",
            "operation" to "home",
            "params" to mutableParams,
        )

        val parsed = SourceEngineCodec.parseExecuteArgs(args)
        assertTrue(parsed is ExecuteParseResult.Valid)
        mutableParams["page"] = 999

        val req = parsed.request
        assertEquals(1, req.version)
        assertEquals("req-100", req.requestId)
        assertEquals("src-a", req.sourceId)
        assertEquals("rev-1", req.configRevision)
        assertEquals("home", req.operation)
        assertEquals(1, req.params["page"])
    }

    @Test
    fun `parseExecuteArgs returns typed invalidRequest reply on bad version`() {
        val args = mapOf(
            "version" to 2,
            "requestId" to "req-bad-ver",
            "sourceId" to "src-a",
            "configRevision" to "rev-1",
            "operation" to "home",
            "params" to emptyMap<String, Any?>(),
        )

        val parsed = SourceEngineCodec.parseExecuteArgs(args)
        assertTrue(parsed is ExecuteParseResult.InvalidReply)
        val reply = parsed.reply
        assertEquals(1, reply.version)
        assertEquals("req-bad-ver", reply.requestId)
        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertNull(reply.data)
        val error = reply.error
        assertNotNull(error)
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, error.code)
        assertFalse(error.retryable)
    }

    @Test
    fun `parseExecuteArgs returns typed invalidRequest reply on non-string nested map key`() {
        val args = mapOf(
            "version" to 1,
            "requestId" to "req-bad-map",
            "sourceId" to "src-a",
            "configRevision" to "rev-1",
            "operation" to "search",
            "params" to mapOf(
                "nested" to mapOf(99 to "bad-key"),
            ),
        )

        val parsed = SourceEngineCodec.parseExecuteArgs(args)
        assertTrue(parsed is ExecuteParseResult.InvalidReply)
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, parsed.reply.error?.code)
    }

    @Test
    fun `parseExecuteArgs throws InvalidTransportArgsException when requestId is missing`() {
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseExecuteArgs(mapOf("version" to 1))
        }
        assertFailsWith<InvalidTransportArgsException> {
            SourceEngineCodec.parseExecuteArgs(null)
        }
    }

    @Test
    fun `reply toWireMap produces expected contract shapes`() {
        val okWire = SourceEngineReply.ok(
            requestId = "r1",
            data = mapOf("items" to emptyList<Any?>()),
        ).toWireMap()
        assertEquals(1, okWire["version"])
        assertEquals("r1", okWire["requestId"])
        assertEquals("ok", okWire["status"])
        assertNotNull(okWire["data"])
        assertFalse(okWire.containsKey("error"))

        val partialWire = SourceEngineReply.partial(
            requestId = "r2",
            data = mapOf("items" to listOf(mapOf("id" to "1"))),
            error = SourceEngineError(
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Skipped 1 malformed row",
            ),
        ).toWireMap()
        assertEquals("partial", partialWire["status"])
        assertNotNull(partialWire["data"])
        @Suppress("UNCHECKED_CAST")
        val partialErr = partialWire["error"] as Map<String, Any?>
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, partialErr["code"])
        assertEquals(false, partialErr["retryable"])
        assertEquals("Skipped 1 malformed row", partialErr["diagnostics"])
    }

    @Test
    fun `safeDiagnostics redacts crt query parameters and Bearer tokens`() {
        val raw = "HTTP 403 at https://api.schale.network/books/detail/1/a?crt=secret_tok_999&x=1 Authorization: Bearer my_bearer_secret"
        val sanitized = SourceEngineCodec.safeDiagnostics(raw)
        assertNotNull(sanitized)
        assertFalse(sanitized.contains("secret_tok_999"))
        assertFalse(sanitized.contains("my_bearer_secret"))
        assertTrue(sanitized.contains("?crt=[REDACTED]&x=1"))
        assertTrue(sanitized.contains("Bearer [REDACTED]"))
    }
}
