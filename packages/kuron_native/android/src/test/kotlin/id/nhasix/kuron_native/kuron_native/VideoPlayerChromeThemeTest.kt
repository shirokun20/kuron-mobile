package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class VideoPlayerChromeThemeTest {

    private companion object {
        val WHITE = -1 // 0xFFFFFFFF (Color.WHITE as raw ARGB)
        val BLACK = 0xFF000000.toInt()

        // Theme palettes (ARGB ints; inverseSurface/onInverseSurface exist in
        // the launch extras but must NOT be used for the header anymore).
        val LIGHT_SURFACE = 0xFFF5EDE4.toInt()
        val LIGHT_ON_SURFACE = 0xFF2E2722.toInt()
        val LIGHT_PRIMARY = 0xFFC76A62.toInt()
        val NOTE_SURFACE = 0xFFF5F5F5.toInt()
        val NOTE_PRIMARY = 0xFF000000.toInt()
        val DARK_SURFACE = 0xFF221E1C.toInt()
        val DARK_ON_SURFACE = 0xFFD4CCC4.toInt()
        val DARK_PRIMARY = 0xFFF1958E.toInt()
    }

    // --- Header colors: surface/onSurface directly in every theme ---

    @Test
    fun `header colors are surface and onSurface in light theme`() {
        assertEquals(
            LIGHT_SURFACE to LIGHT_ON_SURFACE,
            VideoPlayerActivity.headerColors(LIGHT_SURFACE, LIGHT_ON_SURFACE),
        )
    }

    @Test
    fun `header colors are surface and onSurface in note theme`() {
        assertEquals(
            NOTE_SURFACE to NOTE_PRIMARY,
            VideoPlayerActivity.headerColors(NOTE_SURFACE, NOTE_PRIMARY),
        )
    }

    @Test
    fun `header colors are surface and onSurface in dark theme`() {
        assertEquals(
            DARK_SURFACE to DARK_ON_SURFACE,
            VideoPlayerActivity.headerColors(DARK_SURFACE, DARK_ON_SURFACE),
        )
    }

    // --- System bar icons ---

    @Test
    fun `status icons dark only when chrome visible over light surface`() {
        // Light + visible + nav bar over BLACK root: status dark, nav light-on-dark.
        assertEquals(
            true to false,
            VideoPlayerActivity.systemBarIconAppearance(
                chromeVisible = true,
                surfaceLight = true,
                navBarBackgroundLight = false,
            ),
        )
        // Chrome hidden (fullscreen): both revert to light-on-dark.
        assertEquals(
            false to false,
            VideoPlayerActivity.systemBarIconAppearance(
                chromeVisible = false,
                surfaceLight = true,
                navBarBackgroundLight = false,
            ),
        )
        // Dark theme + visible: unchanged light-on-dark.
        assertEquals(
            false to false,
            VideoPlayerActivity.systemBarIconAppearance(
                chromeVisible = true,
                surfaceLight = false,
                navBarBackgroundLight = false,
            ),
        )
        // Only a genuinely light nav-bar background flips nav icons dark.
        assertEquals(
            true to true,
            VideoPlayerActivity.systemBarIconAppearance(
                chromeVisible = true,
                surfaceLight = true,
                navBarBackgroundLight = true,
            ),
        )
    }

    // --- Seekbar contrast over the light scrim ---

    @Test
    fun `seekbar keeps note black primary over light scrim`() {
        // Note primary #000000 over #F5F5F5@235-over-black: high contrast, kept.
        assertEquals(
            NOTE_PRIMARY,
            VideoPlayerActivity.seekbarPlayedColor(
                primary = NOTE_PRIMARY,
                surface = NOTE_SURFACE,
                onSurface = NOTE_PRIMARY,
                lightScrim = true,
            ),
        )
    }

    @Test
    fun `seekbar falls back to onSurface when light coral contrast is low`() {
        // #C76A62 over #F5EDE4@235-over-black measures ~2.7:1 (< 3.0), so the
        // reliable-contrast fallback kicks in instead of a washed-out bar.
        assertEquals(
            LIGHT_ON_SURFACE,
            VideoPlayerActivity.seekbarPlayedColor(
                primary = LIGHT_PRIMARY,
                surface = LIGHT_SURFACE,
                onSurface = LIGHT_ON_SURFACE,
                lightScrim = true,
            ),
        )
    }

    @Test
    fun `seekbar contrast is sampled at the top scrim stop behind exo_progress`() {
        // #7A7A7A vs #F5EDE4 blended at 235 over black measures ~3.1:1
        // (would pass), but exo_progress sits at the TOP stop (215 ->
        // ~2.6:1), so the fallback must trigger. Pins worst-case sampling.
        assertEquals(215, VideoPlayerActivity.SEEKER_SCRIM_ALPHA)
        assertEquals(
            LIGHT_ON_SURFACE,
            VideoPlayerActivity.seekbarPlayedColor(
                primary = 0xFF7A7A7A.toInt(),
                surface = LIGHT_SURFACE,
                onSurface = LIGHT_ON_SURFACE,
                lightScrim = true,
            ),
        )
    }

    @Test
    fun `seekbar falls back to onSurface when primary matches light scrim`() {
        // Primary identical to the surface underneath it: no contrast.
        assertEquals(
            LIGHT_ON_SURFACE,
            VideoPlayerActivity.seekbarPlayedColor(
                primary = LIGHT_SURFACE,
                surface = LIGHT_SURFACE,
                onSurface = LIGHT_ON_SURFACE,
                lightScrim = true,
            ),
        )
    }

    @Test
    fun `seekbar keeps primary untouched in dark theme`() {
        // Even a primary that would fail on a light scrim stays in dark,
        // where Media3's own dim backdrop is left untouched.
        assertEquals(
            DARK_PRIMARY,
            VideoPlayerActivity.seekbarPlayedColor(
                primary = DARK_PRIMARY,
                surface = DARK_SURFACE,
                onSurface = DARK_ON_SURFACE,
                lightScrim = false,
            ),
        )
        assertEquals(
            DARK_SURFACE,
            VideoPlayerActivity.seekbarPlayedColor(
                primary = DARK_SURFACE,
                surface = DARK_SURFACE,
                onSurface = DARK_ON_SURFACE,
                lightScrim = false,
            ),
        )
    }

    // --- Spinner tint over the black canvas ---

    @Test
    fun `spinner tint falls back to white for near-black primary over black canvas`() {
        // `note` theme primary is pure black (#000000).
        assertEquals(
            WHITE,
            VideoPlayerActivity.spinnerTintOverBlack(BLACK),
        )
        assertEquals(
            WHITE,
            VideoPlayerActivity.spinnerTintOverBlack(0xFF1A1A1F.toInt()),
        )
    }

    @Test
    fun `spinner tint keeps chromatic primary unchanged`() {
        assertEquals(
            LIGHT_PRIMARY,
            VideoPlayerActivity.spinnerTintOverBlack(LIGHT_PRIMARY),
        )
        assertEquals(
            DARK_PRIMARY,
            VideoPlayerActivity.spinnerTintOverBlack(DARK_PRIMARY),
        )
    }

    // --- Contrast primitives sanity ---

    @Test
    fun `contrast ratio of black on white is maximal`() {
        assertTrue(
            VideoPlayerActivity.contrastRatio(BLACK, WHITE) > 20.0,
        )
        assertFalse(
            VideoPlayerActivity.contrastRatio(LIGHT_SURFACE, LIGHT_SURFACE) > 1.5,
        )
    }
}
