package id.nhasix.kuron_native.kuron_native.sourceengine

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.json.JSONObject

internal class DefaultSourceEngineRestEnvelopePaginationTest {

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

    private fun komiktapSnapshot(revision: String = "1.1.11"): SourceConfigSnapshot =
        SourceConfigSnapshot(
            sourceId = "komiktap",
            configRevision = revision,
            config = mapOf(
                "source" to "komiktap",
                "version" to revision,
                "baseUrl" to "https://ktapk.org",
                "api" to mapOf(
                    "enabled" to true,
                    "url" to "https://ktapk.org",
                    "endpoints" to mapOf(
                        "allGalleries" to "/api/v2/catalog/comics?page={page}&perPage=20&orderBy=lastUpdated&order=desc",
                        "search" to "/api/v2/catalog/comics?q={query}&page={page}&perPage=20",
                    ),
                    "list" to mapOf(
                        "items" to "$.data.items[*]",
                        "pagination" to mapOf(
                            "currentPage" to mapOf("path" to "$.data.pagination.page"),
                            "totalPages" to mapOf("path" to "$.data.pagination.totalPages"),
                            "total" to mapOf("path" to "$.data.pagination.total"),
                            "limit" to mapOf("path" to "$.data.pagination.perPage"),
                        ),
                        "fields" to mapOf(
                            "id" to mapOf("selector" to "$.id"),
                            "title" to mapOf("transform" to "cleanText", "selector" to "$.title"),
                            "coverUrl" to mapOf("selector" to "$.coverUrl"),
                            "tags" to mapOf("selector" to "$.genres[*]", "multi" to true),
                            "status" to mapOf("selector" to "$.status", "optional" to true),
                            "uploadDate" to mapOf("selector" to "$.lastUpdated", "optional" to true),
                        ),
                    ),
                ),
            ),
        )

    private fun mangadexSnapshot(revision: String = "1.0.0"): SourceConfigSnapshot =
        SourceConfigSnapshot(
            sourceId = "mangadex",
            configRevision = revision,
            config = mapOf(
                "source" to "mangadex",
                "version" to revision,
                "baseUrl" to "https://api.mangadex.org",
                "api" to mapOf(
                    "endpoints" to mapOf(
                        "allGalleries" to "/manga?limit={limit}&offset={offset}&includes[]=cover_art&includes[]=author&includes[]=artist",
                        "search" to "/manga?title={query}&limit={limit}&offset={offset}&includes[]=cover_art&includes[]=author&includes[]=artist",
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
                ),
            ),
        )

    @Test
    fun `komiktap p1 fixture preserves items, page-number envelope pagination, and lane-bound token`() {
        val p1Body = readFixture("komiktap_list_p1.json")
        val expected = JSONObject(readFixture("komiktap_list_expected_p1.json"))
        val expectedItems = expected.getJSONArray("items")
        val expectedPagination = expected.getJSONObject("pagination")

        val p2Body = JSONObject(p1Body).apply {
            getJSONObject("data").getJSONObject("pagination").put("page", 2)
        }.toString()

        val seenUrls = ArrayList<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                val body = if (request.url.contains("page=2")) p2Body else p1Body
                return SourceHttpResponse(200, request.url, emptyMap(), body)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = komiktapSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val p1Reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-home-1",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "home",
                params = mapOf("page" to 1),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p1Reply.status)
        assertEquals(
            "https://ktapk.org/api/v2/catalog/comics?page=1&perPage=20&orderBy=lastUpdated&order=desc",
            seenUrls[0],
        )

        @Suppress("UNCHECKED_CAST")
        val items = p1Reply.data!!["items"] as List<Map<String, Any?>>
        assertEquals(expectedItems.length(), items.size)

        for (i in 0 until expectedItems.length()) {
            val expItem = expectedItems.getJSONObject(i)
            val actualItem = items[i]
            assertEquals(expItem.getString("id"), actualItem["id"])
            assertEquals("komiktap", actualItem["sourceId"])
            assertEquals(expItem.getString("title"), actualItem["title"])
            assertEquals(expItem.getString("coverUrl"), actualItem["coverUrl"])

            @Suppress("UNCHECKED_CAST")
            val classifications = actualItem["classifications"] as List<Map<String, Any?>>
            val expTags = expItem.getJSONArray("tags")
            assertEquals(expTags.length(), classifications.size)
            for (t in 0 until expTags.length()) {
                assertEquals("tag", classifications[t]["kind"])
                assertEquals(expTags.getJSONObject(t).getString("name"), classifications[t]["label"])
                assertNull(classifications[t]["sourceKey"])
            }
            // Do not fabricate absent language or category classifications.
            assertFalse(classifications.any { it["kind"] == "language" || it["kind"] == "category" })
        }

        @Suppress("UNCHECKED_CAST")
        val p1Pagination = p1Reply.data!!["pagination"] as Map<String, Any?>
        assertEquals(expectedPagination.getInt("currentPage"), p1Pagination["currentPage"])
        assertEquals(expectedPagination.getInt("totalPages"), p1Pagination["totalPages"])
        assertEquals(expectedPagination.getInt("totalItems"), p1Pagination["totalItems"])
        assertEquals(expectedPagination.getInt("perPage"), p1Pagination["perPage"])
        assertEquals(expectedPagination.getBoolean("hasNextPage"), p1Pagination["hasNext"])
        val p1Token = p1Pagination["nextToken"] as String
        assertNotNull(p1Token)

        // Continuation token advances to page 2 within the same lane.
        val p2Reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-home-2",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "home",
                params = mapOf("pageToken" to p1Token),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, p2Reply.status)
        assertTrue(seenUrls[1].contains("page=2"))
        @Suppress("UNCHECKED_CAST")
        val p2Pagination = p2Reply.data!!["pagination"] as Map<String, Any?>
        assertEquals(2, p2Pagination["currentPage"])
        assertEquals(3, p2Pagination["totalPages"])
        assertEquals(true, p2Pagination["hasNext"])
        assertNotNull(p2Pagination["nextToken"])

        // Lane-bound token rejected across operation mismatch (home -> search).
        val laneMismatch = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-mismatch",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "search",
                params = mapOf("query" to "solo", "pageToken" to p1Token),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, laneMismatch.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, laneMismatch.error?.code)
    }

    @Test
    fun `komiktap last page yields hasNext false and null nextToken`() {
        val p3Body = JSONObject(readFixture("komiktap_list_p1.json")).apply {
            getJSONObject("data").getJSONObject("pagination").put("page", 3)
        }.toString()

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(200, request.url, emptyMap(), p3Body)
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = komiktapSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val p3Reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-home-3",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "home",
                params = mapOf("page" to 3),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p3Reply.status)
        @Suppress("UNCHECKED_CAST")
        val pagination = p3Reply.data!!["pagination"] as Map<String, Any?>
        assertEquals(3, pagination["currentPage"])
        assertEquals(3, pagination["totalPages"])
        assertEquals(60, pagination["totalItems"])
        assertEquals(20, pagination["perPage"])
        assertEquals(false, pagination["hasNext"])
        assertNull(pagination["nextToken"])
    }

    @Test
    fun `mangadex offset pagination regression remains intact`() {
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
                requestId = "req-md-reg-1",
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
        val pagination = p1.data!!["pagination"] as Map<String, Any?>
        assertEquals(true, pagination["hasNext"])
        assertEquals(1, pagination["currentPage"])
        assertEquals(2, pagination["totalPages"])
        assertEquals(45, pagination["totalItems"])
        assertNull(pagination["perPage"])
        val token = pagination["nextToken"] as String

        val p2 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-md-reg-2",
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
    }
}
