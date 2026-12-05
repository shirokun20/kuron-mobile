package id.nhasix.kuron_native.kuron_native.sourceengine

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class HtmlHomeExtractorTest {

    private fun readFixture(name: String): String {
        val candidates = listOf(
            "packages/kuron_generic/test/fixtures/native_source_engine/$name",
            "../../kuron_generic/test/fixtures/native_source_engine/$name",
            "../../../packages/kuron_generic/test/fixtures/native_source_engine/$name",
            "../packages/kuron_generic/test/fixtures/native_source_engine/$name",
        )
        for (path in candidates) {
            val file = File(path)
            if (file.exists()) return file.readText()
        }
        error("Missing fixture $name from cwd=${File(".").absolutePath}")
    }

    private fun nicomangaHomeConfig(): Map<String, Any?> = mapOf(
        "source" to "nicomanga",
        "version" to "1.3.5",
        "baseUrl" to "https://nicomanga.com",
        "network" to mapOf(
            "headers" to mapOf(
                "Referer" to "https://nicomanga.com/",
                "User-Agent" to "Mozilla/5.0",
            ),
            "rateLimit" to mapOf(
                "enabled" to true,
                "requestsPerSecond" to 1,
                "maxConcurrentRequests" to 2,
            ),
        ),
        "scraper" to mapOf(
            "urlPatterns" to mapOf(
                "home" to mapOf(
                    "url" to "/manga-list.html?p={page}&v=grid",
                    "list" to mapOf(
                        "container" to ".manga-grid .manga-card",
                        "fields" to mapOf(
                            "id" to mapOf("selector" to "a.manga-title", "attribute" to "href"),
                            "title" to mapOf("selector" to ".manga-title", "transform" to "cleanText"),
                            "coverUrl" to mapOf("selector" to "a.manga-cover img", "attribute" to "src"),
                        ),
                        "pagination" to mapOf(
                            "next" to ".custom-pagination .page-link.next:not(.disabled)",
                            "links" to ".custom-pagination .page-link",
                        ),
                    ),
                ),
            ),
        ),
    )

    @Test
    fun `p1 fixture extracts ordered cards, cleanText, relative cover, lazy cover, and pagination`() {
        val html = readFixture("nicomanga_home_p1.html")
        val reply = HtmlHomeExtractor.extract(
            requestId = "req-p1",
            sourceId = "nicomanga",
            configRevision = "1.3.5",
            operation = "home",
            currentPage = 1,
            effectiveBaseUrl = "https://nicomanga.com",
            html = html,
            config = nicomangaHomeConfig(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        val data = reply.data
        assertNotNull(data)

        @Suppress("UNCHECKED_CAST")
        val items = data["items"] as List<Map<String, Any?>>
        assertEquals(3, items.size)

        assertEquals(
            listOf(
                "https://nicomanga.com/manga6770/395a262c.html",
                "https://nicomanga.com/manga7008/9483f2aa.html",
                "https://nicomanga.com/manga6239/391bd06b.html",
            ),
            items.map { it["id"] },
        )
        assertEquals(
            "ORE WA GAKUEN ZUNOU BATTLE NO ENSYUTSUKA! RAW",
            items[0]["title"],
        )
        assertEquals(
            "HANGYAKUSHA TO SHITE OUKOKU DE SHOKEI SARETA KAKURE SAIKYU KISHI",
            items[1]["title"],
        )
        assertEquals(
            "https://s4.ihlv1.xyz/images4/20260109/image_6960b7efe052a.jpg?imgmax=200",
            items[0]["coverUrl"],
        )
        assertEquals(
            "https://nicomanga.com/uploads/no-cover.jpg",
            items[1]["coverUrl"],
        )
        assertEquals(
            "https://s4.ihlv1.xyz/images4/20260219/lazy-item_69971a9508fe4.jpg?imgmax=200",
            items[2]["coverUrl"],
        )
        assertEquals(setOf("nicomanga"), items.map { it["sourceId"] }.toSet())
        assertTrue(items.all { !it.containsKey("classifications") })

        @Suppress("UNCHECKED_CAST")
        val pagination = data["pagination"] as Map<String, Any?>
        assertEquals(true, pagination["hasNext"])
        assertEquals(1, pagination["currentPage"])
        assertEquals(274, pagination["totalPages"])
        val nextToken = pagination["nextToken"] as? String
        assertNotNull(nextToken)
        assertTrue(nextToken.isNotBlank())
    }

    @Test
    fun `p2 fixture extracts second page distinct ids`() {
        val html = readFixture("nicomanga_home_p2.html")
        val reply = HtmlHomeExtractor.extract(
            requestId = "req-p2",
            sourceId = "nicomanga",
            configRevision = "1.3.5",
            operation = "home",
            currentPage = 2,
            effectiveBaseUrl = "https://nicomanga.com",
            html = html,
            config = nicomangaHomeConfig(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        @Suppress("UNCHECKED_CAST")
        val items = reply.data!!["items"] as List<Map<String, Any?>>
        assertEquals(2, items.size)
        assertEquals(
            listOf(
                "https://nicomanga.com/manga7010/aa11bb22.html",
                "https://nicomanga.com/manga7011/cc33dd44.html",
            ),
            items.map { it["id"] },
        )
    }

    @Test
    fun `empty fixture returns ok with empty items and hasNext false`() {
        val html = readFixture("nicomanga_home_empty.html")
        val reply = HtmlHomeExtractor.extract(
            requestId = "req-empty",
            sourceId = "nicomanga",
            configRevision = "1.3.5",
            operation = "home",
            currentPage = 1,
            effectiveBaseUrl = "https://nicomanga.com",
            html = html,
            config = nicomangaHomeConfig(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        @Suppress("UNCHECKED_CAST")
        val items = reply.data!!["items"] as List<Map<String, Any?>>
        assertTrue(items.isEmpty())

        @Suppress("UNCHECKED_CAST")
        val pagination = reply.data!!["pagination"] as Map<String, Any?>
        assertEquals(false, pagination["hasNext"])
        assertNull(pagination["nextToken"])
    }

    @Test
    fun `mismatch fixture returns parseFailure instead of empty ok`() {
        val html = readFixture("nicomanga_home_mismatch.html")
        val reply = HtmlHomeExtractor.extract(
            requestId = "req-mismatch",
            sourceId = "nicomanga",
            configRevision = "1.3.5",
            operation = "home",
            currentPage = 1,
            effectiveBaseUrl = "https://nicomanga.com",
            html = html,
            config = nicomangaHomeConfig(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertNull(reply.data)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, reply.error?.code)
        assertFalse(reply.error!!.retryable)
    }

    @Test
    fun `partial fixture returns usable rows with partial status and reason`() {
        val html = """
            <html><body>
              <div class="manga-grid">
                <div class="manga-card">
                  <a class="manga-title" href="/manga1/a.html">Valid Card</a>
                  <a class="manga-cover"><img src="/cover1.jpg"></a>
                </div>
                <div class="manga-card">
                  <span class="broken">Missing title link</span>
                </div>
              </div>
            </body></html>
        """.trimIndent()

        val reply = HtmlHomeExtractor.extract(
            requestId = "req-partial",
            sourceId = "nicomanga",
            configRevision = "1.3.5",
            operation = "home",
            currentPage = 1,
            effectiveBaseUrl = "https://nicomanga.com",
            html = html,
            config = nicomangaHomeConfig(),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        @Suppress("UNCHECKED_CAST")
        val items = reply.data!!["items"] as List<Map<String, Any?>>
        assertEquals(1, items.size)
        assertEquals("https://nicomanga.com/manga1/a.html", items[0]["id"])
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, reply.error?.code)
    }

    @Test
    fun `typed list fields emit normalized classifications while absent category and language are omitted`() {
        val html = """
            <html><body>
              <div class="manga-grid">
                <div class="manga-card">
                  <a class="manga-title" href="/manga10/card.html">Card With Taxonomy</a>
                  <a class="manga-cover"><img src="/c10.jpg"></a>
                  <span class="card-author">Hanse</span>
                  <span class="card-author">Jungeon Studio</span>
                  <a class="card-genre" data-key="g-act" href="/g/action">Action</a>
                  <a class="card-genre" data-key="g-act" href="/g/action">Action</a>
                  <a class="card-tag" data-key="t-act" href="/t/action">Action</a>
                </div>
              </div>
            </body></html>
        """.trimIndent()

        val config = mapOf(
            "source" to "test-src",
            "baseUrl" to "https://example.com",
            "scraper" to mapOf(
                "urlPatterns" to mapOf(
                    "home" to mapOf(
                        "url" to "/list?p={page}",
                        "list" to mapOf(
                            "container" to ".manga-grid .manga-card",
                            "fields" to mapOf(
                                "id" to mapOf("selector" to "a.manga-title", "attribute" to "href"),
                                "title" to mapOf("selector" to ".manga-title", "transform" to "cleanText"),
                                "coverUrl" to mapOf("selector" to "a.manga-cover img", "attribute" to "src"),
                                "author" to mapOf("selector" to ".card-author", "multi" to true),
                                "genres" to mapOf(
                                    "selector" to "a.card-genre",
                                    "multi" to true,
                                    "keyAttribute" to "data-key",
                                    "targetFilterKind" to "genre",
                                ),
                                "tags" to mapOf(
                                    "selector" to "a.card-tag",
                                    "multi" to true,
                                    "keyAttribute" to "data-key",
                                    "targetFilterKind" to "tag",
                                ),
                            ),
                        ),
                    ),
                ),
            ),
        )

        val reply = HtmlHomeExtractor.extract(
            requestId = "req-tax-html",
            sourceId = "test-src",
            configRevision = "1.0.0",
            operation = "home",
            currentPage = 1,
            effectiveBaseUrl = "https://example.com",
            html = html,
            config = config,
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        @Suppress("UNCHECKED_CAST")
        val items = reply.data!!["items"] as List<Map<String, Any?>>
        assertEquals(1, items.size)
        @Suppress("UNCHECKED_CAST")
        val classifications = items[0]["classifications"] as List<Map<String, Any?>>
        assertEquals(4, classifications.size)

        assertEquals("author", classifications[0]["kind"])
        assertEquals("Hanse", classifications[0]["label"])
        assertEquals("author", classifications[1]["kind"])
        assertEquals("Jungeon Studio", classifications[1]["label"])

        assertEquals("genre", classifications[2]["kind"])
        assertEquals("Action", classifications[2]["label"])
        assertEquals("g-act", classifications[2]["sourceKey"])
        assertEquals(mapOf("filterKind" to "genre", "value" to "g-act"), classifications[2]["target"])

        assertEquals("tag", classifications[3]["kind"])
        assertEquals("Action", classifications[3]["label"])
        assertEquals("t-act", classifications[3]["sourceKey"])
        assertTrue(classifications.none { it["kind"] == "category" || it["kind"] == "language" })
    }
}
