package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

internal class DefaultSourceEngineEhentaiDetailTest {

    private val partModeDetailPage0Html = """
        <html><body>
          <h1 id="gn">Part Mode Sample</h1>
          <div id="gd1"><div style="background:transparent url(https://ehgt.org/t/123.jpg) 0 0 no-repeat"></div></div>
          <div id="gdn"><a href="/uploader/test_uploader">test_uploader</a></div>
          <td class="gdt2">2026-03-24 03:00</td>
          <td class="gdt2">6 pages</td>
          <div id="gdt">
            <a href="/s/hash-a/123-1">p1</a>
            <a href="/s/hash-b/123-2">p2</a>
          </div>
          <div class="ptt">
            <a href="/g/123/abc/?p=0">1</a>
            <a href="/g/123/abc/?p=1">2</a>
            <a href="/g/123/abc/?p=2">3</a>
          </div>
        </body></html>
    """.trimIndent()

    private val singlePartDetailHtml = """
        <html><body>
          <h1 id="gn">Single Part Sample</h1>
          <td class="gdt2">2 pages</td>
          <div id="gdt">
            <a href="/s/hash-x/321-1">p1</a>
            <a href="/s/hash-y/321-2">p2</a>
          </div>
        </body></html>
    """.trimIndent()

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

    @Test
    fun `detail operation returns ordered Part 1 through Part 3 and preserves metadata`() {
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
                    body = partModeDetailPage0Html,
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = ehentaiSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "eh-detail-1",
                sourceId = "ehentai",
                configRevision = "1.0.0",
                operation = "detail",
                params = mapOf("contentId" to "123/abc"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(listOf("https://e-hentai.org/g/123/abc/"), requestedUrls)
        assertEquals(SourceEngineStatus.OK, reply.status)
        assertNull(reply.error)
        val data = assertNotNull(reply.data)
        assertEquals("123/abc", data["id"])
        assertEquals("ehentai", data["sourceId"])
        assertEquals("Part Mode Sample", data["title"])
        assertEquals("https://ehgt.org/t/123.jpg", data["coverUrl"])
        assertEquals("2026-03-24T03:00:00", data["uploadDate"])
        assertEquals(6, data["pageCount"])

        @Suppress("UNCHECKED_CAST")
        val classifications = data["classifications"] as List<Map<String, Any?>>
        assertEquals(1, classifications.size)
        assertEquals("uploader", classifications.single()["kind"])
        assertEquals("test_uploader", classifications.single()["label"])

        @Suppress("UNCHECKED_CAST")
        val chapters = data["chapters"] as List<Map<String, Any?>>
        assertEquals(
            listOf("__ehpart__:123:abc:0", "__ehpart__:123:abc:1", "__ehpart__:123:abc:2"),
            chapters.map { it["id"] },
        )
        assertEquals(listOf("Part 1", "Part 2", "Part 3"), chapters.map { it["title"] })
    }

    @Test
    fun `detail operation falls back to single Part 1 and rejects malformed HTML`() {
        var bodyToReturn = singlePartDetailHtml
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                statusCode = 200,
                finalUrl = request.url,
                body = bodyToReturn,
            )
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = ehentaiSnapshot()
        engine.configureSource(snapshot)

        val singleReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "eh-detail-single",
                sourceId = "ehentai",
                configRevision = "1.0.0",
                operation = "detail",
                params = mapOf("contentId" to "321/xyz"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, singleReply.status)
        assertNull(singleReply.data!!["uploadDate"])
        assertNull(singleReply.data!!["classifications"])
        assertEquals(2, singleReply.data!!["pageCount"])
        @Suppress("UNCHECKED_CAST")
        val singleChapters = singleReply.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(1, singleChapters.size)
        assertEquals("__ehpart__:321:xyz:0", singleChapters.single()["id"])
        assertEquals("Part 1", singleChapters.single()["title"])

        bodyToReturn = "<html><body><div>truncated error page</div></body></html>"
        val badReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "eh-detail-bad",
                sourceId = "ehentai",
                configRevision = "1.0.0",
                operation = "detail",
                params = mapOf("contentId" to "321/xyz"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, badReply.status)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, badReply.error?.code)
    }
}
