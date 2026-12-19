package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

// Declarative ad-slot filter for the visible reader route: bounded schema,
// fail-closed validation, fixed removal program, popup/redirect denial.
// Pure JVM decisions (no Activity needed); the WebView only runs the
// fixed program on trusted session origins.
internal class WebViewContentFilterTest {

    @Test
    fun `accepts the exact confirmed slots`() {
        assertEquals(
            listOf(".chapter_top_adv", "ins.pubadx-slot"),
            WebViewActivity.sanitizeHideSelectors(
                listOf(".chapter_top_adv", "ins.pubadx-slot"),
            ),
        )
    }

    @Test
    fun `absent empty or oversized input disables filtering`() {
        assertTrue(WebViewActivity.sanitizeHideSelectors(null).isEmpty())
        assertTrue(WebViewActivity.sanitizeHideSelectors(emptyList()).isEmpty())
        assertTrue(
            WebViewActivity.sanitizeHideSelectors(List(9) { ".adv" }).isEmpty(),
        )
    }

    @Test
    fun `non-selector grammar disables the whole filter`() {
        for (bad in listOf(
            "*",
            "#chapter_top_adv",
            "div",
            "div > .adv",
            ".adv:hover",
            "img[src=\"x\"]",
            "",
            "ins .pubadx-slot",
            ".chapter_top_adv ",
        )) {
            assertTrue(
                WebViewActivity.sanitizeHideSelectors(
                    listOf(".chapter_top_adv", bad),
                ).isEmpty(),
                "must fail closed on [$bad]",
            )
        }
    }

    @Test
    fun `overlong entries disable the whole filter`() {
        assertTrue(
            WebViewActivity.sanitizeHideSelectors(
                listOf(".chapter_top_adv", "." + "a".repeat(64)),
            ).isEmpty(),
        )
    }

    @Test
    fun `filtering is active only for opted-in reader sessions`() {
        val selectors = listOf(".chapter_top_adv")
        assertTrue(WebViewActivity.readerFilteringActive(true, selectors))
        assertFalse(WebViewActivity.readerFilteringActive(false, selectors))
        assertFalse(WebViewActivity.readerFilteringActive(true, emptyList()))
        assertFalse(WebViewActivity.readerFilteringActive(false, emptyList()))
    }

    @Test
    fun `hide script quotes validated tokens and nothing else`() {
        val script = WebViewActivity.buildHideScript(
            listOf(".chapter_top_adv", "ins.pubadx-slot"),
        )!!
        assertTrue(script.contains("\".chapter_top_adv\""))
        assertTrue(script.contains("\"ins.pubadx-slot\""))
        assertTrue(script.contains("querySelectorAll"))
        assertTrue(script.contains(".remove()"))
    }

    @Test
    fun `hide script is null when empty and bounded at max input`() {
        assertNull(WebViewActivity.buildHideScript(emptyList()))
        // Worst case (8 max-length tokens) still builds a small program:
        // the length cap is a guard rail, never a false trigger.
        val maxed = List(8) { "." + "a".repeat(63) }
        assertEquals(8, WebViewActivity.sanitizeHideSelectors(maxed).size)
        val script = WebViewActivity.buildHideScript(maxed)!!
        assertTrue(script.length <= WebViewActivity.MAX_HIDE_SCRIPT_LENGTH)
    }
}
