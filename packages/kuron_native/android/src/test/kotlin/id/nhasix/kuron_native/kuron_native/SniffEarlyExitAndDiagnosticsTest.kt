package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class SniffEarlyExitAndDiagnosticsTest {

    @Test
    fun `early exit triggers on main-frame 4xx and 5xx when no streams collected`() {
        for (status in listOf(400, 403, 404, 429, 500, 502, 503, 599)) {
            assertTrue(
                ProxyWebViewHandler.shouldEarlyExitSniffHttpError(
                    isMainFrame = true,
                    statusCode = status,
                    hasCollectedStreams = false,
                ),
                "Expected early exit for main-frame HTTP $status",
            )
        }
    }

    @Test
    fun `early exit never triggers for subframe errors`() {
        for (status in listOf(403, 404, 500)) {
            assertFalse(
                ProxyWebViewHandler.shouldEarlyExitSniffHttpError(
                    isMainFrame = false,
                    statusCode = status,
                    hasCollectedStreams = false,
                ),
                "Expected no early exit for subframe HTTP $status",
            )
        }
    }

    @Test
    fun `early exit preserves already collected streams`() {
        for (status in listOf(403, 404, 500)) {
            assertFalse(
                ProxyWebViewHandler.shouldEarlyExitSniffHttpError(
                    isMainFrame = true,
                    statusCode = status,
                    hasCollectedStreams = true,
                ),
                "Expected no early exit when streams already collected on HTTP $status",
            )
        }
    }

    @Test
    fun `early exit ignores non-error HTTP statuses`() {
        for (status in listOf(-1, 0, 200, 204, 301, 302, 307, 399, 600)) {
            assertFalse(
                ProxyWebViewHandler.shouldEarlyExitSniffHttpError(
                    isMainFrame = true,
                    statusCode = status,
                    hasCollectedStreams = false,
                ),
                "Expected no early exit for HTTP $status",
            )
        }
    }

    @Test
    fun `safeLogHost strips path query fragment and userinfo`() {
        assertEquals(
            "cdn.example.com",
            ProxyWebViewHandler.safeLogHost(
                "https://user:secret@CDN.EXAMPLE.COM:8443/v/master.m3u8?token=abc#frag",
            ),
        )
        assertEquals("unknown", ProxyWebViewHandler.safeLogHost(null))
        assertEquals("unknown", ProxyWebViewHandler.safeLogHost(""))
        assertEquals("unknown", ProxyWebViewHandler.safeLogHost("not a valid url?token=abc"))
    }

    @Test
    fun `classifyMediaRejectReason distinguishes scheme from host gate`() {
        assertEquals(
            ProxyWebViewHandler.Companion.MediaRejectReason.SCHEME,
            ProxyWebViewHandler.classifyMediaRejectReason("ftp://cdn.example.com/v.mp4"),
        )
        assertEquals(
            ProxyWebViewHandler.Companion.MediaRejectReason.SCHEME,
            ProxyWebViewHandler.classifyMediaRejectReason("/relative/v.m3u8"),
        )
        assertEquals(
            ProxyWebViewHandler.Companion.MediaRejectReason.HOST_GATE,
            ProxyWebViewHandler.classifyMediaRejectReason("https://foreign.example/v.m3u8"),
        )
    }

    @Test
    fun `early exit gate blocks stream loss under concurrent record and exit`() {
        val pool = Executors.newFixedThreadPool(3)
        try {
            repeat(500) {
                val collected = LinkedHashMap<String, String>()
                val gate = ProxyWebViewHandler.Companion.SniffEarlyExitGate(collected)
                val ready = CountDownLatch(3)
                val go = CountDownLatch(1)
                val recordedUi = AtomicBoolean(false)
                val recordedBg = AtomicBoolean(false)
                val exited = AtomicBoolean(false)
                val insertedCount = AtomicInteger(0)

                val fUi = pool.submit {
                    ready.countDown()
                    go.await(2, TimeUnit.SECONDS)
                    // Mirrors pollHanimeManifest holding collected lock first.
                    synchronized(collected) {
                        recordedUi.set(
                            gate.tryRecordStream {
                                val added = collected.put("https://cdn.example/ui.m3u8", "ui") == null
                                if (added) insertedCount.incrementAndGet()
                                added
                            },
                        )
                    }
                }
                val fBg = pool.submit {
                    ready.countDown()
                    go.await(2, TimeUnit.SECONDS)
                    // Mirrors shouldInterceptRequest / onJsonBody using gate lock.
                    recordedBg.set(
                        gate.tryRecordStream {
                            val added = collected.put("https://cdn.example/bg.m3u8", "bg") == null
                            if (added) insertedCount.incrementAndGet()
                            added
                        },
                    )
                }
                val fExit = pool.submit {
                    ready.countDown()
                    go.await(2, TimeUnit.SECONDS)
                    exited.set(gate.tryEarlyExit(isMainFrame = true, statusCode = 404))
                }

                assertTrue(ready.await(2, TimeUnit.SECONDS))
                go.countDown()
                fUi.get(2, TimeUnit.SECONDS)
                fBg.get(2, TimeUnit.SECONDS)
                fExit.get(2, TimeUnit.SECONDS)

                val anyRecorded = recordedUi.get() || recordedBg.get()
                // Mutual exclusion: never both record a stream AND early-exit empty.
                assertFalse(anyRecorded && exited.get())
                // Exactly one outcome wins (no lost stream, no deadlock).
                assertTrue(anyRecorded || exited.get())
                assertEquals(if (exited.get()) 0 else collected.size, insertedCount.get())
                assertEquals(if (exited.get()) 0 else insertedCount.get(), collected.size)
            }
        } finally {
            pool.shutdownNow()
        }
    }

    @Test
    fun `early exit gate refuses second exit and post-exit inserts`() {
        val gate = ProxyWebViewHandler.Companion.SniffEarlyExitGate()
        assertTrue(gate.tryEarlyExit(isMainFrame = true, statusCode = 500))
        assertFalse(gate.tryEarlyExit(isMainFrame = true, statusCode = 500))
        assertFalse(gate.tryRecordStream { true })
    }
}
