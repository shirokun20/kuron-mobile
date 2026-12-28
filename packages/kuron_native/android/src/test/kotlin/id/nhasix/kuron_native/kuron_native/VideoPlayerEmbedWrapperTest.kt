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
    fun `nhplayer v embeds wrap`() {
        for (url in listOf(
            "https://nhplayer.com/v/abc123/",
            "https://nhplayer.com/v/abc123",
            "https://www.nhplayer.com/v/abc123/?from=1",
            "https://NHPLAYER.COM/v/abc123/",
            "  https://nhplayer.com/v/abc123/  ",
        )) {
            assertTrue(
                VideoPlayerActivity.shouldWrapEmbedInIframe(url),
                "must wrap $url",
            )
            assertTrue(
                VideoPlayerActivity.isNhPlayerEmbedUrl(url),
                "must recognize $url",
            )
        }
    }

    @Test
    fun `nhplayer lookalikes never wrap`() {
        for (url in listOf(
            "http://nhplayer.com/v/abc123/",
            "https://evil-nhplayer.com/v/abc123/",
            "https://nhplayer.com.evil.com/v/abc123/",
            "https://sub.nhplayer.com/v/abc123/",
            "https://nhplayer.com@evil.com/v/abc123/",
            "https://user@nhplayer.com/v/abc123/",
            "https://evil.com/v/abc123/?u=nhplayer.com",
            "https://nhplayer.com/",
            "https://nhplayer.com/v/",
            "https://nhplayer.com/watch/abc123/",
            "not a url",
            "",
        )) {
            assertFalse(
                VideoPlayerActivity.shouldWrapEmbedInIframe(url),
                "must not wrap $url",
            )
            assertFalse(
                VideoPlayerActivity.isNhPlayerEmbedUrl(url),
                "must not recognize $url",
            )
        }
    }

    @Test
    fun `nhplayer shell mirrors live no-referrer iframe`() {
        val shell = VideoPlayerActivity.buildEmbedIframeShell(
            "https://nhplayer.com/v/abc123/?x=1&y=2",
        )
        assertTrue(shell.contains("<iframe "), "no iframe: $shell")
        assertTrue(
            shell.contains("src=\"https://nhplayer.com/v/abc123/?x=1&amp;y=2\""),
            "url not escaped: $shell",
        )
        assertTrue(
            shell.contains("referrerpolicy=\"no-referrer\""),
            "no referrerpolicy: $shell",
        )
        assertTrue(
            shell.contains("<meta name=\"referrer\" content=\"no-referrer\">"),
            "no no-referrer meta: $shell",
        )
        // Inline empty favicon in <head>: kills the cosmetic
        // shell-origin /favicon.ico 404 (anihentai.com/favicon.ico).
        assertTrue(
            shell.contains("<link rel=\"icon\" href=\"data:,\">"),
            "no inline favicon: $shell",
        )
        assertTrue(
            shell.indexOf("<link rel=\"icon\"") <
                shell.indexOf("</head>"),
            "favicon link must be inside head: $shell",
        )
        assertTrue(
            shell.contains(
                "sandbox=\"allow-scripts allow-same-origin allow-presentation\"",
            ),
            "sandbox mismatch: $shell",
        )
        assertTrue(
            shell.contains("allow=\"fullscreen; picture-in-picture; autoplay\""),
            "allow mismatch: $shell",
        )
        assertTrue(shell.contains("allowfullscreen"), "no fullscreen: $shell")
        assertFalse(
            shell.contains("content=\"origin\""),
            "cross-origin referer origin leaks: $shell",
        )
    }

    @Test
    fun `abyssplayer shell keeps origin referrer and no sandbox`() {
        val shell = VideoPlayerActivity.buildEmbedIframeShell(
            "https://player.abyssplayer.com/embed/a?x=1&y=2",
        )
        assertTrue(
            shell.contains("<meta name=\"referrer\" content=\"origin\">"),
            "abyss referer policy changed: $shell",
        )
        assertFalse(shell.contains("sandbox"), "abyss must stay unsandboxed: $shell")
        assertFalse(shell.contains("no-referrer"), "abyss must keep referer: $shell")
        assertTrue(
            shell.contains("allow=\"autoplay; fullscreen; encrypted-media\""),
            "abyss allow changed: $shell",
        )
    }

    @Test
    fun `nhplayer matcher rejects ports dot segments and extra segments`() {
        assertTrue(
            VideoPlayerActivity.isNhPlayerEmbedUrl(
                "https://nhplayer.com:443/v/abc123/",
            ),
        )
        assertTrue(
            VideoPlayerActivity.isNhPlayerEmbedUrl(
                "  https://nhplayer.com/v/abc123/  ",
            ),
            "space-padded valid target must still match (loader trims)",
        )
        for (url in listOf(
            "https://nhplayer.com:8443/v/abc123/",
            "https://nhplayer.com/v/abc123/extra/",
            "https://nhplayer.com/v//abc123/",
            "https://nhplayer.com/v/abc123//",
            "https://nhplayer.com/v/./",
            "https://nhplayer.com/v/../",
            "https://nhplayer.com/v/%2e%2e/",
            "https://nhplayer.com/v/a%2fb/",
            "https://nhplayer.com/v/a%20b/",
            "https://nhplayer.com./v/abc123/",
            "ftp://nhplayer.com/v/abc123/",
        )) {
            assertFalse(
                VideoPlayerActivity.isNhPlayerEmbedUrl(url),
                "must not recognize $url",
            )
        }
    }

    @Test
    fun `nhplayer wrapper base never shares the child origin`() {
        // Missing referer and same-host referer both fall back to the
        // dedicated distinct base; a chapter referer keeps its origin.
        assertEquals(
            VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
            VideoPlayerActivity.wrapperBaseUrl(
                "https://nhplayer.com/v/abc123/", null,
            ),
        )
        assertEquals(
            VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
            VideoPlayerActivity.wrapperBaseUrl(
                "https://nhplayer.com/v/abc123/",
                "https://www.nhplayer.com/watch/abc123/",
            ),
        )
        assertEquals(
            "https://anihentai.example",
            VideoPlayerActivity.wrapperBaseUrl(
                "https://nhplayer.com/v/abc123/",
                "https://anihentai.example/watch/1",
            ),
        )
        assertEquals(
            VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
            VideoPlayerActivity.wrapperBaseUrl(
                "https://nhplayer.com/v/abc123/",
                "not a url",
            ),
        )
        // Abyssplayer base logic untouched.
        assertEquals(
            "https://player.abyssplayer.com",
            VideoPlayerActivity.wrapperBaseUrl(
                "https://player.abyssplayer.com/embed/a", null,
            ),
        )
        assertEquals(
            "https://chapter.example",
            VideoPlayerActivity.wrapperBaseUrl(
                "https://player.abyssplayer.com/embed/a",
                "https://chapter.example/read/1",
            ),
        )
    }

    @Test
    fun `bridge stays exposed except for nhplayer wrapper loads`() {
        assertFalse(
            VideoPlayerActivity.shouldExposeWebSourcesBridge(
                "https://nhplayer.com/v/abc123/",
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldExposeWebSourcesBridge(
                "https://player.abyssplayer.com/embed/a",
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldExposeWebSourcesBridge(
                "https://example.com/page",
            ),
        )
    }

    @Test
    fun `wrapper synthetic page start keeps the logical embed target`() {
        val current = "https://nhplayer.com/v/abc123/"
        assertEquals(
            current,
            VideoPlayerActivity.wrapperAwarePageStartUrl(
                reportedUrl = VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
                currentUrl = current,
                wrapperBaseUrl = VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
            ),
        )
        assertEquals(
            "https://nhplayer.com/v/other/",
            VideoPlayerActivity.wrapperAwarePageStartUrl(
                reportedUrl = "https://nhplayer.com/v/other/",
                currentUrl = current,
                wrapperBaseUrl = VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
            ),
        )
        // No wrapper marker: legacy behavior (reported URL wins).
        assertEquals(
            VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
            VideoPlayerActivity.wrapperAwarePageStartUrl(
                reportedUrl = VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
                currentUrl = current,
                wrapperBaseUrl = null,
            ),
        )
        assertEquals(
            current,
            VideoPlayerActivity.wrapperAwarePageStartUrl(
                reportedUrl = "  ",
                currentUrl = current,
                wrapperBaseUrl = VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL,
            ),
        )
        // Canonical GURL form (slash/case/default port) of a chapter base
        // still counts as the synthetic wrapper start.
        assertEquals(
            current,
            VideoPlayerActivity.wrapperAwarePageStartUrl(
                reportedUrl = "https://ANIHENTAI.example:443/",
                currentUrl = current,
                wrapperBaseUrl = "https://anihentai.example",
            ),
        )
        assertEquals(
            "https://anihentai.example/watch/1",
            VideoPlayerActivity.wrapperAwarePageStartUrl(
                reportedUrl = "https://anihentai.example/watch/1",
                currentUrl = current,
                wrapperBaseUrl = "https://anihentai.example",
            ),
        )
        // `//` is a distinct path, not the canonical root.
        assertEquals(
            "https://anihentai.example//",
            VideoPlayerActivity.wrapperAwarePageStartUrl(
                reportedUrl = "https://anihentai.example//",
                currentUrl = current,
                wrapperBaseUrl = "https://anihentai.example",
            ),
        )
    }

    @Test
    fun `webview recreates at nhplayer boundaries only`() {
        val base = VideoPlayerActivity.NHPLAYER_WRAPPER_BASE_URL
        val nhplayer = "https://nhplayer.com/v/abc123/"
        val normal = "https://example.com/page"
        val abyss = "https://player.abyssplayer.com/embed/a"
        // Into a wrapper, out of a wrapper, and wrapper -> wrapper all
        // recreate (fresh history per embed/policy segment).
        assertTrue(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(null, nhplayer),
        )
        assertTrue(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(base, normal),
        )
        assertTrue(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(base, nhplayer),
        )
        // Normal -> normal (incl. legacy abyss) keeps instance + history.
        assertFalse(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(null, normal),
        )
        assertFalse(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(null, abyss),
        )
    }

    @Test
    fun `stale scan callbacks are fenced across recreation`() {
        // Same generation + same bridge publishes; a generation bump
        // (new load / recreation) or a replaced bridge drops the result.
        assertTrue(
            VideoPlayerActivity.isCurrentScanCallback(
                capturedGeneration = 3,
                currentGeneration = 3,
                isCurrentBridge = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.isCurrentScanCallback(
                capturedGeneration = 3,
                currentGeneration = 4,
                isCurrentBridge = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.isCurrentScanCallback(
                capturedGeneration = 3,
                currentGeneration = 3,
                isCurrentBridge = false,
            ),
        )
    }

    @Test
    fun `handoff referer stays absent for nhplayer wrapper candidates`() {
        assertEquals(
            null,
            VideoPlayerActivity.resolveHandoffReferer(
                candidateReferer = null,
                pageUrl = "https://nhplayer.com/v/abc123/",
                fallbackReferer = "https://anihentai.example/watch/1",
                preserveMissingReferer = true,
            ),
        )
        assertEquals(
            "https://nhplayer.com/v/abc123/",
            VideoPlayerActivity.resolveHandoffReferer(
                candidateReferer = "https://nhplayer.com/v/abc123/",
                pageUrl = "https://nhplayer.com/v/abc123/",
                fallbackReferer = "https://anihentai.example/watch/1",
                preserveMissingReferer = true,
            ),
        )
        // Legacy synthesis intact when not preserving absence.
        assertEquals(
            "https://page.example/",
            VideoPlayerActivity.resolveHandoffReferer(
                candidateReferer = " ",
                pageUrl = "https://page.example/",
                fallbackReferer = "https://chapter.example/",
                preserveMissingReferer = false,
            ),
        )
        assertEquals(
            "https://chapter.example/",
            VideoPlayerActivity.resolveHandoffReferer(
                candidateReferer = null,
                pageUrl = null,
                fallbackReferer = "https://chapter.example/",
                preserveMissingReferer = false,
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
