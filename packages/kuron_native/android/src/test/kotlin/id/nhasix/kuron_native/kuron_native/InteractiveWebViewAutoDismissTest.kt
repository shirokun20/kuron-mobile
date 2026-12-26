package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class InteractiveWebViewAutoDismissTest {

    @Test
    fun `same origin redirected away from challenge path dismisses`() {
        assertTrue(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "https://comix.li/title/dwzjk-test",
                challengePath = "/@waf/challenge",
            ),
        )
        assertTrue(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "https://comix.li/",
                challengePath = "/@waf/challenge",
            ),
        )
    }

    @Test
    fun `host and scheme comparison is case insensitive`() {
        assertTrue(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://COMIX.LI/@waf/challenge",
                finishedUrl = "HTTPS://comix.li/home",
                challengePath = "/@waf/challenge",
            ),
        )
    }

    @Test
    fun `same challenge path never dismisses`() {
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "https://comix.li/@waf/challenge",
                challengePath = "/@waf/challenge",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "https://comix.li/@waf/challenge/",
                challengePath = "/@waf/challenge",
            ),
        )
    }

    @Test
    fun `known challenge paths never dismiss`() {
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/title/abc",
                finishedUrl = "https://comix.li/@waf/challenge",
                challengePath = "/title/abc",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/title/abc",
                finishedUrl = "https://comix.li/cdn-cgi/challenge-platform/h/b",
                challengePath = "/title/abc",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/title/abc",
                finishedUrl = "https://comix.li/cdn-cgi/l/chk_jschl",
                challengePath = "/title/abc",
            ),
        )
    }

    @Test
    fun `different origin never dismisses`() {
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "https://challenges.cloudflare.com/turnstile/v0/api.js",
                challengePath = "/@waf/challenge",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "https://other.example/title/abc",
                challengePath = "/@waf/challenge",
            ),
        )
    }

    @Test
    fun `non http schemes and malformed urls never dismiss`() {
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "about:blank",
                challengePath = "/@waf/challenge",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "javascript:void(0)",
                challengePath = "/@waf/challenge",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = null,
                challengePath = "/@waf/challenge",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "",
                challengePath = "/@waf/challenge",
            ),
        )
    }

    @Test
    fun `scheme and port mismatches never dismiss`() {
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "http://comix.li/title/abc",
                challengePath = "/@waf/challenge",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "https://comix.li:8443/title/abc",
                challengePath = "/@waf/challenge",
            ),
        )
        assertTrue(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/@waf/challenge",
                finishedUrl = "https://comix.li:443/title/abc",
                challengePath = "/@waf/challenge",
            ),
        )
    }

    @Test
    fun `encoded and double-slash challenge paths never dismiss`() {
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/title/abc",
                finishedUrl = "https://comix.li/%40waf/challenge",
                challengePath = "/title/abc",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/title/abc",
                finishedUrl = "https://comix.li/cdn-cgi/%63hallenge-platform/h/b",
                challengePath = "/title/abc",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/title/abc",
                finishedUrl = "https://comix.li//@waf//challenge/",
                challengePath = "/title/abc",
            ),
        )
        assertFalse(
            KuronNativePlugin.shouldAutoDismissInteractiveWebView(
                targetUrl = "https://comix.li/title/abc",
                finishedUrl = "https://comix.li/title/abc",
                challengePath = null,
            ),
        )
    }
}
