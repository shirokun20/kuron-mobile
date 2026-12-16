package id.nhasix.kuron_native.kuron_native.download

import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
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
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Semaphore
import kotlin.math.min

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
internal class IwaraFailoverSession {
    private val lock = Any()
    private var baseHost: String? = null
    private var hostOverride: String? = null
    private val triedHosts = mutableSetOf<String>()

    fun override(): String? = synchronized(lock) { hostOverride }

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

    fun hasUntriedFallback(): Boolean = synchronized(lock) {
        RangeChunkedDataSource.IWARA_FALLBACK_HOSTS.any { it !in triedHosts }
    }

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
                triedHosts,
            ) ?: return null
            if (next != active) {
                triedHosts.add(next)
                hostOverride = next
            }
            return next
        }
}

@UnstableApi
internal open class RangeChunkedDataSource(
    private val client: OkHttpClient,
    private val defaultRequestProperties: Map<String, String> = emptyMap(),
    private val failoverSession: IwaraFailoverSession = IwaraFailoverSession(),
) : BaseDataSource(true) {

    companion object {
        /** Fixed slice size: 1 MiB. */
        const val CHUNK_SIZE: Long = 1024L * 1024L

        /** Max chunks buffered — bounds memory to ~5 MiB. */
        private const val MAX_WINDOW_CHUNKS = 5

        /**
         * Max concurrent Range workers (demand + prefetch share this).
         * Kept at 2 so prefetch never splits HTTP/2 bandwidth 3 ways or
         * starves a demand fetch.
         */
        private const val MAX_CONCURRENT_FETCH = 2

        /** Chunks prefetched ahead of the read position. */
        private const val PREFETCH_AHEAD_CHUNKS = 2

        private const val TAG = "RangeChunked"

        /**
         * Fast Iwara CDN nodes, tried in order when the origin host stalls.
         * Hosts are lowercase; keep them that way ([triedHosts] compares
         * lowercased host strings).
         */
        internal val IWARA_FALLBACK_HOSTS = listOf("mikoto.iwara.tv", "hime.iwara.tv")

        /** Below this throughput over at least [SLOW_MIN_MS], the node is slow. */
        private const val SLOW_BYTES_PER_SEC = 80_000L
        private const val SLOW_MIN_MS = 1_500L

        /**
         * Mid-chunk slow-drip abort: [readCapped] throws [SlowHostException]
         * once a chunk body reads below [SLOW_BYTES_PER_SEC] for at least
         * this long, failing over ~2s in instead of riding a 1 MiB drip or
         * waiting out the 12s read timeout.
         */
        private const val SLOW_ABORT_MIN_MS = 2_000L

        private val UNSET: Long = C.LENGTH_UNSET.toLong()

        internal fun hostOf(url: String): String? =
            runCatching { url.toHttpUrl().host.lowercase() }.getOrNull()

        internal fun isIwaraHost(host: String): Boolean =
            host == "iwara.tv" || host.endsWith(".iwara.tv")

        /** Rewrites only the host, preserving exact path and query params. */
        internal fun withHost(url: String, newHost: String): String =
            runCatching {
                url.toHttpUrl().newBuilder().host(newHost).build().toString()
            }.getOrDefault(url)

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
    ): String? {
        if (attemptedHost != activeHost) return activeHost
        return IWARA_FALLBACK_HOSTS.firstOrNull { it !in tried }
    }
    }

    private val lock = Any()
    private val activeCalls: MutableSet<Call> =
        Collections.synchronizedSet(mutableSetOf())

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
                fetchChunk(headers, start, end, index, null)
            } catch (e: IOException) {
                // First chunk unusable (truncated, refused range, ...):
                // plain streaming can still play it.
                Log.w(TAG, "first chunk $index failed, streaming fallback", e)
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
                putChunkLocked(index, fetched.bytes)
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
        // A chunked attempt may already have failed over: stream from the
        // live node, never back on the original dead host.
        val effective = synchronized(lock) {
            val override = failoverSession.override()
            if (override == null) {
                dataSpec
            } else {
                dataSpec.withUri(
                    android.net.Uri.parse(withHost(dataSpec.uri.toString(), override)),
                )
            }
        }
        val delegate = OkHttpDataSource.Factory(client).apply {
            if (headers.isNotEmpty()) setDefaultRequestProperties(headers)
        }.createDataSource()
        // Throws on connect failure: the catch in open() restores closed-state.
        val opened = delegate.open(effective)
        synchronized(lock) {
            fallback = delegate
            bytesRemaining = opened
        }
        return opened
    }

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
        try {
            val chunkOffset = (readPosition() % CHUNK_SIZE).toInt()
            val inChunk = chunk.size - chunkOffset
            if (inChunk <= 0) return C.RESULT_END_OF_INPUT
            val remaining = synchronized(lock) { bytesRemaining }
            val count = min(min(inChunk.toLong(), length.toLong()), remaining).toInt()
            if (count <= 0) return C.RESULT_END_OF_INPUT
            chunk.copyInto(buffer, offset, chunkOffset, chunkOffset + count)
            synchronized(lock) {
                readPosition += count
                bytesRemaining -= count
            }
            bytesTransferred(count)
            return count
        } finally {
            synchronized(lock) {
                if (pinnedIndex == chunkIndex) pinnedIndex = null
            }
            kickPrefetch()
        }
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
            gen = generation
            val base = readPosition / CHUNK_SIZE
            val lastIndex = (total - 1) / CHUNK_SIZE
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
                    Log.w(TAG, "prefetch chunk $index failed", e)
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

    private data class ChunkFetch(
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
     * truncated chunk. Only network/timeout/5xx failures advance the Iwara
     * [hostOverride]; protocol refusals (non-206 2xx/4xx, misaligned or
     * total-less responses) throw [NoFailoverException] and never switch
     * hosts.
     */
    private fun fetchChunk(
        headers: Map<String, String>,
        start: Long,
        end: Long,
        index: Long,
        totalHint: Long?,
    ): ChunkFetch {
        var attempts = 0
        while (true) {
            val url: String
            val attemptedHost: String?
            synchronized(lock) {
                url = currentRequestUrlLocked()
                attemptedHost = hostOf(url)
            }
            val t0 = System.nanoTime()
            val call = newRangeCall(headers, url, start, end)
            // Tracked across execute() AND body streaming so close() aborts
            // a stalled readCapped() immediately instead of waiting out the
            // read timeout.
            synchronized(activeCalls) { activeCalls.add(call) }
            try {
                val response = call.execute()
                response.use { resp ->
                    val code = resp.code
                    val contentRange = resp.header("Content-Range")
                    if (code != 206) {
                        // A 5xx may be node-local: eligible for failover. A
                        // 200/4xx means the route itself refuses ranges —
                        // retrying another node cannot help.
                        if (code in 500..599) {
                            throw IOException(
                                "range response $code for chunk $index",
                            )
                        }
                        throw NoFailoverException(
                            "unexpected range response $code for chunk $index",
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
                    // stream dripping below 80 KB/s fails over ~2s in via
                    // SlowHostException instead of riding the full 1 MiB
                    // drip or waiting out the 12s read timeout.
                    val bytes = readCapped(resp.body, expected) {
                        isSlowAbortAvailable(url, attemptedHost)
                    }
                    if (bytes.size.toLong() != expected) {
                        throw IOException(
                            "truncated chunk $index: got ${bytes.size}, expected $expected",
                        )
                    }
                    val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
                    noteChunkStats(index, bytes.size.toLong(), elapsedMs, attemptedHost)
                    val multiHeaders = mutableMapOf<String, MutableList<String>>()
                    for (name in resp.headers.names()) {
                        multiHeaders[name] = resp.headers.values(name).toMutableList()
                    }
                    return ChunkFetch(contentRange, multiHeaders, bytes, total)
                }
            } catch (e: NoFailoverException) {
                Log.w(TAG, "chunk $index fetch failed", e)
                throw e
            } catch (e: IOException) {
                // Only the attempt running on the active host may advance the
                // override: a concurrent chunk failing on a stale host
                // retries the current host instead of double-advancing past
                // mikoto.iwara.tv.
                val next = synchronized(lock) { tryFailoverLocked(attemptedHost) }
                if (next == null || attempts >= IWARA_FALLBACK_HOSTS.size + 1) {
                    Log.w(TAG, "chunk $index fetch failed", e)
                    throw e
                }
                attempts++
                Log.w(TAG, "chunk $index fetch failed, failing over to $next", e)
            } finally {
                synchronized(activeCalls) { activeCalls.remove(call) }
            }
        }
    }

    /** Request URL with the active session Iwara override applied, if any. */
    private fun currentRequestUrlLocked(): String {
        val base = dataSpec?.uri?.toString() ?: throw IOException("no DataSpec")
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
    private fun tryFailoverLocked(attemptedHost: String?): String? {
        if (closed || attemptedHost == null || !isIwaraHost(attemptedHost)) return null
        if (dataSpec?.uri?.toString() == null) return null
        // Active-host resolution and advance are atomic inside the session:
        // no override snapshot is taken outside its lock.
        return failoverSession.tryAdvance(attemptedHost)
    }

    private fun noteChunkStats(
        index: Long,
        bytes: Long,
        elapsedMs: Long,
        attemptedHost: String?,
    ) {
        val bps = if (elapsedMs > 0L) bytes * 1000L / elapsedMs else Long.MAX_VALUE
        val via = synchronized(lock) { failoverSession.override() }
        Log.d(TAG, "chunk $index: $bytes B in ${elapsedMs}ms (${bps}B/s via ${via ?: "origin"})")
        if (elapsedMs >= SLOW_MIN_MS && bps < SLOW_BYTES_PER_SEC) {
            // Same guarded path as failures: non-Iwara hosts never rewrite
            // to mikoto, and staleness is resolved atomically in-session.
            val next = synchronized(lock) { tryFailoverLocked(attemptedHost) }
            if (next != null) {
                Log.w(TAG, "chunk $index slow (${bps}B/s over ${elapsedMs}ms), switched to $next")
            }
        }
    }

    private fun putChunkLocked(index: Long, bytes: ByteArray) {
        chunks[index] = bytes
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
        val snapshot: List<Call>
        synchronized(activeCalls) {
            snapshot = activeCalls.toList()
            activeCalls.clear()
        }
        for (call in snapshot) {
            runCatching { call.cancel() }
        }
    }

    /** Protocol refusal: never triggers Iwara host failover. */
    private class NoFailoverException(message: String) : IOException(message)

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
    private fun isSlowAbortAvailable(url: String, attemptedHost: String?): Boolean {
        if (attemptedHost == null || !isIwaraHost(attemptedHost)) return false
        if (!url.contains("/view")) return false
        return failoverSession.hasUntriedFallback()
    }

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
                        readSoFar * 1000L / elapsedMs < SLOW_BYTES_PER_SEC &&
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
) : DataSource.Factory {

    private val live: MutableSet<RangeChunkedDataSource> =
        Collections.synchronizedSet(mutableSetOf())

    internal val failoverSession = IwaraFailoverSession()

    override fun createDataSource(): RangeChunkedDataSource {
        val source = object : RangeChunkedDataSource(client, defaultRequestProperties, failoverSession) {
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
    }
}
