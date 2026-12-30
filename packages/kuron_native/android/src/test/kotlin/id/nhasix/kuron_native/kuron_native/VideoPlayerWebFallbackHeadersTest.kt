package id.nhasix.kuron_native.kuron_native

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class VideoPlayerWebFallbackHeadersTest {

    @Test
    fun `chapter referer wins over explicit stream referer`() {
        assertEquals(
            "https://chapter.example/watch/1",
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "https://chapter.example/watch/1",
                explicitReferer = "https://stream-cdn.example/embed/9",
                url = "https://embed.example/e/1",
            ),
        )
    }

    @Test
    fun `self referer and blanks resolve to null`() {
        assertNull(
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "  ",
                explicitReferer = "https://embed.example/e/1",
                url = "https://embed.example/e/1",
            ),
        )
        assertNull(
            VideoPlayerActivity.resolveWebFallbackReferer(null, null, "https://embed.example/e/1"),
        )
        assertEquals(
            "https://chapter.example/watch/1",
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = null,
                explicitReferer = "https://chapter.example/watch/1",
                url = "https://embed.example/e/1",
            ),
        )
    }

    @Test
    fun `fallback headers carry referer, drop UA cookie auth and host`() {
        val headers = VideoPlayerActivity.buildWebFallbackHeaders(
            webHeaders = mapOf(
                "User-Agent" to "DesktopUA/1.0",
                "Cookie" to "a=1",
                "Authorization" to "Bearer secret",
                "Host" to "evil.example",
                "X-Configured" to "yes",
            ),
            entryHeaders = mapOf(
                "Referer" to "https://stale.example/",
                "X-Entry" to "on",
                "Bad\nKey" to "x",
                "X-Bad" to "a\r\nb",
            ),
            referer = "https://chapter.example/watch/1",
        )
        assertEquals(
            mapOf(
                "X-Configured" to "yes",
                "X-Entry" to "on",
                "Referer" to "https://chapter.example/watch/1",
            ),
            headers,
        )
    }

    @Test
    fun `entry headers overlay configured ones`() {
        val headers = VideoPlayerActivity.buildWebFallbackHeaders(
            webHeaders = mapOf("X-Mode" to "configured", "X-Keep" to "1"),
            entryHeaders = mapOf("X-Mode" to "entry"),
            referer = null,
        )
        assertEquals(mapOf("X-Mode" to "entry", "X-Keep" to "1"), headers)
    }

    @Test
    fun `user agent and cookie prefer entry headers case-insensitively`() {
        assertEquals(
            "EntryUA/2.0",
            VideoPlayerActivity.webUserAgent(
                webHeaders = mapOf("user-agent" to "ConfiguredUA/1.0"),
                entryHeaders = mapOf("USER-AGENT" to "EntryUA/2.0"),
            ),
        )
        assertEquals(
            "ConfiguredUA/1.0",
            VideoPlayerActivity.webUserAgent(
                webHeaders = mapOf("user-agent" to "ConfiguredUA/1.0"),
                entryHeaders = emptyMap(),
            ),
        )
        assertEquals(
            "b=2",
            VideoPlayerActivity.webCookieHeader(
                webHeaders = mapOf("Cookie" to "a=1"),
                entryHeaders = mapOf("cookie" to "b=2"),
            ),
        )
        assertNull(
            VideoPlayerActivity.webUserAgent(
                webHeaders = mapOf("User-Agent" to "bad\nua"),
                entryHeaders = emptyMap(),
            ),
        )
    }

    @Test
    fun `Item 242 Fix A - bypass UA wins, missing bypass UA falls back to stock`() {
        val configured = mapOf("User-Agent" to "WindowsUA/131")
        val entry = mapOf("User-Agent" to "EntryWindowsUA/123")
        // Bypass + stored bypass UA: bypass wins over config AND entry.
        assertEquals(
            "BypassUA/1.0",
            VideoPlayerActivity.resolveWebUserAgent(
                configured, entry, requiresBypass = true,
                bypassUserAgent = "BypassUA/1.0",
            ),
        )
        // Bypass + null/blank bypass UA: null (caller restores stock UA);
        // config/entry desktop UAs are never forced.
        assertNull(
            VideoPlayerActivity.resolveWebUserAgent(
                configured, entry, requiresBypass = true, bypassUserAgent = null,
            ),
        )
        assertNull(
            VideoPlayerActivity.resolveWebUserAgent(
                configured, entry, requiresBypass = true, bypassUserAgent = "  ",
            ),
        )
        assertNull(
            VideoPlayerActivity.resolveWebUserAgent(
                configured, entry, requiresBypass = true,
                bypassUserAgent = "bad\r\nua",
            ),
        )
        // Non-bypass: existing config/entry behavior unchanged.
        assertEquals(
            "EntryWindowsUA/123",
            VideoPlayerActivity.resolveWebUserAgent(
                configured, entry, requiresBypass = false,
                bypassUserAgent = "BypassUA/1.0",
            ),
        )
        assertEquals(
            "WindowsUA/131",
            VideoPlayerActivity.resolveWebUserAgent(
                configured, emptyMap(), requiresBypass = false,
                bypassUserAgent = null,
            ),
        )
        // Cross-origin hop (bypass UA not scoped to source): stock UA,
        // even with a stored bypass UA present.
        assertNull(
            VideoPlayerActivity.resolveWebUserAgent(
                configured, entry, requiresBypass = true,
                bypassUserAgent = "BypassUA/1.0",
                bypassUaScopedToSource = false,
            ),
        )
    }

    @Test
    fun `Item 242 sniff header sanitization rejects malformed UA values`() {
        assertEquals(
            mapOf("User-Agent" to "GoodUA/1.0", "Referer" to "https://x.example/"),
            ProxyWebViewHandler.sanitizeSniffHeaders(
                mapOf(
                    "User-Agent" to "GoodUA/1.0",
                    "Referer" to "https://x.example/",
                ),
            ),
        )
        assertTrue(
            ProxyWebViewHandler.sanitizeSniffHeaders(
                mapOf("User-Agent" to "bad\r\nInjected: 1"),
            ).isEmpty(),
        )
        assertTrue(
            ProxyWebViewHandler.sanitizeSniffHeaders(
                mapOf("Bad:Key" to "v", "  " to "v", "X-Ok" to "  "),
            ).isEmpty(),
        )
    }

    @Test
    fun `flattened web headers parse pairs and drop odd trailing`() {
        assertEquals(
            mapOf("User-Agent" to "DesktopUA/1.0", "X-A" to "1"),
            VideoPlayerActivity.parseWebHeaders(
                listOf("User-Agent", "DesktopUA/1.0", "X-A", "1", "orphan"),
            ),
        )
        assertTrue(VideoPlayerActivity.parseWebHeaders(null).isEmpty())
        assertTrue(VideoPlayerActivity.parseWebHeaders(emptyList()).isEmpty())
    }

    @Test
    fun `non-http schemes are rejected as fallback urls and referers`() {
        for (url in listOf(
            "javascript:alert(1)",
            "file:///etc/passwd",
            "content://media/1",
            "data:text/html,hi",
            "ftp://host.example/x",
            "https://user:pass@host.example/x",
            "not a url",
            "",
        )) {
            assertFalse(VideoPlayerActivity.isHttpUrl(url), "must reject: $url")
        }
        assertTrue(VideoPlayerActivity.isHttpUrl("https://host.example/x?q=1"))
        assertTrue(VideoPlayerActivity.isHttpUrl("http://127.0.0.1:8080/e"))
        // Invalid chapter referer falls through to a valid legacy referer.
        assertEquals(
            "https://legacy.example/watch",
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "javascript:alert(1)",
                explicitReferer = "https://legacy.example/watch",
                url = "https://embed.example/e/1",
            ),
        )
        assertNull(
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "file:///etc/passwd",
                explicitReferer = null,
                url = "https://embed.example/e/1",
            ),
        )
    }

    @Test
    fun `self referer by host path and query is rejected, same-host other page is valid`() {
        assertNull(
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "https://embed.example/e/1",
                explicitReferer = null,
                url = "https://embed.example/e/1",
            ),
        )
        assertEquals(
            "https://embed.example/watch/1",
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "https://embed.example/watch/1",
                explicitReferer = null,
                url = "https://embed.example/e/1",
            ),
        )
    }

    @Test
    fun `cookie pairs split and validate individually`() {
        assertEquals(
            listOf("a=1", "b=2", "c=3=4"),
            VideoPlayerActivity.parseCookiePairs(
                "a=1; b=2; badpair; =novalue; c=3=4; bad name=1; d=e\nf",
            ),
        )
        assertTrue(VideoPlayerActivity.parseCookiePairs(null).isEmpty())
        assertTrue(VideoPlayerActivity.parseCookiePairs("").isEmpty())
    }

    @Test
    fun `cookies only apply on exact or proper-subdomain source hosts`() {
        // Exact match and proper subdomains of the source host only.
        assertTrue(VideoPlayerActivity.isSameSourceHost("source.example", "source.example"))
        assertTrue(VideoPlayerActivity.isSameSourceHost("cdn.source.example", "source.example"))
        assertTrue(VideoPlayerActivity.isSameSourceHost("deep.cdn.source.example", "source.example"))
        assertTrue(VideoPlayerActivity.isSameSourceHost("sub.a.co.uk", "a.co.uk"))
        // Sibling subdomains, parent-of-base, shared multi-part TLDs: not the source host.
        assertFalse(VideoPlayerActivity.isSameSourceHost("www.source.example", "cdn.source.example"))
        assertFalse(VideoPlayerActivity.isSameSourceHost("source.example", "cdn.source.example"))
        assertFalse(VideoPlayerActivity.isSameSourceHost("a.co.uk", "b.co.uk"))
        assertFalse(VideoPlayerActivity.isSameSourceHost("embed.example", "source.example"))
        // IP literals: exact match only, never suffix matching.
        assertTrue(VideoPlayerActivity.isSameSourceHost("1.2.3.4", "1.2.3.4"))
        assertFalse(VideoPlayerActivity.isSameSourceHost("5.1.2.3.4", "1.2.3.4"))
        assertFalse(VideoPlayerActivity.isSameSourceHost("1.2.3.4", "5.1.2.3.4"))
        assertTrue(VideoPlayerActivity.isSameSourceHost("::1", "::1"))
        assertFalse(VideoPlayerActivity.isSameSourceHost("2001:db8::1", "::1"))
        // Blanks fail closed.
        assertFalse(VideoPlayerActivity.isSameSourceHost("source.example", null))
        assertFalse(VideoPlayerActivity.isSameSourceHost(null, "source.example"))
        assertFalse(VideoPlayerActivity.isSameSourceHost("source.example", ""))
    }

    @Test
    fun `null web base host suppresses cookies entirely`() {
        val headers = mapOf("Cookie" to "a=1; b=2")
        // No strict base host -> no cookie authority at all (a chapter
        // referer can never substitute: it is not even a parameter).
        assertTrue(
            VideoPlayerActivity.acceptedCookiePairs(
                headers, emptyMap(), "source.example", null,
            ).isEmpty(),
        )
        assertTrue(
            VideoPlayerActivity.acceptedCookiePairs(
                headers, emptyMap(), "source.example", "",
            ).isEmpty(),
        )
        assertEquals(
            listOf("a=1", "b=2"),
            VideoPlayerActivity.acceptedCookiePairs(
                headers, emptyMap(), "cdn.source.example", "source.example",
            ),
        )
        assertTrue(
            VideoPlayerActivity.acceptedCookiePairs(
                headers, emptyMap(), "embed.example", "source.example",
            ).isEmpty(),
        )
    }

    @Test
    fun `third-party origins receive only the referer header`() {
        val web = mapOf("X-Configured" to "yes", "User-Agent" to "DesktopUA/1.0")
        val entry = mapOf("X-Entry" to "on")
        val chapterRef = "https://chapter.example/watch/1"
        assertEquals(
            mapOf("Referer" to chapterRef),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, entry, chapterRef,
                "https://embed.example/e/1", "source.example",
                "https://source.example/watch/1",
            ),
        )
        // Same-source origin (host policy + https + default port) keeps
        // the full sanitized header set.
        assertEquals(
            mapOf(
                "X-Configured" to "yes",
                "X-Entry" to "on",
                "Referer" to chapterRef,
            ),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, entry, chapterRef,
                "https://cdn.source.example/page", "source.example",
                "https://source.example/watch/1",
            ),
        )
        // Third-party with no referer: nothing at all crosses.
        assertTrue(
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, entry, null,
                "https://embed.example/e/1", "source.example",
                "https://source.example/watch/1",
            ).isEmpty(),
        )
    }

    @Test
    fun `same host http downgrade from https base receives referer only`() {
        val web = mapOf("X-Configured" to "yes")
        assertEquals(
            mapOf("Referer" to "https://source.example/watch/1"),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, emptyMap(), "https://source.example/watch/1",
                "http://cdn.source.example/page", "source.example",
                "https://source.example/watch/1",
            ),
        )
    }

    @Test
    fun `same host non-default port receives referer only`() {
        val web = mapOf("X-Configured" to "yes")
        assertEquals(
            mapOf("Referer" to "https://source.example/watch/1"),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, emptyMap(), "https://source.example/watch/1",
                "https://cdn.source.example:8443/page", "source.example",
                "https://source.example/watch/1",
            ),
        )
        // Explicit default port still counts as the same origin.
        assertEquals(
            mapOf(
                "X-Configured" to "yes",
                "Referer" to "https://source.example/watch/1",
            ),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, emptyMap(), "https://source.example/watch/1",
                "https://cdn.source.example:443/page", "source.example",
                "https://source.example/watch/1",
            ),
        )
    }

    @Test
    fun `referer on a non-default port cannot widen the configured base origin`() {
        val web = mapOf("X-Configured" to "yes")
        // Chapter referer itself sits on :8443, but the configured base
        // origin is https :443 — the referer is never the authority.
        assertEquals(
            mapOf("Referer" to "https://source.example:8443/watch/1"),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, emptyMap(), "https://source.example:8443/watch/1",
                "https://cdn.source.example:8443/page", "source.example",
                "https://source.example",
            ),
        )
        // Absent configured base origin fails closed even on the same host.
        assertEquals(
            mapOf("Referer" to "https://source.example/watch/1"),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, emptyMap(), "https://source.example/watch/1",
                "https://cdn.source.example/page", "source.example",
                null,
            ),
        )
    }

    @Test
    fun `equal-port scheme change receives referer only`() {
        val web = mapOf("X-Configured" to "yes")
        // Ports match (80) but schemes differ: exact scheme equality required.
        assertEquals(
            mapOf("Referer" to "http://source.example/watch/1"),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, emptyMap(), "http://source.example/watch/1",
                "https://cdn.source.example:80/page", "source.example",
                "http://source.example:80",
            ),
        )
        assertEquals(
            mapOf("Referer" to "https://source.example/watch/1"),
            VideoPlayerActivity.webFallbackHeadersForTarget(
                web, emptyMap(), "https://source.example/watch/1",
                "http://cdn.source.example:443/page", "source.example",
                "https://source.example:443",
            ),
        )
    }

    @Test
    fun `canonical self referer with default port and trailing slash is rejected`() {
        assertNull(
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "https://EMBED.example:443/e/1/",
                explicitReferer = null,
                url = "https://embed.example/e/1",
            ),
        )
        assertNull(
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "http://embed.example:80/e/1/",
                explicitReferer = null,
                url = "http://embed.example/e/1",
            ),
        )
        // A non-default port is a genuinely different origin: valid.
        assertEquals(
            "https://embed.example:8443/e/1",
            VideoPlayerActivity.resolveWebFallbackReferer(
                chapterReferer = "https://embed.example:8443/e/1",
                explicitReferer = null,
                url = "https://embed.example/e/1",
            ),
        )
    }

    @Test
    fun `credential headers filtered case-insensitively and overlay dedupes`() {
        val headers = VideoPlayerActivity.buildWebFallbackHeaders(
            webHeaders = mapOf(
                "X-Mode" to "configured",
                "Proxy-Authorization" to "Basic secret",
                "Content-Length" to "42",
                "authorization" to "Bearer secret",
            ),
            entryHeaders = mapOf("x-mode" to "entry"),
            referer = null,
        )
        assertEquals(mapOf("x-mode" to "entry"), headers)
    }

    @Test
    fun `wrapper base url prefers the referer origin`() {
        assertEquals(
            "https://chapter.example",
            VideoPlayerActivity.wrapperBaseUrl(
                "https://player.abyssplayer.com/embed/abc",
                "https://chapter.example/watch/1?x=2",
            ),
        )
        assertEquals(
            "https://player.abyssplayer.com",
            VideoPlayerActivity.wrapperBaseUrl(
                "https://player.abyssplayer.com/embed/abc",
                "javascript:alert(1)",
            ),
        )
    }

    @Test
    fun `wrapper shell declares an origin referrer policy`() {
        val shell = VideoPlayerActivity.buildEmbedIframeShell(
            "https://player.abyssplayer.com/embed/abc",
        )
        assertTrue(
            shell.contains("<meta name=\"referrer\" content=\"origin\">"),
            "shell must let the iframe present its wrapper origin: $shell",
        )
        assertFalse(shell.contains("sandbox"), "wrapper must not sandbox: $shell")
    }

    // Item 328 RCA: single-source 2004 must rescue to the web page
    // instead of the terminal dead-end.
    @Test
    fun `terminal rescue prefers explicit fallback page`() {
        assertEquals(
            "https://hentaimama.io/episodes/ep-1/",
            VideoPlayerActivity.terminalWebFallbackTarget(
                "https://hentaimama.io/episodes/ep-1/",
                null,
                "https://hentaimama.io/?dt_embed=r2-mp4&ep=385",
                "https://gdvid.info/v.mp4",
            ),
        )
    }

    @Test
    fun `terminal rescue falls back to embed wrapper referer with query`() {
        assertEquals(
            "https://hentaimama.io/?dt_embed=r2-mp4&ep=385",
            VideoPlayerActivity.terminalWebFallbackTarget(
                null,
                null,
                "https://hentaimama.io/?dt_embed=r2-mp4&ep=385",
                "https://gdvid.info/v.mp4",
            ),
        )
    }

    @Test
    fun `terminal rescue falls back to episode page referer`() {
        assertEquals(
            "https://site.example/watch/ep-1",
            VideoPlayerActivity.terminalWebFallbackTarget(
                "  ",
                null,
                "https://site.example/watch/ep-1",
                "https://cdn.example/v.mp4",
            ),
        )
    }

    @Test
    fun `terminal rescue rejects bare origin, self and non-http referers`() {
        assertNull(
            VideoPlayerActivity.terminalWebFallbackTarget(
                null,
                null,
                "https://site.example/",
                "https://cdn.example/v.mp4",
            ),
        )
        assertNull(
            VideoPlayerActivity.terminalWebFallbackTarget(
                null,
                null,
                "https://cdn.example/v.mp4",
                "https://cdn.example/v.mp4",
            ),
        )
        assertNull(
            VideoPlayerActivity.terminalWebFallbackTarget(
                null,
                null,
                "data:text/html,hi",
                "https://cdn.example/v.mp4",
            ),
        )
        assertNull(
            VideoPlayerActivity.terminalWebFallbackTarget(null, null, null, null),
        )
    }

    @Test
    fun `terminal rescue prefers rescue page over source referer`() {
        assertEquals(
            "https://site.example/watch/ep-1",
            VideoPlayerActivity.terminalWebFallbackTarget(
                null,
                "https://site.example/watch/ep-1",
                "https://hentaimama.io/?dt_embed=r2-mp4&ep=385",
                "https://gdvid.info/v.mp4",
            ),
        )
    }

    @Test
    fun `terminal rescue rejects canonical self variants`() {
        // Host casing, default port and fragment must not smuggle the
        // failed media URL back in as its own rescue page.
        assertNull(
            VideoPlayerActivity.terminalWebFallbackTarget(
                null,
                null,
                "HTTPS://GDVID.INFO:443/v.mp4#frag",
                "https://gdvid.info/v.mp4",
            ),
        )
    }
}
