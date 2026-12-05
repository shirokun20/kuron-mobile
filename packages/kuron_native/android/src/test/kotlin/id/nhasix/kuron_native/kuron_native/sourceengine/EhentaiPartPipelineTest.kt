package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Hermetic JVM composition tests for [EhentaiPartReaderResolver], which wires
 * [EhentaiPartPageLinks], [EhentaiReaderImageHtml], and
 * [EhentaiPartResultMapper] behind a caller-supplied [readPageHtml] fake.
 * Test code only, no runtime glue: page HTML comes from an inline
 * URL-to-page-HTML map standing in for fetched `/s/...` reader pages.
 *
 * Gallery fixture is the Part 2 page from
 * `packages/kuron_special/test/ehentai/ehentai_scraper_adapter_test.dart`
 * (`partModeDetailPage1Html`: gallery 123/abc, gallery page index 1, /s/
 * image pages 3 and 4).
 */
internal class EhentaiPartPipelineTest {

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

    private fun resolveThroughHelper(
        pageHtmlByUrl: Map<String, String>,
        cancellationSignal: EngineCancellationSignal = EngineCancellationSignal(),
        onRead: ((pageUrl: String) -> Unit)? = null,
        partHtml: String = part2GalleryHtml,
    ): SourceEngineReply {
        return EhentaiPartReaderResolver.resolve(
            input = EhentaiPartReaderResolver.ResolveInput(
                requestId = "req-pipeline-part-2",
                partId = "__ehpart__:123:abc:1",
                partHtml = partHtml,
            ),
            cancellationSignal = cancellationSignal,
            readPageHtml = { pageUrl ->
                onRead?.invoke(pageUrl)
                pageHtmlByUrl[pageUrl]
            },
        )
    }

    private fun windowPartHtml(vararg links: String): String {
        val anchors = links.joinToString("\n") { url ->
            val label = url.substringAfterLast("-")
            """<a href="$url">p$label</a>"""
        }
        return """
        <html><body>
          <h1 id="gn">Part Mode Sample</h1>
          <td class="gdt2">6 pages</td>
          <p>Showing 3-4 of 6 images</p>
          <div id="gdt">
            $anchors
          </div>
          <div class="ptt">
            <a href="/g/123/abc/?p=0">1</a>
            <a href="/g/123/abc/?p=1">2</a>
            <a href="/g/123/abc/?p=2">3</a>
          </div>
        </body></html>
        """.trimIndent()
    }

    @Test
    fun `part 2 pipeline resolves ordered positions to ok and download-ready`() {
        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
                "https://e-hentai.org/s/hash-d/123-4" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc124.jpg"),
            ),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertNull(reply.error)
        val data = assertNotNull(reply.data)
        assertEquals("__ehpart__:123:abc:1", data["chapterId"])
        assertEquals("Part 2", data["chapterTitle"])
        assertEquals("https://e-hentai.org/g/123/abc/?p=1", data["referer"])
        assertEquals(true, data["downloadReady"])
        assertEquals("__ehpart__:123:abc:0", data["prevChapterId"])
        assertEquals("Part 1", data["prevChapterTitle"])
        assertEquals("__ehpart__:123:abc:2", data["nextChapterId"])
        assertEquals("Part 3", data["nextChapterTitle"])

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
        assertEquals(listOf("directImage", "directImage"), pages.map { it["kind"] })
    }

    @Test
    fun `missing required image produces partial and not download-ready`() {
        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
                "https://e-hentai.org/s/hash-d/123-4" to readerPageHtml(null),
            ),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(false, data["downloadReady"])
        val error = assertNotNull(reply.error)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, error.code)
        assertTrue(error.retryable)

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(listOf(3, 4), pages.map { it["pageNumber"] })
        assertEquals("https://cdn.e-hentai.org/img/abc123.jpg", pages[0]["url"])
        assertEquals("directImage", pages[0]["kind"])
        assertNull(pages[1]["url"])
        assertEquals("unresolved", pages[1]["kind"])
    }

    @Test
    fun `unmapped page url becomes unresolved and partial`() {
        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
            ),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(false, data["downloadReady"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(listOf(3, 4), pages.map { it["pageNumber"] })
        assertNull(pages[1]["url"])
    }

    @Test
    fun `pre-cancelled signal short-circuits without reading pages`() {
        val signal = EngineCancellationSignal()
        signal.cancel()
        val readCalls = ArrayList<String>()

        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
            ),
            cancellationSignal = signal,
            onRead = { readCalls.add(it) },
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertNull(reply.data)
        val error = assertNotNull(reply.error)
        assertEquals(SourceEngineErrorCode.CANCELLED, error.code)
        assertTrue(readCalls.isEmpty())
    }

    @Test
    fun `window declaring 3-4 but containing only link 3 results partial`() {
        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
            ),
            partHtml = windowPartHtml("https://e-hentai.org/s/hash-c/123-3"),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(false, data["downloadReady"])
        val error = assertNotNull(reply.error)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, error.code)

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(listOf(3, 4), pages.map { it["pageNumber"] })
        assertEquals("https://cdn.e-hentai.org/img/abc123.jpg", pages[0]["url"])
        assertEquals("directImage", pages[0]["kind"])
        assertNull(pages[1]["url"])
        assertEquals("unresolved", pages[1]["kind"])
    }

    @Test
    fun `duplicate positions keep first occurrence and stay partial`() {
        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
                "https://e-hentai.org/s/hash-d/123-4" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc124.jpg"),
            ),
            partHtml = windowPartHtml(
                "https://e-hentai.org/s/hash-c/123-3",
                "/s/hash-c/123-3",
                "https://e-hentai.org/s/hash-d/123-4",
            ),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(false, data["downloadReady"])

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
    fun `out-of-window positions are dropped and stay partial`() {
        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
                "https://e-hentai.org/s/hash-d/123-4" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc124.jpg"),
                "https://e-hentai.org/s/hash-e/123-5" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc125.jpg"),
            ),
            partHtml = windowPartHtml(
                "https://e-hentai.org/s/hash-c/123-3",
                "https://e-hentai.org/s/hash-d/123-4",
                "https://e-hentai.org/s/hash-e/123-5",
            ),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(false, data["downloadReady"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(listOf(3, 4), pages.map { it["pageNumber"] })
    }

    @Test
    fun `final read cancel yields cancelled`() {
        val signal = EngineCancellationSignal()
        val lastUrl = "https://e-hentai.org/s/hash-d/123-4"

        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
                lastUrl to readerPageHtml("https://cdn.e-hentai.org/img/abc124.jpg"),
            ),
            cancellationSignal = signal,
            onRead = { pageUrl -> if (pageUrl == lastUrl) signal.cancel() },
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertNull(reply.data)
        val error = assertNotNull(reply.error)
        assertEquals(SourceEngineErrorCode.CANCELLED, error.code)
    }

    @Test
    fun `cancellation during page reads aborts with cancelled error`() {
        val signal = EngineCancellationSignal()

        val reply = resolveThroughHelper(
            mapOf(
                "https://e-hentai.org/s/hash-c/123-3" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc123.jpg"),
                "https://e-hentai.org/s/hash-d/123-4" to
                    readerPageHtml("https://cdn.e-hentai.org/img/abc124.jpg"),
            ),
            cancellationSignal = signal,
            onRead = { signal.cancel() },
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertNull(reply.data)
        val error = assertNotNull(reply.error)
        assertEquals(SourceEngineErrorCode.CANCELLED, error.code)
    }
}
