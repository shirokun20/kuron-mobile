package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

// Item 154 — the floating Sources pill must not stick around while the native
// Media3 controller (and therefore the header) is hidden. One tap restores the
// header's Sources button. WebView mode must stay untouched.
internal class SourcesChipControllerVisibilityTest {

    @Test
    fun `native controller hidden keeps sources chip hidden even with a choice`() {
        assertFalse(
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = false,
                hasSelectable = true,
                controllerVisible = false,
            ),
        )
    }

    @Test
    fun `toolbar sources and floating chip are never visible together`() {
        assertFalse(
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = true,
                hasSelectable = true,
                controllerVisible = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = true,
                hasSelectable = true,
                controllerVisible = false,
            ),
        )
    }

    @Test
    fun `webview mode keeps its original chip rule`() {
        // WebView callers omit controllerVisible (default true).
        assertTrue(
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = false,
                hasSelectable = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = false,
                hasSelectable = false,
            ),
        )
    }
}
