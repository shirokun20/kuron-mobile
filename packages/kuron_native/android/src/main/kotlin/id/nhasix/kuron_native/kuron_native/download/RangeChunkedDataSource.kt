package id.nhasix.kuron_native.kuron_native.download

import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.ResponseBody
import java.io.IOException
import java.io.InterruptedIOException
import java.util.Collections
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
 * `open()` first sends a 1-byte probe at the requested position to learn the
 * total, then fetches the aligned chunk containing it — never an unaligned
 * slice, never an unbounded `dataSpec.length`. `read()` indexing via
 * `(readPosition % CHUNK_SIZE)` therefore always matches the stored buffer,
 * including non-aligned seeks such as the `moov` atom read near EOF.
 *
 * - Falls back to a plain [OkHttpDataSource] when the server answers without
 *   `206 Partial Content`, reports no usable total, or ignores the requested
 *   range (misaligned `Content-Range`). HLS/DASH never reach here — the
 *   activity routes only `progressive` entries to this factory.
 * - `moov`-atom seeks near EOF only fetch the chunks they touch: the prefetch
 *   window extends forward from the read position and is clamped to the total
 *   length, never prefetched from EOF backwards.
 * - A new [open] with a position outside the current window (seek gap)
 *   cancels pending prefetch jobs and resets the window.
 * - [close] is idempotent, calls `transferEnded()` only when a transfer was
 *   started, and cancels every prefetch job and every in-flight OkHttp [Call].
 */
@UnstableApi
internal open class RangeChunkedDataSource(
    private val client: OkHttpClient,
    private val defaultRequestProperties: Map<String, String> = emptyMap(),
) : BaseDataSource(true) {

    companion object {
        /** Fixed slice size: 1 MiB. */
        const val CHUNK_SIZE: Long = 1024L * 1024L

        /** Max chunks buffered — bounds memory to ~5 MiB. */
        private const val MAX_WINDOW_CHUNKS = 5

        /** Max concurrent Range workers (demand + prefetch share this). */
        private const val MAX_CONCURRENT_FETCH = 3

        private val UNSET: Long = C.LENGTH_UNSET.toLong()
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
    // Chunk indices with a prefetch already running. Guarded by [lock].
    private val inFlight = mutableSetOf<Long>()
    // Chunk index currently being copied out in read(); never evicted.
    private var pinnedIndex: Long? = null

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
            inFlight.clear()
            pinnedIndex = null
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
            // 1-byte probe at the read position: learns the total while
            // keeping every stored fetch aligned. 200/non-rangeable (or an
            // unusable total) → plain streaming fallback below.
            val totalProbe = executeRange(headers, pos, pos)
            val total = parseTotalLength(totalProbe.contentRange)
            val probeHeaders = totalProbe.headers
            totalProbe.body?.close()
            if (totalProbe.code != 206 || total == null || total <= 0L) {
                return openFallback(dataSpec, headers)
            }
            if (pos >= total) {
                // Seek at/past EOF (e.g. zero-length tail read): nothing to do.
                synchronized(lock) {
                    totalLength = total
                    responseHeaders = probeHeaders
                    bytesRemaining = 0L
                }
                markTransferStarted(dataSpec)
                return 0L
            }
            // Strictly aligned fetch containing the requested position.
            val index = pos / CHUNK_SIZE
            val start = index * CHUNK_SIZE
            val end = min(start + CHUNK_SIZE - 1, total - 1)
            val chunkProbe = executeRange(headers, start, end)
            if (chunkProbe.code != 206 ||
                parseRangeStart(chunkProbe.contentRange) != start
            ) {
                // Server ignores ranges: never store an unaligned response.
                chunkProbe.body?.close()
                return openFallback(dataSpec, headers)
            }
            val bytes = readCapped(chunkProbe.body, end - start + 1)
            synchronized(lock) {
                totalLength = total
                responseHeaders = chunkProbe.headers
                bytesRemaining = if (dataSpec.length != UNSET) {
                    min(dataSpec.length, total - pos).coerceAtLeast(0L)
                } else {
                    (total - pos).coerceAtLeast(0L)
                }
                putChunkLocked(index, bytes)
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
        val delegate = OkHttpDataSource.Factory(client).apply {
            if (headers.isNotEmpty()) setDefaultRequestProperties(headers)
        }.createDataSource()
        // Throws on connect failure: the catch in open() restores closed-state.
        val opened = delegate.open(dataSpec)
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
            inFlight.clear()
            pinnedIndex = null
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
     * Blocking demand fetch on the loader thread. Shares [ioPermits] with
     * prefetch so total concurrency stays ≤ [MAX_CONCURRENT_FETCH]; the
     * permit is always released in `finally`, and [close] cancels the
     * underlying [Call] instead of waiting — no latch, no deadlock.
     * Returns null only at EOF (or after close()).
     */
    private fun fetchDemand(index: Long): ByteArray? {
        val (start, end) = chunkRange(index)
        if (end < start) return null
        val headers = synchronized(lock) {
            val spec = dataSpec ?: return null
            defaultRequestProperties + spec.httpRequestHeaders
        }
        try {
            ioPermits.acquire()
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            throw InterruptedIOException("interrupted range fetch")
        }
        try {
            return fetchBytes(headers, start, end, index, store = true)
        } finally {
            ioPermits.release()
        }
    }

    /**
     * Prefetches the window ahead of the read position: at most
     * [MAX_WINDOW_CHUNKS] chunks total, clamped to the known length so a
     * `moov` seek near EOF fetches ~1 chunk instead of the file tail.
     * Every path — success, failure, or [CancellationException] — releases
     * its permit and clears its in-flight mark in `finally`.
     */
    private fun kickPrefetch() {
        val total = synchronized(lock) { totalLength }
        if (total == UNSET || total <= 0L) return
        val base = chunkIndexOf(readPosition())
        val lastIndex = (total - 1) / CHUNK_SIZE
        val targets = mutableListOf<Long>()
        synchronized(lock) {
            var i = base + 1
            // Bounded loop: at most MAX_WINDOW_CHUNKS iterations.
            while (i <= lastIndex && targets.size < MAX_WINDOW_CHUNKS - 1) {
                if (!chunks.containsKey(i) && inFlight.add(i)) targets.add(i)
                i++
            }
            // Prune dead jobs; also bounded (≤ window size).
            windowJobs = windowJobs.filterTo(mutableListOf()) { it.isActive }
        }
        for (index in targets) {
            val job = ioScope.launch {
                var acquired = false
                try {
                    withContext(Dispatchers.IO) {
                        ioPermits.acquire()
                        acquired = true
                    }
                    ensureActive()
                    val (start, end) = chunkRange(index)
                    val headers = synchronized(lock) {
                        val spec = dataSpec ?: return@launch
                        defaultRequestProperties + spec.httpRequestHeaders
                    }
                    ensureActive()
                    fetchBytes(headers, start, end, index, store = true)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    // Best-effort: demand fetch retries on read().
                } catch (_: Exception) {
                    // Best-effort: demand fetch retries on read().
                } finally {
                    if (acquired) ioPermits.release()
                    synchronized(lock) { inFlight.remove(index) }
                }
            }
            synchronized(lock) { windowJobs.add(job) }
        }
    }

    /**
     * Executes one Range GET and optionally stores the body as [index].
     * Returns null body bytes only when the server short-reads past EOF.
     */
    private fun fetchBytes(
        headers: Map<String, String>,
        start: Long,
        end: Long,
        index: Long,
        store: Boolean,
    ): ByteArray? {
        val probe = executeRange(headers, start, end)
        if (probe.code != 206) {
            probe.body?.close()
            throw IOException("unexpected range response ${probe.code}")
        }
        if (parseRangeStart(probe.contentRange) != start) {
            probe.body?.close()
            throw IOException("misaligned range response for chunk $index")
        }
        val bytes = readCapped(probe.body, end - start + 1)
        if (store && bytes.isNotEmpty()) {
            synchronized(lock) { putChunkLocked(index, bytes) }
        }
        return bytes.takeIf { it.isNotEmpty() }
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
        inFlight.clear()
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

    private data class RangeProbe(
        val code: Int,
        val contentRange: String?,
        val headers: Map<String, List<String>>,
        val body: ResponseBody?,
    )

    private fun executeRange(
        headers: Map<String, String>,
        start: Long,
        end: Long,
    ): RangeProbe {
        val spec = synchronized(lock) { dataSpec }
            ?: throw IOException("no DataSpec")
        val builder = Request.Builder().url(spec.uri.toString())
        for ((k, v) in headers) builder.header(k, v)
        builder.header("Range", "bytes=$start-$end")
        val call = client.newCall(builder.build())
        synchronized(activeCalls) { activeCalls.add(call) }
        try {
            val response = call.execute()
            val multiHeaders = mutableMapOf<String, MutableList<String>>()
            for (name in response.headers.names()) {
                multiHeaders[name] = response.headers.values(name).toMutableList()
            }
            val code = response.code
            val contentRange = response.header("Content-Range")
            return RangeProbe(code, contentRange, multiHeaders, response.body)
        } finally {
            synchronized(activeCalls) { activeCalls.remove(call) }
        }
    }

    /**
     * Reads at most [maxBytes] body bytes, then closes. Throws instead of
     * growing unbounded when a server ignores the Range and streams the
     * whole file (the OOM this transport exists to prevent).
     */
    private fun readCapped(body: ResponseBody?, maxBytes: Long): ByteArray {
        if (body == null) return ByteArray(0)
        body.use { b ->
            val source = b.source()
            val buffer = okio.Buffer()
            var remaining = maxBytes + 1 // +1 detects overflow
            while (remaining > 0) {
                val read = source.read(buffer, min(remaining, 8192L))
                if (read == -1L) break
                remaining -= read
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
 */
@UnstableApi
internal class RangeChunkedDataSourceFactory(
    private val client: OkHttpClient,
    private val defaultRequestProperties: Map<String, String> = emptyMap(),
) : DataSource.Factory {

    private val live: MutableSet<RangeChunkedDataSource> =
        Collections.synchronizedSet(mutableSetOf())

    override fun createDataSource(): RangeChunkedDataSource {
        val source = object : RangeChunkedDataSource(client, defaultRequestProperties) {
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
