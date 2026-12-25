package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

// Item #243 Part 2 — in Web Page mode the document must start below the
// status bar + toolbar (never under either), while native playback keeps
// the full-bleed surface and custom-view fullscreen owns the window.
internal class WebPageTopInsetTest {

    @Test
    fun `top inset sums status bar, toolbar row, and fade room`() {
        // e.g. cutout status bar 80px + 56dp row at 3x (168px) + 20dp fade.
        assertEquals(
            80 + 168 + 60,
            VideoPlayerActivity.webPageTopInsetPx(
                toolbarTopPaddingPx = 80,
                toolbarContentHeightPx = 168,
                toolbarBottomPaddingPx = 60,
            ),
        )
    }

    @Test
    fun `zero status bar still clears the toolbar row`() {
        assertEquals(
            168 + 60,
            VideoPlayerActivity.webPageTopInsetPx(0, 168, 60),
        )
    }

    @Test
    fun `negative inputs clamp to zero instead of shrinking the inset`() {
        assertEquals(0, VideoPlayerActivity.webPageTopInsetPx(-10, -5, -1))
        assertEquals(50, VideoPlayerActivity.webPageTopInsetPx(-10, 50, 0))
    }

    @Test
    fun `applies only in web page mode without a custom view`() {
        assertTrue(
            VideoPlayerActivity.shouldApplyWebPageTopInset(
                webPageActive = true,
                customViewActive = false,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldApplyWebPageTopInset(
                webPageActive = false,
                customViewActive = false,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldApplyWebPageTopInset(
                webPageActive = true,
                customViewActive = true,
            ),
        )
    }
}
