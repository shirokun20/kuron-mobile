package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class SniffQueryStripTest {

    private val rule = SniffQueryStripRule(
        urlContains = "/xhr/video/",
        param = "supportedFormats",
        stripValues = listOf("av1"),
    )

    private fun rewrite(url: String, r: SniffQueryStripRule = rule): String? =
        ProxyWebViewHandler.rewriteSniffQueryStripUrl(url, r)

    @Test
    fun `strips av1 and leaves other params intact`() {
        assertEquals(
            "https://www.eporner.com/xhr/video/ZXDVILAf4mY?hash=abc123&domain=www.eporner.com" +
                "&supportedFormats=hls,dash,h265,vp9,mp4&_=42",
            rewrite(
                "https://www.eporner.com/xhr/video/ZXDVILAf4mY?hash=abc123" +
                    "&domain=www.eporner.com&supportedFormats=hls,dash,h265,vp9,av1,mp4&_=42",
            ),
        )
    }

    @Test
    fun `preserves unrelated params raw encoding and order`() {
        assertEquals(
            "https://h.example/xhr/video/V?q=a%20b&supportedFormats=hls,mp4&tok=%2F%3D",
            rewrite(
                "https://h.example/xhr/video/V?q=a%20b&supportedFormats=hls,av1,mp4&tok=%2F%3D",
            ),
        )
    }

    @Test
    fun `returns null when strip value absent`() {
        assertNull(
            rewrite("https://h.example/xhr/video/V?supportedFormats=hls,mp4"),
        )
    }

    @Test
    fun `preserves unrelated urls without urlContains match`() {
        assertNull(
            rewrite("https://h.example/other?supportedFormats=hls,av1,mp4"),
        )
        // Value present but host/path different: param untouched elsewhere.
        assertNull(rewrite("https://h.example/video?supportedFormats=av1"))
    }

    @Test
    fun `canonical eporner case - av1 only ladder becomes plain hls ladder`() {
        // Rule strips av1 only; dash/h265/vp9 stay (probe proved they do
        // not affect the returned HLS ladder).
        assertEquals(
            "https://dash.example/xhr/video/ZXDVILAf4mY?hash=tok&supportedFormats=hls,dash,h265,vp9,mp4",
            rewrite(
                "https://dash.example/xhr/video/ZXDVILAf4mY?hash=tok" +
                    "&supportedFormats=hls,dash,h265,vp9,av1,mp4",
            ),
        )
    }

    @Test
    fun `handles empty whitespace and malformed urls`() {
        assertNull(rewrite(""))
        assertNull(rewrite("   "))
        assertNull(rewrite("not a url"))
        assertNull(rewrite("https://h.example/xhr/video/V"))
        assertNull(rewrite("https://h.example/xhr/video/V?other=1"))
        assertNull(rewrite("https://h.example/xhr/video/V?supportedFormats="))
    }

    @Test
    fun `rejects non http schemes and hostless urls`() {
        assertNull(rewrite("ftp://h.example/xhr/video/V?supportedFormats=av1,mp4"))
        assertNull(rewrite("file:///xhr/video/V?supportedFormats=av1,mp4"))
        assertNull(rewrite("/xhr/video/V?supportedFormats=av1,mp4"))
        assertNull(rewrite("https:///xhr/video/V?supportedFormats=av1,mp4"))
    }

    @Test
    fun `case insensitive value and strip matching with whitespace`() {
        val messy = SniffQueryStripRule(
            urlContains = "/xhr/video/",
            param = "supportedFormats",
            stripValues = listOf(" AV1 ", "Vp9"),
        )
        assertEquals(
            "https://h.example/xhr/video/V?supportedFormats=hls,mp4",
            rewrite(
                "https://h.example/xhr/video/V?supportedFormats=hls,%20Av1%20,VP9,mp4",
                messy,
            ),
        )
    }

    @Test
    fun `all values stripped drops param and question mark cleanly`() {
        assertEquals(
            "https://h.example/xhr/video/V?hash=abc",
            rewrite("https://h.example/xhr/video/V?hash=abc&supportedFormats=av1"),
        )
        assertEquals(
            "https://h.example/xhr/video/V",
            rewrite("https://h.example/xhr/video/V?supportedFormats=av1"),
        )
    }

    @Test
    fun `incomplete rules never rewrite`() {
        val url = "https://h.example/xhr/video/V?supportedFormats=hls,av1,mp4"
        assertNull(rewrite(url, rule.copy(urlContains = "")))
        assertNull(rewrite(url, rule.copy(param = "  ")))
        assertNull(rewrite(url, rule.copy(stripValues = emptyList())))
        assertNull(rewrite(url, rule.copy(stripValues = listOf(" ", ""))))
    }

    @Test
    fun `fragment is preserved and uppercase scheme accepted`() {
        assertEquals(
            "HTTPS://h.example/xhr/video/V?supportedFormats=hls#frag",
            rewrite("HTTPS://h.example/xhr/video/V?supportedFormats=hls,av1#frag"),
        )
    }

    @Test
    fun `encoded comma value still splits`() {
        assertEquals(
            "https://h.example/xhr/video/V?supportedFormats=hls,mp4",
            rewrite("https://h.example/xhr/video/V?supportedFormats=hls%2Cav1%2Cmp4"),
        )
    }

    @Test
    fun `extractStreamUrlsFromJsonBody unescapes slashes and orders hls first`() {
        val json = """
            {
              "available": true,
              "sources": {
                "mp4": {
                  "720p": {"src": "https:\/\/vid-s21.eporner.com\/v1\/tok\/123-720p.mp4"}
                },
                "hls": {
                  "auto": {"src": "https:\/\/dash-s21.eporner.com\/hls\/v1\/123-.mp4.urlset\/master.m3u8?hash=abc\u0026expires=999\u0026ip=1.2.3.4"}
                }
              },
              "thumb": "https:\/\/static.eporner.com\/thumb.jpg"
            }
        """.trimIndent()
        val urls = ProxyWebViewHandler.extractStreamUrlsFromJsonBody(json)
        assertEquals(
            listOf(
                "https://dash-s21.eporner.com/hls/v1/123-.mp4.urlset/master.m3u8?hash=abc&expires=999&ip=1.2.3.4",
                "https://vid-s21.eporner.com/v1/tok/123-720p.mp4",
            ),
            urls,
        )
    }

    @Test
    fun `extractStreamUrlsFromJsonBody ignores non-media and oversized bodies`() {
        assertTrue(ProxyWebViewHandler.extractStreamUrlsFromJsonBody("").isEmpty())
        assertTrue(
            ProxyWebViewHandler.extractStreamUrlsFromJsonBody(
                """{"page":"https://eporner.com/video-abc/slug/"}""",
            ).isEmpty(),
        )
        val huge = "a".repeat(ProxyWebViewHandler.SNIFF_QUERY_STRIP_MAX_BYTES + 1)
        assertTrue(ProxyWebViewHandler.extractStreamUrlsFromJsonBody(huge).isEmpty())
    }
}
