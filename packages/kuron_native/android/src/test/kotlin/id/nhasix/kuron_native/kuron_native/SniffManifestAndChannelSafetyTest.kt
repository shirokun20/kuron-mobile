package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import io.flutter.plugin.common.MethodCall
import org.junit.jupiter.api.Test
import org.mockito.Mockito
import kotlin.test.assertEquals
import kotlin.test.assertTrue

internal class SniffManifestAndChannelSafetyTest {

    // android.jar stubs Uri.parse in unit tests; mirror java.net.URI
    // (same pattern as StreamAdFilterTest).
    private fun withParsedUri(block: () -> Unit) {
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

    @Test
    fun `manifest candidates run ad and collection gates`() {
        withParsedUri {
            val accepted = ProxyWebViewHandler.filterManifestCandidates(
                urls = listOf(
                    "https://cdn.example.com/v/master.m3u8",
                    "https://ads.cdn.example.com/v/master.m3u8",
                    "https://foreign.example/v/master.m3u8",
                    "not a url",
                    "",
                ),
                allowedHosts = setOf("cdn.example.com"),
                extraAdHosts = setOf("ads.cdn.example.com"),
                collectionGateHosts = setOf("cdn.example.com"),
            )
            assertEquals(
                listOf("https://cdn.example.com/v/master.m3u8"),
                accepted,
            )
        }
    }

    @Test
    fun `manifest with only rejected candidates yields empty (no early settle)`() {
        withParsedUri {
            val accepted = ProxyWebViewHandler.filterManifestCandidates(
                urls = listOf(
                    "https://ads.cdn.example.com/v/master.m3u8",
                    "https://foreign.example/v/master.m3u8",
                ),
                allowedHosts = setOf("cdn.example.com"),
                extraAdHosts = setOf("ads.cdn.example.com"),
                collectionGateHosts = setOf("cdn.example.com"),
            )
            assertTrue(accepted.isEmpty())
        }
    }

    @Test
    fun `channel string list extraction drops non-String members`() {
        val call = MethodCall(
            "sniffVideoStreams",
            mapOf<String, Any?>(
                "allowedHosts" to listOf("cdn.example.com", 42, null, true),
                "extraAdHosts" to "not-a-list",
                "enforceAllowedHosts" to listOf("a.example.com"),
            ),
        )
        assertEquals(
            listOf("cdn.example.com"),
            KuronNativePlugin.safeStringListArg(call, "allowedHosts"),
        )
        assertEquals(
            emptyList(),
            KuronNativePlugin.safeStringListArg(call, "extraAdHosts"),
        )
        assertEquals(
            listOf("a.example.com"),
            KuronNativePlugin.safeStringListArg(call, "enforceAllowedHosts"),
        )
        assertEquals(
            emptyList(),
            KuronNativePlugin.safeStringListArg(call, "missing"),
        )
    }

    @Test
    fun `live executor is ensured after shutdown on reattach`() {
        val dead = java.util.concurrent.Executors.newFixedThreadPool(1)
        dead.shutdown()
        val live = KuronNativePlugin.ensureLiveExecutor(dead)
        kotlin.test.assertNotSame(dead, live)
        kotlin.test.assertFalse(live.isShutdown)
        val ran = java.util.concurrent.CountDownLatch(1)
        live.execute { ran.countDown() }
        kotlin.test.assertTrue(ran.await(2, java.util.concurrent.TimeUnit.SECONDS))
        val again = KuronNativePlugin.ensureLiveExecutor(live)
        kotlin.test.assertSame(live, again)
        live.shutdown()
    }

    @Test
    fun `channel headers extraction drops non-String entries`() {
        val call = MethodCall(
            "sniffVideoStreams",
            mapOf<String, Any?>(
                "headers" to mapOf<Any?, Any?>(
                    "Referer" to "https://example.com/",
                    "X-Num" to 7,
                    3 to "bad-key",
                ),
            ),
        )
        assertEquals(
            mapOf("Referer" to "https://example.com/"),
            KuronNativePlugin.safeStringMapArg(call, "headers"),
        )
    }
}
