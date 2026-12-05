package id.nhasix.kuron_native.kuron_native.sourceengine

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

internal class DefaultSourceEngineRestTest {

    private fun readFixture(name: String): String {
        val candidates = listOf(
            "packages/kuron_generic/test/fixtures/native_source_engine/$name",
            "../../kuron_generic/test/fixtures/native_source_engine/$name",
            "../../../packages/kuron_generic/test/fixtures/native_source_engine/$name",
        )
        for (path in candidates) {
            val file = File(path)
            if (file.exists()) return file.readText()
        }
        error("Missing fixture $name")
    }

    private fun mangadexSnapshot(revision: String = "1.0.0"): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "mangadex",
        configRevision = revision,
        config = mapOf(
            "source" to "mangadex",
            "version" to revision,
            "baseUrl" to "https://api.mangadex.org",
            "network" to mapOf(
                "headers" to mapOf("User-Agent" to "Kuron/1.0"),
            ),
            "api" to mapOf(
                "queryRules" to mapOf(
                    "search" to mapOf(
                        "ensureParams" to mapOf("hasAvailableChapters" to "true"),
                    ),
                ),
                "endpoints" to mapOf(
                    "allGalleries" to "/manga?limit={limit}&offset={offset}&includes[]=cover_art&includes[]=author&includes[]=artist",
                    "search" to "/manga?title={query}&limit={limit}&offset={offset}&includes[]=cover_art&includes[]=author&includes[]=artist",
                    "detail" to "/manga/{id}?includes[]=cover_art&includes[]=author&includes[]=artist",
                ),
                "list" to mapOf(
                    "pagination" to mapOf("offsetMode" to true, "pageSize" to 30),
                    "fields" to mapOf(
                        "coverUrl" to mapOf(
                            "type" to "coverBuilder",
                            "template" to "https://mangadex.org/covers/{mangaId}/{fileName}.512.jpg",
                        ),
                    ),
                ),
                "detail" to mapOf(
                    "fields" to mapOf(
                        "coverUrl" to mapOf(
                            "type" to "coverBuilder",
                            "template" to "https://mangadex.org/covers/{mangaId}/{fileName}.512.jpg",
                        ),
                    ),
                ),
            ),
        ),
    )

    @Test
    fun `rest home and offset pagination isolation work with deterministic fixtures`() {
        val listBody = readFixture("mangadex_list.json")
        val seenUrls = ArrayList<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                return SourceHttpResponse(200, request.url, emptyMap(), listBody)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangadexSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val p1 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-home-1",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "home",
                params = mapOf("page" to 1),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p1.status)
        assertTrue(seenUrls[0].contains("offset=0"))
        assertTrue(seenUrls[0].contains("limit=30"))

        @Suppress("UNCHECKED_CAST")
        val p1Items = p1.data!!["items"] as List<Map<String, Any?>>
        assertEquals(1, p1Items.size)
        assertEquals("32d76d19-8a05-4db0-9fc2-e0b0648fe9d0", p1Items[0]["id"])
        assertEquals("Na Honjaman Level-Up", p1Items[0]["title"])
        assertEquals(
            "https://mangadex.org/covers/32d76d19-8a05-4db0-9fc2-e0b0648fe9d0/e90bdc47-cover.jpg.512.jpg",
            p1Items[0]["coverUrl"],
        )

        @Suppress("UNCHECKED_CAST")
        val pagination = p1.data!!["pagination"] as Map<String, Any?>
        assertEquals(true, pagination["hasNext"])
        assertEquals(2, pagination["totalPages"])
        assertEquals(45, pagination["totalItems"])
        val token = pagination["nextToken"] as String
        assertNotNull(token)

        // Valid continuation advances offset to 30.
        val p2 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-home-2",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "home",
                params = mapOf("pageToken" to token),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, p2.status)
        assertTrue(seenUrls[1].contains("offset=30"))

        // Lane mismatch (passing home token to search) is rejected.
        val mismatched = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-mismatch",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "search",
                params = mapOf("query" to "kingdom", "pageToken" to token),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, mismatched.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, mismatched.error?.code)
    }

    @Test
    fun `rest search and detail preserve canonical taxonomy, source identities, and typed creators`() {
        val searchBody = readFixture("mangadex_search.json")
        val detailBody = readFixture("mangadex_detail_taxonomy.json")
        val seenUrls = ArrayList<String>()

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                val body = if (request.url.contains("/manga?")) searchBody else detailBody
                return SourceHttpResponse(200, request.url, emptyMap(), body)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangadexSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val searchReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-search",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "search",
                params = mapOf("query" to "kingdom", "page" to 1),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, searchReply.status)
        assertTrue(seenUrls[0].contains("title=kingdom"))
        assertTrue(seenUrls[0].contains("hasAvailableChapters=true"))

        val detailReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-detail",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "detail",
                params = mapOf("contentId" to "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, detailReply.status)

        @Suppress("UNCHECKED_CAST")
        val classifications = detailReply.data!!["classifications"] as List<Map<String, Any?>>
        assertTrue(classifications.any { it["kind"] == "genre" && it["label"] == "Action" && it["sourceKey"] == "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" })
        assertTrue(classifications.any { it["kind"] == "tag" && it["label"] == "Action" && it["sourceKey"] == "ffffffff-1111-2222-3333-444444444444" })
        assertTrue(classifications.any { it["kind"] == "author" && it["label"] == "Hanse" && it["sourceKey"] == "12345678-1234-1234-1234-123456789012" })
        assertTrue(classifications.any { it["kind"] == "artist" && it["label"] == "Jungeon" && it["sourceKey"] == "87654321-4321-4321-4321-210987654321" })
        assertTrue(classifications.any { it["kind"] == "language" && it["label"] == "ja" })
        assertFalse(classifications.any { it["kind"] == "category" })
    }

    @Test
    fun `rest transport typed failure and cancellation propagate cleanly`() {
        val signal = EngineCancellationSignal()
        val cancelledTransport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                signal.cancel()
                throw SourceHttpException(SourceEngineErrorCode.CANCELLED, false, "cancelled")
            }
        }
        val engine1 = DefaultSourceEngine(httpTransport = cancelledTransport)
        val snapshot = mangadexSnapshot()
        assertTrue(engine1.configureSource(snapshot))
        val cancelReply = engine1.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-cancel",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "home",
                params = mapOf("page" to 1),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = signal,
        )
        assertEquals(SourceEngineStatus.ERROR, cancelReply.status)
        assertEquals(SourceEngineErrorCode.CANCELLED, cancelReply.error?.code)

        val rateLimitTransport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                throw SourceHttpException(SourceEngineErrorCode.NETWORK, true, "HTTP 429")
            }
        }
        val engine2 = DefaultSourceEngine(httpTransport = rateLimitTransport)
        assertTrue(engine2.configureSource(snapshot))
        val rateReply = engine2.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-429",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "detail",
                params = mapOf("contentId" to "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, rateReply.status)
        assertEquals(SourceEngineErrorCode.NETWORK, rateReply.error?.code)
        assertTrue(rateReply.error!!.retryable)
    }
}
