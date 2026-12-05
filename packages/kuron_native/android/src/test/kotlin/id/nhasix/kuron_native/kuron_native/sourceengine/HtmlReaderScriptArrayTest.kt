package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class HtmlReaderScriptArrayTest {

    private fun mangakatanaSnapshot(
        scriptArrayRegex: String = """var\s+thzq\s*=\s*\[(.*?)\]\s*;""",
    ): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "mangakatana",
        configRevision = "1.0.0",
        config = mapOf(
            "source" to "mangakatana",
            "idType" to "slug",
            "version" to "1.0.0",
            "baseUrl" to "https://mangakatana.com",
            "network" to mapOf(
                "requiresBypass" to false,
                "headers" to mapOf(
                    "Referer" to "https://mangakatana.com/",
                    "User-Agent" to "Mozilla/5.0",
                ),
                "imageHeaders" to mapOf(
                    "Referer" to "https://mangakatana.com/",
                ),
            ),
            "scraper" to mapOf(
                "enabled" to true,
                "urlPatterns" to mapOf(
                    "chapter" to "/manga/{id}",
                ),
                "selectors" to mapOf(
                    "reader" to mapOf(
                        "scriptArrayRegex" to scriptArrayRegex,
                        "images" to mapOf(
                            "selector" to "#imgs .wrap_img img",
                            "attribute" to "data-src",
                        ),
                        "nav" to mapOf(
                            "next" to "a.next_bt[href*='/manga/']",
                            "prev" to "a.prev_bt[href*='/manga/']",
                        ),
                    ),
                ),
            ),
        ),
    )

    @Test
    fun `mangakatana scriptArrayRegex extracts ordered pages, duplicates, canonical context, and nav`() {
        val seenRequests = ArrayList<SourceHttpRequest>()
        val html = """
            <!DOCTYPE html>
            <html>
            <body>
              <a class="prev_bt" href="https://mangakatana.com/manga/kindergarten-wars.26652/c148">Prev</a>
              <a class="next_bt" href="https://mangakatana.com/manga/kindergarten-wars.26652/c150">Next</a>
              <div id="imgs">
                <div class="wrap_img"><img data-src="#" alt="page 1"/></div>
                <div class="wrap_img"><img data-src="#" alt="page 2"/></div>
              </div>
              <script>
                var ytaw=['https://i1.mangakatana.com/wrong/0.jpg',];
                var thzq=[
                  'https://i1.mangakatana.com/token/abc/0.jpg',
                  '//i1.mangakatana.com/token/abc/spacer.jpg',
                  'https:\/\/i1.mangakatana.com\/token\/def\/2.jpg',
                  'https://i1.mangakatana.com/token/abc/spacer.jpg',
                ];
              </script>
            </body>
            </html>
        """.trimIndent()

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenRequests.add(request)
                return SourceHttpResponse(
                    statusCode = 200,
                    finalUrl = "https://mangakatana.com/manga/kindergarten-wars.26652/c149",
                    headers = emptyMap(),
                    body = html,
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangakatanaSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-mk-1",
                sourceId = "mangakatana",
                configRevision = "1.0.0",
                operation = "reader",
                params = mapOf("chapterId" to "kindergarten-wars.26652/c149"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertNull(reply.error)
        assertEquals(1, seenRequests.size)
        assertEquals(
            "https://mangakatana.com/manga/kindergarten-wars.26652/c149",
            seenRequests[0].url,
        )

        val data = reply.data!!
        assertEquals("kindergarten-wars.26652/c149", data["chapterId"])
        assertEquals("https://mangakatana.com/manga/kindergarten-wars.26652/c149", data["referer"])
        assertEquals("kindergarten-wars.26652/c148", data["prevChapterId"])
        assertEquals("kindergarten-wars.26652/c150", data["nextChapterId"])

        @Suppress("UNCHECKED_CAST")
        val globalHeaders = data["globalHeaders"] as Map<String, String>
        assertEquals("https://mangakatana.com/", globalHeaders["Referer"])
        assertEquals("Mozilla/5.0", globalHeaders["User-Agent"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(4, pages.size)

        assertEquals(1, pages[0]["pageNumber"])
        assertEquals("https://i1.mangakatana.com/token/abc/0.jpg", pages[0]["url"])
        assertEquals("directImage", pages[0]["kind"])

        assertEquals(2, pages[1]["pageNumber"])
        assertEquals("https://i1.mangakatana.com/token/abc/spacer.jpg", pages[1]["url"])
        assertEquals("directImage", pages[1]["kind"])

        assertEquals(3, pages[2]["pageNumber"])
        assertEquals("https://i1.mangakatana.com/token/def/2.jpg", pages[2]["url"])
        assertEquals("directImage", pages[2]["kind"])

        // Duplicate URL at distinct position 4 must be preserved, not deduplicated.
        assertEquals(4, pages[3]["pageNumber"])
        assertEquals("https://i1.mangakatana.com/token/abc/spacer.jpg", pages[3]["url"])
        assertEquals("directImage", pages[3]["kind"])
    }

    @Test
    fun `scriptArrayRegex returns typed partial incomplete error when array contains unresolved slots`() {
        val html = """
            <html><body>
              <script>
                var thzq=['https://i1.mangakatana.com/token/0.jpg','',null,'#','https://i1.mangakatana.com/token/4.jpg'];
              </script>
            </body></html>
        """.trimIndent()

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                statusCode = 200,
                finalUrl = request.url,
                headers = emptyMap(),
                body = html,
            )
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangakatanaSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-mk-partial",
                sourceId = "mangakatana",
                configRevision = "1.0.0",
                operation = "reader",
                params = mapOf("chapterId" to "kindergarten-wars.26652/c149"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val error = reply.error
        assertNotNull(error)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, error.code)
        assertFalse(error.retryable)

        @Suppress("UNCHECKED_CAST")
        val pages = reply.data!!["pages"] as List<Map<String, Any?>>
        assertEquals(5, pages.size)
        assertEquals("directImage", pages[0]["kind"])
        assertEquals("unresolved", pages[1]["kind"])
        assertNull(pages[1]["url"])
        assertEquals("unresolved", pages[2]["kind"])
        assertNull(pages[2]["url"])
        assertEquals("unresolved", pages[3]["kind"])
        assertNull(pages[3]["url"])
        assertEquals("directImage", pages[4]["kind"])
    }

    @Test
    fun `scriptArrayRegex missing array with hash placeholders fails with typed PARSE_FAILURE`() {
        val html = """
            <html><body>
              <div id="imgs">
                <div class="wrap_img"><img data-src="#" alt="page 1"/></div>
                <div class="wrap_img"><img data-src="#" alt="page 2"/></div>
              </div>
            </body></html>
        """.trimIndent()

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                statusCode = 200,
                finalUrl = request.url,
                headers = emptyMap(),
                body = html,
            )
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangakatanaSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-mk-empty",
                sourceId = "mangakatana",
                configRevision = "1.0.0",
                operation = "reader",
                params = mapOf("chapterId" to "kindergarten-wars.26652/c149"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertNull(reply.data)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, reply.error?.code)
        assertFalse(reply.error!!.retryable)
    }

    @Test
    fun `scriptArrayRegex invalid pattern returns typed PARSE_FAILURE`() {
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                statusCode = 200,
                finalUrl = request.url,
                headers = emptyMap(),
                body = "<html><script>var thzq=['https://i1.mangakatana.com/0.jpg'];</script></html>",
            )
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangakatanaSnapshot(scriptArrayRegex = "[unclosed(")
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-mk-bad-regex",
                sourceId = "mangakatana",
                configRevision = "1.0.0",
                operation = "reader",
                params = mapOf("chapterId" to "kindergarten-wars.26652/c149"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, reply.error?.code)
        assertFalse(reply.error!!.retryable)
    }

    @Test
    fun `scriptArrayRegex reader honours cancellation signal`() {
        val signal = EngineCancellationSignal()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                signal.cancel()
                return SourceHttpResponse(
                    statusCode = 200,
                    finalUrl = request.url,
                    headers = emptyMap(),
                    body = "<html><script>var thzq=['https://i1.mangakatana.com/0.jpg'];</script></html>",
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangakatanaSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-mk-cancel",
                sourceId = "mangakatana",
                configRevision = "1.0.0",
                operation = "reader",
                params = mapOf("chapterId" to "kindergarten-wars.26652/c149"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = signal,
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.CANCELLED, reply.error?.code)
        assertFalse(reply.error!!.retryable)
    }
}
