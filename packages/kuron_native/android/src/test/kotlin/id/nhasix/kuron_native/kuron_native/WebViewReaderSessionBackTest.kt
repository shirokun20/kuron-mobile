package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

// Visible-reader sessions (interactive webviewDom fallback, no DOM selectors
// of their own): Back/Up with no history must report RESULT_CANCELED so the
// reader returns quietly. Default-off: login/challenge flows keep
// finishWithSuccess, and history navigation is never hijacked.
internal class WebViewReaderSessionBackTest {

    @Test
    fun `up with history never cancels`() {
        assertFalse(
            WebViewActivity.backPressCancels(
                canGoBack = true,
                hasDomSelectors = true,
                isReaderSession = true,
            ),
        )
    }

    @Test
    fun `history navigation never cancels`() {
        assertFalse(
            WebViewActivity.backPressCancels(
                canGoBack = true,
                hasDomSelectors = false,
                isReaderSession = true,
            ),
        )
    }

    @Test
    fun `reader session without history cancels`() {
        assertTrue(
            WebViewActivity.backPressCancels(
                canGoBack = false,
                hasDomSelectors = false,
                isReaderSession = true,
            ),
        )
    }

    @Test
    fun `dom selectors without history cancel as before`() {
        assertTrue(
            WebViewActivity.backPressCancels(
                canGoBack = false,
                hasDomSelectors = true,
                isReaderSession = false,
            ),
        )
    }

    @Test
    fun `login flow without history keeps success`() {
        assertFalse(
            WebViewActivity.backPressCancels(
                canGoBack = false,
                hasDomSelectors = false,
                isReaderSession = false,
            ),
        )
    }
}
