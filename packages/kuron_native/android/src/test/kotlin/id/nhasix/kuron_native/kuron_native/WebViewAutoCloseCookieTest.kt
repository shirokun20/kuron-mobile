package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class WebViewAutoCloseCookieTest {

    @Test
    fun `exact cookie name matches`() {
        assertTrue(
            WebViewActivity.matchesAutoCloseCookie(
                "cf_clearance=abc; other=1",
                "cf_clearance",
            ),
        )
        assertTrue(
            WebViewActivity.matchesAutoCloseCookie("cf_clearance=abc", "cf_clearance"),
        )
    }

    @Test
    fun `trailing star matches by prefix`() {
        assertTrue(
            WebViewActivity.matchesAutoCloseCookie(
                "techaro.lol-anubis-auth-9f2c=token; session=x",
                "techaro.lol-anubis-auth-*",
            ),
        )
        // Bare prefix (no suffix yet) also counts as the auth cookie family.
        assertTrue(
            WebViewActivity.matchesAutoCloseCookie(
                "techaro.lol-anubis-auth-=token",
                "techaro.lol-anubis-auth-*",
            ),
        )
    }

    @Test
    fun `value or substring occurrences do not match`() {
        // Pattern appearing inside another cookie's value must not close.
        assertFalse(
            WebViewActivity.matchesAutoCloseCookie(
                "other=cf_clearance; session=my-cf_clearance-value",
                "cf_clearance",
            ),
        )
        // Prefix boundary: longer unrelated name sharing the prefix text
        // without the separator is not the auth family.
        assertFalse(
            WebViewActivity.matchesAutoCloseCookie(
                "techaro.lol-anubis-authx=1",
                "techaro.lol-anubis-auth-*",
            ),
        )
    }

    @Test
    fun `verification cookie never matches`() {
        assertFalse(
            WebViewActivity.matchesAutoCloseCookie(
                "cookie-verification=1",
                "cookie-verification",
            ),
        )
        assertFalse(
            WebViewActivity.matchesAutoCloseCookie(
                "cookie-verification=1; other=2",
                "cookie-*",
            ),
        )
        // ...but a real auth cookie alongside it still matches.
        assertTrue(
            WebViewActivity.matchesAutoCloseCookie(
                "cookie-verification=1; cf_clearance=abc",
                "cf_clearance",
            ),
        )
    }

    @Test
    fun `null and blank inputs never match`() {
        assertFalse(WebViewActivity.matchesAutoCloseCookie(null, "cf_clearance"))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("", "cf_clearance"))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("cf_clearance=1", null))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("cf_clearance=1", ""))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("cf_clearance=1", " "))
    }

    @Test
    fun `bare star and empty prefix never match`() {
        assertFalse(WebViewActivity.matchesAutoCloseCookie("cf_clearance=1", "*"))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("anything=1", "*"))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("=1; a=2", "*"))
    }

    @Test
    fun `malformed cookie segments do not match`() {
        // Segment without '=' is not a name=value pair.
        assertFalse(WebViewActivity.matchesAutoCloseCookie("cf_clearance", "cf_clearance"))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("cf_clearance; other=1", "cf_clearance"))
        // Empty name segment.
        assertFalse(WebViewActivity.matchesAutoCloseCookie("=cf_clearance", "cf_clearance"))
        // Well-formed sibling still matches.
        assertTrue(WebViewActivity.matchesAutoCloseCookie("garbage; cf_clearance=1", "cf_clearance"))
    }

    @Test
    fun `malformed patterns never match`() {
        assertFalse(WebViewActivity.matchesAutoCloseCookie("a=1", "a;b"))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("a=1", "a=b"))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("a=1", " a"))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("a=1", "a "))
        assertFalse(WebViewActivity.matchesAutoCloseCookie("a-b=1", "a-*;b"))
    }

    @Test
    fun `mid-pattern star is literal`() {
        assertFalse(
            WebViewActivity.matchesAutoCloseCookie("cf_foo_clearance=1", "cf_*_clearance"),
        )
        assertTrue(
            WebViewActivity.matchesAutoCloseCookie("cf_*_clearance=1", "cf_*_clearance"),
        )
    }
}
