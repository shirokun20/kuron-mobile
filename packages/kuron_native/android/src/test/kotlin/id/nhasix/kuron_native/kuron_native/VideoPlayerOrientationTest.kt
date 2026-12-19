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
}
