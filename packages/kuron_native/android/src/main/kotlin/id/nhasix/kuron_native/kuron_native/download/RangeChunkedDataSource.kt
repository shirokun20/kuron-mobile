package id.nhasix.kuron_native.kuron_native.download

import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import okhttp3.Call
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.ResponseBody
import java.io.IOException
import java.io.InterruptedIOException
import java.net.SocketTimeoutException
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Semaphore
import kotlin.math.min

/**
 * Item 237 — a throwable carrying a typed HTTP status for the
 * sanitized native diagnostics walk. The status is data only; it
 * never changes which catch branch handles the failure.
 */
internal interface TypedHttpStatusCause {
    val httpStatusCode: Int?
}

/**
 * Bounded parallel range transport for progressive MP4 over [client].
 *
 * Reads the stream in fixed [CHUNK_SIZE] slices with at most
 * [MAX_CONCURRENT_FETCH] in-flight HTTP Range workers and a sliding window of
 * at most [MAX_WINDOW_CHUNKS] buffered chunks, so memory stays bounded
 * (~5 MiB) no matter how large the file is.
 *
 * Alignment: every stored chunk covers exactly
 * `[index * CHUNK_SIZE, min((index + 1) * CHUNK_SIZE - 1, totalLength - 1)]`.
 * `open()` directly fetches the aligned chunk containing the requested
 * position and learns the total from its `Content-Range` — no 1-byte probe —
 * so `read()` indexing via `(readPosition % CHUNK_SIZE)` always matches the
 * stored buffer, including non-aligned seeks such as the `moov` atom read
 * near EOF.
 *
 * - Falls back to a plain [OkHttpDataSource] when the server answers without
 *   `206 Partial Content`, reports no usable total, or ignores the requested
 *   range (misaligned `Content-Range`). HLS/DASH never reach here — the
 *   activity routes only `progressive` entries to this factory.
 * - Demand and prefetch fetches for the same chunk are coalesced through
 *   [inFlight]: a demand `read()` awaits an already-running prefetch instead
 *   of firing a duplicate Range GET.
 * - `moov`-atom seeks near EOF only fetch the chunks they touch: the prefetch
 *   window extends forward from the read position and is clamped to the total
 *   length, never prefetched from EOF backwards.
 * - Iwara (`*.iwara.tv`) URIs fail over across [IWARA_FALLBACK_HOSTS] when a
 *   chunk fetch fails at the network/timeout/5xx level or measures slow;
 *   protocol refusals (200/4xx, misaligned ranges) never switch hosts. Only
 *   the attempt running on the active host advances the override, so
 * concurrent chunks cannot double-advance and skip a node; each fallback
 * host is tried at most once per session, so there is no retry loop. The
 * streaming fallback reuses the latest override, never the dead origin. The
 * override and tried-host set live session-wide on the factory (see
 * [IwaraFailoverSession]), so seeks and fragment re-opens keep the fast node.
 * - A new [open] with a position outside the current window (seek gap)
 *   cancels pending prefetch jobs and resets the window.
 * - [close] is idempotent, calls `transferEnded()` only when a transfer was
 *   started, and cancels every prefetch job and every in-flight OkHttp [Call].
 */
/**
 * Iwara CDN failover state shared by every [RangeChunkedDataSource] a
 * [RangeChunkedDataSourceFactory] hands out for one playback session.
 *
 * ExoPlayer (via `CacheDataSource`) creates a fresh data source per `open()`
 * — `moov`-atom seeks and fragment re-opens included — so per-instance state
 * would reset [hostOverride] back to the slow origin (`asta`/`acheron`/
 * `firefly`) on every seek. Hoisting it here keeps the selected fast node
 * (`mikoto`/`hime`) for the whole session; the factory dies with the source
 * switch, so no stale override can leak into the next video.
 *
 * All compound decisions are atomic under [lock]; callers must never hold a
 * data-source lock while calling in — the data source always takes its own
 * lock first, then this one, so the order is fixed and deadlock-free.
 */
internal class IwaraFailoverSession(
    private val fallbacks: List<String> =
        RangeChunkedDataSource.IWARA_FALLBACK_HOSTS,
) {
    private val lock = Any()
    private var baseHost: String? = null
    private var hostOverride: String? = null
    private val triedHosts = mutableSetOf<String>()
    private var relayDirect: String? = null
    private var relayFailures = 0

    fun override(): String? = synchronized(lock) { hostOverride }

    /** Direct Iwara URL after a one-shot relay→direct fallback, if any. */
    fun directOverride(): String? = synchronized(lock) { relayDirect }

    /**
     * Seeds the session origin (first open wins; the factory lives for one
     * source, so the base never changes) and marks it tried.
     */
    fun setBaseHost(host: String) {
        synchronized(lock) {
            if (baseHost == null) baseHost = host
            triedHosts.add(host)
        }
    }

    /**
     * Pins the multi-CDN pre-race winner for the whole session so `moov`
     * seeks and fragment re-opens keep the fast node.
     */
    fun pinOverride(host: String) {
        synchronized(lock) {
            // A stall-excluded mirror is never re-pinned: a stale in-flight
            // failure racing the exclusion must not resurrect the slow
            // route for the next window.
            if (excludedHosts.contains(host.lowercase())) return
            triedHosts.add(host)
            hostOverride = host
        }
    }

    /**
     * Per-playback-session stall exclusion set. Hosts land here only via
     * [abandonSlowRoute] — a stall watchdog recovery that attributed the
     * stall to the active mirror — never for pause/seek alone or transient
     * slowness while playable progress continues. Bounded
     * ([RangeChunkedDataSource.MAX_EXCLUDED_HOSTS], oldest evicted); in-memory only, carried
     * across in-session recovery reloads and seeks via factory seeding,
     * reset on every genuinely new session. Excluded hosts are skipped in
     * candidate selection ([untriedFallbacks], pre-race, [tryAdvance]) and
     * pinning ([pinOverride], [pinDirect]), but the explicit dataSpec URL
     * always stays eligible as a last resort so an all-excluded session
     * degrades instead of refusing to play.
     */
    private val excludedHosts = LinkedHashSet<String>()

    /** True when [host] was stall-excluded this session. */
    fun isExcluded(host: String): Boolean =
        synchronized(lock) { excludedHosts.contains(host.lowercase()) }

    /** Snapshot for seeding a recovery factory. Bounded, oldest-first. */
    fun excludedSnapshot(): Set<String> = synchronized(lock) {
        LinkedHashSet(excludedHosts)
    }

    /** Pre-seeds exclusions carried across an in-session recovery reload. */
    fun seedExcluded(hosts: Set<String>) {
        synchronized(lock) {
            for (h in hosts) {
                val host = h.trim().lowercase()
                if (host.isEmpty()) continue
                excludedHosts.add(host)
                while (excludedHosts.size > RangeChunkedDataSource.MAX_EXCLUDED_HOSTS) {
                    val oldest = excludedHosts.iterator()
                    if (!oldest.hasNext()) break
                    oldest.next()
                    oldest.remove()
                }
            }
        }
    }

    /**
     * Records [host] as stall-excluded. Idempotent; bounded like the seed.
     * Returns true when newly added.
     */
    fun excludeHost(host: String): Boolean {
        val h = host.trim().lowercase()
        if (h.isEmpty()) return false
        synchronized(lock) {
            val added = excludedHosts.add(h)
            while (excludedHosts.size > RangeChunkedDataSource.MAX_EXCLUDED_HOSTS) {
                val oldest = excludedHosts.iterator()
                if (!oldest.hasNext()) break
                oldest.next()
                oldest.remove()
            }
            return added
        }
    }

    /**
     * Immediate stall failover bookkeeping: unpins the active route
     * (override, else the session base) and records it in the exclusion
     * set, so the next open re-resolves candidates without waiting for the
     * blocked chunk — and a stale in-flight failure can never re-pin it.
     * Returns the abandoned host, or null when no route was active.
     * Does NOT touch the relay→direct escape or failure counters: those
     * stay governed by their own bounds.
     */
    fun abandonSlowRoute(): String? = synchronized(lock) {
        val active = (hostOverride ?: baseHost)?.lowercase() ?: return null
        hostOverride = null
        excludeHost(active)
        return active
    }

    /** Marks a probed host tried so later failover skips measured-slow/refused nodes. */
    fun addTried(host: String) {
        synchronized(lock) { triedHosts.add(host) }
    }

    /**
     * Bounded relay→direct fallback: the first transient relay failure
     * (`429`/`5xx`/timeout/slow-drip on a `?url=` relay URL) only retries
     * the relay URL (returns false — no switch yet); the second consecutive
     * failure switches the session to the direct `*.iwara.tv/view` URL,
     * where normal CDN failover applies. Later calls return false — a single
     * fallback per session, no relay/direct ping-pong. A healthy (fast)
     * chunk completion resets the counter via [noteRelaySuccess].
     *
     * The session origin moves to the unwrapped direct host too: without
     * this, `baseHost` stays the relay host and the next failure loops on
     * the first direct node instead of advancing through `cdnFallbackHosts`
     * (`mikoto` → `hime` → …).
     */
    fun tryRelayFallback(innerDirectUrl: String): Boolean = synchronized(lock) {
        if (relayDirect != null) return false
        relayFailures++
        if (relayFailures < 2) return false
        setDirectLocked(innerDirectUrl)
        true
    }

    /**
     * Pins the direct URL won by the streaming fallback (which never went
     * through [tryRelayFallback]). Idempotent; resets the failure counter
     * and clears any previously failed CDN override, so subsequent requests
     * route to the winner instead of a dead node.
     */
    fun pinDirect(innerDirectUrl: String) {
        synchronized(lock) {
            // Never pin a stall-excluded mirror as the direct escape:
            // routing would fall straight back to the abandoned node.
            val directHost = runCatching {
                innerDirectUrl.toHttpUrl().host.lowercase()
            }.getOrNull()
            if (directHost != null && excludedHosts.contains(directHost)) return
            setDirectLocked(innerDirectUrl)
            hostOverride = null
            relayFailures = 0
        }
    }

    /**
     * Forces the relay→direct switch regardless of the shared failure
     * counter — used when a single fetch already spent its own bounded relay
     * retry while concurrent healthy chunks kept resetting the counter.
     * Returns false only when a direct URL is already pinned (the fetch loop
     * then retries on it via [directOverride]).
     */
    fun forceRelayFallback(innerDirectUrl: String): Boolean = synchronized(lock) {
        if (relayDirect != null) return true
        setDirectLocked(innerDirectUrl)
        true
    }

    private fun setDirectLocked(innerDirectUrl: String) {
        relayDirect = innerDirectUrl
        val directHost = runCatching {
            innerDirectUrl.toHttpUrl().host.lowercase()
        }.getOrNull()
        if (directHost != null) {
            baseHost = directHost
            triedHosts.add(directHost)
        }
    }

    /**
     * CDN fallback nodes not tried yet — bounds the streaming fallback.
     * Stall-excluded mirrors are skipped: they were already measured slow
     * this session.
     */
    fun untriedFallbacks(): List<String> = synchronized(lock) {
        fallbacks.filter { it !in triedHosts && it.lowercase() !in excludedHosts }
    }

    /** Resets the consecutive-relay-failure counter after a healthy chunk. */
    fun noteRelaySuccess() {
        synchronized(lock) { relayFailures = 0 }
    }

    fun hasUntriedFallback(): Boolean = synchronized(lock) {
        fallbacks.any { it !in triedHosts && it.lowercase() !in excludedHosts }
    }

    /** Failover node count — bounds the fetch retry loop. */
    fun fallbackCount(): Int = synchronized(lock) { fallbacks.size }

    /**
     * Records a failure on [attemptedHost] and, when it ran on the active
     * host, advances to the next untried fallback node — atomically under
     * [lock]. The active host is resolved inside the lock (override, else
     * the session base), so two instances racing on the same origin cannot
     * snapshot a stale override and double-advance past `mikoto.iwara.tv`:
     * the loser sees the already-selected override and retries it without
     * consuming a node. Returns null to give up.
     */
    fun tryAdvance(attemptedHost: String): String? =
        synchronized(lock) {
            triedHosts.add(attemptedHost)
            val active = hostOverride ?: baseHost ?: return null
            val next = RangeChunkedDataSource.nextFailoverHost(
                attemptedHost,
                active,
                // Excluded mirrors are ineligible even when untried: a stale
                // in-flight failure must advance past them, never onto them.
                triedHosts + excludedHosts,
                fallbacks,
            ) ?: return null
            if (next != active) {
                triedHosts.add(next)
                hostOverride = next
            }
            return next
        }
}

/**
 * Shared-cache identity: one video+resolution stream, one aligned slice.
 * Keyed by stream — never by bare chunk index — so switching resolution
 * (`540 → 360 → Source`) or video on the same factory cannot serve the
 * previous URL's bytes.
 */
internal data class ChunkKey(val streamKey: String, val chunkIndex: Long)

/**
 * Derives the shared-cache identity for [url]. Iwara `/view` streams keep
 * path + query but drop the CDN host, so `asta → mikoto → hime` failover
 * still shares chunks for the same video; the resolution stays distinct via
 * the `filename=<id>_<height>.mp4` query. Anything else keys on the full
 * URL (host included), so distinct videos never collide.
 */
internal fun streamKeyOf(url: String): String {
    // A relayed URL carries the direct Iwara URL in `?url=`: key on the inner
    // URL so relay→direct fallback keeps sharing the same cached chunks.
    val effective = RangeChunkedDataSource.relayDirectUrl(url) ?: url
    val host = RangeChunkedDataSource.hostOf(effective)
    if (host != null && RangeChunkedDataSource.isIwaraHost(host)) {
        runCatching {
            val http = effective.toHttpUrl()
            val query = http.encodedQuery
            return "iwara:${http.encodedPath}" +
                (if (query.isNullOrEmpty()) "" else "?$query")
        }
    }
    return url
}

@UnstableApi
internal open class RangeChunkedDataSource(
    private val client: OkHttpClient,
    private val defaultRequestProperties: Map<String, String> = emptyMap(),
    private val failoverSession: IwaraFailoverSession = IwaraFailoverSession(),
    private val sharedChunks: MutableMap<ChunkKey, ByteArray>? = null,
    private val sharedOwner: RangeChunkedDataSourceFactory? = null,
) : BaseDataSource(true) {

    companion object {
        /** Fixed slice size: 1 MiB. */
        const val CHUNK_SIZE: Long = 1024L * 1024L

        /** Max chunks buffered — bounds memory to ~5 MiB. */
        private const val MAX_WINDOW_CHUNKS = 5

        /**
         * Cap for the per-session stall exclusion set: session fallback
         * lists hold a handful of hosts (origin + 2–3 CDN nodes), so 8
         * never truncates a live session but keeps the set bounded.
         */
        internal const val MAX_EXCLUDED_HOSTS = 8

        /**
         * Max concurrent Range workers (demand + prefetch share this).
         * Kept at 2 so prefetch never splits HTTP/2 bandwidth 3 ways or
         * starves a demand fetch.
         */
        private const val MAX_CONCURRENT_FETCH = 2

        /** Chunks prefetched ahead of the read position. */
        private const val PREFETCH_AHEAD_CHUNKS = 2


        /**
         * Fast Iwara CDN nodes, tried in order when the origin host stalls.
         * Hosts are lowercase; keep them that way ([triedHosts] compares
         * lowercased host strings).
         */
        internal val IWARA_FALLBACK_HOSTS = listOf("mikoto.iwara.tv", "hime.iwara.tv")

        /**
         * Slow-node thresholds, scaled by resolution (Item 120): `<= 540p`
         * tolerates a `250_000L` floor, while `>= 720p` / `Source` (and
         * unknown heights) need `750_000L` — a 1080p stream starves where a
         * 540p one still plays.
         */
        private const val SLOW_BYTES_PER_SEC_LOW = 250_000L
        private const val SLOW_BYTES_PER_SEC_HIGH = 750_000L

        /** Resolution-scaled slow threshold for [qualityHeight]. */
        internal fun slowThresholdFor(qualityHeight: Int?): Long =
            if (qualityHeight != null && qualityHeight <= 540) {
                SLOW_BYTES_PER_SEC_LOW
            } else {
                SLOW_BYTES_PER_SEC_HIGH
            }

        private const val SLOW_MIN_MS = 1_500L

        /**
         * Multi-CDN pre-race probe size: `Range: bytes=0-262143` (256 KiB).
         * Short enough to stay cheap on every open, long enough to separate
         * a fast node from a throttled one.
         */
        internal const val PRE_RACE_BYTES: Long = 256L * 1024L

        /** Total budget for the whole pre-race across all candidate hosts. */
        private const val PRE_RACE_BUDGET_MS = 2_500L

        /** Candidate hosts raced per open: origin + top fallbacks. */
        private const val PRE_RACE_MAX_HOSTS = 3

    /**
     * Mid-chunk slow-drip abort: [readCapped] throws [SlowHostException]
     * once a chunk body reads below the resolution-scaled [slowThreshold]
     * for at least this long, failing over ~2s in instead of riding a 1 MiB
     * drip or waiting out the read timeout.
     */
    private const val SLOW_ABORT_MIN_MS = 2_000L

        private val UNSET: Long = C.LENGTH_UNSET.toLong()

        internal fun hostOf(url: String): String? =
            runCatching { url.toHttpUrl().host.lowercase() }.getOrNull()

        internal fun isIwaraHost(host: String): Boolean =
            host == "iwara.tv" || host.endsWith(".iwara.tv")

        /** Credential headers that must never cross origins unpermitted. */
        internal fun isCredentialHeader(name: String): Boolean {
            if (name.equals("Cookie", ignoreCase = true)) return true
            if (name.equals("Cookie2", ignoreCase = true)) return true
            if (name.equals("Authorization", ignoreCase = true)) return true
            if (name.equals("Proxy-Authorization", ignoreCase = true)) return true
            if (name.equals("Set-Cookie", ignoreCase = true)) return true
            return false
        }

        /**
         * Recognized Iwara media routes: a relayed URL carrying a direct
         * Iwara `view` URL, or an Iwara `/view` URL itself. 403/404 on these
         * is failover-eligible (expired edge grant); any other host — and any
         * non-`/view` path — stays terminal.
         */
        internal fun isIwaraUrl(url: String): Boolean {
            if (relayDirectUrl(url) != null) return true
            return isIwaraViewUrl(url)
        }

        /** True for signed Iwara progressive streams (`*.iwara.tv/.../view...`). */
        internal fun isIwaraViewUrl(url: String): Boolean {
            val http = runCatching { url.toHttpUrl() }.getOrNull() ?: return false
            val host = http.host.lowercase()
            if (!isIwaraHost(host)) return false
            return http.encodedPath.contains("/view")
        }

        /**
         * Extracts the direct Iwara `view` URL carried in a relayed URL's
         * `?url=<encoded_iwara_view>` query param, or null when absent or
         * not an Iwara view URL. Pure — unit-testable.
         */
        internal fun relayDirectUrl(url: String): String? {
            val inner = runCatching { url.toHttpUrl().queryParameter("url") }
                .getOrNull()?.trim().orEmpty()
            if (inner.isEmpty() || !isIwaraViewUrl(inner)) return null
            return inner
        }

        /** Rewrites only the host, preserving exact path and query params. */
        internal fun withHost(url: String, newHost: String): String =
            runCatching {
                url.toHttpUrl().newBuilder().host(newHost).build().toString()
            }.getOrDefault(url)

        /**
         * Request origin: scheme + host + effective port (`HttpUrl.port`
         * resolves the scheme default, so `https://h` and `https://h:443`
         * compare equal while `:8443` does not).
         */
        internal data class Origin(
            val scheme: String,
            val host: String,
            val port: Int,
        )

        internal fun originOf(url: String?): Origin? {
            if (url.isNullOrBlank()) return null
            val http = runCatching { url.toHttpUrl() }.getOrNull() ?: return null
            return Origin(http.scheme.lowercase(), http.host.lowercase(), http.port)
        }

        /**
         * Single credential-forwarding policy for every outgoing request AND
         * redirect hop: same origin always; otherwise only inside the
         * same-scheme Iwara CDN family (shared signed-URL session — a
         * plaintext downgrade never carries credentials). Used by
         * [RangeChunkedDataSource.headersForUrl] and the
         * [VideoHttpClient][id.nhasix.kuron_native.kuron_native.download.VideoHttpClient]
         * redirect interceptor so the two paths cannot drift.
         */
        internal fun originsAllowCredentials(
            original: Origin,
            candidate: Origin,
        ): Boolean {
            if (original == candidate) return true
            return original.scheme == candidate.scheme &&
                isIwaraHost(original.host) && isIwaraHost(candidate.host)
        }

    internal fun parseRangeEnd(contentRange: String?): Long? {
        // "bytes 0-1048575/12345678" → 1048575; absent/garbage → null.
        if (contentRange.isNullOrBlank()) return null
        val range = contentRange.substringBefore('/', "").substringAfter(' ', "")
        return range.substringAfter('-', "").trim().toLongOrNull()
    }

    /**
     * Pure Iwara failover decision. A stale attempt (a concurrent chunk
     * already moved past [attemptedHost]) retries [activeHost] — even when
     * every fallback is tried, the already-selected override is still the
     * right host. Only an attempt running on the active host advances to the
     * next untried node. Returns null to give up (no active host, or the
     * active attempt exhausted every fallback).
     */
    internal fun nextFailoverHost(
        attemptedHost: String,
        activeHost: String?,
        tried: Set<String>,
        fallbacks: List<String> = IWARA_FALLBACK_HOSTS,
    ): String? {
        if (attemptedHost != activeHost) return activeHost
        return fallbacks.firstOrNull { it !in tried }
    }
    }

    private val lock = Any()
    private val activeCalls: MutableSet<Call> = ConcurrentHashMap.newKeySet()

    private var ioScope: CoroutineScope = newScope()
    private var windowJobs = mutableListOf<Job>()

    /**
     * Blocking semaphore shared by the loader-thread demand fetch and the
     * prefetch coroutines, so total concurrency stays ≤ [MAX_CONCURRENT_FETCH].
     * `close()` never waits on it: it cancels jobs and [Call]s instead, and
     * every holder releases in `finally` (including on cancellation), so no
     * deadlock is possible.
     */
    private val ioPermits = Semaphore(MAX_CONCURRENT_FETCH)

    // Chunks already fetched, keyed by chunk index. Guarded by [lock].
    private val chunks = LinkedHashMap<Long, ByteArray>()

    /**
     * One entry per chunk with a fetch already running. A demand `read()`
     * awaits the entry instead of firing a duplicate Range GET; every path —
     * success, failure, or cancellation — completes and removes its entry in
     * `finally`, so awaiters can never hang. [open]/[close] bump [generation]
     * and complete every pending entry via [failInFlightLocked] before
     * clearing, so no awaiter survives a window reset; stale prefetch
     * coroutines check the generation and die without repopulating.
     */
    private val inFlight = ConcurrentHashMap<Long, CompletableDeferred<ByteArray?>>()

    /**
     * Window generation, bumped on every [open] and [close] under [lock].
     * Prefetch coroutines capture it at launch and abort when it changes, so
     * a stale prefetch can neither store chunks nor revive [inFlight] entries
     * for a dead window.
     */
    private var generation = 0L

    // Chunk index currently being copied out in read(); never evicted.
    private var pinnedIndex: Long? = null

    // Iwara CDN failover state, shared session-wide via [failoverSession] so
    // moov seeks and CacheDataSource fragment re-opens keep the override.
    // Instance fields below stay guarded by [lock].

    // Shared-cache scope for this window: the canonical stream key plus the
    // factory generation captured at open(). A stale window (pass a
    // closeAll()) never reads or writes another stream's chunks.
    // Guarded by [lock].
    private var sharedStreamKey: String? = null
    private var sharedGen: Long = -1L

    private var dataSpec: DataSpec? = null
    private var responseHeaders: Map<String, List<String>> = emptyMap()
    private var totalLength: Long = UNSET
    private var readPosition: Long = 0L
    private var bytesRemaining: Long = 0L
    private var fallback: OkHttpDataSource? = null

    // Idempotent lifecycle: close() before open() (or twice) is a safe no-op,
    // and transferEnded() runs only after transferStarted().
    private var closed = true
    private var transferStartedFlag = false

    /** Resolution-scaled slow threshold for this session's stream. */
    private fun slowThreshold(): Long =
        slowThresholdFor(sharedOwner?.qualityHeight)

    override fun open(dataSpec: DataSpec): Long {
        synchronized(lock) {
            cancelWindowJobsLocked()
            chunks.clear()
            pinnedIndex = null
            generation++
            // Session failover state intentionally survives open(): a moov
            // seek or fragment re-open must reuse the fast node, never fall
            // back to the slow origin. Only seed the session origin.
            hostOf(dataSpec.uri.toString())?.let { failoverSession.setBaseHost(it) }
            val stale = fallback
            fallback = null
            if (stale != null) runCatching { stale.close() }
            if (!ioScope.isActive) ioScope = newScope()
            this.dataSpec = dataSpec
            readPosition = dataSpec.position
            responseHeaders = emptyMap()
            totalLength = UNSET
            bytesRemaining = 0L
            closed = false
            transferStartedFlag = false
        }
        // Capture the factory generation before the first fetch: closeAll()
        // during this open must make trackCall reject new registrations.
        synchronized(lock) {
            sharedGen = sharedOwner?.currentFactoryGeneration() ?: -1L
        }
        transferInitializing(dataSpec)
        try {
            val headers = defaultRequestProperties + dataSpec.httpRequestHeaders
            val pos = dataSpec.position
            // Single aligned fetch containing the requested position: the
            // total comes from its Content-Range, so no 1-byte probe is sent.
            // `end` is intentionally unclamped (total unknown) — the server
            // clamps the tail and the expected length is derived from the
            // response Content-Range.
            val index = pos / CHUNK_SIZE
            val start = index * CHUNK_SIZE
            val end = start + CHUNK_SIZE - 1
            val fetched = try {
                preRaceFirstChunk(headers, index, start, end)
                    ?: fetchChunk(headers, start, end, index, null)
            } catch (e: IOException) {
                // Seek/close teardown is not a failure: propagate without
                // burning the bounded relay retry or opening a fallback.
                if (isTeardown(e)) throw e
                // First chunk unusable (truncated, refused range, ...):
                // plain streaming can still play it.
                // Item 237: no throwable/URL interpolation to logcat on
                // the playback path — failures ride typed exceptions.
                return openFallback(dataSpec, headers)
            }
            val total = fetched.total
            if (total == null || total <= 0L) {
                return openFallback(dataSpec, headers)
            }
            if (pos >= total) {
                // Seek at/past EOF (e.g. zero-length tail read): nothing to do.
                synchronized(lock) {
                    totalLength = total
                    responseHeaders = fetched.headers
                    bytesRemaining = 0L
                }
                markTransferStarted(dataSpec)
                return 0L
            }
            synchronized(lock) {
                totalLength = total
                responseHeaders = fetched.headers
                bytesRemaining = if (dataSpec.length != UNSET) {
                    min(dataSpec.length, total - pos).coerceAtLeast(0L)
                } else {
                    (total - pos).coerceAtLeast(0L)
                }
                sharedStreamKey = streamKeyOf(dataSpec.uri.toString())
                sharedGen = sharedOwner?.currentFactoryGeneration() ?: -1L
                putChunkLocked(index, fetched.bytes)
                // Seed the rest of this fragment from the factory-shared
                // LRU: a CacheDataSource boundary re-open reuses prefetched
                // chunks instead of discarding them.
                seedSharedLocked()
            }
            markTransferStarted(dataSpec)
            kickPrefetch()
            return synchronized(lock) { bytesRemaining }
        } catch (e: Exception) {
            // Failed open: restore closed-state so a later close() is a no-op.
            synchronized(lock) { closed = true }
            cancelCalls()
            throw e
        }
    }

    private fun openFallback(
        dataSpec: DataSpec,
        headers: Map<String, String>,
    ): Long {
        val originalUrl = dataSpec.uri.toString()
        // Window generation at entry: close()/reopen() resets closed=false
        // but bumps generation, so the delegate install below must match
        // this entry generation — never a reopened window's.
        val entryGen = synchronized(lock) { generation }
        // Route through live failover state: stream from the direct override
        // or winning CDN host, never back on the original rejected relay URL.
        val candidates: List<String> = synchronized(lock) { fallbackCandidatesLocked() }
        val directUrl = failoverSession.directOverride() ?: relayDirectUrl(originalUrl)
        var lastError: IOException? = null
        for (candidate in candidates) {
            val delegateHeaders = headersForUrl(headers, originalUrl, candidate)
            val specHeaders = headersForUrl(
                dataSpec.httpRequestHeaders ?: emptyMap(),
                originalUrl,
                candidate,
            )
            // Uri.parse never returns null on device for these URLs; the
            // null-fallback only triggers under unit-test android.jar stubs.
            val parsed = android.net.Uri.parse(candidate)
            val effective = (if (parsed == null) dataSpec else dataSpec.withUri(parsed))
                .withRequestHeaders(specHeaders)
            val delegate = OkHttpDataSource.Factory(client).apply {
                if (delegateHeaders.isNotEmpty()) setDefaultRequestProperties(delegateHeaders)
            }.createDataSource()
            try {
                // Throws on connect failure: the catch in open() restores
                // closed-state.
                val opened = delegate.open(effective)
                synchronized(lock) {
                    if (closed || generation != entryGen) {
                        // close() won the race while opening — or a full
                        // close()/reopen() cycle replaced this window (a
                        // reopen resets closed=false, so the entry
                        // generation above is the only guard): never install
                        // the stale delegate (socket leak + reads served
                        // from the wrong window) — close it and fail.
                        // The catch in open() sees closed-state already set.
                        runCatching { delegate.close() }
                        throw IOException("Closed")
                    }
                    if (Thread.currentThread().isInterrupted) {
                        // A torn-down loader thread must not pin a winner
                        // for a window that is already gone.
                        runCatching { delegate.close() }
                        throw InterruptedIOException("interrupted during fallback open")
                    }
                    // Pin the winning route so fragment re-opens keep it:
                    // the unwrapped direct URL when the delegate streamed
                    // from it (pinning its CDN host instead would route back
                    // to the dead relay), else the winning CDN host. Nothing
                    // is pinned when every route refused — the session must
                    // not stick on a broken candidate.
                    pinFallbackWinner(candidate, directUrl)
                    fallback = delegate
                    bytesRemaining = opened
                }
                return opened
            } catch (e: IOException) {
                runCatching { delegate.close() }
                val code = (e as? HttpDataSource.InvalidResponseCodeException)?.responseCode
                if ((code == 403 || code == 404) && isIwaraUrl(candidate)) {
                    // The route refused here too: bounded walk over the
                    // remaining eligible routes before failing cleanly.
                    lastError = e
                    continue
                }
                throw e
            }
        }
        throw lastError ?: IOException("streaming fallback exhausted")
    }

    /**
     * Streaming fallback routes, most-live first: the current failover URL
     * ([directOverride] / winning CDN host), then — for Iwara routes only —
     * the unwrapped direct URL (when no override is pinned yet) plus every
     * untried CDN node. Strictly bounded: 1 + 1 + [untriedFallbacks].
     */
    private fun fallbackCandidatesLocked(): List<String> {
        val base = dataSpec?.uri?.toString() ?: throw IOException("no DataSpec")
        val live = currentRequestUrlLocked()
        // A stall-excluded live route is skipped so automatic retries never
        // reintroduce the abandoned mirror. The explicit live URL returns
        // only as a last resort when it is genuinely separate — i.e. NOT
        // stall-excluded. An excluded live with no other eligible candidate
        // yields an empty list: the caller throws instead of looping the
        // slow mirror, and the error path offers manual retry.
        val liveHost = hostOf(live)?.lowercase()
        val skipLive = liveHost != null && failoverSession.isExcluded(liveHost)
        val out = mutableListOf<String>()
        if (!skipLive) out.add(live)
        val direct = failoverSession.directOverride()
            ?: relayDirectUrl(base) ?: relayDirectUrl(live)
        // The unwrapped direct URL is a derived alias of the same content,
        // not an independent route: when its host is stall-excluded it is
        // filtered exactly like every other candidate. This is the proof
        // against reintroduction — no automatic path can select an excluded
        // host, because live, direct, pre-race, pinning, and failover
        // advance all consult the same per-session exclusion set.
        val directHost = direct?.let { hostOf(it)?.lowercase() }
        val skipDirect = directHost != null && failoverSession.isExcluded(directHost)
        val iwaraBase: String? = when {
            direct != null -> direct
            hostOf(live)?.let { isIwaraHost(it) } == true -> live
            else -> null
        }
        if (iwaraBase != null) {
            if (direct != null && !skipDirect && direct != live &&
                out.none { it == direct }
            ) {
                out.add(direct)
            }
            val seen = out.mapNotNullTo(mutableSetOf()) { hostOf(it)?.lowercase() }
            for (host in failoverSession.untriedFallbacks()) {
                if (seen.add(host.lowercase())) out.add(withHost(iwaraBase, host))
            }
        }
        if (out.isEmpty() && !skipLive) out.add(live)
        return out
    }

    /**
     * Pins a streaming-fallback win. Testable decision extracted from
     * [openFallback]: the unwrapped direct URL wins over its CDN host
     * (otherwise routing falls back to the dead relay), a CDN host win is
     * pinned as override, and anything off the Iwara family pins nothing.
     * Pure decision — liveness (interrupted / closed / stale generation) is
     * enforced by the callers ([openFallback], [preRaceFirstChunk]), which
     * must never pin a winner for a dead window.
     */
    internal fun pinFallbackWinner(candidate: String, directUrl: String?) {
        if (directUrl != null && candidate == directUrl) {
            failoverSession.pinDirect(directUrl)
            return
        }
        val host = hostOf(candidate)
        if (host == null || !isIwaraHost(host)) return
        if (directUrl != null) {
            // CDN rewrite of the unwrapped direct URL: the direct escape
            // must be pinned too, or routing (directOverride null) reverts
            // to the failed relay and forgets the winning CDN route.
            // pinDirect clears the failed override first; re-pin the winner.
            failoverSession.pinDirect(directUrl)
        }
        failoverSession.pinOverride(host)
    }

    /**
     * Headers safe to forward from [originalHost] to [candidateHost]. The
     * transport manages its own Range, so a stale Range is always dropped.
     * `Cookie`/`Authorization` and other credentials never cross hosts —
     * except inside the same host or the same-site Iwara CDN family, which
     * shares the signed-URL session. Safe playback headers (`User-Agent`,
     * `Referer`, `Origin`, …) always survive.
     */
    internal fun headersForHost(
        headers: Map<String, String>,
        originalHost: String?,
        candidateHost: String?,
    ): Map<String, String> {
        var out = headers.filterKeys { !it.equals("Range", ignoreCase = true) }
        if (!allowsCredentials(originalHost, candidateHost)) {
            out = out.filterKeys { !isCredentialHeader(it) }
        }
        return out
    }

    private fun allowsCredentials(originalHost: String?, candidateHost: String?): Boolean {
        if (originalHost == null || candidateHost == null) return false
        if (originalHost.equals(candidateHost, ignoreCase = true)) return true
        // Same-site Iwara CDN family shares the signed-URL session.
        return isIwaraHost(originalHost) && isIwaraHost(candidateHost)
    }

    /**
     * Headers safe to forward from [originalUrl] to [candidateUrl].
     * Origin-scoped (`scheme://host:effective-port`): a scheme downgrade or
     * port change strips credentials exactly like a cross-host hop, and an
     * unparseable URL fails closed. The same-site Iwara CDN family still
     * shares the signed-URL session, but only over the same scheme. This is
     * the production path — [headersForHost] stays for host-only callers.
     */
    internal fun headersForUrl(
        headers: Map<String, String>,
        originalUrl: String?,
        candidateUrl: String?,
    ): Map<String, String> {
        var out = headers.filterKeys { !it.equals("Range", ignoreCase = true) }
        val original = originOf(originalUrl)
        val candidate = originOf(candidateUrl)
        if (original == null || candidate == null || !allowsOrigin(original, candidate)) {
            out = out.filterKeys { !isCredentialHeader(it) }
        }
        return out
    }

    private fun allowsOrigin(original: Origin, candidate: Origin): Boolean =
        originsAllowCredentials(original, candidate)

    private fun markTransferStarted(dataSpec: DataSpec) {
        transferStarted(dataSpec)
        synchronized(lock) { transferStartedFlag = true }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        fallback?.let { return it.read(buffer, offset, length) }
        if (length == 0) return 0
        synchronized(lock) {
            if (closed || bytesRemaining == 0L) return C.RESULT_END_OF_INPUT
        }
        val chunkIndex = chunkIndexOf(readPosition())
        val chunk: ByteArray = synchronized(lock) { chunks[chunkIndex] }
            ?: fetchDemand(chunkIndex)
            ?: return C.RESULT_END_OF_INPUT

        // Pin the chunk for the duration of the copy so prefetch eviction
        // can never drop the buffer under us (the local ref alone would be
        // enough — the pin makes the invariant explicit and checkable).
        synchronized(lock) { pinnedIndex = chunkIndex }
        val result: Int
        try {
            val chunkOffset = (readPosition() % CHUNK_SIZE).toInt()
            val inChunk = chunk.size - chunkOffset
            val remaining = synchronized(lock) { bytesRemaining }
            val count = min(min(inChunk.toLong(), length.toLong()), remaining).toInt()
            if (inChunk <= 0 || count <= 0) {
                result = C.RESULT_END_OF_INPUT
            } else {
                chunk.copyInto(buffer, offset, chunkOffset, chunkOffset + count)
                synchronized(lock) {
                    readPosition += count
                    bytesRemaining -= count
                }
                bytesTransferred(count)
                result = count
            }
        } finally {
            synchronized(lock) {
                if (pinnedIndex == chunkIndex) pinnedIndex = null
            }
            kickPrefetch()
        }
        return result
    }

    override fun getUri(): android.net.Uri? = synchronized(lock) { dataSpec?.uri }

    override fun getResponseHeaders(): Map<String, List<String>> =
        synchronized(lock) { fallback?.responseHeaders ?: responseHeaders }

    override fun close() {
        val delegate: OkHttpDataSource?
        val endTransfer: Boolean
        synchronized(lock) {
            if (closed) return
            closed = true
            cancelWindowJobsLocked()
            chunks.clear()
            pinnedIndex = null
            generation++
            // See open(): close() must not reset the session override.
            dataSpec = null
            bytesRemaining = 0L
            delegate = fallback
            fallback = null
            endTransfer = transferStartedFlag
            transferStartedFlag = false
        }
        ioScope.cancel()
        cancelCalls()
        if (delegate != null) runCatching { delegate.close() }
        // transferEnded() NPEs when no transfer was started (BaseDataSource
        // castNonNulls its cleared dataSpec), hence the flag above.
        if (endTransfer) runCatching { transferEnded() }
    }

    // ------------------------------------------------------------------ internals

    private fun newScope(): CoroutineScope =
        CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private fun readPosition(): Long = synchronized(lock) { readPosition }

    private fun chunkIndexOf(position: Long): Long = position / CHUNK_SIZE

    private fun chunkRange(index: Long): Pair<Long, Long> {
        val start = index * CHUNK_SIZE
        val total = synchronized(lock) { totalLength }
        val end = if (total != UNSET) {
            min(start + CHUNK_SIZE - 1, total - 1)
        } else {
            start + CHUNK_SIZE - 1
        }
        return start to end
    }

    /**
     * Blocking demand fetch on the loader thread. When a prefetch for [index]
     * is already running, awaits its [inFlight] entry instead of firing a
     * duplicate Range GET, then re-checks [chunks] (a failed prefetch falls
     * through to a synchronous fetch on this thread). Shares [ioPermits] with
     * prefetch so total concurrency stays ≤ [MAX_CONCURRENT_FETCH]; the
     * permit is always released in `finally`, and [close] cancels the
     * underlying [Call] instead of waiting — no latch, no deadlock.
     * Returns null only at EOF (or after close()).
     */
    private fun fetchDemand(index: Long): ByteArray? {
        synchronized(lock) { chunks[index]?.let { return it } }
        // Factory-shared LRU hit from a previous CacheDataSource fragment:
        // adopt it instead of firing a duplicate Range GET. Keyed by stream,
        // so a resolution/video switch never adopts the old URL's bytes.
        val streamKey = synchronized(lock) { sharedStreamKey }
        val sharedHit = streamKey?.let { sharedChunks?.get(ChunkKey(it, index)) }
        if (sharedHit != null) {
            synchronized(lock) {
                if (!closed) putChunkLocked(index, sharedHit)
                chunks[index]?.let { return it }
            }
        }
        while (true) {
            val existing = inFlight[index]
            if (existing == null) {
                val (start, end) = chunkRange(index)
                if (end < start) return null
                val headers = synchronized(lock) {
                    val spec = dataSpec ?: throw IOException("closed")
                    defaultRequestProperties + spec.httpRequestHeaders
                }
                val deferred = CompletableDeferred<ByteArray?>()
                if (inFlight.putIfAbsent(index, deferred) != null) continue
                try {
                    ioPermits.acquire()
                } catch (e: InterruptedException) {
                    Thread.currentThread().interrupt()
                    inFlight.remove(index, deferred)
                    deferred.completeExceptionally(e)
                    throw InterruptedIOException("interrupted range fetch")
                }
                try {
                    val totalHint = synchronized(lock) {
                        totalLength.takeIf { it != UNSET }
                    }
                    val fetched = fetchChunk(headers, start, end, index, totalHint)
                    synchronized(lock) { putChunkLocked(index, fetched.bytes) }
                    deferred.complete(fetched.bytes)
                    return fetched.bytes
                } catch (e: Throwable) {
                    deferred.completeExceptionally(e)
                    throw e
                } finally {
                    inFlight.remove(index, deferred)
                    ioPermits.release()
                }
            } else {
                try {
                    runBlocking { existing.await() }
                } catch (_: Exception) {
                    // Prefetch failed or was cancelled (seek/close): retry
                    // synchronously on this thread below.
                }
                synchronized(lock) {
                    if (closed) throw IOException("closed")
                    chunks[index]?.let { return it }
                }
                // Stored by nobody (prefetch failed and cleared its entry):
                // loop around and fetch on this thread. The entry is gone,
                // so the next iteration takes the fetch branch — no spin.
            }
        }
    }

    /**
     * Prefetches up to [PREFETCH_AHEAD_CHUNKS] chunks ahead of the read
     * position, clamped to the known length so a `moov` seek near EOF fetches
     * ~1 chunk instead of the file tail. Every path — success, failure, or
     * [CancellationException] — completes its [inFlight] entry and releases
     * its permit in `finally`.
     */
    private fun kickPrefetch() {
        // Single lock hold: generation/closed, window bounds, target
        // registration, and job pruning commit atomically — no split-lock gap
        // for a close()/open() to slip a stale prefetch through.
        val targets = mutableListOf<Pair<Long, CompletableDeferred<ByteArray?>>>()
        val gen: Long
        synchronized(lock) {
            if (closed) return
            val total = totalLength
            if (total == UNSET || total <= 0L) return
            // Clamp to this fragment: a CacheDataSource boundary re-open
            // carries its own [DataSpec.length], and prefetching past it
            // only fetches chunks the next open() would discard.
            val spec = dataSpec
            val endPos = if (spec != null && spec.length != UNSET) {
                min(total, spec.position + spec.length)
            } else {
                total
            }
            if (endPos <= 0L) return
            gen = generation
            val base = readPosition / CHUNK_SIZE
            val lastIndex = (endPos - 1) / CHUNK_SIZE
            var i = base + 1
            // Bounded loop: at most PREFETCH_AHEAD_CHUNKS launches.
            while (i <= lastIndex && targets.size < PREFETCH_AHEAD_CHUNKS) {
                if (!chunks.containsKey(i)) {
                    val deferred = CompletableDeferred<ByteArray?>()
                    if (inFlight.putIfAbsent(i, deferred) == null) {
                        targets.add(i to deferred)
                    }
                }
                i++
            }
            // Prune dead jobs; also bounded (≤ window size).
            windowJobs = windowJobs.filterTo(mutableListOf()) { it.isActive }
        }
        for ((index, deferred) in targets) {
            val job = ioScope.launch {
                var acquired = false
                try {
                    withContext(Dispatchers.IO) {
                        ioPermits.acquire()
                        acquired = true
                    }
                    ensureActive()
                    if (synchronized(lock) { closed || gen != generation }) {
                        // Seek/close superseded this window: never repopulate
                        // inFlight or store chunks for a dead generation.
                        deferred.completeExceptionally(
                            CancellationException("prefetch superseded"),
                        )
                        return@launch
                    }
                    val (start, end) = chunkRange(index)
                    if (end < start) {
                        deferred.complete(null)
                        return@launch
                    }
                    val headers = synchronized(lock) {
                        val spec = dataSpec ?: throw IOException("closed")
                        defaultRequestProperties + spec.httpRequestHeaders
                    }
                    ensureActive()
                    val totalHint = synchronized(lock) {
                        totalLength.takeIf { it != UNSET }
                    }
                    val fetched = fetchChunk(headers, start, end, index, totalHint)
                    synchronized(lock) { putChunkLocked(index, fetched.bytes) }
                    deferred.complete(fetched.bytes)
                } catch (e: CancellationException) {
                    deferred.completeExceptionally(e)
                    throw e
                } catch (e: Exception) {
                    if (e is InterruptedException) Thread.currentThread().interrupt()
                    deferred.completeExceptionally(e)
                    // Best-effort: demand fetch retries on read().
                } finally {
                    if (acquired) ioPermits.release()
                    inFlight.remove(index, deferred)
                }
            }
            synchronized(lock) { windowJobs.add(job) }
        }
    }

    internal data class ChunkFetch(
        val contentRange: String?,
        val headers: Map<String, List<String>>,
        val bytes: ByteArray,
        val total: Long?,
    )

    /**
     * Executes one Range GET for chunk [index] and returns its exact bytes.
     * The OkHttp [Call] stays tracked in [activeCalls] across both execute()
     * and body streaming, so close() aborts even a stalled mid-body read.
     * Short reads are rejected against the full requested span
     * (`min(end, total - 1) - start + 1`, never the response's own range
     * end): a short mid-file 206 throws [IOException] instead of caching a
     * truncated chunk. Network/timeout/5xx/429 failures advance the Iwara
     * [hostOverride], as do 403/404 on recognized Iwara media routes
     * ([isIwaraUrl]); other protocol refusals (non-206 2xx, off-route 4xx,
     * misaligned or total-less responses) throw [NoFailoverException] and
     * never switch hosts.
     */
    private fun fetchChunk(
        headers: Map<String, String>,
        start: Long,
        end: Long,
        index: Long,
        totalHint: Long?,
    ): ChunkFetch {
        var attempts = 0
        var relayRetries = 0
        while (true) {
            val url: String
            val attemptedHost: String?
            val baseUrl: String?
            val wgen: Long
            synchronized(lock) {
                url = currentRequestUrlLocked()
                attemptedHost = hostOf(url)
                baseUrl = dataSpec?.uri?.toString()
                wgen = generation
            }
            val t0 = System.nanoTime()
            // Credentials never cross origins mid-failover (relay Cookie
            // must not leak to direct/CDN range GETs — same scheme, host
            // AND effective port required); same-origin and same-scheme
            // Iwara-family requests keep their session headers.
            val call = newRangeCall(headersForUrl(headers, baseUrl, url), url, start, end)
            // Tracked across execute() AND body streaming so close() aborts
            // a stalled readCapped() immediately instead of waiting out the
            // read timeout. Self-cancels when created after close() or when
            // this window's generation already moved on (close/reopen).
            trackCall(call, wgen)
            try {
                val response = call.execute()
                response.use { resp ->
                    val code = resp.code
                    val contentRange = resp.header("Content-Range")
                    if (code != 206) {
                        // A 5xx may be node-local: eligible for failover, as
                        // is a 429 (relay/CDN rate-limit — retry on the next
                        // node or, for relay URLs, on the direct URL). A 403
                        // or 404 on a recognized Iwara media route is an
                        // expired edge grant, not a dead route: bounded
                        // relay→direct→CDN recovery applies. Any other 2xx
                        // or 4xx (including 403/404 off Iwara routes) refuses
                        // the route itself and stays terminal.
                        if (code in 500..599 || code == 429) {
                            throw RangeStatusException(
                                "range response $code for chunk $index", code,
                            )
                        }
                        if ((code == 403 || code == 404) && isIwaraUrl(url)) {
                            throw RangeStatusException(
                                "range response $code for chunk $index (iwara route)", code,
                            )
                        }
                        throw NoFailoverException(
                            "unexpected range response $code for chunk $index", code,
                        )
                    }
                    if (parseRangeStart(contentRange) != start) {
                        throw NoFailoverException(
                            "misaligned range response for chunk $index",
                        )
                    }
                    val total = parseTotalLength(contentRange) ?: totalHint
                    if (total == null || total <= 0L) {
                        throw NoFailoverException(
                            "missing total length for chunk $index",
                        )
                    }
                    val expected = min(end, total - 1) - start + 1
                    if (expected <= 0L) {
                        throw NoFailoverException("empty range for chunk $index")
                    }
                    // Mid-chunk slow-drip abort: a retryable Iwara /view
                    // stream dripping below the resolution-scaled threshold
                    // fails over ~2s in via SlowHostException instead of
                    // riding the full 1 MiB drip or waiting out the timeout.
                    val threshold = slowThreshold()
                    val bytes = readCapped(resp.body, expected, threshold) {
                        isSlowAbortAvailable(url, attemptedHost)
                    }
                    if (bytes.size.toLong() != expected) {
                        throw IOException(
                            "truncated chunk $index: got ${bytes.size}, expected $expected",
                        )
                    }
                    val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
                    noteChunkStats(index, bytes.size.toLong(), elapsedMs, attemptedHost, url)
                    val multiHeaders = mutableMapOf<String, MutableList<String>>()
                    for (name in resp.headers.names()) {
                        multiHeaders[name] = resp.headers.values(name).toMutableList()
                    }
                    return ChunkFetch(contentRange, multiHeaders, bytes, total)
                }
            } catch (e: NoFailoverException) {
                throw e
            } catch (e: IOException) {
                // User seek / close cancellation is never a CDN or relay
                // failure: rethrow before touching failover state so a seek
                // never burns the bounded relay retry or a fallback node.
                if (isUserCancel(e, call)) {
                    throw e
                }
                // Only the attempt running on the active host may advance the
                // override: a concurrent chunk failing on a stale host
                // retries the current host instead of double-advancing past
                // mikoto.iwara.tv. A retryable failure on a `?url=` relay URL
                // retries the relay once, then arms relay→direct fallback.
                val next = synchronized(lock) { tryFailoverLocked(attemptedHost, url) }
                if (next == null || attempts >= failoverSession.fallbackCount() + 1) {
                    throw e
                }
                // The bounded relay self-retry must not consume the CDN
                // attempt budget: otherwise a relay blip starves the final
                // fallback node (relay, relay, direct, mikoto — hime skipped).
                if (next != url) {
                    attempts++
                } else if (relayRetries >= 1) {
                    // Strict per-fetch cap: a concurrent healthy chunk may
                    // have reset the shared relay counter, but this fetch
                    // already spent its one relay retry — force the switch
                    // instead of looping on the relay forever.
                    val inner = relayDirectUrl(url)
                    val forced = inner != null &&
                        synchronized(lock) { failoverSession.forceRelayFallback(inner) }
                    if (!forced) throw e
                    attempts++
                } else {
                    relayRetries++
                }
            } finally {
                activeCalls.remove(call)
            }
        }
    }

    /**
     * Request URL with the active session routing applied, if any. The
     * relay→direct one-shot wins first (the direct Iwara URL can itself
     * carry a pinned CDN override); a CDN override only rewrites Iwara
     * hosts, never a relay host — host-swapping a `?url=` relay URL would
     * destroy it.
     */
    private fun currentRequestUrlLocked(): String {
        val base = dataSpec?.uri?.toString() ?: throw IOException("no DataSpec")
        failoverSession.directOverride()?.let { direct ->
            val override = failoverSession.override()
            return if (override != null) withHost(direct, override) else direct
        }
        val host = hostOf(base)
        if (host == null || !isIwaraHost(host)) return base
        val override = failoverSession.override() ?: return base
        return withHost(base, override)
    }

    /**
     * Decides the retry host after a failed attempt that ran on
     * [attemptedHost]. Only that attempt may advance the override when it is
     * still the active host; a stale attempt (a concurrent chunk already
     * moved past [attemptedHost]) retries the current host without consuming
     * a fallback node, so two racing chunks can never double-advance and skip
     * mikoto.iwara.tv. Returns null to give up (non-Iwara URL, closed
     * instance, or every fallback already tried).
     */
    /**
     * True when [e] came from the player tearing the fetch down (seek or
     * close): the instance is closed, the thread was interrupted, or the
     * failure is an interruption rather than a timeout. Coroutine
     * cancellation and a server-driven HTTP/2 `CANCEL` reset are teardowns
     * too — never relay/CDN failures. Single-exit, lock-free, no monitors:
     * safe beside any `try/finally`.
     */
    internal fun isTeardown(e: Exception): Boolean {
        if (e is CancellationException) return true
        val wasClosed = synchronized(lock) { closed }
        if (wasClosed) return true
        if (Thread.currentThread().isInterrupted) return true
        if (e is InterruptedIOException && e !is SocketTimeoutException) return true
        var cause: Throwable? = e
        while (cause != null) {
            if (cause is okhttp3.internal.http2.StreamResetException) {
                return cause.errorCode == okhttp3.internal.http2.ErrorCode.CANCEL
            }
            cause = cause.cause
        }
        return false
    }

    internal fun isUserCancel(e: IOException, call: Call): Boolean {
        if (call.isCanceled()) return true
        return isTeardown(e)
    }

    private fun tryFailoverLocked(attemptedHost: String?, attemptedUrl: String?): String? {
        if (closed) return null
        if (attemptedUrl != null) {
            val inner = relayDirectUrl(attemptedUrl)
            if (inner != null) {
                if (failoverSession.tryRelayFallback(inner)) {
                    return inner
                }
                // First consecutive relay failure: bounded retry on the
                // relay URL itself. Returns non-null so the fetch loop
                // retries instead of giving up.
                return attemptedUrl
            }
        }
        if (attemptedHost == null || !isIwaraHost(attemptedHost)) return null
        if (dataSpec?.uri?.toString() == null) return null
        // Active-host resolution and advance are atomic inside the session:
        // no override snapshot is taken outside its lock.
        return failoverSession.tryAdvance(attemptedHost)
    }

    internal fun noteChunkStats(
        index: Long,
        bytes: Long,
        elapsedMs: Long,
        attemptedHost: String?,
        attemptedUrl: String?,
    ) {
        val threshold = slowThreshold()
        val bps = if (elapsedMs > 0L) bytes * 1000L / elapsedMs else Long.MAX_VALUE
        if (elapsedMs >= SLOW_MIN_MS && bps < threshold) {
            // Same guarded path as failures: non-Iwara hosts never rewrite
            // to mikoto, and staleness is resolved atomically in-session. A
            // slow relay completion counts toward the bounded relay retry.
            val next = synchronized(lock) { tryFailoverLocked(attemptedHost, attemptedUrl) }
            if (next != null && next != attemptedUrl) {
                // Failover already applied inside the session; no log.
            }
        } else {
            failoverSession.noteRelaySuccess()
        }
    }

    /**
     * Copies factory-shared chunks covering the current [dataSpec] into the
     * window (bounded: never more than [MAX_WINDOW_CHUNKS]). Must hold [lock].
     */
    private fun seedSharedLocked() {
        val shared = sharedChunks ?: return
        val streamKey = sharedStreamKey ?: return
        val spec = dataSpec ?: return
        val endPos = if (spec.length != UNSET) spec.position + spec.length else totalLength
        if (totalLength == UNSET || endPos == UNSET || endPos <= spec.position) return
        var idx = chunkIndexOf(spec.position)
        val last = (endPos - 1) / CHUNK_SIZE
        while (idx <= last && chunks.size < MAX_WINDOW_CHUNKS) {
            if (!chunks.containsKey(idx)) {
                shared[ChunkKey(streamKey, idx)]?.let { chunks[idx] = it }
            }
            idx++
        }
    }

    private fun putChunkLocked(index: Long, bytes: ByteArray) {
        chunks[index] = bytes
        // Mirror into the factory-shared LRU so the next CacheDataSource
        // boundary re-open seeds its window without refetching. Skipped when
        // this window is stale: a fetch finishing after closeAll() must not
        // resurrect chunks into the next generation.
        val streamKey = sharedStreamKey
        if (streamKey != null && !closed) {
            val owner = sharedOwner
            if (owner == null || owner.currentFactoryGeneration() == sharedGen) {
                runCatching { sharedChunks?.put(ChunkKey(streamKey, index), bytes) }
            }
        }
        // Evict behind the read position first; never the chunk being read.
        while (chunks.size > MAX_WINDOW_CHUNKS) {
            val current = readPosition / CHUNK_SIZE
            val pinned = pinnedIndex
            val candidates = chunks.keys.filter { it != pinned }
            val victim = candidates.filter { it < current }.minOrNull()
                ?: candidates.minOrNull()
                ?: break
            chunks.remove(victim)
        }
    }

    private fun cancelWindowJobsLocked() {
        for (job in windowJobs) job.cancel()
        windowJobs.clear()
        // Complete (don't strand) every awaiter before dropping the entries:
        // a demand read may be parked in runBlocking on one of these, and a
        // prefetch coroutine that never runs (cancelled scope) would
        // otherwise leave it hanging forever.
        failInFlightLocked(CancellationException("window reset"))
    }

    private fun failInFlightLocked(cause: CancellationException) {
        val pending = inFlight.values.toList()
        inFlight.clear()
        for (deferred in pending) {
            runCatching { deferred.completeExceptionally(cause) }
        }
    }

    private fun cancelCalls() {
        val snapshot = activeCalls.toList()
        for (call in snapshot) {
            activeCalls.remove(call)
            runCatching { call.cancel() }
        }
    }

    /**
     * Registers [call] so [close] aborts it even mid-body. Races cleanly
     * with [cancelCalls]: a call created after `close()` already ran cancels
     * itself immediately instead of leaking past the snapshot; a call added
     * before the snapshot is cancelled by it. Either way no tracked call
     * survives `close()`. Lock-free (no `synchronized` inside `try/catch`).
     *
     * [originGen] is the window generation captured when the caller built
     * the request: registration after a close()/reopen() cycle (which
     * resets closed=false) is still rejected, so a stale window can never
     * register — or execute — calls into the new window. Null keeps the
     * legacy closed/factory check for external callers.
     */
    internal fun trackCall(call: Call, originGen: Long? = null) {
        activeCalls.add(call)
        // Reject when closed, when this window's generation moved on
        // (close()/reopen() or closeAll() on a video/quality switch), or
        // when [originGen] no longer matches: a stale window must never
        // register — or execute — new in-flight calls. Lock-free, no
        // `synchronized` inside `try/catch`.
        val stale = synchronized(lock) {
            closed || (originGen != null && generation != originGen) ||
                (sharedOwner != null &&
                    sharedOwner.currentFactoryGeneration() != sharedGen)
        }
        if (stale) {
            activeCalls.remove(call)
            runCatching { call.cancel() }
        }
    }

    /**
     * Bounded multi-CDN pre-race (Item 120). On a direct `*.iwara.tv/view`
     * URL with no pinned override yet, probes up to 3 candidate hosts
     * (origin + top `cdnFallbackHosts`, mikoto first) with a 256 KiB range
     * GET inside a ~2.5s budget, pins the fastest 206 responder for the
     * session, cancels every losing call, and seeds the fetched bytes into
     * chunk 0 (only the remainder is then fetched, from the winner).
     * Returns null when racing is inapplicable or inconclusive — the normal
     * first-chunk fetch then applies. A 403/404 on a non-origin probe host
     * only skips that candidate, never throws.
     *
     * Relayed (`?url=`) URLs skip the race: the relay host is single-homed,
     * and the one-shot relay→direct fallback plus normal failover covers it.
     * After a fallback the effective URL is direct, so the race runs then.
     */
    private fun preRaceFirstChunk(
        headers: Map<String, String>,
        index: Long,
        start: Long,
        end: Long,
    ): ChunkFetch? {
        if (start != 0L || index != 0L) return null
        val entry = synchronized(lock) {
            Pair(generation, runCatching { currentRequestUrlLocked() }.getOrNull())
        }
        val entryGen = entry.first
        val effective = entry.second ?: return null
        if (relayDirectUrl(effective) != null) return null
        val originHost = hostOf(effective) ?: return null
        if (!isIwaraHost(originHost) || !isIwaraViewUrl(effective)) return null
        if (failoverSession.override() != null) return null
        if (!failoverSession.hasUntriedFallback()) return null
        val configured = sharedOwner?.cdnFallbackHosts ?: IWARA_FALLBACK_HOSTS
        // Stall-excluded mirrors never race: re-probing an abandoned route
        // wastes the budget and risks re-pinning it.
        val ordered = (listOf(originHost) + configured
            .map { it.trim().lowercase() }
            .filter { it.isNotEmpty() && it != originHost }
            .sortedBy { if (it == "mikoto.iwara.tv") 0 else 1 })
            .distinct()
            .filter { !failoverSession.isExcluded(it) }
            .take(PRE_RACE_MAX_HOSTS)
        if (ordered.size < 2) return null
        val win = runPreRace(effective, ordered, headers, entryGen) ?: return null
        // A teardown (seek/close raced the race), a window reopen, or an
        // interrupt must never pin the winner: the next window would inherit
        // a route pinned by a dead generation.
        if (Thread.currentThread().isInterrupted ||
            synchronized(lock) { closed || generation != entryGen }
        ) {
            return null
        }
        failoverSession.pinOverride(win.host)
        // Only failed non-origin probe hosts are marked tried: the origin
        // stays eligible for the normal fetch/failover path, while refused
        // or timed-out fallbacks are skipped without another attempt.
        for (loser in win.probedLosers) {
            if (loser != originHost) failoverSession.addTried(loser)
        }
        // Seeded head: prefer the remainder-fetch so the probe bytes are
        // reused; a full re-fetch from the winner is the bounded fallback.
        // Teardown (seek/close) must propagate, never degrade to null.
        return assembleFirstChunk(effective, win, headers, end, entryGen)
            ?: runCatching { fetchChunk(headers, start, end, index, null) }.getOrElse { e ->
                if (e is Exception && isTeardown(e)) throw e
                null
            }
    }

    internal data class PreRaceWin(
        val host: String,
        val bytes: ByteArray,
        val total: Long?,
        val responseHeaders: Map<String, List<String>>,
        val probedLosers: List<String>,
    )

    /**
     * Visibility contract: each [Probe] is a single object shared between
     * its worker thread (records) and this thread (joins, then scores).
     * Fields are `@Volatile` so every write is visible; `Thread.join`
     * adds happens-before for terminated workers. The winner snapshot is
     * still null-tolerant (`total` may be unknown) because a still-running
     * worker's grouped fields have no atomicity guarantee — the remainder
     * fetch re-parses `Content-Range` instead of trusting the snapshot.
     */
    private fun runPreRace(
        raceUrl: String,
        hosts: List<String>,
        headers: Map<String, String>,
        originGen: Long,
    ): PreRaceWin? {
        // One object per candidate, shared by its probe thread (records) and
        // the main thread (joins, then scores). A copy here would freeze
        // every probe at its initial state and always lose the race.
        class Probe(val host: String, val call: Call) {
            @Volatile var thread: Thread? = null
            @Volatile var code: Int = -1
            @Volatile var bytes: ByteArray? = null
            @Volatile var total: Long? = null
            @Volatile var responseHeaders: Map<String, List<String>> = emptyMap()
            @Volatile var elapsedMs: Long = Long.MAX_VALUE
        }
        val probeClient = client.newBuilder().apply {
            callTimeout(PRE_RACE_BUDGET_MS, java.util.concurrent.TimeUnit.MILLISECONDS)
        }.build()
        val probes = hosts.map { host ->
            val url = withHost(raceUrl, host)
            // Each probe goes to a different host: scope credentials per
            // candidate origin, or a relay Cookie rides to every CDN node.
            val builder = Request.Builder().url(url)
            for ((k, v) in headersForUrl(headers, raceUrl, url)) builder.header(k, v)
            // 256 KiB probe: `bytes=0-262143`.
            builder.header("Range", "bytes=0-${PRE_RACE_BYTES - 1}")
            val call = probeClient.newCall(builder.build())
            trackCall(call, originGen)
            val probe = Probe(host, call)
            val thread = Thread({
                val t0 = System.nanoTime()
                try {
                    call.execute().use { resp ->
                        val elapsed = (System.nanoTime() - t0) / 1_000_000L
                        if (resp.code != 206) {
                            probe.code = resp.code
                            probe.elapsedMs = elapsed
                            return@use
                        }
                        val body = resp.body
                        val buffer = okio.Buffer()
                        var remaining = PRE_RACE_BYTES + 1
                        body.source().use { source ->
                            while (remaining > 0) {
                                val read = source.read(buffer, min(remaining, 8192L))
                                if (read == -1L) break
                                remaining -= read
                            }
                        }
                        val out = buffer.readByteArray()
                        if (out.size > PRE_RACE_BYTES || out.isEmpty()) return@use
                        // A 206 without a parseable Content-Range is not a
                        // genuine partial response — skip the candidate.
                        val total =
                            parseTotalLength(resp.header("Content-Range"))
                                ?: return@use
                        if (total <= 0L) return@use
                        val multi = mutableMapOf<String, MutableList<String>>()
                        for (name in resp.headers.names()) {
                            multi[name] = resp.headers.values(name).toMutableList()
                        }
                        probe.code = 206
                        probe.bytes = out
                        probe.total = total
                        probe.responseHeaders = multi
                        probe.elapsedMs = elapsed
                    }
                } catch (e: InterruptedException) {
                    // Teardown: restore the flag and stop probing now.
                    Thread.currentThread().interrupt()
                } catch (e: Exception) {
                    // Skip candidate: timeouts/5xx/429 on a probe never throw.
                    // A torn-down probe cancels its call so nothing leaks.
                    if (isTeardown(e)) runCatching { call.cancel() }
                } finally {
                    activeCalls.remove(call)
                }
            }, "iwara-pre-race-$host").apply { isDaemon = true }
            probe.thread = thread
            thread.start()
            probe
        }
        // Bounded wait: every host shares one budget, then stragglers die.
        val deadlineNanos = System.nanoTime() + PRE_RACE_BUDGET_MS * 1_000_000L
        for (probe in probes) {
            val remainingMs = (deadlineNanos - System.nanoTime()) / 1_000_000L
            if (remainingMs <= 0L) break
            try {
                probe.thread?.join(remainingMs)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                break
            }
        }
        // Cancel every losing call immediately — including slow stragglers
        // still inside the budget — then reap them without blocking playback.
        val winner = probes
            .filter { it.code == 206 && (it.bytes?.isNotEmpty() == true) }
            .minByOrNull { it.elapsedMs }
        for (probe in probes) {
            if (probe.thread?.isAlive == true) runCatching { probe.call.cancel() }
        }
        for (probe in probes) {
            if (probe.thread?.isAlive == true) {
                try {
                    probe.thread?.join(250L)
                } catch (_: InterruptedException) {
                    // Never swallow: restore the flag so teardown propagates.
                    Thread.currentThread().interrupt()
                }
            }
        }
        if (winner == null) {
            // No winner: leave the session pristine so the normal
            // first-chunk fetch + failover runs exactly as before the race.
            return null
        }
        val losers = probes.map { it.host }.filter { it != winner.host }
        return PreRaceWin(
            host = winner.host,
            bytes = winner.bytes ?: return null,
            total = winner.total,
            responseHeaders = winner.responseHeaders,
            probedLosers = losers,
        )
    }

    /**
     * Seeds the pre-race head bytes into chunk 0: fetches only the remainder
     * from the winner and concatenates. Any failure returns null so the
     * caller falls back to a full first-chunk fetch from the winner.
     */
    internal fun assembleFirstChunk(
        raceUrl: String,
        win: PreRaceWin,
        headers: Map<String, String>,
        end: Long,
        originGen: Long? = null,
    ): ChunkFetch? {
        try {
            val head = win.bytes
            val total = win.total
            if (total != null && total in 1..head.size.toLong()) {
                return ChunkFetch(null, win.responseHeaders, head.copyOf(total.toInt()), total)
            }
            val from = head.size.toLong()
            if (from <= 0L) return null
            val winnerUrl = withHost(raceUrl, win.host)
            // The winner may differ from the raced origin: re-scope before
            // the remainder fetch instead of reusing ambient headers.
            val call = newRangeCall(headersForUrl(headers, raceUrl, winnerUrl), winnerUrl, from, end)
            trackCall(call, originGen)
            return try {
                call.execute().use { resp ->
                    val rangeStart = parseRangeStart(resp.header("Content-Range"))
                    val t = parseTotalLength(resp.header("Content-Range")) ?: total
                    val expectedTail = if (t != null && t > 0L) min(end, t - 1) - from + 1 else 0L
                    if (resp.code != 206 || rangeStart != from || t == null || t <= 0L || expectedTail <= 0L) {
                        null
                    } else {
                        val tail = readCapped(resp.body, expectedTail, slowThreshold(), null)
                        if (tail.size.toLong() != expectedTail) {
                            null
                        } else {
                            val multi = mutableMapOf<String, MutableList<String>>()
                            for (name in resp.headers.names()) {
                                multi[name] = resp.headers.values(name).toMutableList()
                            }
                            ChunkFetch(
                                resp.header("Content-Range"),
                                multi,
                                head + tail,
                                t,
                            )
                        }
                    }
                }
            } finally {
                activeCalls.remove(call)
            }
        } catch (e: Exception) {
            // Seek/close teardown propagates without burning relay fallback;
            // anything else degrades to a full first-chunk fetch.
            if (isTeardown(e)) throw e
            return null
        }
    }

    /**
     * Protocol refusal: never triggers Iwara host failover. Item 237:
     * optionally carries the typed HTTP status for diagnostics; the
     * no-failover catch path is unchanged.
     */
    internal class NoFailoverException(
        message: String,
        override val httpStatusCode: Int? = null,
    ) : IOException(message), TypedHttpStatusCause

    /**
     * Retryable range refusal (5xx/429, Iwara 403/404): a plain
     * [IOException] for catch-order purposes (never
     * [NoFailoverException]), additionally carrying its typed status.
     */
    internal class RangeStatusException(
        message: String,
        override val httpStatusCode: Int,
    ) : IOException(message), TypedHttpStatusCause

    /**
     * Mid-chunk slow drip below [SLOW_BYTES_PER_SEC]: eligible for Iwara
     * host failover exactly like a timeout (caught by the [IOException]
     * branch in [fetchChunk], never by [NoFailoverException]).
     */
    internal class SlowHostException(message: String) : IOException(message)

    /**
     * True when aborting a slow chunk body read can actually fail over:
     * an Iwara `/view` URL with an untried fallback node left. Checked on
     * every slow 8 KiB step inside [readCapped], so no point aborting when
     * there is nowhere to go.
     */
    internal fun isSlowAbortAvailable(url: String, attemptedHost: String?): Boolean {
        // A relayed URL dripping below threshold must abort fast into
        // SlowHostException (then the bounded relay retry), not stall out
        // the read timeout — but only while no direct override is pinned.
        if (relayDirectUrl(url) != null) return failoverSession.directOverride() == null
        if (attemptedHost == null || !isIwaraHost(attemptedHost)) return false
        if (!url.contains("/view")) return false
        return failoverSession.hasUntriedFallback()
    }

    /**
     * Builds one Range GET. Contract: [headers] must already be
     * origin-scoped for [url] ([headersForUrl]) — this helper attaches
     * headers verbatim and never re-scopes, so every caller must scope
     * first. Redirect hops are re-scoped by the shared
     * [VideoHttpClient][id.nhasix.kuron_native.kuron_native.download.VideoHttpClient]
     * interceptor, never here.
     */
    private fun newRangeCall(
        headers: Map<String, String>,
        url: String,
        start: Long,
        end: Long,
    ): Call {
        val builder = Request.Builder().url(url)
        for ((k, v) in headers) builder.header(k, v)
        builder.header("Range", "bytes=$start-$end")
        return client.newCall(builder.build())
    }

    /**
     * Reads at most [maxBytes] body bytes, then closes. Throws instead of
     * growing unbounded when a server ignores the Range and streams the
     * whole file (the OOM this transport exists to prevent). Callers verify
     * the exact expected length and reject short reads as truncated.
     */
    private fun readCapped(
        body: ResponseBody?,
        maxBytes: Long,
        slowThresholdBytesPerSec: Long,
        slowAbort: (() -> Boolean)? = null,
    ): ByteArray {
        if (body == null) return ByteArray(0)
        body.use { b ->
            val source = b.source()
            val buffer = okio.Buffer()
            var remaining = maxBytes + 1 // +1 detects overflow
            val t0 = System.nanoTime()
            var readSoFar = 0L
            while (remaining > 0) {
                val read = source.read(buffer, min(remaining, 8192L))
                if (read == -1L) break
                remaining -= read
                readSoFar += read
                if (slowAbort != null) {
                    val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
                    if (elapsedMs >= SLOW_ABORT_MIN_MS &&
                        readSoFar * 1000L / elapsedMs < slowThresholdBytesPerSec &&
                        slowAbort()
                    ) {
                        throw SlowHostException(
                            "slow drip: $readSoFar B in ${elapsedMs}ms",
                        )
                    }
                }
            }
            val out = buffer.readByteArray()
            if (out.size > maxBytes) {
                throw IOException("range overflow: ${out.size} > $maxBytes")
            }
            return out
        }
    }

    private fun parseTotalLength(contentRange: String?): Long? {
        // "bytes 0-1048575/12345678" → 12345678; "bytes */1234" → 1234.
        if (contentRange.isNullOrBlank()) return null
        val total = contentRange.substringAfterLast('/', "").trim()
        if (total.isEmpty() || total == "*") return null
        return total.toLongOrNull()
    }

    private fun parseRangeStart(contentRange: String?): Long? {
        // "bytes 0-1048575/12345678" → 0; absent/garbage → null.
        if (contentRange.isNullOrBlank()) return null
        val range = contentRange.substringBefore('/', "").substringAfter(' ', "")
        return range.substringBefore('-', "").trim().toLongOrNull()
    }
}

/**
 * Factory for [RangeChunkedDataSource] that tracks every instance it hands
 * out so the hosting activity can force-close them (leak backup — ExoPlayer
 * already closes each source after use).
 *
 * Owns the [IwaraFailoverSession] for one playback session: every instance
 * created here shares it, so `moov` seeks and `CacheDataSource` fragment
 * re-opens keep the fast Iwara node instead of resetting to the slow origin.
 */
@UnstableApi
internal class RangeChunkedDataSourceFactory(
    private val client: OkHttpClient,
    private val defaultRequestProperties: Map<String, String> = emptyMap(),
    /**
     * Item 120 — selected stream height: scales the slow-node threshold
     * (`<= 540p` → 250 kB/s, `>= 720p` / `Source` / null → 750 kB/s).
     */
    internal val qualityHeight: Int? = null,
    /**
     * Item 120 — per-source Iwara fallback nodes
     * (`api.images.cdnFallbackHosts`); empty falls back to the transport
     * default (`mikoto`/`hime`).
     */
    fallbackHosts: List<String> = RangeChunkedDataSource.IWARA_FALLBACK_HOSTS,
    /**
     * Stall exclusions carried across an in-session recovery reload: hosts
     * the watchdog already attributed a stall to. Seeded into the new
     * session so the refreshed source never re-selects or re-pins them.
     * Empty on every genuinely new video/session — never persisted.
     */
    excludedHosts: Set<String> = emptySet(),
) : DataSource.Factory {

    internal val cdnFallbackHosts: List<String> =
        fallbackHosts.map { it.trim().lowercase() }
            .filter { it.isNotEmpty() }.distinct()
            .ifEmpty { RangeChunkedDataSource.IWARA_FALLBACK_HOSTS }

    private val live: MutableSet<RangeChunkedDataSource> =
        Collections.synchronizedSet(mutableSetOf())

    internal val failoverSession = IwaraFailoverSession(cdnFallbackHosts).also {
        it.seedExcluded(excludedHosts)
    }

    /**
     * Immediate stall failover for the active route: unpins the slow mirror
     * and records it in the session exclusion set. Call [closeAll] right
     * after (or rely on the activity's source replace) to cancel the
     * blocked request without waiting for the old chunk to finish; stale
     * in-flight failures can no longer re-pin the abandoned host.
     * Returns the abandoned host for the activity to carry across the
     * recovery reload, or null when no route was active.
     */
    fun excludeSlowRoute(): String? = failoverSession.abandonSlowRoute()

    private val genLock = Any()
    private var factoryGeneration = 0L

    /** Generation bumped by [closeAll]; stale windows must not repopulate. */
    internal fun currentFactoryGeneration(): Long = synchronized(genLock) {
        factoryGeneration
    }

    /**
     * Chunks shared across this session's data sources, keyed by
     * ([ChunkKey]) stream + aligned chunk index. `CacheDataSource` creates a
     * fresh source per fragment re-open (5 MiB boundary, `moov` seek);
     * without sharing, prefetched chunks are discarded on every boundary.
     * Bounded LRU ([MAX_SHARED_CHUNKS]); cleared in [closeAll].
     */
    internal val sharedChunks: MutableMap<ChunkKey, ByteArray> =
        Collections.synchronizedMap(
            object : LinkedHashMap<ChunkKey, ByteArray>(16, 0.75f, true) {
                override fun removeEldestEntry(
                    eldest: MutableMap.MutableEntry<ChunkKey, ByteArray>,
                ): Boolean = size > MAX_SHARED_CHUNKS
            },
        )

    override fun createDataSource(): RangeChunkedDataSource {
        val factory = this@RangeChunkedDataSourceFactory
        val source = object : RangeChunkedDataSource(client, defaultRequestProperties, failoverSession, sharedChunks, factory) {
            override fun close() {
                try {
                    super.close()
                } finally {
                    live.remove(this)
                }
            }
        }
        live.add(source)
        return source
    }

    /** Cancels and drops every outstanding source. Idempotent. */
    fun closeAll() {
        val snapshot: List<RangeChunkedDataSource>
        synchronized(live) {
            snapshot = live.toList()
            live.clear()
        }
        for (source in snapshot) runCatching { source.close() }
        synchronized(genLock) { factoryGeneration++ }
        sharedChunks.clear()
    }

    companion object {
        /** Shared LRU chunk budget across one session's data sources. */
        const val MAX_SHARED_CHUNKS = 8
    }
}
