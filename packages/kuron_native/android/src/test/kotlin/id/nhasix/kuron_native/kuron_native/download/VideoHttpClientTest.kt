package id.nhasix.kuron_native.kuron_native.download

import okhttp3.Protocol
import org.junit.jupiter.api.Test
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertSame
import kotlin.test.assertTrue

// Item 239: global HTTP/1.1 pin (b3004c8e) 403s Cloudflare ALPN hosts
// (MissAV c.surrit.com). HTTP/2+1.1 must be the default; HTTP/1.1 pin is
// scoped strictly to the ss.ixq.pp.ua CF Worker relay host.
class VideoHttpClientTest {
    @Test
    fun defaultClientAllowsHttp2AndHttp11() {
        val client = VideoHttpClient.create()
        assertEquals(
            listOf(Protocol.HTTP_2, Protocol.HTTP_1_1),
            client.protocols,
        )
    }

    @Test
    fun relayHostPinsHttp11Only() {
        assertTrue(VideoHttpClient.shouldPinHttp1("ss.ixq.pp.ua"))
        assertTrue(VideoHttpClient.shouldPinHttp1("SS.IXQ.PP.UA"))
        assertTrue(VideoHttpClient.shouldPinHttp1("cdn.ss.ixq.pp.ua"))
        val client = VideoHttpClient.clientForUrl(
            "https://ss.ixq.pp.ua/view?url=https%3A%2F%2Fexample.com%2Fv.mp4",
        )
        assertEquals(listOf(Protocol.HTTP_1_1), client.protocols)
    }

    @Test
    fun generalAndSpoofedHostsUseDefaultProtocols() {
        val general = listOf(
            "https://c.surrit.com/hls/playlist.m3u8",
            "https://missav.live/watch/abc",
            "https://notss.ixq.pp.ua/v/1",
            "https://ss.ixq.pp.ua.evil.com/v/1",
            "https://example.com/v.mp4",
        )
        for (url in general) {
            assertFalse(VideoHttpClient.shouldPinHttp1ForUrl(url), url)
            assertEquals(
                listOf(Protocol.HTTP_2, Protocol.HTTP_1_1),
                VideoHttpClient.clientForUrl(url).protocols,
                url,
            )
        }
        assertFalse(VideoHttpClient.shouldPinHttp1(null))
        assertFalse(VideoHttpClient.shouldPinHttp1(""))
        assertFalse(VideoHttpClient.shouldPinHttp1("ss.ixq.pp.ua.evil.com"))
        assertFalse(VideoHttpClient.shouldPinHttp1("notss.ixq.pp.ua"))
        assertFalse(VideoHttpClient.shouldPinHttp1ForUrl("not-a-url"))
        assertFalse(VideoHttpClient.shouldPinHttp1ForUrl(null))
        // Codex ctx_d7a4253f697f regressions: empty labels / double trailing
        // dot / non-strict scheme authority must never pin.
        assertFalse(VideoHttpClient.shouldPinHttp1("foo..ss.ixq.pp.ua"))
        assertFalse(VideoHttpClient.shouldPinHttp1("ss.ixq.pp.ua.."))
        assertFalse(VideoHttpClient.shouldPinHttp1ForUrl("https:/ss.ixq.pp.ua/"))
        assertFalse(VideoHttpClient.shouldPinHttp1ForUrl("https:ss.ixq.pp.ua/"))
        assertFalse(VideoHttpClient.shouldPinHttp1ForUrl("https:///ss.ixq.pp.ua/"))
        assertFalse(VideoHttpClient.shouldPinHttp1ForUrl("https:////ss.ixq.pp.ua/"))
    }

    @Test
    fun derivedRelayClientSharesPoolAndTimeouts() {
        val relay = VideoHttpClient.clientForUrl(
            "https://ss.ixq.pp.ua/view?url=x",
            connectTimeoutSeconds = 15,
            readTimeoutSeconds = 25,
        )
        val general = VideoHttpClient.clientForUrl(
            "https://c.surrit.com/hls/playlist.m3u8",
            connectTimeoutSeconds = 15,
            readTimeoutSeconds = 25,
        )
        // Same shared pool instance: no second pool/leak from derivation.
        assertSame(general.connectionPool, relay.connectionPool)
        assertSame(general.dispatcher, relay.dispatcher)
        assertEquals(general.connectTimeoutMillis, relay.connectTimeoutMillis)
        assertEquals(general.readTimeoutMillis, relay.readTimeoutMillis)
        assertEquals(15_000, relay.connectTimeoutMillis)
        assertEquals(25_000, relay.readTimeoutMillis)
        // Call timeout flows through the same derivation path.
        val timed = VideoHttpClient.clientForUrl(
            "https://ss.ixq.pp.ua/view?url=x",
            callTimeoutMinutes = 10,
        )
        assertEquals(TimeUnit.MINUTES.toMillis(10), timed.callTimeoutMillis.toLong())
    }
}
