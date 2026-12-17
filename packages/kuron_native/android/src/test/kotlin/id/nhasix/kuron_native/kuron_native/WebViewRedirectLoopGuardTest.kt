package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class WebViewRedirectLoopGuardTest {

    private fun guard(at: () -> Long) = WebViewRedirectLoopGuard(clockMs = at)

    @Test
    fun `three identical navigations in a short window break the loop`() {
        var now = 0L
        val guard = guard { now }
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 100
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 200
        assertTrue(guard.shouldBreak("https://voe.sx/e/abc"))
    }

    @Test
    fun `rotating token on the same base url still breaks`() {
        var now = 0L
        val guard = guard { now }
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc?permanentToken=one"))
        now = 100
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc?permanentToken=two"))
        now = 200
        assertTrue(guard.shouldBreak("https://voe.sx/e/abc?permanentToken=three"))
    }

    @Test
    fun `alternating a b a cycle breaks the loop`() {
        var now = 0L
        val guard = guard { now }
        assertFalse(guard.shouldBreak("https://lk21.test/eps/movie-1/"))
        now = 100
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 200
        assertFalse(guard.shouldBreak("https://lk21.test/eps/movie-1/"))
        now = 300
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 400
        assertTrue(guard.shouldBreak("https://lk21.test/eps/movie-1/"))
    }

    @Test
    fun `cycle counting stays inside the window`() {
        var now = 0L
        val guard = guard { now }
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 100
        assertFalse(guard.shouldBreak("https://voe.sx/e_OTHER/"))
        // Both early visits age out of the 2s window here.
        now = 5_000
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 5_100
        assertFalse(guard.shouldBreak("https://voe.sx/e_OTHER/"))
        now = 5_200
        // Only two in-window hits: no break.
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
    }

    @Test
    fun `different paths and hosts never break`() {
        val guard = guard { 0L }
        assertFalse(guard.shouldBreak("https://lk21.test/eps/movie-1/"))
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        assertFalse(guard.shouldBreak("https://voe.sx/e/def"))
        assertFalse(guard.shouldBreak("https://morencius.com/e/abc"))
    }

    @Test
    fun `navigations spread beyond the window do not break`() {
        var now = 0L
        val guard = guard { now }
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 5_000
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 10_000
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
    }

    @Test
    fun `non http schemes are ignored`() {
        val guard = guard { 0L }
        repeat(5) {
            assertFalse(guard.shouldBreak("javascript:window.location.href='https://voe.sx/e/abc'"))
        }
        assertNull(WebViewRedirectLoopGuard.fingerprint("data:text/html,x"))
    }

    @Test
    fun `fingerprint keeps scheme host path and sorted query keys`() {
        assertEquals(
            "https://voe.sx/e/abc?a&token",
            WebViewRedirectLoopGuard.fingerprint("https://voe.sx/e/abc?token=xyz&a=1"),
        )
        assertEquals(
            WebViewRedirectLoopGuard.fingerprint("https://voe.sx/e/abc?token=other&a=2"),
            WebViewRedirectLoopGuard.fingerprint("https://voe.sx/e/abc?token=xyz&a=1"),
        )
    }

    @Test
    fun `reset clears the observed history`() {
        var now = 0L
        val guard = guard { now }
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        guard.reset()
        now = 300
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 400
        assertFalse(guard.shouldBreak("https://voe.sx/e/abc"))
        now = 500
        assertTrue(guard.shouldBreak("https://voe.sx/e/abc"))
    }
}
