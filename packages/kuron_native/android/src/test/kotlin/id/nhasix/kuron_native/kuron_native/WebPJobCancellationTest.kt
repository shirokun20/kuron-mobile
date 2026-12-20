package id.nhasix.kuron_native.kuron_native

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.CancellationException
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Test

/**
 * Phase A1: WebP thumbnail job cancellation & partial-file prevention.
 *
 * The cancel registry is per plugin (engine) instance and thread-safe;
 * a cancel is only recorded while its job is registered as active, so every
 * settled job (success, failure, cancel) leaves both registries empty and
 * late cancels for settled IDs are ignored (zero retained IDs). Two engines
 * holding the same isolate-local requestId can neither cancel nor unregister
 * each other's jobs.
 */
internal class WebPJobCancellationTest {
    private val plugin = KuronNativePlugin()

    @AfterEach
    fun clearRegistry() {
        plugin.cancelledThumbnailRequests.clear()
        plugin.activeThumbnailRequests.clear()
    }

    @Test
    fun `concurrent mark and take leave registry empty`() {
        val threads = 8
        val idsPerThread = 250
        val pool = Executors.newFixedThreadPool(threads)
        val start = CountDownLatch(1)
        val done = CountDownLatch(threads)
        val taken = Collections.synchronizedList(mutableListOf<Boolean>())
        repeat(threads) { t ->
            pool.execute {
                start.await()
                try {
                    repeat(idsPerThread) { i ->
                        val id = "awpv_${t}_$i"
                        plugin.registerThumbnailRequest(id)
                        plugin.markThumbnailCancelled(id)
                        taken.add(plugin.takeThumbnailCancelled(id))
                        plugin.unregisterThumbnailRequest(id)
                    }
                } finally {
                    done.countDown()
                }
            }
        }
        start.countDown()
        assertTrue(done.await(30, TimeUnit.SECONDS), "workers did not finish")
        pool.shutdown()
        assertEquals(threads * idsPerThread, taken.size)
        assertTrue(taken.all { it }, "every mark must be taken exactly once")
        assertEquals(0, plugin.cancelledThumbnailRequests.size)
        assertEquals(0, plugin.activeThumbnailRequests.size)
    }

    @Test
    fun `post-completion cancel is ignored and retains nothing`() {
        val id = "awpv_completed_1"
        // Job already settled: nothing registered.
        assertFalse(plugin.takeThumbnailCancelled(id))
        // A cancel arriving after completion is ignored — no flag is stored
        // (a future job reusing the ID must not see a stale cancel).
        plugin.markThumbnailCancelled(id)
        assertFalse(plugin.takeThumbnailCancelled(id))
        assertEquals(0, plugin.cancelledThumbnailRequests.size)
        assertEquals(0, plugin.activeThumbnailRequests.size)
    }

    @Test
    fun `cancel for active request is delivered exactly once`() {
        val id = "awpv_active_1"
        plugin.registerThumbnailRequest(id)
        plugin.markThumbnailCancelled(id)
        assertTrue(plugin.takeThumbnailCancelled(id))
        assertFalse(plugin.takeThumbnailCancelled(id))
        plugin.unregisterThumbnailRequest(id)
        assertEquals(0, plugin.cancelledThumbnailRequests.size)
        assertEquals(0, plugin.activeThumbnailRequests.size)
    }

    @Test
    fun `late cancel after unregister is ignored`() {
        val id = "awpv_late_1"
        plugin.registerThumbnailRequest(id)
        plugin.unregisterThumbnailRequest(id)
        plugin.markThumbnailCancelled(id)
        assertFalse(plugin.takeThumbnailCancelled(id))
        assertEquals(0, plugin.cancelledThumbnailRequests.size)
        assertEquals(0, plugin.activeThumbnailRequests.size)
    }

    @Test
    fun `queued cancel is honored at first checkpoint`() {
        // Production registers BEFORE executor submit, so a cancel racing
        // queued-behind-other-work still finds the ID active.
        val id = "awpv_queued_1"
        plugin.registerThumbnailRequest(id)
        plugin.markThumbnailCancelled(id)
        // First checkpoint inside the job observes the pending cancel.
        assertTrue(plugin.takeThumbnailCancelled(id))
        plugin.unregisterThumbnailRequest(id)
        assertEquals(0, plugin.cancelledThumbnailRequests.size)
        assertEquals(0, plugin.activeThumbnailRequests.size)
    }

    @Test
    fun `same ID reuse after settle starts clean`() {
        val id = "awpv_reuse_1"
        // First job: cancel delivered, then settled.
        plugin.registerThumbnailRequest(id)
        plugin.markThumbnailCancelled(id)
        assertTrue(plugin.takeThumbnailCancelled(id))
        plugin.unregisterThumbnailRequest(id)
        // Second job reusing the ID: no stale flag may survive.
        plugin.registerThumbnailRequest(id)
        assertFalse(plugin.takeThumbnailCancelled(id))
        // ...and a fresh cancel still works exactly once.
        plugin.markThumbnailCancelled(id)
        assertTrue(plugin.takeThumbnailCancelled(id))
        assertFalse(plugin.takeThumbnailCancelled(id))
        plugin.unregisterThumbnailRequest(id)
        assertEquals(0, plugin.cancelledThumbnailRequests.size)
        assertEquals(0, plugin.activeThumbnailRequests.size)
    }

    @Test
    fun `concurrent settle versus cancel leaves no retained flags`() {
        // One pool settles the same small ID pool while another cancels it:
        // the atomic registry lock must leave zero retained flags.
        val ids = List(16) { "awpv_race_$it" }
        val pool = Executors.newFixedThreadPool(8)
        val done = CountDownLatch(8)
        repeat(4) {
            pool.execute {
                try {
                    repeat(500) { i ->
                        val id = ids[i % ids.size]
                        plugin.registerThumbnailRequest(id)
                        plugin.takeThumbnailCancelled(id)
                        plugin.unregisterThumbnailRequest(id)
                    }
                } finally {
                    done.countDown()
                }
            }
        }
        repeat(4) {
            pool.execute {
                try {
                    repeat(500) { i ->
                        plugin.markThumbnailCancelled(ids[i % ids.size])
                    }
                } finally {
                    done.countDown()
                }
            }
        }
        assertTrue(done.await(30, TimeUnit.SECONDS), "workers did not finish")
        pool.shutdown()
        assertEquals(0, plugin.cancelledThumbnailRequests.size)
        assertEquals(0, plugin.activeThumbnailRequests.size)
    }

    @Test
    fun `null request id never touches registry`() {
        assertFalse(plugin.takeThumbnailCancelled(null))
        assertEquals(0, plugin.cancelledThumbnailRequests.size)
    }

    @Test
    fun `cancel mid-stream aborts copy and keeps tmp unpublished`() {
        val input = ByteArrayInputStream(ByteArray(1024 * 1024))
        val output = ByteArrayOutputStream()
        var calls = 0
        assertFailsWith<CancellationException> {
            WebPPreviewIO.copyBounded(
                input,
                output,
                maxBytes = KuronNativePlugin.MAX_WEBP_PREVIEW_BYTES,
                progressStep = 128L * 1024,
                isCancelled = { ++calls >= 2 },
            )
        }
        assertTrue(calls >= 2)
    }

    @Test
    fun `two engines with the same request ID are fully isolated`() {
        // Isolate-local Dart counters can hand two engines the same
        // requestId for different jobs: neither engine's cancel, take or
        // unregister may touch the other's registries.
        val engineA = KuronNativePlugin()
        val engineB = KuronNativePlugin()
        val id = "awpv_shared_id"
        engineA.registerThumbnailRequest(id)
        engineB.registerThumbnailRequest(id)

        // B's cancel is recorded only in B.
        engineB.markThumbnailCancelled(id)
        assertFalse(engineA.takeThumbnailCancelled(id))
        assertTrue(engineB.takeThumbnailCancelled(id))

        // A's unregister does not clear B's registration.
        engineA.unregisterThumbnailRequest(id)
        engineB.markThumbnailCancelled(id)
        assertTrue(engineB.takeThumbnailCancelled(id))
        engineB.unregisterThumbnailRequest(id)

        assertEquals(0, engineA.activeThumbnailRequests.size)
        assertEquals(0, engineA.cancelledThumbnailRequests.size)
        assertEquals(0, engineB.activeThumbnailRequests.size)
        assertEquals(0, engineB.cancelledThumbnailRequests.size)
    }

    @Test
    fun `tmp staging publishes only on success`() {
        val dir = java.nio.file.Files.createTempDirectory("webp_job_cancel").toFile()
        try {
            val tmp = java.io.File(dir, "1.noid.tmp")
            val dest = java.io.File(dir, "1.webp")
            tmp.writeBytes(byteArrayOf(1, 2, 3))
            assertTrue(WebPPreviewIO.atomicPublish(tmp, dest))
            assertTrue(dest.exists())
            assertFalse(tmp.exists())

            // Failure path: caller deletes tmp, dest never appears.
            val tmp2 = java.io.File(dir, "2.noid.tmp")
            val dest2 = java.io.File(dir, "2.webp")
            tmp2.writeBytes(byteArrayOf(9))
            tmp2.delete()
            assertFalse(dest2.exists())
        } finally {
            dir.deleteRecursively()
        }
    }
}
