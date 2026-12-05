package id.nhasix.kuron_native.kuron_native.sourceengine

import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import org.json.JSONObject

internal class DefaultSourceEngineDetailTest {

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

    private fun encodeCjkXor(plainJson: String, key: String): String {
        val sb = StringBuilder(plainJson.length)
        for (i in plainJson.indices) {
            val xored = plainJson[i].code xor key[i % key.length].code
            sb.append((xored + 0x4E00).toChar())
        }
        return sb.toString()
    }

    private fun nicomangaDetailSnapshot(): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "nicomanga",
        configRevision = "1.3.5",
        config = mapOf(
            "source" to "nicomanga",
            "version" to "1.3.5",
            "baseUrl" to "https://nicomanga.com",
            "network" to mapOf(
                "headers" to mapOf(
                    "Referer" to "https://nicomanga.com/",
                    "User-Agent" to "Mozilla/5.0",
                ),
            ),
            "scraper" to mapOf(
                "urlPatterns" to mapOf(
                    "detail" to "/{id}",
                    "chapter" to "/{id}",
                ),
                "selectors" to mapOf(
                    "detail" to mapOf(
                        "chaoticKey" to "NicoMangaX2",
                        "secondaryFetch" to mapOf(
                            "enabled" to true,
                            "tokenPattern" to "payloadKey\\D{0,8}([lmc]_[a-f0-9]+)",
                            "url" to "{origin}/ad-frame/data?k={key}",
                            "referer" to "page",
                            "payloadPath" to "chaotic_payload",
                            "decodeKey" to "NicoMangaX2",
                        ),
                        "fields" to mapOf(
                            "title" to mapOf(
                                "selector" to "article.ssr-seo-content h1[itemprop=name]",
                                "transform" to "cleanText",
                            ),
                            "coverUrl" to mapOf(
                                "selector" to "article.ssr-seo-content meta[itemprop=image]",
                                "attribute" to "content",
                            ),
                            "author" to mapOf(
                                "selector" to "article.ssr-seo-content meta[itemprop=author]",
                                "attribute" to "content",
                                "multi" to true,
                            ),
                            "genres" to mapOf(
                                "selector" to "article.ssr-seo-content p:contains(Genres)",
                                "regex" to """Genres:\s*(.+)""",
                                "separator" to ",",
                            ),
                            "artist" to mapOf(
                                "selector" to "article.ssr-seo-content meta[itemprop=artist]",
                                "attribute" to "content",
                                "multi" to true,
                            ),
                            "status" to mapOf(
                                "selector" to "article.ssr-seo-content p:contains(Status)",
                            ),
                            "description" to mapOf(
                                "selector" to "article.ssr-seo-content p[itemprop=description]",
                            ),
                        ),
                        "chapters" to mapOf(
                            "container" to """nav[aria-label="Chapters"] a""",
                            "fields" to mapOf(
                                "id" to mapOf("selector" to "self", "attribute" to "href"),
                                "title" to mapOf("selector" to "self", "transform" to "cleanText"),
                                "date" to mapOf("selector" to "time"),
                            ),
                        ),
                    ),
                ),
            ),
        ),
    )

    @Test
    fun `detail secondaryFetch decodes chaotic_payload with taxonomy and stable chapters`() {
        val innerJson = """
            {
              "manga": {
                "n": "  WARE NI CHEAT O  ",
                "c": "/uploads/cheat.jpg",
                "a": "Hanse",
                "description": "Isekai slow life.",
                "status_text": "Ongoing",
                "genres_list": [
                  {"n": "Action", "ur": "https://nicomanga.com/genre/action"},
                  {"n": "Isekai", "ur": "https://nicomanga.com/tag/isekai"}
                ]
              },
              "chapters_list": [
                {"n": "Chapter 2", "ur": "https://nicomanga.com/manga2122/a189649f/chapter-2.html"},
                {"n": "Chapter 1", "ur": "https://nicomanga.com/manga2122/a189649f/chapter-1.html"}
              ]
            }
        """.trimIndent()
        val secondaryBody = JSONObject().put(
            "chaotic_payload",
            encodeCjkXor(innerJson, "NicoMangaX2"),
        ).toString()
        val shellHtml = """<html><body><script>"payloadKey":"m_deadbeef01"</script></body></html>"""

        val seenUrls = mutableListOf<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    if (request.url.contains("/ad-frame/data")) secondaryBody else shellHtml,
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaDetailSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-detail-sec",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "detail",
                params = mapOf("contentId" to "manga2122/a189649f.html"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals(
            listOf(
                "https://nicomanga.com/manga2122/a189649f.html",
                "https://nicomanga.com/ad-frame/data?k=m_deadbeef01",
            ),
            seenUrls,
        )

        val data = reply.data!!
        assertEquals("WARE NI CHEAT O", data["title"])
        assertEquals("https://nicomanga.com/uploads/cheat.jpg", data["coverUrl"])
        assertEquals("Isekai slow life.", data["description"])
        assertEquals("Ongoing", data["status"])

        @Suppress("UNCHECKED_CAST")
        val classifications = data["classifications"] as List<Map<String, Any?>>
        assertEquals(
            listOf("author:Hanse", "genre:Action", "tag:Isekai"),
            classifications.map { "${it["kind"]}:${it["label"]}" },
        )
        assertTrue(classifications.none { it["kind"] == "category" || it["kind"] == "language" })

        @Suppress("UNCHECKED_CAST")
        val chapters = data["chapters"] as List<Map<String, Any?>>
        assertEquals(2, chapters.size)
        assertEquals("https://nicomanga.com/manga2122/a189649f/chapter-2.html", chapters[0]["id"])
        assertEquals("Chapter 2", chapters[0]["title"])
    }

    @Test
    fun `detail falls back to static DOM when secondaryFetch fails and parses taxonomy plus chapters`() {
        val baseHtml = readFixture("nicomanga_detail_taxonomy.html").replace(
            "</body>",
            """
            <nav aria-label="Chapters">
              <a href="/manga1234/ch-2.html">  Chapter 2  <time>2026-12-01</time></a>
              <a href="/manga1234/ch-1.html">Chapter 1<time>2026-11-30</time></a>
            </nav>
            </body>
            """.trimIndent(),
        )

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(200, request.url, emptyMap(), baseHtml)
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaDetailSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-detail-dom",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "detail",
                params = mapOf("contentId" to "manga1234/synthetic-taxonomy-case.html"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        val data = reply.data!!
        assertEquals("Synthetic Taxonomy Case", data["title"])

        @Suppress("UNCHECKED_CAST")
        val classifications = data["classifications"] as List<Map<String, Any?>>
        assertEquals(
            listOf("author:Hanse", "author:Jungeon Studio", "genre:Action", "genre:Drama", "artist:Jungeon"),
            classifications.map { "${it["kind"]}:${it["label"]}" },
        )

        @Suppress("UNCHECKED_CAST")
        val chapters = data["chapters"] as List<Map<String, Any?>>
        assertEquals(2, chapters.size)
        assertEquals("https://nicomanga.com/manga1234/ch-2.html", chapters[0]["id"])
        assertEquals("2026-12-01", chapters[0]["date"])
    }

    @Test
    fun `detail returns parseFailure when neither title nor chapters match`() {
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                200,
                request.url,
                emptyMap(),
                "<html><body><div>Broken layout</div></body></html>",
            )
        }
        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaDetailSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            SourceEngineRequest(1, "req-detail-bad", "nicomanga", "1.3.5", "detail", mapOf("contentId" to "x.html")),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, reply.error?.code)
        assertFalse(reply.error!!.retryable)
    }

    @Test
    fun `chapters operation enforces lane-scoped continuation before HTTP`() {
        val httpCalls = AtomicInteger(0)
        val html = """
            <html><body>
              <nav aria-label="Chapters">
                <a href="/c1.html">Ch 1</a>
              </nav>
              <div class="custom-pagination">
                <a href="/p2" class="page-link next">Next</a>
              </div>
            </body></html>
        """.trimIndent()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                httpCalls.incrementAndGet()
                return SourceHttpResponse(200, request.url, emptyMap(), html)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaDetailSnapshot()
        engine.configureSource(snapshot)

        val staleToken = SourceContinuation.encode(
            sourceId = "nicomanga",
            configRevision = "1.3.5",
            operation = "chapters",
            page = 2,
            queryFingerprint = "chapters:m1:en::",
        )

        val stale = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-ch-stale",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "chapters",
                params = mapOf("contentId" to "m1", "language" to "ja", "pageToken" to staleToken),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(0, httpCalls.get())
        assertEquals(SourceEngineStatus.ERROR, stale.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, stale.error?.code)

        val ok = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-ch-ok",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "chapters",
                params = mapOf("contentId" to "m1", "language" to "ja"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, ok.status)
        assertEquals(1, httpCalls.get())
        @Suppress("UNCHECKED_CAST")
        val chapters = ok.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(1, chapters.size)
        assertNotNull(chapters[0]["id"])
    }
}
