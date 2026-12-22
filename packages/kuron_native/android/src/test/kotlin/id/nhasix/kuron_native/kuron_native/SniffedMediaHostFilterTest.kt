package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import org.junit.jupiter.api.Test
import org.mockito.Mockito
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class SniffedMediaHostFilterTest {

    // android.jar stubs Uri.parse in unit tests; mirror java.net.URI
    // (same pattern as StreamAdFilterTest).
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
                        Mockito.`when`(uri.scheme).thenReturn(parsed.scheme)
                        Mockito.`when`(uri.userInfo).thenReturn(parsed.userInfo)
                        Mockito.`when`(uri.port).thenReturn(parsed.port)
                        Mockito.`when`(uri.authority).thenReturn(parsed.authority)
                    }
                }
            block()
        }
    }

    private val allowed = setOf("eporner.com", "cdn.example.com")

    @Test
    fun `exact and subdomain hosts pass`() {
        withParsedUri("https://eporner.com/v/1.mp4") {
            assertTrue(ProxyWebViewHandler.isCollectedMediaAllowed("https://eporner.com/v/1.mp4", allowed))
        }
        withParsedUri("https://edge1.cdn.example.com/v.m3u8") {
            assertTrue(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://edge1.cdn.example.com/v.m3u8",
                    allowed,
                ),
            )
        }
    }

    @Test
    fun `lookalike and foreign hosts are rejected`() {
        withParsedUri("https://evileporner.com/v.mp4") {
            assertFalse(ProxyWebViewHandler.isCollectedMediaAllowed("https://evileporner.com/v.mp4", allowed))
        }
        withParsedUri("https://eporner.com.evil.example/v.mp4") {
            assertFalse(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://eporner.com.evil.example/v.mp4",
                    allowed,
                ),
            )
        }
        withParsedUri("https://ads.foreign.example/v.mp4") {
            assertFalse(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://ads.foreign.example/v.mp4",
                    allowed,
                ),
            )
        }
    }

    @Test
    fun `userinfo is rejected outright`() {
        withParsedUri("https://eporner.com@evil.example/v.mp4") {
            assertFalse(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://eporner.com@evil.example/v.mp4",
                    allowed,
                ),
            )
        }
        withParsedUri("https://user@eporner.com/v.mp4") {
            assertFalse(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://user@eporner.com/v.mp4",
                    allowed,
                ),
            )
        }
    }

    @Test
    fun `non-http schemes and malformed ports are rejected`() {
        for (url in listOf(
            "ftp://eporner.com/v.mp4",
            "file:///eporner.com/v.mp4",
            "eporner.com/v.mp4",
            "//eporner.com/v.mp4",
            "https://eporner.com:99999/v.mp4",
            "https://eporner.com:-1/v.mp4",
            "https://eporner.com:abc/v.mp4",
            "https://eporner.com:/v.mp4",
        )) {
            withParsedUri(url) {
                assertFalse(
                    ProxyWebViewHandler.isCollectedMediaAllowed(url, allowed),
                    url,
                )
            }
        }
        withParsedUri("https://eporner.com:443/v.mp4") {
            assertTrue(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://eporner.com:443/v.mp4",
                    allowed,
                ),
            )
        }
        withParsedUri("http://eporner.com:8080/v.mp4") {
            assertTrue(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "http://eporner.com:8080/v.mp4",
                    allowed,
                ),
            )
        }
    }

    @Test
    fun `uppercase schemes pass and encoded authority is rejected`() {
        withParsedUri("HTTPS://EPORNER.COM/v.mp4") {
            assertTrue(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "HTTPS://EPORNER.COM/v.mp4",
                    allowed,
                ),
            )
        }
        withParsedUri("HtTp://eporner.com/v.mp4") {
            assertTrue(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "HtTp://eporner.com/v.mp4",
                    allowed,
                ),
            )
        }
        withParsedUri("https://eporner%2ecom/v.mp4") {
            assertFalse(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://eporner%2ecom/v.mp4",
                    allowed,
                ),
            )
        }
        withParsedUri("https://eporner.com%3a443/v.mp4") {
            assertFalse(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://eporner.com%3a443/v.mp4",
                    allowed,
                ),
            )
        }
    }

    @Test
    fun `empty allow-list is permissive`() {
        withParsedUri("https://anything.example/v.mp4") {
            assertTrue(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://anything.example/v.mp4",
                    emptySet(),
                ),
            )
        }
    }

    @Test
    fun `malformed and hostless urls are rejected when allow-list non-empty`() {
        withParsedUri("/relative/v.mp4") {
            assertFalse(ProxyWebViewHandler.isCollectedMediaAllowed("/relative/v.mp4", allowed))
        }
        assertFalse(ProxyWebViewHandler.isCollectedMediaAllowed("", allowed))
        assertFalse(ProxyWebViewHandler.isCollectedMediaAllowed(null, allowed))
    }

    @Test
    fun `blank and malformed allow-list entries are ignored`() {
        withParsedUri("https://anything.example/v.mp4") {
            assertTrue(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://anything.example/v.mp4",
                    setOf("", "  ", "http://eporner.com/x", "*", "bad_host!", "eporner.com:8080", "eporner.com/path"),
                ),
            )
        }
        withParsedUri("https://foreign.example/v.mp4") {
            assertFalse(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://foreign.example/v.mp4",
                    setOf("junk!!", "eporner.com"),
                ),
            )
        }
    }

    @Test
    fun `entries are normalized for case and dots`() {
        withParsedUri("https://EPORNER.COM/v.mp4") {
            assertTrue(
                ProxyWebViewHandler.isCollectedMediaAllowed(
                    "https://EPORNER.COM/v.mp4",
                    setOf(".Eporner.com."),
                ),
            )
        }
    }
}
