package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Outline of normal [SourceEngine] reader dispatch for E-Hentai Part 2
 * (`__ehpart__:123:abc:1`) with a fake [SourceHttpTransport].
 *
 * The Dev path this mirrors is `NativeSourceClient.fetchReader`
 * (`lib/data/datasources/remote/native_source_client.dart`, operation
 * `'reader'` with the part id as `chapterId`).
 *
 * `DefaultSourceEngine.executeReader` routes valid `__ehpart__` part ids
 * through `EhentaiPartReaderResolver` with a transport-backed `readPageHtml`
 * (gallery part page first, then each `/s/` page in link order), reusing the
 * configured transport, headers, and rate-limit discipline. Non-part
 * chapter ids keep the unenrolled UNSUPPORTED baseline. The hermetic
 * [EhentaiPartPipelineTest] covers the resolver itself; these tests prove
 * the engine wiring, request order, and the complete/partial contract.
 */
internal class EhentaiPartReaderDispatchTest {

    private fun ehentaiSnapshot(): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "ehentai",
        configRevision = "1.0.0",
        config = mapOf(
            "source" to "ehentai",
            "version" to "1.0.0",
            "baseUrl" to "https://e-hentai.org",
            "scraper" to mapOf(
                "urlPatterns" to mapOf(
                    "detail" to "/g/{id}/",
                ),
            ),
        ),
    )

    private fun readerRequest() = SourceEngineRequest(
        version = 1,
        requestId = "eh-reader-part-2",
        sourceId = "ehentai",
        configRevision = "1.0.0",
        operation = "reader",
        params = mapOf("chapterId" to "__ehpart__:123:abc:1"),
    )

    private val part2GalleryHtml = """
        <html><body>
          <h1 id="gn">Part Mode Sample</h1>
          <td class="gdt2">6 pages</td>
          <div id="gdt">
            <a href="/s/hash-c/123-3">p3</a>
            <a href="/s/hash-d/123-4">p4</a>
          </div>
          <div class="ptt">
            <a href="/g/123/abc/?p=0">1</a>
            <a href="/g/123/abc/?p=1">2</a>
            <a href="/g/123/abc/?p=2">3</a>
          </div>
        </body></html>
    """.trimIndent()

    private fun readerPageHtml(imageSrc: String?): String {
        val img = if (imageSrc == null) {
            "<p>Image removed</p>"
        } else {
            """<img id="img" src="$imageSrc">"""
        }
        return "<html><body><div id=\"i3\">$img</div></body></html>"
    }

    private fun dispatchReader(
        pageHtmlByUrl: Map<String, String>,
        requestedUrls: MutableList<String>,
        cancellationSignal: EngineCancellationSignal = EngineCancellationSignal(),
    ): SourceEngineReply {
        val bodies = mapOf(
            "https://e-hentai.org/g/123/abc/?p=1" to part2GalleryHtml,
        ) + pageHtmlByUrl
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                requestedUrls.add(request.url)
                return SourceHttpResponse(
                    statusCode = 200,
                    finalUrl = request.url,
                    body = bodies[request.url].orEmpty(),
                )
            }
        }

        val snapshot = ehentaiSnapshot()
        val engine = DefaultSourceEngine(httpTransport = transport)
        engine.configureSource(snapshot)

        return engine.execute(
            request = readerRequest(),
            configuredSnapshot = snapshot,
            cancellationSignal = cancellationSignal,
        )
    }

    @Test
    fun `reader dispatch for part 2 requests gallery then pages in order and resolves complete`() {
        val requestedUrls = mutableListOf<String>()
        val reply = dispatchReader(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
                "https://e-hentai.org/s/hash-d/123-4" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc124.jpg"),
            ),
            requestedUrls,
        )

        assertEquals(
            listOf(
                "https://e-hentai.org/g/123/abc/?p=1",
                "https://e-hentai.org/s/hash-c/123-3",
                "https://e-hentai.org/s/hash-d/123-4",
            ),
            requestedUrls,
        )
        assertEquals(SourceEngineStatus.OK, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(true, data["downloadReady"])
        assertEquals("__ehpart__:123:abc:1", data["chapterId"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(listOf(3, 4), pages.map { it["pageNumber"] })
        assertEquals(
            listOf(
                "https://cdn.e-hentai.org/img/abc123.jpg",
                "https://cdn.e-hentai.org/img/abc124.jpg",
            ),
            pages.map { it["url"] },
        )
    }

    @Test
    fun `reader dispatch with a missing image resolves partial and not download-ready`() {
        val requestedUrls = mutableListOf<String>()
        val reply = dispatchReader(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
                "https://e-hentai.org/s/hash-d/123-4" to readerPageHtml(null),
            ),
            requestedUrls,
        )

        assertEquals(
            listOf(
                "https://e-hentai.org/g/123/abc/?p=1",
                "https://e-hentai.org/s/hash-c/123-3",
                "https://e-hentai.org/s/hash-d/123-4",
            ),
            requestedUrls,
        )
        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(false, data["downloadReady"])
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, assertNotNull(reply.error).code)

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(listOf(3, 4), pages.map { it["pageNumber"] })
        assertNull(pages[1]["url"])
        assertEquals("unresolved", pages[1]["kind"])
    }

    @Test
    fun `pre-cancelled reader dispatch short-circuits without transport`() {
        val requestedUrls = mutableListOf<String>()
        val signal = EngineCancellationSignal()
        signal.cancel()

        val reply = dispatchReader(emptyMap(), requestedUrls, signal)

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.CANCELLED, assertNotNull(reply.error).code)
        assertTrue(requestedUrls.isEmpty())
    }

    @Test
    fun `non-part chapter ids keep the unenrolled baseline`() {
        val requestedUrls = mutableListOf<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                requestedUrls.add(request.url)
                return SourceHttpResponse(
                    statusCode = 200,
                    finalUrl = request.url,
                    body = "",
                )
            }
        }

        val snapshot = ehentaiSnapshot()
        val engine = DefaultSourceEngine(httpTransport = transport)
        engine.configureSource(snapshot)

        val reply = engine.execute(
            request = readerRequest().copy(params = mapOf("chapterId" to "123/abc")),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        val error = assertNotNull(reply.error)
        assertEquals(SourceEngineErrorCode.UNSUPPORTED, error.code)
        assertEquals("Operation 'reader' is not enrolled on native engine", error.diagnostics)
        assertTrue(requestedUrls.isEmpty(), "unenrolled reader must not touch transport")
    }

    @Test
    fun `part 2 dispatch input is well formed for the future enrolled route`() {
        val parsed = EhentaiPartSemantics.parsePartId("__ehpart__:123:abc:1")
        assertNotNull(parsed)
        assertEquals("123", parsed.gid)
        assertEquals("abc", parsed.token)
        assertEquals(1, parsed.page)
        assertEquals(
            "https://e-hentai.org/g/123/abc/?p=1",
            EhentaiPartSemantics.buildCanonicalRequestUrl(
                baseUrl = "https://e-hentai.org",
                gid = parsed.gid,
                token = parsed.token,
                page = parsed.page,
            ),
        )
        assertEquals(2, EhentaiPartSemantics.extractMaxGalleryPageFromHtml(
            "<div class=\"ptt\">" +
                "<a href=\"/g/123/abc/?p=0\">1</a>" +
                "<a href=\"/g/123/abc/?p=1\">2</a>" +
                "<a href=\"/g/123/abc/?p=2\">3</a>" +
                "</div>",
        ))
    }
}
