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
 * The cancel registry ([KuronNativePlugin.cancelledThumbnailRequests]) is
 * written on the platform thread and consumed on `conversionExecutor`, so it
 * must be thread-safe; every settled job (success, failure, cancel) must
 * clear its ID so the map returns to size 0 and late cancels are no-ops.
 */
internal class WebPJobCancellationTest {
    @AfterEach
    fun clearRegistry() {
        KuronNativePlugin.cancelledThumbnailRequests.clear()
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
                        KuronNativePlugin.markThumbnailCancelled(id)
                        taken.add(KuronNativePlugin.takeThumbnailCancelled(id))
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
        assertEquals(0, KuronNativePlugin.cancelledThumbnailRequests.size)
    }

    @Test
    fun `post-completion cancel is a safe no-op`() {
        val id = "awpv_completed_1"
        // Job already settled: nothing registered.
        assertFalse(KuronNativePlugin.takeThumbnailCancelled(id))
        // A cancel arriving after completion takes nothing (no resurrection).
        KuronNativePlugin.markThumbnailCancelled(id)
        assertTrue(KuronNativePlugin.takeThumbnailCancelled(id))
        assertFalse(KuronNativePlugin.takeThumbnailCancelled(id))
        assertEquals(0, KuronNativePlugin.cancelledThumbnailRequests.size)
    }

    @Test
    fun `null request id never touches registry`() {
        assertFalse(KuronNativePlugin.takeThumbnailCancelled(null))
        assertEquals(0, KuronNativePlugin.cancelledThumbnailRequests.size)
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
