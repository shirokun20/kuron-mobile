package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

// F1 (CWE-79): the session trust guard must keep the normal flow working
// (same domain, subdomains, Cloudflare challenge pages) while refusing to
// treat foreign origins as the session target.
internal class WebViewSessionGuardsTest {

    @Test
    fun `denied navigation before first commit finishes with error`() {
        // Lagoonscans blank-screen repro: deny fired before any page
        // finished -> surface recoverable error, do not hang blank.
        assertTrue(
            WebViewActivity.shouldFinishOnDeniedNavigation(
                hasCommittedPage = false,
                hasFinishedResult = false,
            ),
        )
    }

    @Test
    fun `denied navigation after commit keeps current page`() {
        assertFalse(
            WebViewActivity.shouldFinishOnDeniedNavigation(
                hasCommittedPage = true,
                hasFinishedResult = false,
            ),
        )
    }

    @Test
    fun `denied navigation never finishes twice`() {
        assertFalse(
            WebViewActivity.shouldFinishOnDeniedNavigation(
                hasCommittedPage = false,
                hasFinishedResult = true,
            ),
        )
        assertFalse(
            WebViewActivity.shouldFinishOnDeniedNavigation(
                hasCommittedPage = true,
                hasFinishedResult = true,
            ),
        )
    }

    @Test
    fun `same host is trusted`() {
        assertTrue(
            WebViewActivity.isTrustedSessionUrl(
                "https://komiktap.info/manga",
                "komiktap.info",
            ),
        )
    }

    @Test
    fun `subdomain of session target is trusted`() {
        assertTrue(
            WebViewActivity.isTrustedSessionUrl(
                "https://challenge.komiktap.info/cdn-cgi/challenge-platform",
                "komiktap.info",
            ),
        )
    }

    @Test
    fun `http scheme on session domain is trusted`() {
        assertTrue(
            WebViewActivity.isTrustedSessionUrl(
                "http://komiktap.info/",
                "komiktap.info",
            ),
        )
    }

    @Test
    fun `host comparison is case-insensitive`() {
        assertTrue(
            WebViewActivity.isTrustedSessionUrl(
                "https://KomikTap.INFO/",
                "komiktap.info",
            ),
        )
    }

    @Test
    fun `foreign host is rejected`() {
        assertFalse(
            WebViewActivity.isTrustedSessionUrl(
                "https://evil.com/login",
                "komiktap.info",
            ),
        )
    }

    @Test
    fun `lookalike suffix host is rejected`() {
        assertFalse(
            WebViewActivity.isTrustedSessionUrl(
                "https://komiktap.info.evil.com/",
                "komiktap.info",
            ),
        )
    }

    @Test
    fun `non-http schemes are rejected`() {
        assertFalse(WebViewActivity.isTrustedSessionUrl("javascript:alert(1)", "komiktap.info"))
        assertFalse(WebViewActivity.isTrustedSessionUrl("intent://evil.com#Intent;end", "komiktap.info"))
        assertFalse(WebViewActivity.isTrustedSessionUrl("data:text/html,<h1>x</h1>", "komiktap.info"))
        assertFalse(WebViewActivity.isTrustedSessionUrl("ftp://komiktap.info/f", "komiktap.info"))
    }

    @Test
    fun `blank or unknown urls are rejected`() {
        assertFalse(WebViewActivity.isTrustedSessionUrl(null, "komiktap.info"))
        assertFalse(WebViewActivity.isTrustedSessionUrl("", "komiktap.info"))
        assertFalse(WebViewActivity.isTrustedSessionUrl("https://komiktap.info/", null))
        assertFalse(WebViewActivity.isTrustedSessionUrl("https://komiktap.info/", ""))
        assertFalse(WebViewActivity.isTrustedSessionUrl("not a url at all", "komiktap.info"))
    }

    // F1 main-frame decision: foreign navigations are denied in place in
    // BOTH session kinds. The enum has no open-externally variant, so a
    // bypass session can never ACTION_VIEW-hijack to the phone browser.
    @Test
    fun `same-domain main-frame navigation is allowed in both session kinds`() {
        assertEquals(
            BypassNavigationAction.ALLOW,
            WebViewActivity.mainFrameNavigationAction(
                "https://sub.komiktap.info/manga",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertEquals(
            BypassNavigationAction.ALLOW,
            WebViewActivity.mainFrameNavigationAction(
                "https://komiktap.info/manga",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = false,
            ),
        )
    }

    @Test
    fun `cloudflare challenge host is allowed only in bypass sessions`() {
        assertEquals(
            BypassNavigationAction.ALLOW,
            WebViewActivity.mainFrameNavigationAction(
                "https://challenges.cloudflare.com/cdn-cgi/challenge-platform",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        // Exact host only: subdomains of the challenge host are denied.
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://sub.challenges.cloudflare.com/cdn-cgi/challenge-platform",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        // The cloudflare.com apex (login/dashboard surfaces) and other
        // subdomains are NOT the challenge origin: denied even in
        // bypass sessions, so a foreign redirect can never land the
        // credential-bearing WebView on a real Cloudflare login page.
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://cloudflare.com/login",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://dash.cloudflare.com/",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        // Filtered reader sessions keep the ads boundary: CF main-frame
        // navigation is denied there exactly like any foreign host.
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://challenges.cloudflare.com/cdn-cgi/challenge-platform",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = false,
            ),
        )
    }

    @Test
    fun `foreign host is denied in place during bypass, never diverted externally`() {
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://evil.com/login",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://evil.com/login",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = false,
            ),
        )
    }

    @Test
    fun `cloudflare lookalike hosts are denied in bypass sessions`() {
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://cloudflare.com.evil.com/challenge",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://evilcloudflare.com/challenge",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://evilchallenges.cloudflare.com/challenge",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://challenges.cloudflare.com.evil.com/challenge",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertFalse(
            WebViewActivity.isCloudflareChallengeUrl(
                "https://cloudflare.com.evil.com/",
            ),
        )
    }

    @Test
    fun `subframe and non-http navigations keep previous behavior`() {
        // Subframe (challenge iframe) foreign navigations are untouched.
        assertEquals(
            BypassNavigationAction.ALLOW,
            WebViewActivity.mainFrameNavigationAction(
                "https://evil.com/frame",
                "komiktap.info",
                isMainFrame = false,
                bypassSession = true,
            ),
        )
        // Non-http(s) schemes are not widened or narrowed by this guard.
        assertEquals(
            BypassNavigationAction.ALLOW,
            WebViewActivity.mainFrameNavigationAction(
                "intent://evil.com#Intent;end",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
    }

    @Test
    fun `blank or unparseable main-frame urls fail closed`() {
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                null,
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "not a url at all",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
    }

    @Test
    fun `foreign sso callback is denied by the decision, handled earlier by caller`() {
        // shouldOverrideUrlLoading checks checkSsoRedirect BEFORE this
        // decision, so a configured SSO callback still completes the
        // session; the pure decision itself never trusts foreign hosts.
        assertEquals(
            BypassNavigationAction.DENY_IN_PLACE,
            WebViewActivity.mainFrameNavigationAction(
                "https://auth.example-corp.com/callback?code=x",
                "komiktap.info",
                isMainFrame = true,
                bypassSession = true,
            ),
        )
    }

    @Test
    fun `registrableDomain takes last two labels`() {
        assertEquals("komiktap.info", WebViewActivity.registrableDomain("sub.komiktap.info"))
        assertEquals("komiktap.info", WebViewActivity.registrableDomain("komiktap.info"))
        assertEquals("localhost", WebViewActivity.registrableDomain("localhost"))
    }
}
