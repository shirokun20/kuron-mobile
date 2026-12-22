package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Bounded repeating sniff trigger: repeats every interval strictly until
 * the sniff deadline, stops permanently on stop()/deadline, and a
 * redirect `onPageFinished` while the loop is live triggers once on the
 * new page WITHOUT spawning a second overlapping loop.
 */
internal class SniffTriggerLoopTest {

    /** Deterministic Handler stand-in: scheduled runnables fire only when
     *  the fake clock is advanced past their fire time. */
    private class FakeScheduler {
        var nowMs = 0L
        val queue = mutableListOf<Pair<Runnable, Long>>()
        val removed = mutableListOf<Runnable>()

        fun postDelayed(runnable: Runnable, delayMs: Long) {
            queue.add(runnable to nowMs + delayMs)
        }

        fun removeCallbacks(runnable: Runnable) {
            removed.add(runnable)
            queue.removeAll { it.first === runnable }
        }

        fun advanceBy(deltaMs: Long) {
            val target = nowMs + deltaMs
            while (true) {
                val next = queue
                    .filter { it.second <= target }
                    .minByOrNull { it.second }
                    ?: break
                queue.remove(next)
                nowMs = next.second
                next.first.run()
            }
            nowMs = target
        }

        fun pendingRunnable(): Runnable? = queue.singleOrNull()?.first
    }

    private fun loop(scheduler: FakeScheduler) =
        ProxyWebViewHandler.RepeatingSniffTrigger(
            intervalMs = 1200L,
            clockMs = { scheduler.nowMs },
            postDelayed = scheduler::postDelayed,
            removeCallbacks = scheduler::removeCallbacks,
        )

    @Test
    fun `repeats every interval strictly until the 30s deadline then stops`() {
        val scheduler = FakeScheduler()
        val trigger = loop(scheduler)
        var count = 0

        trigger.start(deadlineMs = 30_000L) { count++ }
        assertTrue(trigger.isActive)

        scheduler.advanceBy(30_000L)
        // Fires at 0, 1200, ..., 28800 = 25 times; the 30000 slot is the
        // deadline itself and must not trigger.
        assertEquals(25, count)
        assertFalse(trigger.isActive)
        assertTrue(scheduler.queue.isEmpty(), "no leaked pending callbacks")

        scheduler.advanceBy(120_000L)
        assertEquals(25, count, "nothing fires after the deadline")
    }

    @Test
    fun `stop cancels the pending callback and stale runnables stay inert`() {
        val scheduler = FakeScheduler()
        val trigger = loop(scheduler)
        var count = 0

        trigger.start(deadlineMs = 30_000L) { count++ }
        scheduler.advanceBy(1200L)
        assertEquals(2, count)

        val stale = scheduler.pendingRunnable()!!
        trigger.stop()

        assertFalse(trigger.isActive)
        assertTrue(scheduler.removed.contains(stale), "pending callback removed from handler")
        assertTrue(scheduler.queue.isEmpty())

        // A runnable that escaped removal (already dequeued by the handler)
        // must be a no-op after stop.
        stale.run()
        scheduler.advanceBy(10_000L)
        assertEquals(2, count)
    }

    @Test
    fun `redirect finish while active triggers once and keeps a single loop`() {
        val scheduler = FakeScheduler()
        val trigger = loop(scheduler)
        var count = 0
        val action: () -> Unit = { count++ }

        trigger.onPageFinished(deadlineMs = 30_000L, action)
        scheduler.advanceBy(0L)
        assertEquals(1, count)

        // Intermediate redirect (/video-ID/ -> /video-ID/slug/): the new
        // page finishes while the loop is live.
        trigger.onPageFinished(deadlineMs = 30_000L, action)
        assertEquals(2, count, "redirect page triggers immediately")
        assertEquals(1, scheduler.queue.size, "no duplicate overlapping loop")

        scheduler.advanceBy(1200L)
        assertEquals(3, count, "exactly one scheduled repeat fired")
        assertEquals(1, scheduler.queue.size)
    }

    @Test
    fun `start at or past the deadline is a no-op`() {
        val scheduler = FakeScheduler()
        val trigger = loop(scheduler)
        var count = 0

        trigger.start(deadlineMs = 0L) { count++ }
        trigger.onPageFinished(deadlineMs = 0L) { count++ }

        assertFalse(trigger.isActive)
        scheduler.advanceBy(10_000L)
        assertEquals(0, count)
    }

    @Test
    fun `non-positive interval is floored so it cannot busy-spin`() {
        val scheduler = FakeScheduler()
        val trigger = ProxyWebViewHandler.RepeatingSniffTrigger(
            intervalMs = 0L,
            clockMs = { scheduler.nowMs },
            postDelayed = scheduler::postDelayed,
            removeCallbacks = scheduler::removeCallbacks,
        )
        var count = 0

        trigger.start(deadlineMs = 1000L) { count++ }
        scheduler.advanceBy(1000L)

        // Floored to 100ms: fires at 0,100,...,900 = 10 times (not ~1000).
        assertEquals(10, count)
        assertFalse(trigger.isActive)
    }

    @Test
    fun `action stopping the loop from inside does not reschedule`() {
        val scheduler = FakeScheduler()
        val trigger = loop(scheduler)
        var count = 0

        trigger.start(deadlineMs = 30_000L) {
            count++
            trigger.stop()
        }
        scheduler.advanceBy(10_000L)

        assertEquals(1, count)
        assertFalse(trigger.isActive)
        assertTrue(scheduler.queue.isEmpty())
    }

    @Test
    fun `restart after stop runs only the new action`() {
        val scheduler = FakeScheduler()
        val trigger = loop(scheduler)
        var first = 0
        var second = 0

        trigger.start(deadlineMs = 30_000L) { first++ }
        scheduler.advanceBy(0L)
        assertEquals(1, first)

        trigger.stop()
        trigger.start(deadlineMs = scheduler.nowMs + 30_000L) { second++ }
        scheduler.advanceBy(2400L)

        assertEquals(1, first, "old action never fires after restart")
        assertEquals(3, second)
    }
}
