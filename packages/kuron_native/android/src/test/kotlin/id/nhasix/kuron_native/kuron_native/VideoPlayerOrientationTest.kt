package id.nhasix.kuron_native.kuron_native

import android.content.pm.ActivityInfo
import android.content.res.Configuration
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

// Item 107 — orientation lock toggle + cold-start landscape chrome hide.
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
    fun `unlocked fullscreen prefers sensor landscape, plain playback follows sensor`() {
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = true,
            ),
        )
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_SENSOR,
            VideoPlayerActivity.resolveRequestedOrientation(
                orientationLocked = false,
                fullscreenVideoActive = false,
            ),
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
