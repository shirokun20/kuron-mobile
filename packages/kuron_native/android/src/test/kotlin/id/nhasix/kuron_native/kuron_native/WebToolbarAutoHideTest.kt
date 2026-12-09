package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

// Issue #89 — the WebView fallback has no Media3 controller, so its toolbar
// (Source / Quality / browser actions) must fade on a timer. The policy must
// not touch the Media3 player or a fullscreen video.
internal class WebToolbarAutoHideTest {

    @Test
    fun `auto-hides only while a web page is active`() {
        assertTrue(
            VideoPlayerActivity.shouldAutoHideWebToolbar(
                webPageActive = true,
                customViewActive = false,
                nativeFullscreen = false,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldAutoHideWebToolbar(
                webPageActive = false,
                customViewActive = false,
                nativeFullscreen = false,
            ),
        )
    }

    @Test
    fun `never auto-hides a fullscreen custom view`() {
        assertFalse(
            VideoPlayerActivity.shouldAutoHideWebToolbar(
                webPageActive = true,
                customViewActive = true,
                nativeFullscreen = false,
            ),
        )
    }

    @Test
    fun `never auto-hides native fullscreen playback`() {
        assertFalse(
            VideoPlayerActivity.shouldAutoHideWebToolbar(
                webPageActive = true,
                customViewActive = false,
                nativeFullscreen = true,
            ),
        )
    }

    @Test
    fun `delay is long enough to read the Source action`() {
        assertEquals(3_500L, VideoPlayerActivity.WEB_TOOLBAR_AUTO_HIDE_MS)
    }

    @Test
    fun `parses scanned WebView source options and skips blank entries`() {
        val parsed = VideoPlayerActivity.parseWebSourceOptions(
            """
            [
              {"index":0,"label":"VIKINGFILE • 1080p","selected":false},
              {"index":1,"label":"   ","selected":false},
              {"index":2,"label":"STREAMTAPE • 1080p","selected":true}
            ]
            """.trimIndent(),
        )
        assertEquals(2, parsed.size)
        assertEquals("VIKINGFILE • 1080p", parsed[0].label)
        assertFalse(parsed[0].selected)
        assertEquals(2, parsed[1].index)
        assertEquals("STREAMTAPE • 1080p", parsed[1].label)
        assertTrue(parsed[1].selected)
    }

    @Test
    fun `returns empty list for malformed or blank WebView source payloads`() {
        assertTrue(VideoPlayerActivity.parseWebSourceOptions(null).isEmpty())
        assertTrue(VideoPlayerActivity.parseWebSourceOptions("not-json").isEmpty())
    }

    @Test
    fun `merges extra web source host keywords safely into regex pattern`() {
        val pattern = VideoPlayerActivity.buildWebSourceHostRegexPattern(
            listOf("TURBOVID", "  ", "vid.plus"),
        )
        val regex = Regex(pattern, RegexOption.IGNORE_CASE)
        assertTrue(regex.containsMatchIn("STREAMTAPE"))
        assertTrue(regex.containsMatchIn("Server 2"))
        assertTrue(regex.containsMatchIn("TURBOVID"))
        assertTrue(regex.containsMatchIn("vid.plus"))
        assertFalse(regex.containsMatchIn("vidXplus"))
    }
}
