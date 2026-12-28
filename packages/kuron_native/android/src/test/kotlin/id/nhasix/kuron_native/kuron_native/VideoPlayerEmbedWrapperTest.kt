package id.nhasix.kuron_native.kuron_native

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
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
    fun `anihentai episode pages load bridge-free and shim-free`() {
        // Item 327 Part 2: mode="page" episode URLs (apex/www, the
        // source's /episodes/{id}/ pattern) get no KuronWebBridge and
        // no popunder/scanner DOM injection.
        for (url in listOf(
            "https://anihentai.com/episodes/ep-1/",
            "https://anihentai.com/episodes/ep-1",
            "https://www.anihentai.com/episodes/some-title-42/",
            "https://anihentai.com:443/episodes/ep-1/",
            "https://ANIHENTAI.COM/episodes/ep-1/",
            "https://anihentai.com/episodes/ep-1/?ref=home",
            "  https://anihentai.com/episodes/ep-1/  ",
            // Chromium serializes non-ASCII slugs percent-encoded in
            // callbacks; the encoded form must match identically.
            "https://anihentai.com/episodes/caf%C3%A9/",
            // Chromium normalizes dot segments before loading, so the
            // classifier normalizes identically (round-2 review).
            "https://anihentai.com/episodes/./ep-1/",
            "https://anihentai.com/episodes/../episodes/ep-1/",
            "https://anihentai.com/foo/../episodes/ep-1/",
            // Encoded dot segments are dot segments to Chromium too.
            "https://anihentai.com/episodes/%2e/ep-1/",
            "https://anihentai.com/episodes/%2E%2e/episodes/ep-1/",
            "https://anihentai.com/episodes/.%2e/episodes/ep-1/",
        )) {
            assertTrue(
                VideoPlayerActivity.isAniHentaiEpisodePageUrl(url),
                "must recognize $url",
            )
            assertTrue(
                VideoPlayerActivity.isBridgeFreePageUrl(url),
                "must be bridge-free: $url",
            )
            assertFalse(
                VideoPlayerActivity.shouldExposeWebSourcesBridge(url),
                "bridge must stay unexposed for $url",
            )
            assertFalse(
                VideoPlayerActivity.shouldInjectDomShims(url),
                "no DOM shims may inject into $url",
            )
        }
    }

    @Test
    fun `anihentai lookalikes and other paths stay bridged`() {
        // Host-boundary hygiene: no substring/suffix matching, https
        // only, no userinfo, default port only, exactly one plain
        // segment after /episodes/.
        for (url in listOf(
            "http://anihentai.com/episodes/ep-1/",
            "https://evil-anihentai.com/episodes/ep-1/",
            "https://anihentai.com.evil.com/episodes/ep-1/",
            "https://sub.anihentai.com/episodes/ep-1/",
            "https://anihentai.com@evil.com/episodes/ep-1/",
            "https://user@anihentai.com/episodes/ep-1/",
            "https://anihentai.com:8443/episodes/ep-1/",
            "https://anihentai.com./episodes/ep-1/",
            "https://anihentai.com/episodes",
            "https://anihentai.com/episodes/",
            "https://anihentai.com/episodes//ep-1/",
            "https://anihentai.com/episodes/ep-1//",
            "https://anihentai.com/episodes/ep-1/extra/",
            "https://anihentai.com/episodes/./",
            "https://anihentai.com/episodes/../",
            "https://anihentai.com/episodes/../videos/ep-1/",
            "https://anihentai.com/episodes/ep-1/../",
            "https://anihentai.com/episodes/.%2e/videos/ep-1/",
            "https://anihentai.com/episodes/%2e./ep-1/",
            "https://anihentai.com/episodes/%252e/ep-1/",
            "https://anihentai.com/episodes/%2e%2e/",
            "https://anihentai.com/episodes/a%2fb/",
            "https://anihentai.com/episodes/a%252fb/",
            "https://anihentai.com/episodes/a%zzb/",
            "https://anihentai.com/episodes/a%2/",
            "https://anihentai.com/episodes/%ff/",
            "https://anihentai.com/episodes/a b/",
            "https://anihentai.com/videos/ep-1/",
            "https://anihentai.com/episode/ep-1/",
            "https://example.com/episodes/ep-1/",
            "https://player.abyssplayer.com/embed/a",
        )) {
            assertFalse(
                VideoPlayerActivity.isAniHentaiEpisodePageUrl(url),
                "must not recognize $url",
            )
            assertTrue(
                VideoPlayerActivity.shouldExposeWebSourcesBridge(url),
                "bridge must stay exposed for $url",
            )
            assertTrue(
                VideoPlayerActivity.shouldInjectDomShims(url),
                "legacy DOM shims must stay enabled for $url",
            )
        }
        // Nhplayer bridge-free behavior is unchanged.
        assertTrue(
            VideoPlayerActivity.isBridgeFreePageUrl(
                "https://nhplayer.com/v/abc123/",
            ),
        )
        assertFalse(
            VideoPlayerActivity.isBridgeFreePageUrl(
                "https://example.com/page",
            ),
        )
        // Unknown page keeps legacy injection.
        assertTrue(VideoPlayerActivity.shouldInjectDomShims(null))
    }

    @Test
    fun `injection gate requires both finished and active pages injectable`() {
        val episode = "https://anihentai.com/episodes/ep-1/"
        val normal = "https://example.com/page"
        val abyss = "https://player.abyssplayer.com/embed/a"
        // Finish callback for the old page racing a committed episode
        // document must not inject into the episode page.
        assertFalse(
            VideoPlayerActivity.shouldInjectDomShimsFor(normal, episode),
        )
        assertFalse(
            VideoPlayerActivity.shouldInjectDomShimsFor(episode, episode),
        )
        assertFalse(
            VideoPlayerActivity.shouldInjectDomShimsFor(episode, normal),
        )
        assertTrue(
            VideoPlayerActivity.shouldInjectDomShimsFor(normal, normal),
        )
        assertTrue(
            VideoPlayerActivity.shouldInjectDomShimsFor(abyss, abyss),
        )
        assertTrue(
            VideoPlayerActivity.shouldInjectDomShimsFor(null, normal),
        )
    }

    @Test
    fun `webview recreates at anihentai bridge-free boundaries`() {
        val episode = "https://anihentai.com/episodes/ep-1/"
        val normal = "https://example.com/page"
        // Entry into a bridge-free episode page recreates (fresh
        // history, bridge removed before load).
        assertTrue(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(null, episode),
        )
        // Exit from a bridge-free episode page to a bridged load also
        // recreates (Back can never restore the bridge-free page).
        assertTrue(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(
                null, normal, previousBridgeFree = true,
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(
                null, episode, previousBridgeFree = true,
            ),
        )
        // Normal -> normal still keeps the instance.
        assertFalse(
            VideoPlayerActivity.shouldRecreateWebViewForLoad(
                null, normal, previousBridgeFree = false,
            ),
        )
    }

    @Test
    fun `omitted config UA resolves to null so captured default UA is kept`() {
        // Item 327 Part 2 / Item #242 Fix A: with no User-Agent in the
        // config or entry headers, resolveWebUserAgent returns null and
        // the caller restores the default UA captured at WebView
        // creation (pre-existing "; wv" strip at capture aside) — no
        // fake desktop/Windows UA is ever forced for anihentai.com.
        assertNull(
            VideoPlayerActivity.resolveWebUserAgent(
                emptyMap(), emptyMap(), requiresBypass = false,
                bypassUserAgent = null,
            ),
        )
        assertNull(
            VideoPlayerActivity.resolveWebUserAgent(
                emptyMap(), emptyMap(), requiresBypass = true,
                bypassUserAgent = null,
            ),
        )
    }

    @Test
    fun `cross-policy main-frame navigation is blocked at the bridge boundary`() {
        val episode = "https://anihentai.com/episodes/ep-1/"
        val episodeWww = "https://www.anihentai.com/episodes/ep-2/"
        val normal = "https://anihentai.com/videos/ep-1/"
        val abyss = "https://player.abyssplayer.com/embed/a"
        // Bridged session reaching a bridge-free page (redirect or
        // link): blocked before commit so the bridge cannot leak in.
        assertTrue(
            VideoPlayerActivity.shouldBlockCrossPolicyNavigation(
                currentBridgeFree = false,
                inWrapperSession = false,
                targetUrl = episode,
            ),
        )
        // Bridge-free episode session reaching a bridged page: blocked
        // so the scanner-less page cannot silently lose its bridge,
        // and Back history can only ever hold one policy per session.
        assertTrue(
            VideoPlayerActivity.shouldBlockCrossPolicyNavigation(
                currentBridgeFree = true,
                inWrapperSession = false,
                targetUrl = normal,
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldBlockCrossPolicyNavigation(
                currentBridgeFree = true,
                inWrapperSession = false,
                targetUrl = abyss,
            ),
        )
        // Same-policy transitions pass (episode -> episode incl. the
        // apex/www canonical hop; bridged -> bridged incl. abyss).
        assertFalse(
            VideoPlayerActivity.shouldBlockCrossPolicyNavigation(
                currentBridgeFree = true,
                inWrapperSession = false,
                targetUrl = episodeWww,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldBlockCrossPolicyNavigation(
                currentBridgeFree = false,
                inWrapperSession = false,
                targetUrl = abyss,
            ),
        )
        // Nhplayer wrapper shell sessions are exempt: the shell base
        // URL is not bridge-free and its iframe navs are subframes.
        assertFalse(
            VideoPlayerActivity.shouldBlockCrossPolicyNavigation(
                currentBridgeFree = true,
                inWrapperSession = true,
                targetUrl = normal,
            ),
        )
    }

    @Test
    fun `main-frame POST navigations are refused before any redirect chain`() {
        // Method-preserving 307/308 after a same-policy POST would
        // cross the bridge boundary inside the redirect chain, past
        // both pre-commit gates — so the initial POST itself is
        // refused (main-frame only; subresource POSTs untouched).
        assertTrue(
            VideoPlayerActivity.shouldBlockMainFrameNonGetNavigation(true, "POST"),
        )
        assertTrue(
            VideoPlayerActivity.shouldBlockMainFrameNonGetNavigation(true, "post"),
        )
        assertFalse(
            VideoPlayerActivity.shouldBlockMainFrameNonGetNavigation(true, "GET"),
        )
        assertFalse(
            VideoPlayerActivity.shouldBlockMainFrameNonGetNavigation(true, "HEAD"),
        )
        assertFalse(
            VideoPlayerActivity.shouldBlockMainFrameNonGetNavigation(true, null),
        )
        assertFalse(
            VideoPlayerActivity.shouldBlockMainFrameNonGetNavigation(false, "POST"),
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
