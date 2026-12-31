package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Sniff settle coalescing: one outstanding delayed runnable at all times,
 * subtitle arrivals may extend (never shorten, never past deadline), and
 * close() is terminal. The fake queue applies decisions exactly like
 * ProxyWebViewHandler (remove previous iff replaceOutstanding).
 */
internal class SniffSettleSchedulingTest {

    private class FakeQueue {
        val delays = mutableListOf<Long>()
        var outstanding = 0
            private set
        var posts = 0
            private set

        fun apply(d: ProxyWebViewHandler.SettleDecision?) {
            if (d == null) return
            if (d.replaceOutstanding && outstanding > 0) outstanding--
            outstanding++
            posts++
            delays += d.delayMs
        }
    }

    private fun schedulerAt(
        startMs: Long,
        deadlineMs: Long,
        clock: () -> Long,
    ): ProxyWebViewHandler.SniffSettleScheduler {
        val s = ProxyWebViewHandler.SniffSettleScheduler(clock)
        s.deadlineMs = startMs + deadlineMs
        return s
    }

    @Test
    fun `subtitle before media schedules nothing`() {
        var now = 0L
        val q = FakeQueue()
        val s = schedulerAt(0L, 30_000L) { now }
        q.apply(s.onSubtitle(isNewTrack = true))
        assertEquals(0, q.outstanding)
        assertNull(s.onSubtitle(isNewTrack = false))
        now = 100L
        q.apply(s.onSubtitle(isNewTrack = true))
        assertEquals(0, q.outstanding)
    }

    @Test
    fun `media schedules once, repeats do not extend, HLS escalation extends once`() {
        var now = 0L
        val q = FakeQueue()
        val s = schedulerAt(0L, 30_000L) { now }

        val first = s.onMedia(isHls = false, settleDelayMs = 1500L)
        assertNotNull(first)
        assertEquals(1500L, first!!.delayMs)
        q.apply(first)
        assertEquals(1, q.outstanding)

        now += 100L
        assertNull(s.onMedia(isHls = false, settleDelayMs = 1500L))
        q.apply(s.onMedia(isHls = false, settleDelayMs = 1500L))
        assertEquals(1, q.outstanding)

        // Progressive -> HLS escalation: due extends to now+2500.
        val esc = s.onMedia(isHls = true, settleDelayMs = 2500L)
        assertNotNull(esc)
        assertTrue(esc!!.replaceOutstanding)
        assertEquals(2500L, esc.delayMs)
        q.apply(esc)
        assertEquals(1, q.outstanding)

        // HLS latch: repeat HLS arrivals never extend again.
        now += 500L
        assertNull(s.onMedia(isHls = true, settleDelayMs = 2500L))
        assertNull(s.onSubtitle(isNewTrack = false))
        assertEquals(1, q.outstanding)
    }

    @Test
    fun `subtitle arrival extends due but never shortens`() {
        var now = 0L
        val q = FakeQueue()
        val s = schedulerAt(0L, 30_000L) { now }
        q.apply(s.onMedia(isHls = true, settleDelayMs = 2500L))

        // Early subtitle: now+800 < due(2500) -> no change needed.
        now += 100L
        assertNull(s.onSubtitle(isNewTrack = true))
        assertEquals(1, q.outstanding)

        // Late subtitle near due: extends to now+800.
        now = 2000L
        val ext = s.onSubtitle(isNewTrack = true)
        assertNotNull(ext)
        assertEquals(800L, ext!!.delayMs)
        q.apply(ext)
        assertEquals(1, q.outstanding)
    }

    @Test
    fun `extension capped at deadline and post-deadline settles immediately`() {
        var now = 0L
        val q = FakeQueue()
        val s = schedulerAt(0L, 3000L) { now }
        q.apply(s.onMedia(isHls = false, settleDelayMs = 1500L))

        now = 2600L
        val capped = s.onSubtitle(isNewTrack = true)
        assertNotNull(capped)
        assertEquals(400L, capped!!.delayMs) // deadline 3000 - now 2600

        now = 3100L // past deadline
        val immediate = s.onMedia(isHls = true, settleDelayMs = 2500L)
        assertNotNull(immediate)
        assertEquals(0L, immediate!!.delayMs)
    }

    @Test
    fun `subtitle burst coalesces to one outstanding runnable`() {
        var now = 0L
        val q = FakeQueue()
        val s = schedulerAt(0L, 30_000L) { now }
        q.apply(s.onMedia(isHls = false, settleDelayMs = 1500L))
        now = 1000L
        repeat(100) { q.apply(s.onSubtitle(isNewTrack = true)) }
        assertEquals(1, q.outstanding)
        // First late subtitle replaces; the rest see due already extended.
        assertEquals(2, q.posts)
    }

    @Test
    fun `post-deadline immediate decision fires only once`() {
        var now = 0L
        val q = FakeQueue()
        val s = schedulerAt(0L, 3000L) { now }
        q.apply(s.onMedia(isHls = false, settleDelayMs = 1500L))
        now = 3100L
        val first = s.onMedia(isHls = true, settleDelayMs = 2500L)
        assertNotNull(first)
        assertEquals(0L, first!!.delayMs)
        // Repeats at the same capped due time must not repost.
        assertNull(s.onMedia(isHls = true, settleDelayMs = 2500L))
        assertNull(s.onSubtitle(isNewTrack = true))
        assertNull(s.onSubtitle(isNewTrack = true))
    }

    @Test
    fun `extension clamped at deadline does not repost`() {
        var now = 0L
        val q = FakeQueue()
        val s = schedulerAt(0L, 3000L) { now }
        q.apply(s.onMedia(isHls = false, settleDelayMs = 1500L))
        now = 2600L
        val capped = s.onSubtitle(isNewTrack = true)
        assertNotNull(capped)
        assertEquals(400L, capped!!.delayMs)
        q.apply(capped)
        // Same capped due time: repeats are no-ops, queue keeps 1 runnable.
        assertNull(s.onSubtitle(isNewTrack = true))
        assertNull(s.onSubtitle(isNewTrack = true))
        assertEquals(1, q.outstanding)
        assertEquals(2, q.posts)
    }

    @Test
    fun `subtitle admission retains at most sixteen unique tracks`() {
        val collected = LinkedHashSet<String>()
        var admitted = 0
        repeat(100) { i ->
            if (ProxyWebViewHandler.tryAdmitSubtitle(collected, "https://cdn.example/s$i.vtt")) {
                admitted++
            }
        }
        // Duplicates never re-admit.
        if (ProxyWebViewHandler.tryAdmitSubtitle(collected, "https://cdn.example/s0.vtt")) {
            admitted++
        }
        assertEquals(16, collected.size)
        assertEquals(16, admitted)
    }

    @Test
    fun `close is terminal`() {
        var now = 0L
        val s = schedulerAt(0L, 30_000L) { now }
        s.onMedia(isHls = false, settleDelayMs = 1500L)
        s.close()
        assertNull(s.onMedia(isHls = true, settleDelayMs = 2500L))
        assertNull(s.onSubtitle(isNewTrack = true))
        now += 10_000L
        assertNull(s.onSubtitle(isNewTrack = true))
    }
}
