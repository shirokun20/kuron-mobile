package id.nhasix.kuron_native.kuron_native

import kotlin.math.abs
import kotlin.math.max

/**
 * Lane B — automatic recovery for stalled native playback.
 *
 * Production evidence (single pinned mirror): smooth start, then ~24–34 s
 * with zero rendered frames while 1 MiB chunks trickle at ~11–36 KB/s and
 * complete out of order, no HTTP error, no mirror switch, decoder input
 * starved. The failure is invisible to the error path — ExoPlayer sits in
 * `STATE_BUFFERING` with a frozen `bufferedPosition` and nothing fires —
 * so this watchdog detects *sustained buffering with no meaningful buffered
 * progress* during intended playback and asks the activity to recover once
 * per episode through the existing source-hop path.
 *
 * Pure JVM logic — no Android framework calls — so every rule below is
 * unit-testable with a fake clock.
 *
 * Episode model: one buffering stretch. A stretch ends (and the episode
 * resets) when playback leaves buffering, when the user pauses or the
 * stream is not intended to play, on a seek jump, or on route change /
 * release. A manual backwards seek during buffering therefore restarts the
 * episode with a fresh grace period instead of stacking a duplicate
 * recovery, and recovery always anchors to the post-seek position the
 * activity passes back in.
 *
 * Bounds: at most [MAX_TOTAL_RECOVERIES] automatic recoveries per session,
 * at least [RECOVERY_COOLDOWN_MS] apart, single-flight via an internal
 * in-flight flag the activity clears by calling [onRecoveryIssued] (route
 * taken) or [cancelPending] (recovery declined). After exhaustion the
 * activity falls back to the manual path (existing Sources dialog).
 */
internal class StalledPlaybackWatchdog(
    private val stallWindowMs: Long = STALL_WINDOW_MS,
    private val minBufferedProgressMs: Long = MIN_BUFFERED_PROGRESS_MS,
    private val graceMs: Long = STARTUP_SEEK_GRACE_MS,
    private val maxTotalRecoveries: Int = MAX_TOTAL_RECOVERIES,
    private val cooldownMs: Long = RECOVERY_COOLDOWN_MS,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    /** Recovery route the activity should take for a confirmed stall. */
    internal enum class StallAction {
        /** Refresh the same entry in place at the current position. */
        REFRESH,

        /** Hop to the next native-playable entry in playlist order. */
        HOP_NEXT,

        /** Leave native playback for the web fallback page. */
        HOP_FALLBACK,

        /** Budget exhausted: manual retry through the Sources dialog. */
        MANUAL,
    }

    companion object {
        /**
         * Sustained-buffering window. Normal rebuffers resolve within the
         * player's 2.5 s post-rebuffer target; 15 s is far above normal yet
         * far below the observed 24–34 s hangs.
         */
        const val STALL_WINDOW_MS = 15_000L

        /**
         * Buffered-progress floor per window. Healthy 1x playback grows the
         * buffer ~15 s per 15 s wall; a ~12–36 KB/s trickle on a
         * several-hundred-kbps stream grows it <2 s. 3 s keeps a
         * slow-but-keeping-up stream safe while catching starvation.
         */
        const val MIN_BUFFERED_PROGRESS_MS = 3_000L

        /**
         * Quiet period after a route start or seek jump. Covers prepare, the
         * `moov` seek, and the first chunk opens (the range transport
         * fetches 1 MiB synchronously plus a ≤2.5 s pre-race).
         */
        const val STARTUP_SEEK_GRACE_MS = 8_000L

        /** Session-wide cap on automatic stall recoveries. */
        const val MAX_TOTAL_RECOVERIES = 3

        /** Minimum gap between two automatic recoveries. */
        const val RECOVERY_COOLDOWN_MS = 10_000L

        /** Activity poll cadence: ~7–8 samples per stall window. */
        const val POLL_INTERVAL_MS = 2_000L

        /** Position jump that counts as a seek and restarts the episode. */
        private const val SEEK_JUMP_MS = 5_000L

        /**
         * Pure routing decision: the same entry gets one in-place refresh,
         * then recovery moves onward so a stuck route is never retried
         * indefinitely. No byte-range splicing across resources — every
         * action swaps the whole media source.
         */
        internal fun resolveStallAction(
            routeRecoveries: Int,
            hasNextNative: Boolean,
            hasWebFallback: Boolean,
        ): StallAction = when {
            routeRecoveries < 1 -> StallAction.REFRESH
            hasNextNative -> StallAction.HOP_NEXT
            hasWebFallback -> StallAction.HOP_FALLBACK
            else -> StallAction.MANUAL
        }
    }

    private var routeStartMs: Long = clockMs()
    private var lastSeekAnchorMs: Long = routeStartMs
    private var episodeStartMs: Long = -1L
    private var episodeBaseBufferedMs: Long = 0L
    private var maxBufferedMs: Long = 0L
    private var lastPositionMs: Long = 0L
    private var recoveryInFlight = false
    private var lastRecoveryMs: Long = -RECOVERY_COOLDOWN_MS - 1L
    private var currentRouteId: String? = null
    private var routeRecoveries: Int = 0
    var totalRecoveries: Int = 0
        private set

    /** True once the session budget is spent; the activity goes manual. */
    val isExhausted: Boolean
        get() = totalRecoveries >= maxTotalRecoveries

    /** Recoveries already issued for [routeId] (0 for any other route). */
    fun recoveriesForRoute(routeId: String?): Int =
        if (routeId == currentRouteId) routeRecoveries else 0

    /**
     * One poll tick. Returns true exactly once per episode, when the
     * activity should recover now. [buffering] is
     * `playbackState == STATE_BUFFERING`, [intended] is `playWhenReady`
     * (false while paused — pause resets the episode), [armed] lets the
     * activity decline while another recovery is already in progress.
     * Live streams never fire: the behind-live-window path owns those.
     */
    fun update(
        buffering: Boolean,
        intended: Boolean,
        positionMs: Long,
        bufferedMs: Long,
        isLive: Boolean,
        armed: Boolean,
    ): Boolean {
        val now = clockMs()
        if (!intended || isLive) {
            clearEpisode()
            lastPositionMs = positionMs
            return false
        }
        if (!buffering) {
            clearEpisode()
            lastPositionMs = positionMs
            return false
        }
        if (episodeStartMs >= 0 &&
            abs(positionMs - lastPositionMs) >= SEEK_JUMP_MS
        ) {
            // Manual seek (including backwards) mid-buffering: the old
            // episode is dead — restart from the post-seek position with a
            // fresh grace so one seek can never queue two recoveries and
            // the seek landing spot becomes the new anchor.
            startEpisode(now, bufferedMs)
            lastSeekAnchorMs = now
            lastPositionMs = positionMs
            return false
        }
        lastPositionMs = positionMs
        if (episodeStartMs < 0) startEpisode(now, bufferedMs)
        maxBufferedMs = max(maxBufferedMs, bufferedMs)
        if (now - routeStartMs < graceMs) return false
        if (now - lastSeekAnchorMs < graceMs) return false
        if (now - episodeStartMs < stallWindowMs) return false
        if (maxBufferedMs - episodeBaseBufferedMs >= minBufferedProgressMs) {
            return false
        }
        if (recoveryInFlight || !armed || isExhausted) return false
        if (now - lastRecoveryMs < cooldownMs) return false
        recoveryInFlight = true
        return true
    }

    /**
     * The activity issued recovery for [routeId]: single-flight released,
     * counters advanced, and a fresh grace covers the rebuffer after the
     * re-prepare. Same-route refresh increments the per-route count so the
     * next stall on that route hops onward instead of refreshing forever.
     */
    fun onRecoveryIssued(routeId: String?) {
        recoveryInFlight = false
        lastRecoveryMs = clockMs()
        totalRecoveries++
        if (currentRouteId == routeId) {
            routeRecoveries++
        } else {
            currentRouteId = routeId
            routeRecoveries = 1
        }
        routeStartMs = clockMs()
        lastSeekAnchorMs = routeStartMs
        clearEpisode()
    }

    /** Recovery was declined (e.g. another recovery overlapped): re-arm. */
    fun cancelPending() {
        recoveryInFlight = false
    }

    /**
     * User-driven route change: per-route counters reset for the new entry,
     * totals kept. Called for manual source switches, not for stall
     * recoveries (those go through [onRecoveryIssued]).
     */
    fun onRouteChanged(routeId: String?) {
        recoveryInFlight = false
        currentRouteId = routeId
        routeRecoveries = 0
        routeStartMs = clockMs()
        lastSeekAnchorMs = routeStartMs
        clearEpisode()
    }

    /** Web fallback / pause-teardown: drop the episode, keep the budget. */
    fun reset() {
        recoveryInFlight = false
        routeStartMs = clockMs()
        lastSeekAnchorMs = routeStartMs
        clearEpisode()
    }

    /** Full teardown: budget and routes cleared. */
    fun release() {
        recoveryInFlight = false
        currentRouteId = null
        routeRecoveries = 0
        totalRecoveries = 0
        routeStartMs = clockMs()
        lastSeekAnchorMs = routeStartMs
        clearEpisode()
    }

    private fun startEpisode(now: Long, bufferedMs: Long) {
        episodeStartMs = now
        episodeBaseBufferedMs = bufferedMs
        maxBufferedMs = bufferedMs
    }

    private fun clearEpisode() {
        episodeStartMs = -1L
        episodeBaseBufferedMs = 0L
        maxBufferedMs = 0L
    }
}
