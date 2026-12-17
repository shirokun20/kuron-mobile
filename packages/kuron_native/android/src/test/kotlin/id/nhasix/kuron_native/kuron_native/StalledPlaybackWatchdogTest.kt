package id.nhasix.kuron_native.kuron_native

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Lane B — deterministic coverage for stall detection and bounded
 * recovery. A fake clock steps the 2 s poll cadence; every threshold and
 * bound is exercised with small windows where the default 15 s / 10 s
 * would make the test tautological.
 */
internal class StalledPlaybackWatchdogTest {

    private var nowMs = 0L
    private fun watchdog(
        stallWindowMs: Long = StalledPlaybackWatchdog.STALL_WINDOW_MS,
        minBufferedProgressMs: Long = StalledPlaybackWatchdog.MIN_BUFFERED_PROGRESS_MS,
        graceMs: Long = StalledPlaybackWatchdog.STARTUP_SEEK_GRACE_MS,
        maxTotalRecoveries: Int = StalledPlaybackWatchdog.MAX_TOTAL_RECOVERIES,
        cooldownMs: Long = StalledPlaybackWatchdog.RECOVERY_COOLDOWN_MS,
    ) = StalledPlaybackWatchdog(
        stallWindowMs = stallWindowMs,
        minBufferedProgressMs = minBufferedProgressMs,
        graceMs = graceMs,
        maxTotalRecoveries = maxTotalRecoveries,
        cooldownMs = cooldownMs,
        clockMs = { nowMs },
    )

    private fun StalledPlaybackWatchdog.poll(
        buffering: Boolean,
        pos: Long,
        buf: Long,
        intended: Boolean = true,
        live: Boolean = false,
        armed: Boolean = true,
    ): Boolean = update(buffering, intended, pos, buf, live, armed)

    /** Steps [ticks] 2 s polls with frozen progress. Returns fire tick or -1. */
    private fun StalledPlaybackWatchdog.pollFrozen(
        ticks: Int,
        pos: Long = 60_000L,
        buf: Long = 30_000L,
    ): Int {
        repeat(ticks) { i ->
            if (poll(buffering = true, pos = pos, buf = buf)) return i
            nowMs += 2_000L
        }
        return -1
    }

    @Test
    fun sustainedBufferingWithFrozenProgressFiresOncePerEpisode() {
        val w = watchdog()
        nowMs = 9_000L
        // 15 s window from the first buffering poll: fires on the 9th 2 s poll.
        assertEquals(8, w.pollFrozen(10))
        // Single-flight: the same episode never fires twice.
        assertFalse(w.poll(buffering = true, pos = 60_000L, buf = 30_000L))
    }

    @Test
    fun trickleBelowFloorStillFires() {
        val w = watchdog()
        nowMs = 9_000L
        var buf = 30_000L
        var fired = false
        repeat(12) {
            if (w.poll(buffering = true, pos = 60_000L, buf = buf)) fired = true
            // 200 ms of buffer per 2 s wall: starving at 1x, above zero.
            buf += 200L
            nowMs += 2_000L
        }
        assertTrue(fired, "trickle growth must not reset the episode")
    }

    @Test
    fun healthyBufferedGrowthNeverFires() {
        val w = watchdog()
        nowMs = 9_000L
        var buf = 30_000L
        repeat(20) {
            assertFalse(w.poll(buffering = true, pos = 60_000L, buf = buf))
            // 1x playback: buffer keeps pace with the wall clock.
            buf += 2_000L
            nowMs += 2_000L
        }
    }

    @Test
    fun shortRebufferResolvesWithoutFiring() {
        val w = watchdog()
        nowMs = 9_000L
        repeat(3) {
            assertFalse(w.poll(buffering = true, pos = 60_000L, buf = 30_000L))
            nowMs += 2_000L
        }
        // Back to ready before the window: episode dropped, never fires.
        repeat(10) {
            assertFalse(w.poll(buffering = false, pos = 62_000L, buf = 60_000L))
            nowMs += 2_000L
        }
    }

    @Test
    fun startupGraceSuppressesEarlyBuffering() {
        // Small window so the 8 s grace is the binding constraint.
        val w = watchdog(stallWindowMs = 2_000L, graceMs = 8_000L)
        repeat(4) {
            assertFalse(w.poll(buffering = true, pos = 1_000L, buf = 0L))
            nowMs += 2_000L
        }
        // Window (2 s) long elapsed, grace (8 s) just reached.
        assertTrue(w.poll(buffering = true, pos = 1_000L, buf = 0L))
    }

    @Test
    fun backwardsSeekDuringBufferingRestartsEpisode() {
        val w = watchdog()
        nowMs = 9_000L
        // 11 s of frozen buffering, then a back-5 s seek.
        repeat(5) {
            assertFalse(w.poll(buffering = true, pos = 120_000L, buf = 60_000L))
            nowMs += 2_000L
        }
        // The seek itself never fires, even mid-episode.
        assertFalse(w.poll(buffering = true, pos = 115_000L, buf = 60_000L))
        // The old episode is dead: a fresh 15 s window runs from the seek.
        val firedAt = w.pollFrozen(10, pos = 115_000L, buf = 60_000L)
        assertEquals(8, firedAt)
    }

    @Test
    fun pauseResetsEpisodeWithoutFiring() {
        val w = watchdog()
        nowMs = 9_000L
        repeat(5) {
            assertFalse(w.poll(buffering = true, pos = 60_000L, buf = 30_000L))
            nowMs += 2_000L
        }
        // Pause (not intended): episode dropped, no recovery.
        assertFalse(
            w.poll(buffering = true, pos = 60_000L, buf = 30_000L, intended = false),
        )
        // Resume: a fresh window, not the remainder of the old one.
        assertEquals(8, w.pollFrozen(10))
    }

    @Test
    fun liveStreamsNeverFire() {
        val w = watchdog()
        nowMs = 9_000L
        repeat(12) {
            assertFalse(
                w.poll(buffering = true, pos = 60_000L, buf = 30_000L, live = true),
            )
            nowMs += 2_000L
        }
    }

    @Test
    fun cooldownSeparatesAutomaticRecoveries() {
        val w = watchdog(stallWindowMs = 2_000L, cooldownMs = 10_000L)
        nowMs = 9_000L
        assertEquals(1, w.pollFrozen(4))
        w.onRecoveryIssued("route-a")
        // Window re-elapses at +2 s but the 10 s cooldown holds.
        nowMs += 2_000L
        assertFalse(w.poll(buffering = true, pos = 60_000L, buf = 30_000L))
        nowMs += 8_000L
        assertTrue(w.poll(buffering = true, pos = 60_000L, buf = 30_000L))
    }

    @Test
    fun exhaustionStopsAutomaticRecovery() {
        val w = watchdog(
            stallWindowMs = 2_000L,
            cooldownMs = 0L,
            graceMs = 0L,
            maxTotalRecoveries = 2,
        )
        nowMs = 1_000L
        repeat(2) {
            assertTrue(w.pollFrozen(4) >= 0)
            w.onRecoveryIssued("route-a")
            nowMs += 3_000L
        }
        assertTrue(w.isExhausted)
        // The same stall now declines: the activity goes manual instead.
        assertFalse(w.poll(buffering = true, pos = 60_000L, buf = 30_000L))
    }

    @Test
    fun recoveryRoutingRefreshesOnceThenMovesOn() {
        assertEquals(
            StalledPlaybackWatchdog.StallAction.REFRESH,
            StalledPlaybackWatchdog.resolveStallAction(
                routeRecoveries = 0,
                hasNextNative = true,
                hasWebFallback = true,
            ),
        )
        assertEquals(
            StalledPlaybackWatchdog.StallAction.HOP_NEXT,
            StalledPlaybackWatchdog.resolveStallAction(
                routeRecoveries = 1,
                hasNextNative = true,
                hasWebFallback = true,
            ),
        )
        assertEquals(
            StalledPlaybackWatchdog.StallAction.HOP_FALLBACK,
            StalledPlaybackWatchdog.resolveStallAction(
                routeRecoveries = 2,
                hasNextNative = false,
                hasWebFallback = true,
            ),
        )
        // No eligible route left: manual retry instead of looping mirrors.
        assertEquals(
            StalledPlaybackWatchdog.StallAction.MANUAL,
            StalledPlaybackWatchdog.resolveStallAction(
                routeRecoveries = 3,
                hasNextNative = false,
                hasWebFallback = false,
            ),
        )
    }

    @Test
    fun perRouteAccountingResetsOnUserRouteChange() {
        val w = watchdog(stallWindowMs = 2_000L, cooldownMs = 0L, graceMs = 0L)
        nowMs = 1_000L
        assertTrue(w.pollFrozen(4) >= 0)
        assertEquals(0, w.recoveriesForRoute("route-a"))
        w.onRecoveryIssued("route-a")
        assertEquals(1, w.recoveriesForRoute("route-a"))
        assertEquals(0, w.recoveriesForRoute("route-b"))
        // Manual switch: new route starts clean, totals kept.
        w.onRouteChanged("route-b")
        assertEquals(0, w.recoveriesForRoute("route-b"))
        assertEquals(1, w.totalRecoveries)
    }

    @Test
    fun releaseClearsBudgetAndRoutes() {
        val w = watchdog(
            stallWindowMs = 2_000L,
            cooldownMs = 0L,
            graceMs = 0L,
            maxTotalRecoveries = 1,
        )
        nowMs = 1_000L
        assertTrue(w.pollFrozen(4) >= 0)
        w.onRecoveryIssued("route-a")
        assertTrue(w.isExhausted)
        w.release()
        assertFalse(w.isExhausted)
        assertEquals(0, w.totalRecoveries)
        assertEquals(0, w.recoveriesForRoute("route-a"))
    }
}
