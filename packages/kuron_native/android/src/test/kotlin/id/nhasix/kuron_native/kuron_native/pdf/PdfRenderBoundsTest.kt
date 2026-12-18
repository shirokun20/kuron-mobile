package id.nhasix.kuron_native.kuron_native.pdf

import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * Phase B1: bounded PDF render dimensions.
 *
 * Extreme aspect ratios (e.g. `1440 x 60000`) must scale proportionally
 * within the per-render pixel/side cap using `Double`/`Long` math — never
 * `Int` overflow — and invalid dimensions must return null (recoverable
 * page error) instead of throwing.
 */
internal class PdfRenderBoundsTest {
    @Test
    fun `extreme tall page 1440x60000 stays proportional within caps`() {
        val render = PdfReaderActivity.computeBoundedRenderSize(1440, 60000, 1080)
        assertNotNull(render)
        val (w, h) = render
        // Aspect preserved: 1080/1440 scale clamped by 4096 side cap.
        // h hits the side cap: w = 1080*4096/45000 = 98, h = 4096.
        assertEquals(4096, h)
        assertEquals(98, w)
        assertTrue(w.toLong() * h <= PdfReaderActivity.MAX_PDF_RENDER_PIXELS)
        // Same aspect as the source page (within rounding).
        val srcAspect = 60000.0 / 1440.0
        val dstAspect = h.toDouble() / w.toDouble()
        assertTrue(kotlin.math.abs(srcAspect - dstAspect) / srcAspect < 0.02)
    }

    @Test
    fun `int max dimensions never overflow`() {
        val render = PdfReaderActivity.computeBoundedRenderSize(
            Int.MAX_VALUE, Int.MAX_VALUE, 1080,
        )
        assertNotNull(render)
        val (w, h) = render
        assertTrue(w > 0 && h > 0)
        assertTrue(w <= PdfReaderActivity.MAX_PDF_RENDER_SIDE)
        assertTrue(h <= PdfReaderActivity.MAX_PDF_RENDER_SIDE)
        assertTrue(w.toLong() * h <= PdfReaderActivity.MAX_PDF_RENDER_PIXELS)

        val thin = PdfReaderActivity.computeBoundedRenderSize(
            1, Int.MAX_VALUE, 1080,
        )
        assertNotNull(thin)
        assertTrue(thin.first > 0 && thin.second > 0)
        assertTrue(thin.second <= PdfReaderActivity.MAX_PDF_RENDER_SIDE)
    }

    @Test
    fun `invalid dimensions return null`() {
        assertNull(PdfReaderActivity.computeBoundedRenderSize(0, 100, 1080))
        assertNull(PdfReaderActivity.computeBoundedRenderSize(100, -5, 1080))
        assertNull(PdfReaderActivity.computeBoundedRenderSize(100, 100, 0))
        assertNull(PdfReaderActivity.computeBoundedRenderSize(100, 100, 1080, maxPixels = 0))
        assertNull(PdfReaderActivity.computeBoundedRenderSize(100, 100, 1080, maxSide = 0))
    }

    @Test
    fun `normal page keeps target width and aspect`() {
        val render = PdfReaderActivity.computeBoundedRenderSize(1440, 2560, 1080)
        assertNotNull(render)
        assertEquals(1080, render.first)
        assertEquals(1920, render.second)
    }

    @Test
    fun `huge pixel count scales both sides proportionally`() {
        val render = PdfReaderActivity.computeBoundedRenderSize(
            4000, 4000, 4000,
            maxPixels = PdfReaderActivity.MAX_PDF_RENDER_PIXELS,
            maxSide = 8192,
        )
        assertNotNull(render)
        // 16MP over the 8MP cap: each side scales by sqrt(1/2).
        assertTrue(render.first < 4000 && render.second < 4000)
        assertEquals(render.first, render.second)
        assertTrue(render.first.toLong() * render.second <= PdfReaderActivity.MAX_PDF_RENDER_PIXELS)
    }
}
