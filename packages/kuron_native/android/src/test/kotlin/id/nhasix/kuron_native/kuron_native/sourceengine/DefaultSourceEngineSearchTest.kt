package id.nhasix.kuron_native.kuron_native.sourceengine

import java.nio.charset.StandardCharsets
import java.util.Base64
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import org.json.JSONObject

internal class DefaultSourceEngineSearchTest {

    private fun encodeCjkXor(plainJson: String, key: String): String {
        val sb = StringBuilder(plainJson.length)
        for (i in plainJson.indices) {
            val xored = plainJson[i].code xor key[i % key.length].code
            sb.append((xored + 0x4E00).toChar())
        }
        return sb.toString()
    }

    private fun nicomangaFullSnapshot(): SourceConfigSnapshot = SourceConfigSnapshot(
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
                    "home" to mapOf(
                        "url" to "/manga-list.html?p={page}&v=grid",
                        "list" to mapOf(
                            "secondaryFetch" to mapOf(
                                "enabled" to true,
                                "tokenPattern" to "payloadKey\\D{0,8}([lmc]_[a-f0-9]+)",
                                "url" to "{origin}/ad-frame/data?k={key}",
                                "referer" to "page",
                                "payloadPath" to "items",
                                "decodeKey" to "NicoManga",
                                "itemsPath" to "items",
                                "itemFields" to mapOf(
                                    "id" to mapOf("path" to "ur", "regex" to "^/?(.*)$"),
                                    "title" to mapOf("path" to "n", "transform" to "cleanText"),
                                    "coverUrl" to mapOf("path" to "c"),
                                ),
                                "pagination" to mapOf(
                                    "page" to "pagination.page",
                                    "total" to "pagination.total",
                                    "lastPage" to "pagination.last_page",
                                ),
                            ),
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
                    "search" to mapOf(
                        "url" to "/manga-list.html?n={query}&p={page}&v=grid",
                        "inherits" to "home",
                    ),
                    "searchPage" to mapOf(
                        "url" to "/manga-list.html?n={query}&p={page}&v=grid",
                        "inherits" to "home",
                    ),
                    "genreSearch" to mapOf(
                        "url" to "/manga-list.html?g={tag}&v=grid",
                        "inherits" to "home",
                    ),
                    "tagSearch" to mapOf(
                        "url" to "/g/{tag}.html",
                        "tagTransform" to "base64",
                        "inherits" to "home",
                    ),
                    "tagSearchPage" to mapOf(
                        "url" to "/g/{tag}.html?p={page}",
                        "inherits" to "home",
                    ),
                ),
            ),
            "searchForm" to mapOf(
                "urlPattern" to "search",
                "params" to mapOf(
                    "query" to mapOf(
                        "queryParam" to "n",
                        "type" to "text",
                        "placeholder" to "Search manga...",
                        "required" to true,
                    ),
                    "page" to mapOf(
                        "queryParam" to "p",
                        "type" to "page",
                    ),
                ),
            ),
        ),
    )

    private fun staticListHtml(id: String, title: String, hasNext: Boolean = true): String {
        val nextHtml = if (hasNext) {
            """<a href="/next" class="page-link next">Next</a>"""
        } else {
            """<span class="page-link next disabled">Next</span>"""
        }
        return """
            <html><body>
              <div class="manga-grid">
                <div class="manga-card">
                  <a class="manga-title" href="$id">$title</a>
                  <a class="manga-cover"><img src="/cover.jpg"></a>
                </div>
              </div>
              <div class="custom-pagination">$nextHtml</div>
            </body></html>
        """.trimIndent()
    }

    @Test
    fun `tagFeed uses base64 tagTransform for tagSearch and tagSearchPage on page 2`() {
        val seenUrls = mutableListOf<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                val html = if (request.url.contains("p=2")) {
                    staticListHtml("/manga/p2.html", "Tag Page 2", hasNext = false)
                } else {
                    staticListHtml("/manga/p1.html", "Tag Page 1", hasNext = true)
                }
                return SourceHttpResponse(200, request.url, emptyMap(), html)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaFullSnapshot()
        engine.configureSource(snapshot)

        val expectedB64 = Base64.getEncoder()
            .encodeToString("Action".toByteArray(StandardCharsets.UTF_8))

        val p1 = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-tag-1",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "tagFeed",
                params = mapOf("tag" to "Action", "tagType" to "tag"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p1.status)
        assertEquals("https://nicomanga.com/g/$expectedB64.html", seenUrls[0])

        @Suppress("UNCHECKED_CAST")
        val nextToken = (p1.data!!["pagination"] as Map<String, Any?>)["nextToken"] as String

        val p2 = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-tag-2",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "tagFeed",
                params = mapOf("tag" to "Action", "tagType" to "tag", "pageToken" to nextToken),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p2.status)
        assertEquals("https://nicomanga.com/g/$expectedB64.html?p=2", seenUrls[1])
    }

    @Test
    fun `tagFeed routes genre tagType to genreSearch`() {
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
                    staticListHtml("/manga/g1.html", "Genre Item", hasNext = false),
                )
            }
        }
        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaFullSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-genre-1",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "tagFeed",
                params = mapOf("tag" to "comedy", "tagType" to "genre"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals("https://nicomanga.com/manga-list.html?g=comedy&v=grid", seenUrls.single())
    }

    @Test
    fun `search supports secondaryFetch and rejects query-mismatched continuation before HTTP`() {
        val httpCalls = AtomicInteger(0)
        val innerJson = """
            {
              "items": [
                {"ur": "manga99/one.html", "n": "ONE PIECE", "c": "/c.jpg"}
              ],
              "pagination": {"page": 1, "total": 40, "last_page": 2}
            }
        """.trimIndent()
        val secondaryJson = JSONObject().put("items", encodeCjkXor(innerJson, "NicoManga")).toString()
        val shellHtml = """<html><body><script>"payloadKey":"l_abc999"</script></body></html>"""

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                httpCalls.incrementAndGet()
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    if (request.url.contains("/ad-frame/data")) secondaryJson else shellHtml,
                )
            }
        }
        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaFullSnapshot()
        engine.configureSource(snapshot)

        val p1 = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-search-1",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "search",
                params = mapOf("query" to "one"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p1.status)
        assertEquals(2, httpCalls.get())
        @Suppress("UNCHECKED_CAST")
        val nextToken = (p1.data!!["pagination"] as Map<String, Any?>)["nextToken"] as String

        val stale = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-search-mismatch",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "search",
                params = mapOf("query" to "two", "pageToken" to nextToken),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(2, httpCalls.get())
        assertEquals(SourceEngineStatus.ERROR, stale.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, stale.error?.code)
    }

    @Test
    fun `searchForm returns typed fields and submitForm validates before executing`() {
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
                    staticListHtml("/manga/s1.html", "Naruto", hasNext = false),
                )
            }
        }
        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaFullSnapshot()
        engine.configureSource(snapshot)

        val formReply = engine.execute(
            SourceEngineRequest(1, "req-form", "nicomanga", "1.3.5", "searchForm", emptyMap()),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, formReply.status)
        @Suppress("UNCHECKED_CAST")
        val fields = formReply.data!!["fields"] as List<Map<String, Any?>>
        assertEquals(2, fields.size)
        assertEquals("query", fields[0]["id"])
        assertEquals("text", fields[0]["kind"])
        assertEquals("n", fields[0]["queryParam"])

        // Invalid submission (missing required query) returns fieldErrors without HTTP
        val invalidSubmit = engine.execute(
            SourceEngineRequest(
                1,
                "req-submit-invalid",
                "nicomanga",
                "1.3.5",
                "submitForm",
                mapOf("values" to mapOf("query" to "   ")),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, invalidSubmit.status)
        assertEquals(false, invalidSubmit.data!!["valid"])
        @Suppress("UNCHECKED_CAST")
        val fieldErrors = invalidSubmit.data!!["fieldErrors"] as Map<String, Any?>
        assertNotNull(fieldErrors["query"])
        assertTrue(seenUrls.isEmpty())

        // Valid submission executes search
        val validSubmit = engine.execute(
            SourceEngineRequest(
                1,
                "req-submit-valid",
                "nicomanga",
                "1.3.5",
                "submitForm",
                mapOf("values" to mapOf("query" to "naruto")),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, validSubmit.status)
        assertEquals("https://nicomanga.com/manga-list.html?n=naruto&p=1&v=grid", seenUrls.single())
        @Suppress("UNCHECKED_CAST")
        val items = validSubmit.data!!["items"] as List<Map<String, Any?>>
        assertEquals(1, items.size)
        assertFalse(items.isEmpty())
    }
}
