package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class DefaultSourceEngineRestReaderTest {

    private fun mangadexAtHomeSnapshot(revision: String = "1.1.14"): SourceConfigSnapshot =
        SourceConfigSnapshot(
            sourceId = "mangadex",
            configRevision = revision,
            config = mapOf(
                "source" to "mangadex",
                "version" to revision,
                "baseUrl" to "https://api.mangadex.org",
                "network" to mapOf(
                    "headers" to mapOf("User-Agent" to "Kuron/2.0 (Mobile, Dart)"),
                ),
                "api" to mapOf(
                    "images" to mapOf(
                        "mode" to "atHome",
                        "atHomeEndpoint" to "/at-home/server/{chapterId}",
                    ),
                ),
            ),
        )

    @Test
    fun `atHome reader preserves page order, repeated files, request context, and dataSaver fallback`() {
        val dataPayload = """
            {
              "result": "ok",
              "baseUrl": "https://uploads.mangadex.org/",
              "chapter": {
                "hash": "abc123",
                "data": ["01.jpg", "spacer.jpg", "02.jpg", "spacer.jpg"],
                "dataSaver": ["01-s.jpg"]
              }
            }
        """.trimIndent()

        val saverOnlyPayload = """
            {
              "result": "ok",
              "baseUrl": "https://uploads.mangadex.org",
              "chapter": {
                "hash": "xyz789",
                "data": [],
                "dataSaver": ["01-s.jpg", "02-s.jpg"]
              }
            }
        """.trimIndent()

        val seenUrls = ArrayList<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                val body = if (request.url.contains("ch-saver")) saverOnlyPayload else dataPayload
                return SourceHttpResponse(200, request.url, emptyMap(), body)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangadexAtHomeSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val r1 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-athome-1",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "reader",
                params = mapOf("chapterId" to "ch-data"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, r1.status)
        assertEquals("https://api.mangadex.org/at-home/server/ch-data", seenUrls[0])
        assertEquals("ch-data", r1.data?.get("chapterId"))
        assertEquals("https://api.mangadex.org", r1.data?.get("referer"))

        @Suppress("UNCHECKED_CAST")
        val p1 = r1.data?.get("pages") as List<Map<String, Any?>>
        assertEquals(4, p1.size)
        assertEquals("https://uploads.mangadex.org/data/abc123/01.jpg", p1[0]["url"])
        assertEquals("https://uploads.mangadex.org/data/abc123/spacer.jpg", p1[1]["url"])
        assertEquals("https://uploads.mangadex.org/data/abc123/02.jpg", p1[2]["url"])
        assertEquals("https://uploads.mangadex.org/data/abc123/spacer.jpg", p1[3]["url"])

        val r2 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-athome-2",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "reader",
                params = mapOf("chapterId" to "ch-saver"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, r2.status)
        @Suppress("UNCHECKED_CAST")
        val p2 = r2.data?.get("pages") as List<Map<String, Any?>>
        assertEquals(2, p2.size)
        assertEquals("https://uploads.mangadex.org/data-saver/xyz789/01-s.jpg", p2[0]["url"])
        assertEquals("https://uploads.mangadex.org/data-saver/xyz789/02-s.jpg", p2[1]["url"])
    }

    @Test
    fun `atHome reader preserves external URL, empty payload semantics, cancellation, and typed failure`() {
        var httpCalls = 0
        val signal = EngineCancellationSignal()
        var failNext = false
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                httpCalls++
                if (failNext) {
                    throw SourceHttpException(SourceEngineErrorCode.NETWORK, true, "HTTP 503")
                }
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    """{"result":"ok","baseUrl":"https://uploads.mangadex.org","chapter":{"hash":"","data":[],"dataSaver":[]}}""",
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangadexAtHomeSnapshot()
        assertTrue(engine.configureSource(snapshot))

        // External URL chapterId skips HTTP.
        val externalReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-ext",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "reader",
                params = mapOf("chapterId" to "https://mangaplus.shueisha.co.jp/viewer/100"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, externalReply.status)
        assertEquals(true, externalReply.data?.get("isExternal"))
        assertEquals(0, httpCalls)

        // Empty atHome payload returns emptyPayload=true with 0 pages.
        val emptyReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-empty",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "reader",
                params = mapOf("chapterId" to "ch-empty"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, emptyReply.status)
        assertEquals(true, emptyReply.data?.get("emptyPayload"))
        assertEquals(1, httpCalls)

        // Cancellation aborts before HTTP.
        signal.cancel()
        val cancelReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-cancel",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "reader",
                params = mapOf("chapterId" to "ch-cancel"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = signal,
        )
        assertEquals(SourceEngineStatus.ERROR, cancelReply.status)
        assertEquals(SourceEngineErrorCode.CANCELLED, cancelReply.error?.code)
        assertFalse(cancelReply.error!!.retryable)

        // Typed network failure propagates.
        failNext = true
        val netReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-net",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "reader",
                params = mapOf("chapterId" to "ch-net"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, netReply.status)
        assertEquals(SourceEngineErrorCode.NETWORK, netReply.error?.code)
        assertTrue(netReply.error!!.retryable)
    }
}
