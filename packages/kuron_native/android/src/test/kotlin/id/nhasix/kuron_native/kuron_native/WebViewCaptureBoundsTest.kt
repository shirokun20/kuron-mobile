package id.nhasix.kuron_native.kuron_native

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

// Finding #9: the Binder-thread capture path must be bounded and race-free.
internal class WebViewCaptureBoundsTest {

    @Test
    fun `capture stops at the cap`() {
        val collector = WebViewCaptureCollector(maxUrls = 10)
        repeat(30) { collector.tryAdd("https://img.test/$it.jpg") }
        assertEquals(10, collector.size())
        assertFalse(collector.tryAdd("https://img.test/overflow.jpg"))
        assertEquals(10, collector.size())
    }

    @Test
    fun `blank urls are rejected`() {
        val collector = WebViewCaptureCollector(maxUrls = 10)
        assertFalse(collector.tryAdd(""))
        assertFalse(collector.tryAdd("   "))
        assertEquals(0, collector.size())
    }

    @Test
    fun `finished session rejects further captures`() {
        val collector = WebViewCaptureCollector(maxUrls = 10)
        assertTrue(collector.tryAdd("https://img.test/1.jpg"))
        collector.finished = true
        assertFalse(collector.tryAdd("https://img.test/2.jpg"))
        assertEquals(listOf("https://img.test/1.jpg"), collector.snapshot())
    }

    @Test
    fun `snapshot is a copy`() {
        val collector = WebViewCaptureCollector(maxUrls = 10)
        collector.tryAdd("https://img.test/1.jpg")
        val snap = collector.snapshot().toMutableList()
        snap.clear()
        assertEquals(1, collector.size())
    }

    @Test
    fun `concurrent binder bursts stay within the cap`() {
        val collector = WebViewCaptureCollector()
        val threads = 8
        val perThread = 500
        val start = CountDownLatch(1)
        val done = CountDownLatch(threads)
        val pool = Executors.newFixedThreadPool(threads)
        repeat(threads) { t ->
            pool.execute {
                start.await()
                try {
                    repeat(perThread) { i ->
                        collector.tryAdd("https://img.test/$t/$i.jpg")
                    }
                } finally {
                    done.countDown()
                }
            }
        }
        start.countDown()
        assertTrue(done.await(30, TimeUnit.SECONDS))
        pool.shutdown()
        assertEquals(WebViewActivity.MAX_CAPTURED_IMAGE_URLS, collector.size())
    }

    @Test
    fun `concurrent finish wins over late adds`() {
        val collector = WebViewCaptureCollector(maxUrls = 10_000)
        collector.finished = true
        val pool = Executors.newFixedThreadPool(4)
        val done = CountDownLatch(4)
        repeat(4) {
            pool.execute {
                try {
                    repeat(1000) { i -> collector.tryAdd("https://img.test/$i.jpg") }
                } finally {
                    done.countDown()
                }
            }
        }
        assertTrue(done.await(30, TimeUnit.SECONDS))
        pool.shutdown()
        assertEquals(0, collector.size())
    }

    @Test
    fun `spool policy accepts normal pages and rejects empty or huge ones`() {
        assertFalse(WebViewActivity.shouldSpoolCapturedHtml(0))
        assertFalse(WebViewActivity.shouldSpoolCapturedHtml(-5))
        assertTrue(WebViewActivity.shouldSpoolCapturedHtml(1024))
        assertTrue(
            WebViewActivity.shouldSpoolCapturedHtml(
                WebViewActivity.MAX_SPOOLED_HTML_CHARS,
            ),
        )
        assertFalse(
            WebViewActivity.shouldSpoolCapturedHtml(
                WebViewActivity.MAX_SPOOLED_HTML_CHARS + 1,
            ),
        )
    }

    @Test
    fun `stale spool files are older than a day`() {
        val now = 1_000_000_000L
        assertTrue(
            WebViewActivity.isStaleSpoolFile(
                now - WebViewActivity.STALE_SPOOL_AGE_MS - 1,
                now,
            ),
        )
        assertFalse(
            WebViewActivity.isStaleSpoolFile(
                now - WebViewActivity.STALE_SPOOL_AGE_MS + 1_000,
                now,
            ),
        )
        assertFalse(WebViewActivity.isStaleSpoolFile(now, now))
    }

    @Test
    fun `html capture script slices inside JS with the spool cap`() {
        val script = WebViewActivity.buildHtmlCaptureScript()
        assertTrue(script.contains("slice(0,${WebViewActivity.MAX_SPOOLED_HTML_CHARS})"))
        assertTrue(script.contains("document.documentElement.outerHTML"))
        // Custom cap is honored verbatim.
        assertTrue(WebViewActivity.buildHtmlCaptureScript(1024).contains("slice(0,1024)"))
    }

    @Test
    fun `truncateListToBudget keeps fitting head entries and drops the tail`() {
        val values = listOf("a", "bb", "ccc", "dddd")
        // Costs: 18, 20, 22, 24 (len*2+16). Budget 40 fits "a","bb" (38).
        assertEquals(listOf("a", "bb"), WebViewActivity.truncateListToBudget(values, 40))
        // Tiny budget fits nothing; non-positive budgets are empty.
        assertTrue(WebViewActivity.truncateListToBudget(values, 10).isEmpty())
        assertTrue(WebViewActivity.truncateListToBudget(values, 0).isEmpty())
        assertTrue(WebViewActivity.truncateListToBudget(values, -1).isEmpty())
        assertTrue(WebViewActivity.truncateListToBudget(emptyList(), 1024).isEmpty())
        // Generous budget keeps everything in order.
        assertEquals(values, WebViewActivity.truncateListToBudget(values, 1_000_000))
    }

    @Test
    fun `result extras budget covers realistic payloads with headroom`() {
        // 200 max URLs x ~60 chars (~136 bytes each) plus cookies/script
        // results must stay far below the 512 KiB total budget.
        val perUrl = "https://img.example/capture/0123456789abcdef.jpg".length * 2 + 16
        val urlsBytes = WebViewActivity.MAX_CAPTURED_IMAGE_URLS * perUrl
        assertTrue(urlsBytes < WebViewActivity.MAX_RESULT_EXTRAS_BYTES / 2)
    }

    @Test
    fun `result extras budget charges scalars first and drops oversized ones`() {
        val budget = ResultExtrasBudget(totalBytes = 100)
        assertEquals("abc", budget.takeString("abc"))
        assertEquals(100 - ("abc".length * 2 + 16), budget.remaining)
        // null stays null (absent extra, not a drop).
        assertNull(budget.takeString(null))
        // Oversized scalar is dropped and the remainder is untouched.
        val before = budget.remaining
        assertNull(budget.takeString("x".repeat(1000)))
        assertEquals(before, budget.remaining)
        // Booleans/flags account for a few bytes and always fit here.
        assertTrue(budget.charge(8))
    }

    @Test
    fun `result extras budget truncates lists head-first against the remainder`() {
        val budget = ResultExtrasBudget(totalBytes = 100)
        assertTrue(budget.charge(60))
        // 40 bytes remain: "a" costs 18, "bb" costs 20, "ccc" would need 22.
        assertEquals(listOf("a", "bb"), budget.takeList(listOf("a", "bb", "ccc")))
        assertEquals(40 - 18 - 20, budget.remaining)
        assertTrue(budget.takeList(null).isEmpty())
        assertTrue(budget.takeList(emptyList()).isEmpty())
    }

    @Test
    fun `result extras budget never goes negative`() {
        val budget = ResultExtrasBudget(totalBytes = 10)
        assertNull(budget.takeString("way too long for this budget"))
        assertTrue(budget.takeList(listOf("a", "b")).isEmpty())
        assertEquals(10, budget.remaining)
        assertTrue(!budget.charge(11))
        assertTrue(budget.charge(10))
        assertEquals(0, budget.remaining)
    }
}
