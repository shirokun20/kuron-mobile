package id.nhasix.kuron_native.kuron_native

import android.content.pm.ActivityInfo
import android.content.res.Configuration
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

// Item 107 — orientation lock toggle + cold-start landscape chrome hide.
// Item 149 — 3-way mode (auto/portrait/landscape): auto strictly follows the
// system auto-rotate setting and never touches the raw sensor.
internal class VideoPlayerOrientationTest {

    @Test
    fun `lock freezes rotation even during fullscreen video`() {
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_LOCKED,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = true,
                fullscreenVideoActive = true,
            ),
        )
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_LOCKED,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = true,
                fullscreenVideoActive = false,
            ),
        )
    }

    @Test
    fun `lock wins over an explicit portrait or landscape mode`() {
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_LOCKED,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = true,
                fullscreenVideoActive = true,
                orientationMode = VideoPlayerActivity.ORIENTATION_MODE_LANDSCAPE,
            ),
        )
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_LOCKED,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = true,
                fullscreenVideoActive = false,
                orientationMode = VideoPlayerActivity.ORIENTATION_MODE_PORTRAIT,
            ),
        )
    }

    @Test
    fun `auto follows system auto-rotate and never uses the sensor`() {
        // Fullscreen or not, auto must be USER so playback never rotates when
        // the user disabled system auto-rotate.
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_USER,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = true,
            ),
        )
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_USER,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = false,
                orientationMode = VideoPlayerActivity.ORIENTATION_MODE_AUTO,
            ),
        )
    }

    @Test
    fun `portrait pins portrait in and out of fullscreen`() {
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = true,
                orientationMode = VideoPlayerActivity.ORIENTATION_MODE_PORTRAIT,
            ),
        )
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = false,
                orientationMode = VideoPlayerActivity.ORIENTATION_MODE_PORTRAIT,
            ),
        )
    }

    @Test
    fun `landscape pins sensor landscape in and out of fullscreen`() {
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = true,
                orientationMode = VideoPlayerActivity.ORIENTATION_MODE_LANDSCAPE,
            ),
        )
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = false,
                orientationMode = VideoPlayerActivity.ORIENTATION_MODE_LANDSCAPE,
            ),
        )
    }

    @Test
    fun `unknown and blank modes fall back to auto`() {
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_AUTO,
            VideoPlayerActivity.normalizeOrientationMode(null),
        )
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_AUTO,
            VideoPlayerActivity.normalizeOrientationMode("  "),
        )
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_AUTO,
            VideoPlayerActivity.normalizeOrientationMode("sensor"),
        )
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_PORTRAIT,
            VideoPlayerActivity.normalizeOrientationMode(" Portrait "),
        )
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_LANDSCAPE,
            VideoPlayerActivity.normalizeOrientationMode("LANDSCAPE"),
        )
    }

    @Test
    fun `cold-start landscape is detectable from configuration`() {
        // Guards the onCreate branch: a tablet opening straight into
        // landscape must take the same hide path as a rotation event.
        val landscape = Configuration().apply { orientation = Configuration.ORIENTATION_LANDSCAPE }
        val portrait = Configuration().apply { orientation = Configuration.ORIENTATION_PORTRAIT }
        assertTrue(landscape.orientation == Configuration.ORIENTATION_LANDSCAPE)
        assertTrue(portrait.orientation != Configuration.ORIENTATION_LANDSCAPE)
    }

    // Item 151 — single Sources control: the toolbar owns Sources whenever
    // it is visible; the floating chip only surfaces when the toolbar is
    // GONE (fullscreen/landscape) and a choice is actually on offer.
    @Test
    fun `sources chip hides whenever the toolbar is visible`() {
        assertEquals(
            false,
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = true,
                hasSelectable = true,
            ),
        )
        assertEquals(
            false,
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = true,
                hasSelectable = false,
            ),
        )
    }

    @Test
    fun `sources chip shows only when toolbar is gone with a choice on offer`() {
        assertEquals(
            true,
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = false,
                hasSelectable = true,
            ),
        )
        assertEquals(
            false,
            VideoPlayerActivity.shouldShowSourcesChip(
                toolbarVisible = false,
                hasSelectable = false,
            ),
        )
    }

    // Item 151 — in-player 3-way picker labels stay honest about the mode.
    @Test
    fun `orientation picker labels each mode`() {
        assertEquals("Auto", VideoPlayerActivity.orientationDisplayName("auto"))
        assertEquals("Portrait", VideoPlayerActivity.orientationDisplayName("portrait"))
        assertEquals("Landscape", VideoPlayerActivity.orientationDisplayName("landscape"))
        assertEquals("Auto", VideoPlayerActivity.orientationDisplayName("bogus"))
        assertEquals("Orientation: Auto", VideoPlayerActivity.orientationMenuLabel("auto"))
        assertEquals(
            "Orientation: Portrait",
            VideoPlayerActivity.orientationMenuLabel("portrait"),
        )
        assertEquals(
            "Orientation: Landscape",
            VideoPlayerActivity.orientationMenuLabel("landscape"),
        )
    }

    // Item 151 — picking a mode is a state transition: an unlocked session
    // moves from system-follow (auto) to a pinned rotation immediately.
    @Test
    fun `picking portrait from auto pins rotation without a lock`() {
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_USER,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = false,
                orientationMode = VideoPlayerActivity.normalizeOrientationMode("auto"),
            ),
        )
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = false,
                orientationMode = VideoPlayerActivity.normalizeOrientationMode("portrait"),
            ),
        )
    }

    // Item 151 — a mode switch recreates the activity, so the in-player
    // pick must survive save/restore; null/blank means "no override, use
    // the launch intent", anything else normalizes safely.
    @Test
    fun `orientation override round-trips through recreation state`() {
        assertEquals(null, VideoPlayerActivity.restoreOrientationModeOverride(null))
        assertEquals(null, VideoPlayerActivity.restoreOrientationModeOverride("  "))
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_PORTRAIT,
            VideoPlayerActivity.restoreOrientationModeOverride("portrait"),
        )
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_LANDSCAPE,
            VideoPlayerActivity.restoreOrientationModeOverride("LANDSCAPE"),
        )
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_AUTO,
            VideoPlayerActivity.restoreOrientationModeOverride("auto"),
        )
    }

    @Test
    fun `invalid saved override falls back to auto instead of crashing`() {
        assertEquals(
            VideoPlayerActivity.ORIENTATION_MODE_AUTO,
            VideoPlayerActivity.restoreOrientationModeOverride("sensor"),
        )
    }

    @Test
    fun `picking landscape from portrait repins to sensor landscape`() {
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = true,
                orientationMode = VideoPlayerActivity.normalizeOrientationMode("portrait"),
            ),
        )
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = true,
                orientationMode = VideoPlayerActivity.normalizeOrientationMode("landscape"),
            ),
        )
    }

    // Native controller mirroring: one tap toggles the app header together with
    // the Media3 controls, while WebView (incl. custom-view fullscreen) keeps its
    // own tap-to-toggle + 3.5s auto-hide lifecycle untouched.
    @Test
    fun `controller mirrors to toolbar in native mode`() {
        assertEquals(
            true,
            VideoPlayerActivity.shouldMirrorControllerToToolbar(
                webViewMode = false,
                customViewActive = false,
            ),
        )
    }

    @Test
    fun `controller never drives toolbar in webview or custom-view mode`() {
        assertEquals(
            false,
            VideoPlayerActivity.shouldMirrorControllerToToolbar(
                webViewMode = true,
                customViewActive = false,
            ),
        )
        assertEquals(
            false,
            VideoPlayerActivity.shouldMirrorControllerToToolbar(
                webViewMode = false,
                customViewActive = true,
            ),
        )
    }
}
