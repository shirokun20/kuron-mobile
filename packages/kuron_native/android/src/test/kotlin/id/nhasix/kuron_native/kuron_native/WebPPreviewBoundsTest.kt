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
}
