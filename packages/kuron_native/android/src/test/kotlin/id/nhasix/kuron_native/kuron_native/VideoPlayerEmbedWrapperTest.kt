package id.nhasix.kuron_native.kuron_native

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class VideoPlayerEmbedWrapperTest {

    @Test
    fun `abyssplayer embeds always wrap`() {
        assertTrue(
            VideoPlayerActivity.shouldWrapEmbedInIframe(
                "https://player.abyssplayer.com/embed/abc",
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldWrapEmbedInIframe(
                "https://edge.player.abyssplayer.com/e/abc",
            ),
        )
    }

    @Test
    fun `non-abyssplayer embeds never wrap and keep their referer`() {
        // Item 120 review: wrapping these would drop the chapter Referer
        // hotlink-protected hosts validate against — they load normally.
        for (url in listOf(
            "https://morencius.com/embed/abc",
            "https://bysevepoin.com/embed/abc",
            "https://vibuxer.com/embed/abc",
            "https://filesunny-play.com/embed/abc",
            "https://ads.example/e/x",
            "not a url",
        )) {
            assertFalse(
                VideoPlayerActivity.shouldWrapEmbedInIframe(url),
                "must not wrap $url",
            )
        }
    }

    @Test
    fun `wrapper shell carries the embed without sandbox`() {
        val shell = VideoPlayerActivity.buildEmbedIframeShell(
            "https://player.abyssplayer.com/embed/a?x=1&y=2",
        )
        assertTrue(shell.contains("<iframe "), "no iframe: $shell")
        assertTrue(
            shell.contains("src=\"https://player.abyssplayer.com/embed/a?x=1&amp;y=2\""),
            "url not escaped: $shell",
        )
        assertTrue(shell.contains("allowfullscreen"), "no fullscreen: $shell")
        assertFalse(shell.contains("sandbox"), "wrapper must not sandbox: $shell")
        assertFalse(
            shell.contains("?x=1&y=2\""),
            "raw ampersand leaks: $shell",
        )
    }

    @Test
    fun `escapeHtmlAttribute escapes every attribute breaker`() {
        assertEquals(
            "&lt;&gt;&amp;&quot;&#39;",
            VideoPlayerActivity.escapeHtmlAttribute("<>&\"'"),
        )
        assertEquals(
            "https://h.example/e?a=1",
            VideoPlayerActivity.escapeHtmlAttribute("https://h.example/e?a=1"),
        )
    }

    @Test
    fun `originOf keeps scheme host and port`() {
        assertEquals(
            "https://player.abyssplayer.com",
            VideoPlayerActivity.originOf("https://player.abyssplayer.com/embed/a"),
        )
        assertEquals(
            "http://127.0.0.1:8080",
            VideoPlayerActivity.originOf("http://127.0.0.1:8080/e/a"),
        )
        assertEquals("", VideoPlayerActivity.originOf("not a url"))
        assertEquals("", VideoPlayerActivity.originOf("ftp://h.example/e"))
    }

    @Test
    fun `blocked toast is throttled but fires at first block`() {
        assertTrue(VideoPlayerActivity.shouldShowBlockedToast(10_000L, 0L))
        assertFalse(VideoPlayerActivity.shouldShowBlockedToast(11_000L, 10_000L))
        assertTrue(VideoPlayerActivity.shouldShowBlockedToast(13_000L, 10_000L))
    }
}
