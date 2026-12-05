package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class DefaultSourceEngineRestDirectReaderTest {

    private fun komiktapReaderSnapshot(revision: String = "1.1.11"): SourceConfigSnapshot =
        SourceConfigSnapshot(
            sourceId = "komiktap",
            configRevision = revision,
            config = mapOf(
                "source" to "komiktap",
                "version" to revision,
                "baseUrl" to "https://ktapk.org",
                "network" to mapOf(
                    "headers" to mapOf(
                        "Accept" to "application/json",
                        "User-Agent" to "Kuron/2.0",
                    ),
                ),
                "api" to mapOf(
                    "enabled" to true,
                    "url" to "https://ktapk.org",
                    "endpoints" to mapOf(
                        "images" to mapOf(
                            "path" to "/api/v2/catalog/comics/{id}/chapters/{chapter}",
                        ),
                    ),
                    "images" to mapOf(
                        "mode" to "direct",
                        "items" to "$.data.pages[*]",
                    ),
                ),
            ),
        )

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
    fun `komiktap direct reader preserves composite chapterId, ordered pages, media context, and navigation`() {
        val body = """
            {
              "data": {
                "pages": [
                  "https://cdn.ktapk.org/chapters/solo-leveling/10/01.jpg",
                  "/chapters/solo-leveling/10/02.jpg",
                  "https://cdn.ktapk.org/chapters/solo-leveling/10/03.jpg"
                ],
                "prevChapter": "9",
                "nextChapter": "11"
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
                return SourceHttpResponse(200, request.url, emptyMap(), body)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = komiktapReaderSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-reader-1",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "reader",
                params = mapOf("chapterId" to "solo-leveling/10"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals(
            "https://ktapk.org/api/v2/catalog/comics/solo-leveling/chapters/10",
            seenUrls[0],
        )

        val data = reply.data!!
        assertEquals("solo-leveling/10", data["chapterId"])
        assertEquals("https://ktapk.org", data["referer"])
        assertEquals("solo-leveling/9", data["prevChapterId"])
        assertEquals("solo-leveling/11", data["nextChapterId"])

        @Suppress("UNCHECKED_CAST")
        val globalHeaders = data["globalHeaders"] as Map<String, String>
        assertEquals("application/json", globalHeaders["Accept"])
        assertEquals("Kuron/2.0", globalHeaders["User-Agent"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(3, pages.size)
        assertEquals(1, pages[0]["pageNumber"])
        assertEquals("https://cdn.ktapk.org/chapters/solo-leveling/10/01.jpg", pages[0]["url"])
        assertEquals("directImage", pages[0]["kind"])
        assertEquals(2, pages[1]["pageNumber"])
        assertEquals("https://ktapk.org/chapters/solo-leveling/10/02.jpg", pages[1]["url"])
        assertEquals("directImage", pages[1]["kind"])
        assertEquals(3, pages[2]["pageNumber"])
        assertEquals("https://cdn.ktapk.org/chapters/solo-leveling/10/03.jpg", pages[2]["url"])
        assertEquals("directImage", pages[2]["kind"])
    }

    @Test
    fun `komiktap direct reader returns typed partial for unresolved slots and typed errors for empty or invalid input`() {
        val partialBody = """
            {
              "data": {
                "pages": [
                  "https://cdn.ktapk.org/chapters/solo-leveling/10/01.jpg",
                  "",
                  "https://cdn.ktapk.org/chapters/solo-leveling/10/03.jpg"
                ]
              }
            }
        """.trimIndent()
        val emptyBody = """{"data": {"pages": []}}"""

        var currentBody = partialBody
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(200, request.url, emptyMap(), currentBody)
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = komiktapReaderSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val partialReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-reader-partial",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "reader",
                params = mapOf("chapterId" to "solo-leveling/10"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.PARTIAL, partialReply.status)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, partialReply.error?.code)

        @Suppress("UNCHECKED_CAST")
        val partialPages = partialReply.data!!["pages"] as List<Map<String, Any?>>
        assertEquals(3, partialPages.size)
        assertEquals("directImage", partialPages[0]["kind"])
        assertEquals("unresolved", partialPages[1]["kind"])
        assertNull(partialPages[1]["url"])
        assertEquals(2, partialPages[1]["pageNumber"])
        assertEquals("directImage", partialPages[2]["kind"])

        // Empty pages -> ERROR with PARSE_FAILURE.
        currentBody = emptyBody
        val emptyReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-reader-empty",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "reader",
                params = mapOf("chapterId" to "solo-leveling/10"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, emptyReply.status)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, emptyReply.error?.code)

        // Non-composite chapterId for composite endpoint -> ERROR with INVALID_REQUEST.
        val badIdReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-reader-bad-id",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "reader",
                params = mapOf("chapterId" to "10"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, badIdReply.status)
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, badIdReply.error?.code)
    }

    @Test
    fun `mangadex atHome reader regression remains intact`() {
        val atHomeBody = """
            {
              "result": "ok",
              "baseUrl": "https://uploads.mangadex.org",
              "chapter": {
                "hash": "abc123",
                "data": ["01.jpg", "02.jpg"],
                "dataSaver": ["01-s.jpg"]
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
                return SourceHttpResponse(200, request.url, emptyMap(), atHomeBody)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangadexAtHomeSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-athome-reg",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "reader",
                params = mapOf("chapterId" to "ch-uuid-1"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals("https://api.mangadex.org/at-home/server/ch-uuid-1", seenUrls[0])
        @Suppress("UNCHECKED_CAST")
        val pages = reply.data!!["pages"] as List<Map<String, Any?>>
        assertEquals(2, pages.size)
        assertEquals("https://uploads.mangadex.org/data/abc123/01.jpg", pages[0]["url"])
        assertNotNull(reply.data!!["globalHeaders"])
    }
}
