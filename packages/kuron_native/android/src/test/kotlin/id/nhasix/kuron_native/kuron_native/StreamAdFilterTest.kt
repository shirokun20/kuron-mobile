package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import org.junit.jupiter.api.Test
import org.mockito.Mockito
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class StreamAdFilterTest {

    // android.jar stubs Uri.parse in unit tests; answer with a mock whose
    // host/path mirror java.net.URI (same pattern as RangeChunkedDataSourceTest).
    private fun withParsedUri(url: String, block: () -> Unit) {
        Mockito.mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(Mockito.anyString()) }
                .thenAnswer { invocation ->
                    val raw = invocation.getArgument<String>(0)
                    val parsed = java.net.URI(raw)
                    Mockito.mock(Uri::class.java).also { uri ->
                        Mockito.`when`(uri.toString()).thenReturn(raw)
                        Mockito.`when`(uri.host).thenReturn(parsed.host)
                        Mockito.`when`(uri.path).thenReturn(parsed.path)
                    }
                }
            block()
        }
    }

    @Test
    fun `stream regex matches trailing-slash tokenized mp4`() {
        val match = ProxyWebViewHandler.STREAM_URL_REGEX.find(
            "https://hentai-moon.com/get_file/1/abc/4294.mp4/?v-acctoken=xyz",
        )
        assertNotNull(match)
        assertEquals("mp4", match.groupValues[1].lowercase())
    }

    @Test
    fun `stream regex still matches query and bare extensions`() {
        assertNotNull(ProxyWebViewHandler.STREAM_URL_REGEX.find("https://h/x.mp4?token=1"))
        assertNotNull(ProxyWebViewHandler.STREAM_URL_REGEX.find("https://h/master.m3u8"))
        assertNotNull(ProxyWebViewHandler.STREAM_URL_REGEX.find("https://h/manifest.mpd/"))
    }

    @Test
    fun `stream regex rejects look-alike suffixes`() {
        assertNull(ProxyWebViewHandler.STREAM_URL_REGEX.find("https://h/4294.mp4.html"))
        assertNull(ProxyWebViewHandler.STREAM_URL_REGEX.find("https://h/clip.mp4foo"))
        assertNull(ProxyWebViewHandler.STREAM_URL_REGEX.find("https://example.com/clip.mp4/extra"))
    }

    @Test
    fun `built-in ad hosts are never bypassed by allowedHosts`() {
        val url = "https://www.mgid.com/widget.js"
        withParsedUri(url) {
            assertTrue(
                AdBlocker.isStreamAd(url, allowedHosts = setOf("mgid.com")),
            )
            assertTrue(
                AdBlocker.isStreamAd(url, allowedHosts = setOf("example.com", "mgid.com")),
            )
        }
    }

    @Test
    fun `extraAdHosts blocks even when host is in allowedHosts`() {
        val url = "https://ads.cdn.example.com/4294.mp4/?v-acctoken=xyz"
        withParsedUri(url) {
            assertTrue(
                AdBlocker.isStreamAd(
                    url,
                    allowedHosts = setOf("cdn.example.com"),
                    extraAdHosts = setOf("ads.cdn.example.com"),
                ),
            )
            // Same allowed host without the explicit exclusion is not blocked.
            assertFalse(
                AdBlocker.isStreamAd(
                    url,
                    allowedHosts = setOf("cdn.example.com"),
                ),
            )
            // Non-ad subdomain of the allowed CDN stays allowed.
            assertFalse(
                AdBlocker.isStreamAd(
                    "https://edge.cdn.example.com/4294.mp4",
                    allowedHosts = setOf("cdn.example.com"),
                    extraAdHosts = setOf("ads.cdn.example.com"),
                ),
            )
        }
    }
}
