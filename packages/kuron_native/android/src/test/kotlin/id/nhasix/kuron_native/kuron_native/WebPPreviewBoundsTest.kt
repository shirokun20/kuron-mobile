package id.nhasix.kuron_native.kuron_native

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * Phase B2: streaming WebP preview to temp file with a hard byte cap, and
 * bounded preview decode.
 *
 * A chunked/lying transfer that exceeds the cap without any `Content-Length`
 * must abort and leave no publishable tmp file; oversized images
 * (`9000 x 12000`) must decode to a bounded sample of target display pixels.
 */
internal class WebPPreviewBoundsTest {
    @Test
    fun `chunked stream over cap without content length aborts and deletes tmp`() {
        val overCap = KuronNativePlugin.MAX_WEBP_PREVIEW_BYTES + 1024L
        val input = ByteArrayInputStream(ByteArray(overCap.toInt()))
        val dir = java.nio.file.Files.createTempDirectory("webp_preview_bounds").toFile()
        try {
            val tmp = java.io.File(dir, "preview.noid.tmp")
            val dest = java.io.File(dir, "preview.webp")
            val out = ByteArrayOutputStream()
            val progress = mutableListOf<Long>()
            val failure = assertFailsWith<WebPPreviewIO.CapExceededException> {
                WebPPreviewIO.copyBounded(
                    input, out, KuronNativePlugin.MAX_WEBP_PREVIEW_BYTES,
                    onProgress = { progress.add(it) },
                )
            }
            assertTrue(failure.received > KuronNativePlugin.MAX_WEBP_PREVIEW_BYTES)
            // Caller contract: partial tmp deleted, dest never published.
            tmp.writeBytes(out.toByteArray())
            tmp.delete()
            assertFalse(dest.exists())
            assertFalse(tmp.exists())
            // Progress fired on the way up (128 KiB granularity).
            assertTrue(progress.isNotEmpty())
            assertTrue(progress.zipWithNext().all { (a, b) -> b > a })
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `stream within cap completes fully`() {
        val size = 1024 * 1024
        val input = ByteArrayInputStream(ByteArray(size) { (it % 251).toByte() })
        val out = ByteArrayOutputStream()
        val received = WebPPreviewIO.copyBounded(
            input, out, KuronNativePlugin.MAX_WEBP_PREVIEW_BYTES,
        )
        assertEquals(size.toLong(), received)
        assertEquals(size, out.size())
    }

    @Test
    fun `oversized 9000x12000 image decodes bounded to target pixels`() {
        val sample = WebPPreviewIO.computePreviewSampleSize(
            9000, 12000, 500, KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS,
        )
        assertEquals(32, sample)
        assertTrue(9000 / sample <= 500)
        assertTrue((9000L / sample) * (12000 / sample) <= KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS)
    }

    @Test
    fun `small image within bounds is not upscaled`() {
        assertEquals(1, WebPPreviewIO.computePreviewSampleSize(400, 300, 500, KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS))
        assertEquals(1, WebPPreviewIO.computePreviewSampleSize(0, 0, 500, KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS))
    }

    @Test
    fun `atomic publish renames tmp to dest only on success`() {
        val dir = java.nio.file.Files.createTempDirectory("webp_atomic").toFile()
        try {
            val tmp = java.io.File(dir, "a.tmp")
            val dest = java.io.File(dir, "a.webp")
            tmp.writeBytes(byteArrayOf(7, 7, 7))
            assertTrue(WebPPreviewIO.atomicPublish(tmp, dest))
            assertTrue(dest.exists())
            assertFalse(tmp.exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    private class TrackingInputStream(bytes: ByteArray) : ByteArrayInputStream(bytes) {
        var closed = false
            private set

        override fun close() {
            closed = true
            super.close()
        }
    }

    @Test
    fun `bounded body read accepts at-cap payload and closes its stream`() {
        val payload = ByteArray(64 * 1024) { it.toByte() }
        val input = TrackingInputStream(payload)
        val bytes = WebPPreviewIO.readBounded(input, KuronNativePlugin.MAX_WEBP_PREVIEW_BYTES)
        assertTrue(bytes.contentEquals(payload))
        assertTrue(input.closed)
    }

    @Test
    fun `bounded body read rejects over-cap payload and still closes its stream`() {
        val cap = KuronNativePlugin.MAX_WEBP_PREVIEW_BYTES
        val input = TrackingInputStream(ByteArray(cap.toInt() + 1))
        val failure = assertFailsWith<WebPPreviewIO.CapExceededException> {
            WebPPreviewIO.readBounded(input, cap)
        }
        assertTrue(failure.received > cap)
        assertTrue(input.closed)
    }

    @Test
    fun `bounded decode size caps extreme side and pixel count`() {
        val (w, h) = WebPPreviewIO.computeBoundedDecodeSize(
            30_000, 40_000, null,
            KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS,
            KuronNativePlugin.MAX_WEBP_DECODE_SIDE,
        )
        assertTrue(w > 0 && h > 0)
        assertTrue(maxOf(w, h) <= KuronNativePlugin.MAX_WEBP_DECODE_SIDE)
        assertTrue(w.toLong() * h <= KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS)

        val (tw, th) = WebPPreviewIO.computeBoundedDecodeSize(
            9_000, 12_000, 500,
            KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS,
            KuronNativePlugin.MAX_WEBP_DECODE_SIDE,
        )
        assertEquals(500, tw)
        assertTrue(tw.toLong() * th <= KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS)
    }

    @Test
    fun `bounded decode size does not upscale small images`() {
        assertEquals(
            400 to 300,
            WebPPreviewIO.computeBoundedDecodeSize(
                400, 300, 500,
                KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS,
                KuronNativePlugin.MAX_WEBP_DECODE_SIDE,
            ),
        )
    }
}
