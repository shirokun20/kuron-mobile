package id.nhasix.kuron_native.kuron_native

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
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
}
