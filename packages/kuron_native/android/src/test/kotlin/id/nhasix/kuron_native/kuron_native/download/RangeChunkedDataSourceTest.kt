package id.nhasix.kuron_native.kuron_native.download

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import okhttp3.Dns
import okhttp3.OkHttpClient
import org.mockito.Mockito
import java.io.BufferedReader
import java.io.IOException
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Collections
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/**
 * RangeChunkedDataSource regression tests with zero external deps — the HTTP
 * origin is a minimal [ServerSocket] loopback server.
 *
 * Covers the review findings: strictly aligned chunk fetches on unaligned
 * opens (incl. a `moov`-style tail read), plain-streaming fallback + idempotent
 * double-close without NPE, prompt cancellation without deadlock, coalesced
 * in-flight fetches, no 1-byte probe, truncated-body rejection, and Iwara CDN
 * node auto-fallback.
 */
@androidx.media3.common.util.UnstableApi
class RangeChunkedDataSourceTest {

    companion object {
        private const val CHUNK = 1024L * 1024L
        private const val TOTAL = 3L * 1024L * 1024L
    }

    private data class FakeResponse(
        val code: Int,
        val reason: String,
        val headers: Map<String, String>,
        val body: ByteArray,
        val advertisedLength: Int? = null,
    )

    /** Minimal HTTP/1.1 origin speaking 206/200 + connection-close. */
    private class LoopbackOrigin(
        val content: ByteArray,
        val rangesSeen: MutableList<String>,
        val honorRange: Boolean,
    ) {
        private val socket =
            ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        val port: Int = socket.localPort

        val hostHeaders: MutableList<String> =
            Collections.synchronizedList(mutableListOf())
        val requestLines: MutableList<String> =
            Collections.synchronizedList(mutableListOf())

        /** Extra sleep before answering a range, by (start, end). Test-only. */
        @Volatile
        var delayMsFor: ((Long, Long) -> Long)? = null

        /** Hosts (without port) whose connections stall past client timeouts. */
        val hangHosts: MutableSet<String> =
            Collections.synchronizedSet(mutableSetOf())

        /**
         * Hosts answered with a slow drip (~16 KiB/s: 8 KiB every 500 ms)
         * instead of the full body at once. Drives the mid-chunk slow abort
         * without tripping the client read timeout (use a long one).
         */
        val slowDripHosts: MutableSet<String> =
            Collections.synchronizedSet(mutableSetOf())

        /** Range starts answered with a truncated body (full Content-Range). */
        val truncateStarts: MutableSet<Long> =
            Collections.synchronizedSet(mutableSetOf())

        /** Hostname -> HTTP status served for Range requests (e.g. 500/404). */
        val failStatusHosts: MutableMap<String, Int> =
            Collections.synchronizedMap(mutableMapOf())

        /** Range starts the [failStatusHosts] override applies to. */
        val failStatusStarts: MutableSet<Long> =
            Collections.synchronizedSet(mutableSetOf())

        /** Hosts served `200 + full body` even for Range requests. */
        val ignoreRangeHosts: MutableSet<String> =
            Collections.synchronizedSet(mutableSetOf())

        /**
         * Range starts answered with a lying short span: `Content-Range`
         * covers only the first 100 bytes of the requested chunk span.
         */
        val shortSpanStarts: MutableSet<Long> =
            Collections.synchronizedSet(mutableSetOf())

        /**
         * Range starts that send headers + 1 KiB then stall mid-body past any
         * client read timeout.
         */
        val stallMidBodyStarts: MutableSet<Long> =
            Collections.synchronizedSet(mutableSetOf())

        @Volatile
        private var running = true
        private val acceptThread = thread(isDaemon = true, name = "fake-origin") {
            while (running) {
                try {
                    val client = socket.accept()
                    thread(isDaemon = true) {
                        runCatching { serve(client) }
                    }
                } catch (_: Exception) {
                    // Closed during stop().
                }
            }
        }

        private fun hostNameOf(hostHeader: String): String =
            hostHeader.substringBefore(':').trim().lowercase()

        private fun serve(client: Socket) {
            client.use { sock ->
                val reader: BufferedReader =
                    BufferedReader(InputStreamReader(sock.getInputStream()))
                val requestLine = reader.readLine() ?: return
                var range: String? = null
                var host = ""
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    if (line.startsWith("Range:", ignoreCase = true)) {
                        range = line.substringAfter(':').trim()
                    }
                    if (line.startsWith("Host:", ignoreCase = true)) {
                        host = line.substringAfter(':').trim()
                    }
                }
                requestLines.add(requestLine)
                hostHeaders.add(host)
                val hostName = hostNameOf(host)
                if (hangHosts.contains(hostName)) {
                    // Stalled CDN node: hold the socket past the client read
                    // timeout so the fetch fails over to the next host.
                    Thread.sleep(10_000)
                    return
                }
                val out = sock.getOutputStream()
                val match = Regex("""bytes=(\d+)-(\d+)""").find(range.orEmpty())
                val ranged = honorRange && match != null &&
                    !ignoreRangeHosts.contains(hostName)
                if (ranged) {
                    val start = requireNotNull(match).groupValues[1].toLong()
                        .coerceAtMost(content.size - 1L)
                    val end = match.groupValues[2].toLong()
                        .coerceAtMost(content.size - 1L)
                    delayMsFor?.invoke(start, end)?.let { if (it > 0L) Thread.sleep(it) }
                    val status = failStatusHosts[hostName]
                        ?.takeIf { start in failStatusStarts }
                    if (status != null && status != 206) {
                        rangesSeen.add("$start-$end")
                        out.write(
                            "HTTP/1.1 $status Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                                .toByteArray(Charsets.US_ASCII),
                        )
                        out.flush()
                        return
                    }
                    if (start in shortSpanStarts) {
                        // Lying short span: fewer bytes than the requested
                        // chunk span, with a matching short Content-Range.
                        val shortEnd = minOf(start + 99, end)
                        rangesSeen.add("$start-$shortEnd")
                        val slice = content.copyOfRange(start.toInt(), (shortEnd + 1).toInt())
                        val head = buildString {
                            append("HTTP/1.1 206 Partial Content\r\n")
                            append("Content-Length: ${slice.size}\r\n")
                            append("Connection: close\r\n")
                            append("Accept-Ranges: bytes\r\n")
                            append("Content-Range: bytes $start-$shortEnd/${content.size}\r\n")
                            append("\r\n")
                        }
                        out.write(head.toByteArray(Charsets.US_ASCII))
                        out.write(slice)
                        out.flush()
                        return
                    }
                    rangesSeen.add("$start-$end")
                    val slice = content.copyOfRange(start.toInt(), (end + 1).toInt())
                    if (hostName in slowDripHosts) {
                        val head = buildString {
                            append("HTTP/1.1 206 Partial Content\r\n")
                            append("Content-Length: ${slice.size}\r\n")
                            append("Connection: close\r\n")
                            append("Accept-Ranges: bytes\r\n")
                            append("Content-Range: bytes $start-$end/${content.size}\r\n")
                            append("\r\n")
                        }
                        out.write(head.toByteArray(Charsets.US_ASCII))
                        out.flush()
                        // Slow drip: the client must abort via
                        // SlowHostException (~2s) instead of riding this.
                        // Broken pipe after the abort ends the writes.
                        var off = 0
                        while (off < slice.size) {
                            val n = minOf(8192, slice.size - off)
                            out.write(slice, off, n)
                            out.flush()
                            off += n
                            Thread.sleep(500)
                        }
                        return
                    }
                    val truncated = truncateStarts.contains(start)
                    val body = if (truncated) {
                        slice.copyOf(minOf(64 * 1024, slice.size))
                    } else {
                        slice
                    }
                    val head = buildString {
                        append("HTTP/1.1 206 Partial Content\r\n")
                        append("Content-Length: ${slice.size}\r\n")
                        append("Connection: close\r\n")
                        append("Accept-Ranges: bytes\r\n")
                        append("Content-Range: bytes $start-$end/${content.size}\r\n")
                        append("\r\n")
                    }
                    out.write(head.toByteArray(Charsets.US_ASCII))
                    if (start in stallMidBodyStarts) {
                        // Headers + 1 KiB, then stall past any client read
                        // timeout: only a Call tracked across execute() AND
                        // streaming lets close() abort this.
                        out.write(body, 0, minOf(1024, body.size))
                        out.flush()
                        Thread.sleep(15_000)
                        return
                    }
                    out.write(body)
                    out.flush()
                    return
                }
                // No Range (or range-ignoring origin/host): 200 + full body.
                val response = FakeResponse(200, "OK", emptyMap(), content)
                val head = buildString {
                    append("HTTP/1.1 ${response.code} ${response.reason}\r\n")
                    append("Content-Length: ${response.advertisedLength ?: response.body.size}\r\n")
                    append("Connection: close\r\n")
                    for ((name, value) in response.headers) {
                        append("$name: $value\r\n")
                    }
                    append("\r\n")
                }
                out.write(head.toByteArray(Charsets.US_ASCII))
                out.write(response.body)
                out.flush()
            }
        }

        fun stop() {
            running = false
            runCatching { socket.close() }
            acceptThread.join(TimeUnit.SECONDS.toMillis(5))
        }
    }

    private lateinit var content: ByteArray
    private lateinit var origin: LoopbackOrigin
    private lateinit var baseUrl: String
    private val requestedRanges: MutableList<String> =
        Collections.synchronizedList(mutableListOf())

    private fun mockUri(url: String): Uri {
        val uri = Mockito.mock(Uri::class.java)
        Mockito.`when`(uri.toString()).thenReturn(url)
        return uri
    }

    private fun newSource(client: OkHttpClient = OkHttpClient()): RangeChunkedDataSource =
        RangeChunkedDataSource(client)

    private fun iwaraClient(): OkHttpClient {
        val fakeDns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv")) {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        return OkHttpClient.Builder()
            .dns(fakeDns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(2, TimeUnit.SECONDS)
            .build()
    }

    private fun readFully(source: RangeChunkedDataSource, length: Long): ByteArray {
        val out = ByteArray(length.toInt())
        var filled = 0
        while (filled < out.size) {
            val n = source.read(out, filled, out.size - filled)
            if (n == C.RESULT_END_OF_INPUT) break
            filled += n
        }
        return if (filled == out.size) out else out.copyOf(filled)
    }

    @BeforeTest
    fun setUp() {
        content = ByteArray(TOTAL.toInt()) { (it % 251).toByte() }
        requestedRanges.clear()
        origin = LoopbackOrigin(content, requestedRanges, honorRange = true)
        baseUrl = "http://127.0.0.1:${origin.port}"
    }

    @AfterTest
    fun tearDown() {
        origin.stop()
    }

    @Test
    fun unalignedOpenReadsCorrectBytesWithAlignedFetches() {
        val source = newSource()
        val pos = 100L
        val length = 5000L
        val opened = source.open(DataSpec(mockUri("$baseUrl/video"), pos, length))
        assertEquals(length, opened)
        try {
            val got = readFully(source, length)
            assertContentEquals(
                content.copyOfRange(pos.toInt(), (pos + length).toInt()),
                got,
            )
        } finally {
            source.close()
        }
        // Every stored fetch is chunk-aligned, and no 1-byte total probe is
        // sent: the first request is the aligned chunk containing pos, and no
        // request may span more than one chunk.
        val dataRanges = requestedRanges.toList()
        assertTrue(dataRanges.isNotEmpty(), "expected aligned chunk fetch, saw none")
        assertTrue(
            dataRanges.none { it == "$pos-$pos" },
            "1-byte probe still sent: $dataRanges",
        )
        assertEquals("0-${CHUNK - 1}", dataRanges.first())
        for (range in dataRanges) {
            val (start, end) = range.split("-").map(String::toLong)
            assertEquals(0L, start % CHUNK, "unaligned fetch start: $range")
            assertTrue(end - start + 1 <= CHUNK, "unbounded fetch: $range")
        }
    }

    @Test
    fun prefetchAndDemandForSameChunkCoalesceIntoOneRequest() {
        // Chunk 1 answers slowly so the demand read arrives while its prefetch
        // is still in flight; both must share one HTTP Range request.
        origin.delayMsFor = { start, _ -> if (start == CHUNK) 1200L else 0L }
        val source = newSource()
        val length = CHUNK + 4096L
        val opened = source.open(DataSpec(mockUri("$baseUrl/video"), 0L, length))
        assertEquals(length, opened)
        try {
            val got = readFully(source, length)
            assertContentEquals(content.copyOfRange(0, length.toInt()), got)
        } finally {
            source.close()
        }
        assertEquals(
            1,
            requestedRanges.count { it == "$CHUNK-${2 * CHUNK - 1}" },
            "duplicate fetch for coalesced chunk: ${requestedRanges.toList()}",
        )
    }

    @Test
    fun truncatedChunkBodyThrowsInsteadOfCaching() {
        // Chunk 0 is intact so open() succeeds; chunk 1 short-reads.
        origin.truncateStarts.add(CHUNK)
        val source = newSource()
        val length = CHUNK + 4096L
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, length))
        try {
            val head = readFully(source, CHUNK)
            assertContentEquals(content.copyOfRange(0, CHUNK.toInt()), head)
            assertFailsWith<IOException> {
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = source.read(buf, 0, buf.size)
                    if (n == C.RESULT_END_OF_INPUT) break
                }
            }
        } finally {
            source.close()
        }
    }

    @Test
    fun iwaraStalledNodeFailsOverToFallbackHostPreservingPathAndQuery() {
        val fakeDns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv")) {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val iwaraClient = OkHttpClient.Builder()
            .dns(fakeDns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(2, TimeUnit.SECONDS)
            .build()
        origin.hangHosts.add("asta.iwara.tv")
        // Item 120: the pre-race probes hime too, so hime refuses the probe
        // span to keep the pinned winner deterministic.
        origin.failStatusHosts["hime.iwara.tv"] = 500
        origin.failStatusStarts.add(0L)
        val path = "/view/AbC123?token=xyz&expires=9"
        val source = newSource(iwaraClient)
        val opened = source.open(
            DataSpec(mockUri("http://asta.iwara.tv:${origin.port}$path"), 0L, TOTAL),
        )
        assertEquals(TOTAL, opened)
        try {
            val got = readFully(source, TOTAL)
            assertContentEquals(content, got)
        } finally {
            source.close()
        }
        val hosts = origin.hostHeaders.toList()
        assertTrue(
            hosts.any { it.startsWith("asta.iwara.tv:") },
            "origin never attempted: $hosts",
        )
        assertTrue(
            hosts.any { it.startsWith("mikoto.iwara.tv:") },
            "no failover request to mikoto.iwara.tv: $hosts",
        )
        val mikotoLines = origin.requestLines.toList().filterIndexed { i, _ ->
            hosts[i].startsWith("mikoto.iwara.tv:")
        }
        assertTrue(mikotoLines.isNotEmpty(), "no mikoto request lines recorded")
        for (line in mikotoLines) {
            assertTrue(
                line.contains(path),
                "failover dropped path/query: $line",
            )
        }
    }

    @Test
    fun closeAbortsStalledMidBodyReadAndUnblocksAwaiters() {
        // Chunk 1 sends headers + 1 KiB then stalls: the Call must stay
        // tracked across execute() AND streaming so close() aborts it, and
        // every inFlight entry must complete so the parked demand read wakes.
        origin.stallMidBodyStarts.add(CHUNK)
        val source = newSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, TOTAL))
        val buf = ByteArray(64 * 1024)
        val err = java.util.concurrent.atomic.AtomicReference<Throwable?>(null)
        val reader = thread(isDaemon = true) {
            try {
                while (true) {
                    val n = source.read(buf, 0, buf.size)
                    if (n == C.RESULT_END_OF_INPUT) break
                }
            } catch (e: Exception) {
                err.set(e)
            }
        }
        // Chunk 0 reads in ms; the demand for chunk 1 then parks on the
        // stalled prefetch. close() must abort it well under the stall.
        Thread.sleep(1000)
        source.close()
        reader.join(TimeUnit.SECONDS.toMillis(8))
        assertTrue(!reader.isAlive, "demand awaiter hung past close()")
        assertTrue(err.get() is IOException, "expected IOException after close, got ${err.get()}")
    }

    @Test
    fun concurrentFailuresOnStaleHostDoNotSkipMikoto() {
        // Chunks 1 and 2 fail concurrently on asta: only the attempt still on
        // the active host may advance, so mikoto is tried before hime — hime
        // must never be requested.
        origin.failStatusHosts["asta.iwara.tv"] = 500
        origin.failStatusStarts.addAll(listOf(CHUNK, 2 * CHUNK))
        val source = newSource(iwaraClient())
        val opened = source.open(
            DataSpec(mockUri("http://asta.iwara.tv:${origin.port}/video"), 0L, TOTAL),
        )
        assertEquals(TOTAL, opened)
        try {
            val got = readFully(source, TOTAL)
            assertContentEquals(content, got)
        } finally {
            source.close()
        }
        val hosts = origin.hostHeaders.toList()
        assertTrue(
            hosts.any { it.startsWith("mikoto.iwara.tv:") },
            "no failover to mikoto.iwara.tv: $hosts",
        )
        assertTrue(
            hosts.none { it.startsWith("hime.iwara.tv:") },
            "stale attempt double-advanced past mikoto: $hosts",
        )
    }

    @Test
    fun clientErrorResponsesDoNotTriggerFailover() {
        // A 404 refuses the route itself: no host switch, and the streaming
        // fallback on the same host surfaces the failure.
        origin.failStatusHosts["asta.iwara.tv"] = 404
        origin.failStatusStarts.addAll(listOf(0L, CHUNK, 2 * CHUNK))
        val source = newSource(iwaraClient())
        try {
            assertFailsWith<IOException> {
                source.open(
                    DataSpec(mockUri("http://asta.iwara.tv:${origin.port}/video"), 0L, TOTAL),
                )
            }
        } finally {
            source.close()
        }
        val hosts = origin.hostHeaders.toList()
        assertTrue(hosts.isNotEmpty(), "origin never attempted")
        assertTrue(
            hosts.all { it.startsWith("asta.iwara.tv:") },
            "failover on 404 must not switch hosts: $hosts",
        )
    }

    @Test
    fun streamingFallbackUsesLatestHostOverride() {
        // asta stalls (fail over to mikoto), mikoto answers 200: the fallback
        // must stream from mikoto, not back on the dead asta host.
        // Uri.parse is stubbed: android.jar returns null for it in unit tests.
        origin.hangHosts.add("asta.iwara.tv")
        origin.ignoreRangeHosts.add("mikoto.iwara.tv")
        Mockito.mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(Mockito.anyString()) }
                .thenAnswer { invocation -> mockUri(invocation.getArgument(0)) }
            val source = newSource(iwaraClient())
            val opened = source.open(
                DataSpec(mockUri("http://asta.iwara.tv:${origin.port}/video"), 0L, TOTAL),
            )
            assertEquals(TOTAL, opened)
            try {
                val got = readFully(source, TOTAL)
                assertContentEquals(content, got)
            } finally {
                source.close()
            }
        }
        val hosts = origin.hostHeaders.toList()
        assertTrue(
            hosts.any { it.startsWith("mikoto.iwara.tv:") },
            "fallback never used the override host: $hosts",
        )
    }

    @Test
    fun shortMidFileSpanThrowsAgainstFullChunkSpan() {
        // Chunk 1 answers 206 with a Content-Range covering only its first
        // 100 bytes: the expected length is the full requested span, so this
        // must throw instead of caching a truncated chunk.
        origin.shortSpanStarts.add(CHUNK)
        val source = newSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, TOTAL))
        try {
            val head = readFully(source, CHUNK)
            assertContentEquals(content.copyOfRange(0, CHUNK.toInt()), head)
            assertFailsWith<IOException> {
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = source.read(buf, 0, buf.size)
                    if (n == C.RESULT_END_OF_INPUT) break
                }
            }
        } finally {
            source.close()
        }
    }

    @Test
    fun iwaraHostHelpers() {
        assertTrue(RangeChunkedDataSource.isIwaraHost("asta.iwara.tv"))
        assertTrue(RangeChunkedDataSource.isIwaraHost("mikoto.iwara.tv"))
        assertTrue(RangeChunkedDataSource.isIwaraHost("iwara.tv"))
        assertTrue(!RangeChunkedDataSource.isIwaraHost("example.com"))
        assertEquals(
            "https://mikoto.iwara.tv/view/AbC?token=xyz",
            RangeChunkedDataSource.withHost(
                "https://asta.iwara.tv/view/AbC?token=xyz",
                "mikoto.iwara.tv",
            ),
        )
        assertEquals(1048575L, RangeChunkedDataSource.parseRangeEnd("bytes 0-1048575/12345678"))
        assertEquals(null, RangeChunkedDataSource.parseRangeEnd(null))
    }

    @Test
    fun staleFailoverAttemptRetriesCurrentOverride() {
        val allTried = setOf("asta.iwara.tv", "mikoto.iwara.tv", "hime.iwara.tv")
        // A concurrent worker still failing on mikoto must retry hime (the
        // already-selected override), not give up with null — even when every
        // fallback is marked tried.
        assertEquals(
            "hime.iwara.tv",
            RangeChunkedDataSource.nextFailoverHost("mikoto.iwara.tv", "hime.iwara.tv", allTried),
        )
        // A failure on the active host advances to the next untried node.
        assertEquals(
            "mikoto.iwara.tv",
            RangeChunkedDataSource.nextFailoverHost(
                "asta.iwara.tv",
                "asta.iwara.tv",
                setOf("asta.iwara.tv"),
            ),
        )
        // The active attempt with every fallback tried gives up.
        assertEquals(
            null,
            RangeChunkedDataSource.nextFailoverHost("hime.iwara.tv", "hime.iwara.tv", allTried),
        )
        // A stale attempt with no override to retry gives up.
        assertEquals(
            null,
            RangeChunkedDataSource.nextFailoverHost(
                "asta.iwara.tv",
                null,
                setOf("asta.iwara.tv"),
            ),
        )
    }

    @Test
    fun moovSeekNearEofFetchesOnlyTheTail() {
        val source = newSource()
        val pos = TOTAL - 100L
        val opened = source.open(DataSpec(mockUri("$baseUrl/video"), pos, 100L))
        assertEquals(100L, opened)
        try {
            val got = readFully(source, 100L)
            assertContentEquals(content.copyOfRange(pos.toInt(), TOTAL.toInt()), got)
        } finally {
            source.close()
        }
        // The tail read must not pull the file head: every request starts at
        // or after the aligned chunk containing pos (chunk 2), never at 0.
        val dataRanges = requestedRanges.toList()
        assertTrue(dataRanges.isNotEmpty(), "expected tail chunk fetch, saw none")
        for (range in dataRanges) {
            val (start, end) = range.split("-").map(String::toLong)
            assertTrue(start >= 2 * CHUNK, "prefetch escaped the tail window: $range")
            assertTrue(end < TOTAL, "fetch past EOF: $range")
        }
    }

    @Test
    fun fallbackWhenServerIgnoresRangeAndDoubleCloseIsSafe() {
        val origin200 = LoopbackOrigin(content, requestedRanges, honorRange = false)
        try {
            val source = newSource()
            val url = "http://127.0.0.1:${origin200.port}/video"
            val opened = source.open(DataSpec(mockUri(url), 0L, TOTAL))
            assertEquals(TOTAL, opened)
            try {
                val got = readFully(source, TOTAL)
                assertContentEquals(content, got)
            } finally {
                source.close()
            }
            // Idempotent: double-close and close-before-open must not throw
            // (the old transferEnded() NPE).
            source.close()
            newSource().close()
        } finally {
            origin200.stop()
        }
    }

    @Test
    fun hostOverridePersistsAcrossCloseAndReopenOnSameFactory() {
        // Item 112: moov seeks and CacheDataSource fragment re-opens create a
        // fresh instance per open() — the session override must survive
        // close() instead of resetting to the slow origin on every seek.
        // Item 120: the pre-race probes hime too, so hime refuses the probe
        // span to keep the pinned winner deterministic.
        origin.hangHosts.add("asta.iwara.tv")
        origin.failStatusHosts["hime.iwara.tv"] = 500
        origin.failStatusStarts.add(0L)
        val factory = RangeChunkedDataSourceFactory(iwaraClient())
        val path = "/view/persist1?token=x"
        val first = factory.createDataSource()
        first.open(
            DataSpec(mockUri("http://asta.iwara.tv:${origin.port}$path"), 0L, TOTAL),
        )
        try {
            assertContentEquals(content, readFully(first, TOTAL))
        } finally {
            first.close()
        }
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())

        // A moov-style re-open on a new instance must go straight to the
        // fast node: asta is never attempted again.
        val second = factory.createDataSource()
        second.open(
            DataSpec(
                mockUri("http://asta.iwara.tv:${origin.port}$path"),
                TOTAL - 100L,
                100L,
            ),
        )
        try {
            assertContentEquals(
                content.copyOfRange(TOTAL.toInt() - 100, TOTAL.toInt()),
                readFully(second, 100L),
            )
        } finally {
            second.close()
        }
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
        assertEquals(
            1,
            origin.hostHeaders.count { it.startsWith("asta.iwara.tv:") },
            "re-open reset the override to the slow origin: ${origin.hostHeaders}",
        )
        assertTrue(
            origin.hostHeaders.any { it.startsWith("mikoto.iwara.tv:") },
            "no failover request to mikoto.iwara.tv: ${origin.hostHeaders}",
        )
    }

    @Test
    fun slowDripAbortsEarlyAndFailsOverToNextHost() {
        // Item 112: a < 80 KB/s drip over >= 2s aborts mid-chunk via
        // SlowHostException and fails over immediately — well under the 12s
        // read timeout (30s here, so only the abort can trigger failover).
        origin.slowDripHosts.add("asta.iwara.tv")
        val slowClient = OkHttpClient.Builder()
            .dns(Dns { hostname ->
                if (hostname.endsWith("iwara.tv")) {
                    listOf(InetAddress.getByName("127.0.0.1"))
                } else {
                    Dns.SYSTEM.lookup(hostname)
                }
            })
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .build()
        val factory = RangeChunkedDataSourceFactory(slowClient)
        // Item 120: pin the dripping origin so the multi-CDN pre-race is
        // skipped and this test keeps exercising the mid-chunk slow-drip
        // abort (not the race bypass).
        factory.failoverSession.pinOverride("asta.iwara.tv")
        val source = factory.createDataSource()
        val t0 = System.nanoTime()
        source.open(
            DataSpec(
                mockUri("http://asta.iwara.tv:${origin.port}/view/slow1"),
                0L,
                TOTAL,
            ),
        )
        try {
            assertContentEquals(content, readFully(source, TOTAL))
        } finally {
            source.close()
        }
        val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
        assertTrue(
            origin.hostHeaders.any { it.startsWith("mikoto.iwara.tv:") },
            "no slow-drip failover to mikoto.iwara.tv: ${origin.hostHeaders}",
        )
        // Riding the 16 KiB/s drip for 3 MiB would take ~3 minutes; the abort
        // must fire ~2s in, so the whole read lands far below the timeout.
        assertTrue(
            elapsedMs < 20_000L,
            "slow drip not aborted early: ${elapsedMs}ms",
        )
    }

    @Test
    fun slowNonIwaraChunkNeverFailsOverToIwara() {
        // Review finding: the post-chunk slow path must keep the Iwara
        // guard — a slow generic CDN must never rewrite to mikoto.iwara.tv.
        origin.slowDripHosts.add("127.0.0.1")
        // Short read timeout: the unabortable drip times out into the plain
        // streaming fallback (fast full body), which must also stay put.
        val slowClient = OkHttpClient.Builder()
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.SECONDS)
            .build()
        val factory = RangeChunkedDataSourceFactory(slowClient)
        val source = factory.createDataSource()
        val length = 64L * 1024L
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, length))
        try {
            assertContentEquals(
                content.copyOfRange(0, length.toInt()),
                readFully(source, length),
            )
        } finally {
            source.close()
        }
        assertEquals(null, factory.failoverSession.override())
        val hosts = origin.hostHeaders.toList()
        assertTrue(hosts.isNotEmpty(), "origin never attempted")
        assertTrue(
            hosts.none { it.contains("iwara.tv") },
            "slow non-Iwara chunk failed over to Iwara: $hosts",
        )
    }

    @Test
    fun concurrentInstancesSharingFactoryDoNotSkipMikoto() {
        // Review finding: two instances racing on the same stalled origin
        // must converge on mikoto — never double-advance past it to hime.
        // Item 120: the multi-CDN pre-race probes hime by design, so hime
        // refuses the probe (500 on the probe span) to keep the winner
        // deterministic; the no-double-advance invariant now lives in
        // tryAdvance (see staleFailoverAttemptRetriesCurrentOverride).
        origin.hangHosts.add("asta.iwara.tv")
        origin.failStatusHosts["hime.iwara.tv"] = 500
        origin.failStatusStarts.add(0L)
        val factory = RangeChunkedDataSourceFactory(iwaraClient())
        val url = "http://asta.iwara.tv:${origin.port}/view/race1"
        val length = 4096L
        val errors = Collections.synchronizedList(mutableListOf<Throwable>())
        val t1 = thread(isDaemon = true) {
            val s = factory.createDataSource()
            try {
                s.open(DataSpec(mockUri(url), 0L, length))
                readFully(s, length)
            } catch (e: Throwable) {
                errors.add(e)
            } finally {
                runCatching { s.close() }
            }
        }
        val t2 = thread(isDaemon = true) {
            val s = factory.createDataSource()
            try {
                s.open(DataSpec(mockUri(url), 0L, length))
                readFully(s, length)
            } catch (e: Throwable) {
                errors.add(e)
            } finally {
                runCatching { s.close() }
            }
        }
        t1.join(TimeUnit.SECONDS.toMillis(30))
        t2.join(TimeUnit.SECONDS.toMillis(30))
        assertTrue(!t1.isAlive && !t2.isAlive, "racing open hung")
        assertTrue(errors.isEmpty(), "racing opens failed: $errors")
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
        val hosts = origin.hostHeaders.toList()
        assertTrue(
            hosts.any { it.startsWith("mikoto.iwara.tv:") },
            "no failover to mikoto.iwara.tv: $hosts",
        )
    }

    @Test
    fun streamKeySurvivesIwaraFailoverButSplitsResolution() {
        val sd = streamKeyOf("http://asta.iwara.tv/view?expires=1&filename=abc_540.mp4")
        val same = streamKeyOf("http://mikoto.iwara.tv/view?expires=1&filename=abc_540.mp4")
        assertEquals(sd, same, "failover must share chunks for the same video")
        val res360 = streamKeyOf("http://mikoto.iwara.tv/view?expires=1&filename=abc_360.mp4")
        assertTrue(res360 != sd, "resolution switch must not share chunks")
        val other = streamKeyOf("http://mikoto.iwara.tv/view?expires=1&filename=xyz_540.mp4")
        assertTrue(other != sd, "video switch must not share chunks")
    }

    @Test
    fun streamKeyKeepsHostForNonIwara() {
        assertTrue(
            streamKeyOf("http://cdn-a.example/v.mp4") !=
                streamKeyOf("http://cdn-b.example/v.mp4"),
        )
    }

    @Test
    fun sharedCacheNeverServesAnotherUrlsBytes() {
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val first = factory.createDataSource()
        first.open(DataSpec(mockUri("$baseUrl/video-a"), 0L, TOTAL))
        try {
            readFully(first, TOTAL)
        } finally {
            first.close()
        }
        val headFetchesAfterFirst = requestedRanges.count { it.startsWith("0-") }
        assertTrue(headFetchesAfterFirst > 0, "expected a chunk-0 fetch: $requestedRanges")

        // Same factory, different URL: chunk 0 must be refetched from the
        // network, never adopted from video-a's shared entry.
        val second = factory.createDataSource()
        second.open(DataSpec(mockUri("$baseUrl/video-b"), 0L, 4096L))
        try {
            readFully(second, 4096L)
        } finally {
            second.close()
        }
        assertTrue(
            requestedRanges.count { it.startsWith("0-") } > headFetchesAfterFirst,
            "video-b adopted video-a's chunk 0 from the shared cache: $requestedRanges",
        )
    }

    @Test
    fun closeAllClearsSharedChunksAndBumpsGeneration() {
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val gen0 = factory.currentFactoryGeneration()
        val s = factory.createDataSource()
        s.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        try {
            readFully(s, 4096L)
        } finally {
            s.close()
        }
        assertTrue(factory.sharedChunks.isNotEmpty(), "expected shared chunks after read")
        factory.closeAll()
        assertTrue(factory.sharedChunks.isEmpty(), "closeAll must clear shared chunks")
        assertEquals(gen0 + 1, factory.currentFactoryGeneration())
    }

    @Test
    fun prefetchStaysInsideTheFragment() {
        val source = newSource()
        val length = 100L
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, length))
        try {
            readFully(source, length)
            // Let any stray prefetch jobs fire: with the clamp, none exist.
            Thread.sleep(500)
        } finally {
            source.close()
        }
        for (range in requestedRanges.toList()) {
            val (start, end) = range.split("-").map(String::toLong)
            assertTrue(start >= 0, "negative fetch: $range")
            assertTrue(end < CHUNK, "prefetch escaped the 100-byte fragment: $range")
        }
    }

    @Test
    fun slowThresholdScalesWithResolution() {
        // Item 120: <= 540p tolerates a 250 kB/s floor; >= 720p / Source /
        // unknown heights need 750 kB/s.
        assertEquals(250_000L, RangeChunkedDataSource.slowThresholdFor(540))
        assertEquals(250_000L, RangeChunkedDataSource.slowThresholdFor(360))
        assertEquals(750_000L, RangeChunkedDataSource.slowThresholdFor(541))
        assertEquals(750_000L, RangeChunkedDataSource.slowThresholdFor(720))
        assertEquals(750_000L, RangeChunkedDataSource.slowThresholdFor(1080))
        assertEquals(750_000L, RangeChunkedDataSource.slowThresholdFor(null))
    }

    @Test
    fun relayUrlHelpersUnwrapAndClassify() {
        // Item 120: a relayed URL carries the direct Iwara view URL in `?url=`.
        val inner = "http://asta.iwara.tv/view?filename=a_540.mp4&expires=1"
        val relayed =
            "https://ss.ixq.pp.ua/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        assertTrue(RangeChunkedDataSource.isIwaraViewUrl(inner))
        // The relay host itself is not Iwara — only the unwrapped URL is.
        assertTrue(!RangeChunkedDataSource.isIwaraViewUrl(relayed))
        assertEquals(inner, RangeChunkedDataSource.relayDirectUrl(relayed))
        assertEquals(null, RangeChunkedDataSource.relayDirectUrl(inner))
        assertEquals(
            null,
            RangeChunkedDataSource.relayDirectUrl("https://ss.ixq.pp.ua/view?x=1"),
        )
        // Relay and inner key identically, so relay→direct fallback reuses
        // cached chunks instead of refetching them.
        assertEquals(streamKeyOf(inner), streamKeyOf(relayed))
    }

    @Test
    fun relayFallbackSessionIsOneShot() {
        val session = IwaraFailoverSession()
        assertEquals(null, session.directOverride())
        assertTrue(session.tryRelayFallback("http://asta.iwara.tv/view?x=1"))
        assertEquals(
            "http://asta.iwara.tv/view?x=1",
            session.directOverride(),
        )
        assertTrue(!session.tryRelayFallback("http://hime.iwara.tv/view?x=2"))
        assertEquals(
            "http://asta.iwara.tv/view?x=1",
            session.directOverride(),
        )
    }

    @Test
    fun relayFallbackMovesOriginSoFailoverAdvancesToHime() {
        // Item 120 review: after the relay→direct switch the session origin
        // must be the direct host, or the next failure loops on the first
        // direct node instead of advancing through cdnFallbackHosts.
        val session = IwaraFailoverSession()
        assertTrue(session.tryRelayFallback("http://asta.iwara.tv/view?x=1"))
        assertEquals("mikoto.iwara.tv", session.tryAdvance("asta.iwara.tv"))
        assertEquals("hime.iwara.tv", session.tryAdvance("mikoto.iwara.tv"))
        assertEquals(null, session.tryAdvance("hime.iwara.tv"))
    }

    @Test
    fun nextFailoverHostHonorsCustomFallbacks() {
        assertEquals(
            "hime.iwara.tv",
            RangeChunkedDataSource.nextFailoverHost(
                "asta.iwara.tv",
                "asta.iwara.tv",
                setOf("asta.iwara.tv"),
                listOf("hime.iwara.tv"),
            ),
        )
        assertEquals(
            null,
            RangeChunkedDataSource.nextFailoverHost(
                "hime.iwara.tv",
                "hime.iwara.tv",
                setOf("asta.iwara.tv", "hime.iwara.tv"),
                listOf("hime.iwara.tv"),
            ),
        )
    }

    @Test
    fun range429OnRelayFallsBackToDirectUrl() {
        // Item 120: a retryable relay failure (429 here) switches the session
        // to the direct `*.iwara.tv/view` URL from `?url=` — once, bounded.
        val inner =
            "http://asta.iwara.tv:${origin.port}/view/direct1?expires=1"
        val relayed =
            "http://relay.example:${origin.port}/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        origin.failStatusHosts["relay.example"] = 429
        origin.failStatusStarts.add(0L)
        val relayDns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "relay.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val relayClient = OkHttpClient.Builder()
            .dns(relayDns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.SECONDS)
            .build()
        val factory = RangeChunkedDataSourceFactory(relayClient)
        val source = factory.createDataSource()
        source.open(DataSpec(mockUri(relayed), 0L, TOTAL))
        try {
            assertContentEquals(content, readFully(source, TOTAL))
        } finally {
            source.close()
        }
        assertEquals(inner, factory.failoverSession.directOverride())
        val ranges = requestedRanges.toList()
        // Relayed URLs skip the multi-CDN race (single-homed relay host):
        // no 256 KiB probe is ever sent.
        assertTrue(
            ranges.none { it == "0-262143" },
            "relay URL must not pre-race: $ranges",
        )
        // The relay attempt refused ranges; the direct retry fetched chunk 0.
        assertTrue(
            ranges.any { it == "0-${CHUNK - 1}" },
            "direct retry missing: $ranges",
        )
    }

    @Test
    fun relayFallbackThenOriginFailureAdvancesToMikoto() {
        // Item 120 review: relay 429 → direct URL, then the direct origin
        // 500s → failover must advance to mikoto, not loop on the direct
        // node (baseHost moved off the relay host by tryRelayFallback).
        val inner =
            "http://asta.iwara.tv:${origin.port}/view/direct2?expires=1"
        val relayed =
            "http://relay.example:${origin.port}/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        origin.failStatusHosts["relay.example"] = 429
        origin.failStatusHosts["asta.iwara.tv"] = 500
        origin.failStatusStarts.add(0L)
        val relayDns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "relay.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val relayClient = OkHttpClient.Builder()
            .dns(relayDns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.SECONDS)
            .build()
        val factory = RangeChunkedDataSourceFactory(relayClient)
        val source = factory.createDataSource()
        source.open(DataSpec(mockUri(relayed), 0L, TOTAL))
        try {
            assertContentEquals(content, readFully(source, TOTAL))
        } finally {
            source.close()
        }
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
        val hosts = origin.hostHeaders.toList()
        assertTrue(
            hosts.any { it.startsWith("mikoto.iwara.tv:") },
            "failover did not advance to mikoto: $hosts",
        )
    }

    @Test
    fun preRacePinsWinnerSkipsRefusedAndSeedsHead() {
        // Item 120: dripping origin (probe times out) + refusing hime (500
        // on the probe span) leave mikoto as the deterministic winner. The
        // winner is pinned session-wide and its 256 KiB probe seeds chunk 0
        // (only the remainder is refetched — no full `0-1MiB` fetch).
        origin.slowDripHosts.add("asta.iwara.tv")
        origin.failStatusHosts["hime.iwara.tv"] = 500
        origin.failStatusStarts.add(0L)
        val factory = RangeChunkedDataSourceFactory(
            iwaraClient(),
            qualityHeight = 720,
        )
        val url = "http://asta.iwara.tv:${origin.port}/view/race2?expires=1"
        val first = factory.createDataSource()
        first.open(DataSpec(mockUri(url), 0L, TOTAL))
        try {
            assertContentEquals(content, readFully(first, TOTAL))
        } finally {
            first.close()
        }
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
        // All three probes are sent (asta's times out client-side but still
        // registers server-side); only mikoto's 206 completes.
        val probes = requestedRanges.count { it == "0-262143" }
        assertEquals(3, probes, "expected asta+mikoto+hime probes: $requestedRanges")
        assertTrue(
            requestedRanges.any { it == "262144-${CHUNK - 1}" },
            "winner remainder not fetched: $requestedRanges",
        )
        assertTrue(
            requestedRanges.none { it == "0-${CHUNK - 1}" },
            "probe bytes not seeded (full chunk-0 refetch): $requestedRanges",
        )

        // A fragment re-open reuses the pinned winner without re-racing.
        val second = factory.createDataSource()
        second.open(DataSpec(mockUri(url), 0L, 4096L))
        try {
            assertContentEquals(
                content.copyOfRange(0, 4096),
                readFully(second, 4096L),
            )
        } finally {
            second.close()
        }
        assertEquals(
            3,
            requestedRanges.count { it == "0-262143" },
            "re-open must not re-race: $requestedRanges",
        )
        assertTrue(
            requestedRanges.any { it == "0-${CHUNK - 1}" },
            "re-open must fetch chunk 0 from the winner: $requestedRanges",
        )
    }

    @Test
    fun factoryCarriesQualityHeightAndCdnFallbackHosts() {
        val factory = RangeChunkedDataSourceFactory(
            OkHttpClient(),
            qualityHeight = 360,
            fallbackHosts = listOf(" HIME.iwara.tv ", ""),
        )
        assertEquals(360, factory.qualityHeight)
        assertEquals(listOf("hime.iwara.tv"), factory.cdnFallbackHosts)
        // Empty config falls back to the transport default.
        val plain = RangeChunkedDataSourceFactory(OkHttpClient())
        assertEquals(
            RangeChunkedDataSource.IWARA_FALLBACK_HOSTS,
            plain.cdnFallbackHosts,
        )
    }

    @Test
    fun closeDuringReadsCompletesWithoutDeadlock() {
        val source = newSource()
        source.open(
            DataSpec(
                mockUri("$baseUrl/video"),
                0L,
                C.LENGTH_UNSET.toLong(),
            ),
        )
        val buf = ByteArray(64 * 1024)
        val reader = Thread {
            try {
                while (true) {
                    val n = source.read(buf, 0, buf.size)
                    if (n == C.RESULT_END_OF_INPUT) break
                }
            } catch (_: Exception) {
                // Cancellation surfacing as IOException is the expected path.
            }
        }
        reader.isDaemon = true
        reader.start()
        // Let demand + prefetch get in flight, then tear everything down.
        Thread.sleep(200)
        source.close()
        reader.join(TimeUnit.SECONDS.toMillis(15))
        assertTrue(!reader.isAlive, "reader thread stuck after close()")
        source.close()
    }
}
