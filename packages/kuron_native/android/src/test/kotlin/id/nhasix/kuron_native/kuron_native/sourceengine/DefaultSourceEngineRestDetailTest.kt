package id.nhasix.kuron_native.kuron_native.sourceengine

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.json.JSONObject

internal class DefaultSourceEngineRestDetailTest {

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

    private fun komiktapDetailSnapshot(revision: String = "1.1.11"): SourceConfigSnapshot =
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
                        "detail" to mapOf("path" to "/api/v2/catalog/comics/{id}"),
                        "images" to mapOf("path" to "/api/v2/catalog/comics/{id}/chapters/{chapter}"),
                    ),
                    "detail" to mapOf(
                        "fields" to mapOf(
                            "id" to mapOf("selector" to "$.data.id"),
                            "title" to mapOf("transform" to "cleanText", "selector" to "$.data.title"),
                            "author" to mapOf("selector" to "$.data.author", "optional" to true),
                            "description" to mapOf("selector" to "$.data.synopsis", "optional" to true),
                            "coverUrl" to mapOf("selector" to "$.data.coverUrl"),
                            "status" to mapOf("selector" to "$.data.status", "optional" to true),
                            "tags" to mapOf("selector" to "$.data.genres[*]", "multi" to true),
                            "uploadDate" to mapOf("selector" to "$.data.lastUpdated", "optional" to true),
                            "pageCount" to mapOf("selector" to "$.data.totalChapters", "optional" to true),
                        ),
                        "chapters" to mapOf(
                            "items" to "$.data.chapters[*]",
                            "fields" to mapOf(
                                "id" to mapOf("selector" to "$.number"),
                                "title" to mapOf("transform" to "cleanText", "selector" to "$.title"),
                                "date" to mapOf("selector" to "$.releasedAgo", "optional" to true),
                                "pages" to mapOf("selector" to "$.pageCount", "optional" to true),
                            ),
                            "composeIdWithContentId" to true,
                            "idJoiner" to "/",
                        ),
                    ),
                    "images" to mapOf(
                        "mode" to "direct",
                        "items" to "$.data.pages[*]",
                    ),
                ),
            ),
        )

    @Test
    fun `komiktap detail and embedded chapters match fixture parity and align with direct reader`() {
        val detailBody = readFixture("komiktap_detail_p1.json")
        val expected = JSONObject(readFixture("komiktap_detail_expected_p1.json"))
        val expectedContent = expected.getJSONObject("content")
        val expectedChapters = expected.getJSONArray("chapters")

        val readerBody = """
            {
              "data": {
                "pages": [
                  "https://cdn.ktapk.org/chapters/doctors-rebirth/12/01.jpg"
                ]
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
                val body = if (request.url.contains("/chapters/")) readerBody else detailBody
                return SourceHttpResponse(200, request.url, emptyMap(), body)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = komiktapDetailSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-detail-1",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "detail",
                params = mapOf("contentId" to "doctors-rebirth"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals("https://ktapk.org/api/v2/catalog/comics/doctors-rebirth", seenUrls[0])

        val data = reply.data!!
        assertEquals(expectedContent.getString("id"), data["id"])
        assertEquals("komiktap", data["sourceId"])
        assertEquals(expectedContent.getString("title"), data["title"])
        assertEquals(expectedContent.getString("description"), data["description"])
        assertEquals(expectedContent.getString("coverUrl"), data["coverUrl"])
        assertEquals("Ongoing", data["status"])
        assertEquals("2026-11-20T10:00:00Z", data["uploadDate"])
        assertEquals(expectedContent.getInt("pageCount"), data["pageCount"])

        @Suppress("UNCHECKED_CAST")
        val classifications = data["classifications"] as List<Map<String, Any?>>
        val expTags = expectedContent.getJSONArray("tags")
        assertEquals(expTags.length(), classifications.size)
        for (i in 0 until expTags.length()) {
            assertEquals("tag", classifications[i]["kind"])
            assertEquals(expTags.getJSONObject(i).getString("name"), classifications[i]["label"])
            assertNull(classifications[i]["sourceKey"])
        }
        assertFalse(classifications.any { it["kind"] == "author" || it["kind"] == "language" || it["kind"] == "category" })

        @Suppress("UNCHECKED_CAST")
        val chapters = data["chapters"] as List<Map<String, Any?>>
        assertEquals(expectedChapters.length(), chapters.size)

        for (i in 0 until expectedChapters.length()) {
            val expCh = expectedChapters.getJSONObject(i)
            val actCh = chapters[i]
            assertEquals(expCh.getString("rawId"), actCh["rawId"])
            assertEquals(expCh.getString("compositeId"), actCh["id"])
            assertEquals(expCh.getString("compositeId"), actCh["url"])
            assertEquals(expCh.getString("title"), actCh["title"])
            if (expCh.isNull("uploadDate")) {
                assertNull(actCh["date"])
            } else {
                assertEquals("2026-11-20T10:00:00Z", actCh["date"])
            }
            if (expCh.isNull("pages")) {
                assertNull(actCh["pages"])
            } else {
                assertEquals(expCh.getInt("pages"), actCh["pages"])
            }
        }

        // Composite chapter ID from detail feeds directly into direct Reader.
        val readerReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-detail-to-reader",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "reader",
                params = mapOf("chapterId" to (chapters[0]["id"] as String)),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, readerReply.status)
        assertEquals(
            "https://ktapk.org/api/v2/catalog/comics/doctors-rebirth/chapters/12",
            seenUrls[1],
        )
    }

    @Test
    fun `komiktap detail chapter composition leaves already-prefixed ids untouched`() {
        val body = """
            {
              "data": {
                "id": "doctors-rebirth",
                "title": "Doctor's Rebirth",
                "chapters": [
                  {"number": "doctors-rebirth/15", "title": "Already Prefixed"},
                  {"number": "14", "title": "Raw Number"}
                ]
              }
            }
        """.trimIndent()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(200, request.url, emptyMap(), body)
        }
        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = komiktapDetailSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-kt-detail-prefix",
                sourceId = "komiktap",
                configRevision = "1.1.11",
                operation = "detail",
                params = mapOf("contentId" to "doctors-rebirth"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, reply.status)
        @Suppress("UNCHECKED_CAST")
        val chapters = reply.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals("doctors-rebirth/15", chapters[0]["id"])
        assertEquals("doctors-rebirth/14", chapters[1]["id"])
    }
}
