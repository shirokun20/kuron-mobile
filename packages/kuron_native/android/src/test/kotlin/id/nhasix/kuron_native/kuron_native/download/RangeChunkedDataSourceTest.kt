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
import kotlin.test.assertFalse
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

        /** `Host` (without port) -> `Cookie:`/`Authorization:` lines seen. */
        val credentialsByHost: MutableMap<String, MutableList<String>> =
            Collections.synchronizedMap(mutableMapOf())

        /** Request path -> absolute `Location` answered with a `302`. */
        val redirectPaths: MutableMap<String, String> =
            Collections.synchronizedMap(mutableMapOf())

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
                val credentialLines = mutableListOf<String>()
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    if (line.startsWith("Range:", ignoreCase = true)) {
                        range = line.substringAfter(':').trim()
                    }
                    if (line.startsWith("Host:", ignoreCase = true)) {
                        host = line.substringAfter(':').trim()
                    }
                    if (line.startsWith("Cookie:", ignoreCase = true) ||
                        line.startsWith("Authorization:", ignoreCase = true)
                    ) {
                        credentialLines.add(line.trim())
                    }
                }
                requestLines.add(requestLine)
                hostHeaders.add(host)
                val hostName = hostNameOf(host)
                if (credentialLines.isNotEmpty()) {
                    credentialsByHost
                        .getOrPut(hostName) { Collections.synchronizedList(mutableListOf()) }
                        .addAll(credentialLines)
                }
                if (hangHosts.contains(hostName)) {
                    // Stalled CDN node: hold the socket past the client read
                    // timeout so the fetch fails over to the next host.
                    Thread.sleep(10_000)
                    return
                }
                val out = sock.getOutputStream()
                val requestPath = requestLine.substringAfter(' ').substringBefore(' ')
                redirectPaths[requestPath]?.let { location ->
                    out.write(
                        "HTTP/1.1 302 Found\r\nLocation: $location\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                            .toByteArray(Charsets.US_ASCII),
                    )
                    out.flush()
                    return
                }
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
    fun relayFallbackIsBoundedTwoFailuresThenOneShot() {
        // First transient relay failure only retries the relay — no switch.
        val session = IwaraFailoverSession()
        assertEquals(null, session.directOverride())
        assertTrue(!session.tryRelayFallback("http://asta.iwara.tv/view?x=1"))
        assertEquals(null, session.directOverride())
        // Second consecutive failure switches permanently to direct.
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
    fun relayFailureCounterResetsOnHealthyChunk() {
        val session = IwaraFailoverSession()
        val inner = "http://asta.iwara.tv/view?x=1"
        assertTrue(!session.tryRelayFallback(inner))
        session.noteRelaySuccess()
        // Counter reset: one more lone failure still must not switch.
        assertTrue(!session.tryRelayFallback(inner))
        assertEquals(null, session.directOverride())
        // ...but the very next consecutive failure does.
        assertTrue(session.tryRelayFallback(inner))
        assertEquals(inner, session.directOverride())
    }

    @Test
    fun relayFallbackMovesOriginSoFailoverAdvancesToHime() {
        // Item 120 review: after the relay→direct switch the session origin
        // must be the direct host, or the next failure loops on the first
        // direct node instead of advancing through cdnFallbackHosts.
        val session = IwaraFailoverSession()
        assertTrue(!session.tryRelayFallback("http://asta.iwara.tv/view?x=1"))
        assertTrue(session.tryRelayFallback("http://asta.iwara.tv/view?x=1"))
        assertEquals("mikoto.iwara.tv", session.tryAdvance("asta.iwara.tv"))
        assertEquals("hime.iwara.tv", session.tryAdvance("mikoto.iwara.tv"))
        assertEquals(null, session.tryAdvance("hime.iwara.tv"))
    }

    @Test
    fun slowAbortAvailableOnRelayUntilDirectPinned() {
        // A relayed URL dripping below threshold must abort fast (SlowHost ->
        // bounded relay retry), not stall out the read timeout — until the
        // direct override is pinned, when the relay path is dead anyway.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        val inner = "http://asta.iwara.tv/view?x=slow1"
        val relayed =
            "https://ss.ixq.pp.ua/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        assertTrue(source.isSlowAbortAvailable(relayed, "ss.ixq.pp.ua"))
        // First failure only retries the relay — still no direct override.
        assertTrue(!factory.failoverSession.tryRelayFallback(inner))
        assertTrue(source.isSlowAbortAvailable(relayed, "ss.ixq.pp.ua"))
        // Second failure pins direct — relay slow abort no longer applies.
        assertTrue(factory.failoverSession.tryRelayFallback(inner))
        assertTrue(!source.isSlowAbortAvailable(relayed, "ss.ixq.pp.ua"))
    }

    @Test
    fun userCancelNeverBurnsRelayFallback() {
        // Seek/close teardown (cancelled call, interruption) must rethrow
        // before failover state is touched; timeouts and server resets stay
        // retryable. Uses a directly-constructed relay URL so no network
        // failure is needed to observe the (lack of) session burn.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        try {
            val cancelled = OkHttpClient().newCall(
                okhttp3.Request.Builder().url("$baseUrl/video").build(),
            )
            cancelled.cancel()
            assertTrue(source.isUserCancel(IOException("Canceled"), cancelled))
            val fresh = OkHttpClient().newCall(
                okhttp3.Request.Builder().url("$baseUrl/video").build(),
            )
            assertTrue(
                source.isUserCancel(
                    java.io.InterruptedIOException("interrupted"),
                    fresh,
                ),
            )
            assertTrue(
                source.isUserCancel(
                    IOException(
                        "canceled",
                        okhttp3.internal.http2.StreamResetException(
                            okhttp3.internal.http2.ErrorCode.CANCEL,
                        ),
                    ),
                    fresh,
                ),
            )
            assertTrue(
                !source.isUserCancel(
                    java.net.SocketTimeoutException("timeout"),
                    fresh,
                ),
            )
            assertTrue(
                !source.isUserCancel(
                    IOException("unexpected end of stream"),
                    fresh,
                ),
            )
            assertTrue(
                !source.isUserCancel(
                    IOException(
                        "reset",
                        okhttp3.internal.http2.StreamResetException(
                            okhttp3.internal.http2.ErrorCode.INTERNAL_ERROR,
                        ),
                    ),
                    fresh,
                ),
            )
            assertEquals(null, factory.failoverSession.directOverride())
        } finally {
            source.close()
        }
    }

    @Test
    fun slowRelayCompletionCountsTowardBoundedFallback() {
        // noteChunkStats passes the attempt URL into tryFailoverLocked, so a
        // slow (27 kB/s) relay completion counts toward the bounded retry:
        // first is absorbed, second switches permanently to direct.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        try {
            val inner = "http://asta.iwara.tv/view?x=slow2"
            val relayed =
                "https://ss.ixq.pp.ua/view?url=" +
                    java.net.URLEncoder.encode(inner, "UTF-8")
            source.noteChunkStats(0, 54_000L, 2_000L, "ss.ixq.pp.ua", relayed)
            assertEquals(null, factory.failoverSession.directOverride())
            source.noteChunkStats(0, 54_000L, 2_000L, "ss.ixq.pp.ua", relayed)
            assertEquals(inner, factory.failoverSession.directOverride())
        } finally {
            source.close()
        }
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
        // Bounded retry: chunk 0 was requested twice on the relay (first
        // failure retries the relay) plus once on the direct URL.
        assertEquals(
            3,
            ranges.count { it == "0-${CHUNK - 1}" },
            "expected 2 relay attempts + 1 direct: $ranges",
        )
    }

    @Test
    fun iwaraView403RecoversRelayDirectThenCdn() {
        // A 403 on a recognized Iwara media route is an expired edge grant,
        // not a dead route: relay 403 -> relay retry -> direct 403 ->
        // mikoto serves. Bounded: exactly 2 relay + 1 direct + 1 mikoto
        // range attempts for chunk 0.
        val inner =
            "http://asta.iwara.tv:${origin.port}/view/direct3?expires=1"
        val relayed =
            "http://relay.example:${origin.port}/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        origin.failStatusHosts["relay.example"] = 403
        origin.failStatusHosts["asta.iwara.tv"] = 403
        origin.failStatusStarts.add(0L)
        val dns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "relay.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val relayClient = OkHttpClient.Builder()
            .dns(dns)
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
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
        assertEquals(
            4,
            requestedRanges.count { it == "0-${CHUNK - 1}" },
            "expected relay x2 + direct + mikoto: $requestedRanges",
        )
    }

    @Test
    fun nonIwara404StaysTerminal() {
        // Off Iwara routes a 404 refuses the route itself: no host switch,
        // and the streaming fallback on the same URL surfaces the failure.
        origin.failStatusHosts["127.0.0.1"] = 404
        origin.failStatusStarts.addAll(listOf(0L, CHUNK, 2 * CHUNK))
        val source = newSource()
        try {
            assertFailsWith<IOException> {
                source.open(DataSpec(mockUri("$baseUrl/video"), 0L, TOTAL))
            }
        } finally {
            source.close()
        }
        val hosts = origin.hostHeaders.toList()
        assertTrue(hosts.isNotEmpty(), "origin never attempted")
        assertTrue(
            hosts.all { it.startsWith("127.0.0.1:") },
            "failover on non-Iwara 404 must not switch hosts: $hosts",
        )
    }

    @Test
    fun nonIwara404SurfacesTypedStatusToDiagnostics() {
        // Item 237: the terminal refusal still surfaces its HTTP status
        // through the typed diagnostic extraction (no retry/host switch,
        // as asserted by nonIwara404StaysTerminal above).
        origin.failStatusHosts["127.0.0.1"] = 404
        origin.failStatusStarts.addAll(listOf(0L, CHUNK, 2 * CHUNK))
        val source = newSource()
        try {
            val thrown = assertFailsWith<IOException> {
                source.open(DataSpec(mockUri("$baseUrl/video"), 0L, TOTAL))
            }
            assertEquals(
                404,
                id.nhasix.kuron_native.kuron_native.NativeLoadMapping.httpStatusOf(thrown),
            )
        } finally {
            source.close()
        }
    }

    @Test
    fun finalCdnCandidateIsAttempted() {
        // The relay self-retry must not consume the CDN attempt budget:
        // relay x2 -> direct -> mikoto -> hime serves. (The old bound threw
        // after mikoto, skipping hime.)
        val inner =
            "http://asta.iwara.tv:${origin.port}/view/direct4?expires=1"
        val relayed =
            "http://relay.example:${origin.port}/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        origin.failStatusHosts["relay.example"] = 429
        origin.failStatusHosts["asta.iwara.tv"] = 500
        origin.failStatusHosts["mikoto.iwara.tv"] = 500
        origin.failStatusStarts.add(0L)
        val dns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "relay.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val relayClient = OkHttpClient.Builder()
            .dns(dns)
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
        assertEquals("hime.iwara.tv", factory.failoverSession.override())
    }

    @Test
    fun openFallbackStreamsFromDirectOverride() {
        // Chunked fetch dies on the relay (429 x2 -> direct) and the direct
        // host refuses ranges (200 full): the streaming fallback must build
        // its delegate from currentRequestUrlLocked() (the direct URL), never
        // the original rejected relay URL.
        // Uri.parse is stubbed: android.jar returns null for it in unit tests.
        val inner =
            "http://asta.iwara.tv:${origin.port}/view/direct5?expires=1"
        val relayed =
            "http://relay.example:${origin.port}/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        origin.failStatusHosts["relay.example"] = 429
        origin.failStatusStarts.add(0L)
        origin.ignoreRangeHosts.add("asta.iwara.tv")
        val dns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "relay.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val relayClient = OkHttpClient.Builder()
            .dns(dns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.SECONDS)
            .build()
        Mockito.mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(Mockito.anyString()) }
                .thenAnswer { invocation -> mockUri(invocation.getArgument(0)) }
            val factory = RangeChunkedDataSourceFactory(relayClient)
            val source = factory.createDataSource()
            val opened = source.open(DataSpec(mockUri(relayed), 0L, TOTAL))
            assertEquals(TOTAL, opened)
            try {
                assertContentEquals(content, readFully(source, TOTAL))
            } finally {
                source.close()
            }
            assertEquals(inner, factory.failoverSession.directOverride())
        }
        // The relay was hit for chunked ranges only; the full stream came
        // from the direct host (ignoreRange serves 200 + full body).
        val ranges = requestedRanges.toList()
        assertTrue(
            ranges.none { it == "0-262143" },
            "relay URL must not pre-race: $ranges",
        )
    }

    @Test
    fun excludedDirectAliasSkippedInStreamingFallback() {
        // Lane B — the unwrapped direct URL is a derived alias of the same
        // content, not an independent route: with its host stall-excluded
        // for the session, the streaming fallback must skip it and serve
        // from an eligible mirror instead of reintroducing the abandoned
        // route on automatic retry. Discovery itself is preserved (relay
        // still unwraps to the same inner URL).
        val inner =
            "http://slowmirror.iwara.tv:${origin.port}/view/direct6?expires=1"
        val relayed =
            "http://relay.example:${origin.port}/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        origin.failStatusHosts["relay.example"] = 429
        origin.failStatusStarts.add(0L)
        origin.ignoreRangeHosts.add("slowmirror.iwara.tv")
        val dns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "relay.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val relayClient = OkHttpClient.Builder()
            .dns(dns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.SECONDS)
            .build()
        Mockito.mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(Mockito.anyString()) }
                .thenAnswer { invocation -> mockUri(invocation.getArgument(0)) }
            val factory = RangeChunkedDataSourceFactory(
                relayClient,
                excludedHosts = setOf("slowmirror.iwara.tv"),
            )
            val source = factory.createDataSource()
            source.open(DataSpec(mockUri(relayed), 0L, TOTAL))
            try {
                assertContentEquals(content, readFully(source, TOTAL))
            } finally {
                source.close()
            }
            assertEquals(inner, factory.failoverSession.directOverride())
            assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
            assertTrue(factory.failoverSession.isExcluded("slowmirror.iwara.tv"))
        }
    }

    @Test
    fun exhaustedCandidatesThrowInsteadOfRetryingExcludedMirror() {
        // Lane B — every route stall-excluded (or tried): the fallback must
        // throw instead of looping the abandoned mirror, so the activity
        // error path hops onward and finally offers manual retry.
        val inner =
            "http://slowmirror.iwara.tv:${origin.port}/view/direct7?expires=1"
        val relayed =
            "http://relay.example:${origin.port}/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        origin.failStatusHosts["relay.example"] = 429
        origin.failStatusStarts.add(0L)
        origin.ignoreRangeHosts.add("slowmirror.iwara.tv")
        val dns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "relay.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val relayClient = OkHttpClient.Builder()
            .dns(dns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.SECONDS)
            .build()
        Mockito.mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(Mockito.anyString()) }
                .thenAnswer { invocation -> mockUri(invocation.getArgument(0)) }
            val factory = RangeChunkedDataSourceFactory(
                relayClient,
                excludedHosts = setOf(
                    "slowmirror.iwara.tv",
                    "mikoto.iwara.tv",
                    "hime.iwara.tv",
                ),
            )
            val source = factory.createDataSource()
            try {
                assertFailsWith<IOException> {
                    source.open(DataSpec(mockUri(relayed), 0L, TOTAL))
                }
            } finally {
                source.close()
            }
        }
    }

    @Test
    fun crossHostFallbackStripsCredentials() {
        // Cookie/Authorization must never cross hosts — except inside the
        // same host or the same-site Iwara CDN family. Safe playback headers
        // (User-Agent, Referer, Origin) always survive; Range never does.
        val source = RangeChunkedDataSourceFactory(OkHttpClient()).createDataSource()
        val headers = mapOf(
            "User-Agent" to "UA",
            "Referer" to "https://ss.ixq.pp.ua/v",
            "Origin" to "https://ss.ixq.pp.ua",
            "Cookie" to "sess=abc",
            "Authorization" to "Bearer x",
            "Range" to "bytes=0-1",
        )
        val same = source.headersForHost(headers, "ss.ixq.pp.ua", "ss.ixq.pp.ua")
        assertEquals(
            setOf("User-Agent", "Referer", "Origin", "Cookie", "Authorization"),
            same.keys,
        )
        val toDirect = source.headersForHost(headers, "ss.ixq.pp.ua", "asta.iwara.tv")
        assertEquals(setOf("User-Agent", "Referer", "Origin"), toDirect.keys)
        val toCdn = source.headersForHost(headers, "asta.iwara.tv", "mikoto.iwara.tv")
        assertEquals(
            setOf("User-Agent", "Referer", "Origin", "Cookie", "Authorization"),
            toCdn.keys,
        )
        val toThird = source.headersForHost(headers, "asta.iwara.tv", "evil.example")
        assertEquals(setOf("User-Agent", "Referer", "Origin"), toThird.keys)
    }

    @Test
    fun fallbackPinClearsFailedOverrideAndEscapesRelay() {
        // A direct win clears a previously failed CDN override; a CDN
        // rewrite of the direct URL pins BOTH, or routing (directOverride
        // null) reverts to the failed relay and forgets the CDN route.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        factory.failoverSession.pinOverride("hime.iwara.tv")
        val direct = "http://asta.iwara.tv/view?x=pin2"
        source.pinFallbackWinner(direct, direct)
        assertEquals(direct, factory.failoverSession.directOverride())
        assertEquals(null, factory.failoverSession.override())
        source.pinFallbackWinner("http://mikoto.iwara.tv/view?x=pin2", direct)
        assertEquals(direct, factory.failoverSession.directOverride())
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
    }

    @Test
    fun trackCallRejectsStaleGeneration() {
        // closeAll() on a video/quality switch bumps the factory generation:
        // this window's in-flight registration must then reject and cancel
        // instead of leaking calls from the stale generation.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        try {
            val fresh = OkHttpClient().newCall(
                okhttp3.Request.Builder().url("$baseUrl/video").build(),
            )
            source.trackCall(fresh)
            assertTrue(!fresh.isCanceled())
            factory.closeAll()
            val stale = OkHttpClient().newCall(
                okhttp3.Request.Builder().url("$baseUrl/video").build(),
            )
            source.trackCall(stale)
            assertTrue(stale.isCanceled())
        } finally {
            source.close()
        }
    }

    @Test
    fun fallbackInstallAfterCloseIsAbandoned() {
        // Chunked fails fast (lying short span on chunk 0); only the
        // delegate's full-span Range (end == TOTAL - 1) is delayed 3 s
        // server-side, so close() always wins the race before install: the
        // delegate is closed, never installed, and open() throws Closed
        // instead of returning a stale success.
        origin.shortSpanStarts.add(0L)
        origin.delayMsFor = { _, end -> if (end == TOTAL - 1) 3000L else 0L }
        val source = newSource()
        var err: Throwable? = null
        val opener = kotlin.concurrent.thread {
            err = runCatching {
                source.open(DataSpec(mockUri("$baseUrl/video"), 0L, TOTAL))
            }.exceptionOrNull()
        }
        Thread.sleep(500)
        source.close()
        opener.join(20_000)
        assertTrue(!opener.isAlive, "open thread stuck")
        assertTrue(
            err is IOException && err?.message == "Closed",
            "expected Closed failure, got $err",
        )
    }

    @Test
    fun credentialScopeRequiresSameSchemeAndPort() {
        // Origin-scoped credentials: the same origin keeps
        // Cookie/Authorization (Range still dropped); a scheme downgrade, a
        // port change, or an unparseable URL strips them. Same-scheme Iwara
        // CDN hops keep the signed-URL session; a scheme change across the
        // family does not.
        val source = RangeChunkedDataSourceFactory(OkHttpClient()).createDataSource()
        val headers = mapOf(
            "User-Agent" to "UA",
            "Referer" to "https://ss.ixq.pp.ua/v",
            "Cookie" to "sess=abc",
            "Authorization" to "Bearer x",
            "Range" to "bytes=0-1",
        )
        val same = source.headersForUrl(
            headers,
            "https://cdn.example:443/v/1",
            "https://cdn.example/v/2",
        )
        assertEquals(
            setOf("User-Agent", "Referer", "Cookie", "Authorization"),
            same.keys,
        )
        val downgrade = source.headersForUrl(
            headers,
            "https://cdn.example/v/1",
            "http://cdn.example/v/2",
        )
        assertEquals(setOf("User-Agent", "Referer"), downgrade.keys)
        val portChange = source.headersForUrl(
            headers,
            "https://cdn.example/v/1",
            "https://cdn.example:8443/v/2",
        )
        assertEquals(setOf("User-Agent", "Referer"), portChange.keys)
        val iwaraHop = source.headersForUrl(
            headers,
            "https://asta.iwara.tv/view?x=1",
            "https://mikoto.iwara.tv/view?x=1",
        )
        assertEquals(
            setOf("User-Agent", "Referer", "Cookie", "Authorization"),
            iwaraHop.keys,
        )
        val iwaraDowngrade = source.headersForUrl(
            headers,
            "https://asta.iwara.tv/view?x=1",
            "http://mikoto.iwara.tv/view?x=1",
        )
        assertEquals(setOf("User-Agent", "Referer"), iwaraDowngrade.keys)
        val garbage = source.headersForUrl(
            headers,
            "https://cdn.example/v/1",
            "not a url",
        )
        assertEquals(setOf("User-Agent", "Referer"), garbage.keys)
    }

    @Test
    fun trackCallRejectsStaleOriginGeneration() {
        // A call registered with a superseded window generation (a
        // close()/reopen() cycle resets closed=false, so the closed flag
        // alone cannot catch it) cancels itself instead of executing into
        // the new window. A null origin keeps the legacy closed/factory
        // path.
        val source = newSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        try {
            val live = OkHttpClient().newCall(
                okhttp3.Request.Builder().url("$baseUrl/video").build(),
            )
            source.trackCall(live)
            assertTrue(!live.isCanceled())
            val stale = OkHttpClient().newCall(
                okhttp3.Request.Builder().url("$baseUrl/video").build(),
            )
            source.trackCall(stale, Long.MIN_VALUE)
            assertTrue(stale.isCanceled())
        } finally {
            source.close()
        }
        val late = OkHttpClient().newCall(
            okhttp3.Request.Builder().url("$baseUrl/video").build(),
        )
        source.trackCall(late, Long.MIN_VALUE)
        assertTrue(late.isCanceled())
    }

    @Test
    fun fallbackInstallAfterReopenIsAbandoned() {
        // Chunked fails fast (lying short span on chunk 0); only the
        // delegate's full-span Range (end == TOTAL - 1) is delayed 3 s
        // server-side. close() then open() again while the first open is
        // still in flight: the first open must abandon its delegate (stale
        // entry generation — closed=false again after the reopen) and throw
        // Closed, while the reopened window installs its own delegate and
        // succeeds. No stale delegate may leak into the new window.
        origin.shortSpanStarts.add(0L)
        origin.delayMsFor = { _, end -> if (end == TOTAL - 1) 3000L else 0L }
        val source = newSource()
        var err: Throwable? = null
        val opener = kotlin.concurrent.thread {
            err = runCatching {
                source.open(DataSpec(mockUri("$baseUrl/video"), 0L, TOTAL))
            }.exceptionOrNull()
        }
        Thread.sleep(500)
        source.close()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        try {
            opener.join(20_000)
            assertTrue(!opener.isAlive, "open thread stuck")
            assertTrue(
                err is IOException && err?.message == "Closed",
                "expected Closed failure, got $err",
            )
        } finally {
            source.close()
        }
    }

    @Test
    fun credentialPolicyAllowsOnlySameOriginAndIwaraFamily() {
        // Locks the single shared policy behind headersForUrl AND the
        // VideoHttpClient redirect interceptor: the same origin always
        // passes (an explicit default port equals the implicit one) and
        // everything else passes only inside the same-scheme Iwara family.
        val relay = RangeChunkedDataSource.originOf("https://ss.ixq.pp.ua/v/1")!!
        assertTrue(
            RangeChunkedDataSource.originsAllowCredentials(
                relay,
                RangeChunkedDataSource.originOf("https://ss.ixq.pp.ua:443/v/2")!!,
            ),
        )
        assertFalse(
            RangeChunkedDataSource.originsAllowCredentials(
                relay,
                RangeChunkedDataSource.originOf("http://ss.ixq.pp.ua/v/2")!!,
            ),
        )
        assertFalse(
            RangeChunkedDataSource.originsAllowCredentials(
                relay,
                RangeChunkedDataSource.originOf("https://ss.ixq.pp.ua:8443/v/2")!!,
            ),
        )
        val asta = RangeChunkedDataSource.originOf("https://asta.iwara.tv/view")!!
        assertTrue(
            RangeChunkedDataSource.originsAllowCredentials(
                asta,
                RangeChunkedDataSource.originOf("https://mikoto.iwara.tv/view")!!,
            ),
        )
        assertFalse(
            RangeChunkedDataSource.originsAllowCredentials(
                asta,
                RangeChunkedDataSource.originOf("http://mikoto.iwara.tv/view")!!,
            ),
        )
        assertFalse(
            RangeChunkedDataSource.originsAllowCredentials(relay, asta),
        )
        assertFalse(
            RangeChunkedDataSource.originsAllowCredentials(
                asta,
                RangeChunkedDataSource.originOf("https://evil.example/view")!!,
            ),
        )
    }

    @Test
    fun redirectStripsCredentialsAcrossOrigins() {
        // Synthetic credentials only. A same-origin 302 keeps the Cookie /
        // Authorization end to end; a cross-origin 302 (the second loopback
        // port is a different origin) strips them before the hop hits the
        // wire. The client carries the production interceptors with system
        // DNS — no DoH, no live lookup.
        val second = LoopbackOrigin(content, requestedRanges, honorRange = true)
        try {
            origin.redirectPaths["/hop"] = "http://127.0.0.1:${second.port}/target"
            origin.redirectPaths["/stay"] = "http://127.0.0.1:${origin.port}/target"
            val client = OkHttpClient.Builder()
                .connectTimeout(5, TimeUnit.SECONDS)
                .readTimeout(5, TimeUnit.SECONDS)
                .followRedirects(true)
                .addInterceptor(VideoHttpClient.CredentialScopeTaggingInterceptor)
                .addNetworkInterceptor(VideoHttpClient.CredentialScopeStrippingInterceptor)
                .build()
            fun get(path: String) {
                client.newCall(
                    okhttp3.Request.Builder()
                        .url("$baseUrl$path")
                        .header("Cookie", "sess=synthetic")
                        .header("Authorization", "Bearer synthetic")
                        .build(),
                ).execute().use { resp ->
                    assertEquals(200, resp.code)
                }
            }
            get("/hop")
            get("/stay")
            // Cross-origin hop: the second origin never saw credentials.
            assertTrue(
                second.credentialsByHost.values.flatten().isEmpty(),
                "cross-origin redirect leaked credentials: ${second.credentialsByHost}",
            )
            // Same-origin hop: credentials preserved end to end.
            val stayed = origin.credentialsByHost["127.0.0.1"] ?: emptyList()
            assertTrue(
                stayed.any { it.startsWith("Cookie:", ignoreCase = true) } &&
                    stayed.any { it.startsWith("Authorization:", ignoreCase = true) },
                "same-origin redirect lost credentials: ${origin.credentialsByHost}",
            )
        } finally {
            second.stop()
        }
    }

    @Test
    fun preRaceProbesScopeCredentialsPerCandidate() {
        // Synthetic credentials only. The pre-race fans the ambient headers
        // out to every candidate host: same-scheme Iwara-family candidates
        // keep the session Cookie, but an off-family configured fallback
        // node must see no Cookie/Authorization on the wire.
        val dns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "cdn.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val probeClient = OkHttpClient.Builder()
            .dns(dns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(10, TimeUnit.SECONDS)
            .build()
        val factory = RangeChunkedDataSourceFactory(
            probeClient,
            fallbackHosts = listOf("mikoto.iwara.tv", "cdn.example"),
        )
        val source = factory.createDataSource()
        val url = "http://asta.iwara.tv:${origin.port}/view/scoped"
        source.open(
            DataSpec(mockUri(url), 0L, 4096L)
                .withRequestHeaders(
                    mapOf(
                        "Cookie" to "sess=synthetic",
                        "Authorization" to "Bearer synthetic",
                    ),
                ),
        )
        try {
            assertTrue(
                (origin.credentialsByHost["asta.iwara.tv"] ?: emptyList()).any {
                    it.startsWith("Cookie:", ignoreCase = true)
                },
                "origin probe lost its Cookie: ${origin.credentialsByHost}",
            )
            assertTrue(
                (origin.credentialsByHost["cdn.example"] ?: emptyList()).isEmpty(),
                "off-family probe leaked credentials: ${origin.credentialsByHost}",
            )
        } finally {
            source.close()
        }
    }

    @Test
    fun preRaceReapRestoresInterruptFlag() {
        // Every probe drips past the race budget, so the main thread reaps
        // live probes; interrupts landing in the reap joins must restore the
        // flag (never swallowed) and must never mask teardown as success.
        origin.slowDripHosts.add("asta.iwara.tv")
        origin.slowDripHosts.add("mikoto.iwara.tv")
        origin.slowDripHosts.add("hime.iwara.tv")
        val dns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv")) {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val slowClient = OkHttpClient.Builder()
            .dns(dns)
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .build()
        val source = RangeChunkedDataSourceFactory(slowClient).createDataSource()
        val url = "http://asta.iwara.tv:${origin.port}/view/reap?x=1"
        val main = Thread.currentThread()
        val poker = kotlin.concurrent.thread {
            Thread.sleep(2510)
            main.interrupt()
            Thread.sleep(20)
            main.interrupt()
            Thread.sleep(20)
            main.interrupt()
        }
        // Raw InterruptedException from OkHttp connect also counts: it
        // propagates as teardown instead of being masked as success.
        var toreDown = false
        try {
            source.open(DataSpec(mockUri(url), 0L, 4096L))
        } catch (_: IOException) {
            toreDown = true
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            toreDown = true
        } finally {
            // Join in a flag-preserving loop: poker shots can land mid-join.
            var flagSet = toreDown || Thread.interrupted()
            while (true) {
                try {
                    poker.join(10_000)
                    break
                } catch (_: InterruptedException) {
                    flagSet = true
                }
            }
            Thread.interrupted()
            source.close()
            // The reap joins restore the interrupt flag instead of
            // swallowing it; clear it so later tests are unaffected.
            assertTrue(flagSet)
        }
    }

    @Test
    fun fallbackRoutePinBehavior() {
        // A direct-URL win pins direct (pinning its CDN host instead would
        // route back to the dead relay); a CDN win pins the override;
        // anything off the Iwara family pins nothing.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        val direct = "http://asta.iwara.tv/view?x=pin"
        source.pinFallbackWinner(direct, direct)
        assertEquals(direct, factory.failoverSession.directOverride())
        assertEquals(null, factory.failoverSession.override())
        source.pinFallbackWinner("http://mikoto.iwara.tv/view?x=1", direct)
        assertEquals("mikoto.iwara.tv", factory.failoverSession.override())
        assertEquals(direct, factory.failoverSession.directOverride())

        val fresh = RangeChunkedDataSourceFactory(OkHttpClient())
        val freshSource = fresh.createDataSource()
        freshSource.pinFallbackWinner("http://cdn.example/file.mp4", null)
        assertEquals(null, fresh.failoverSession.directOverride())
        assertEquals(null, fresh.failoverSession.override())
    }

    @Test
    fun closeRegisterRaceCancelsCleanly() {
        // A call tracked before close() is cancelled by close(); a call
        // created after close() already ran cancels itself in trackCall
        // instead of leaking past the cancelCalls snapshot.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        val live = OkHttpClient().newCall(
            okhttp3.Request.Builder().url("$baseUrl/video").build(),
        )
        source.trackCall(live)
        assertTrue(!live.isCanceled())
        source.close()
        assertTrue(live.isCanceled())
        val late = OkHttpClient().newCall(
            okhttp3.Request.Builder().url("$baseUrl/video").build(),
        )
        source.trackCall(late)
        assertTrue(late.isCanceled())
    }

    @Test
    fun assembleCancellationPropagates() {
        // Remainder fetch against an unroutable winner host fails: on an
        // open source that degrades to null (full-fetch fallback), but on a
        // closed source the same failure is teardown and must throw —
        // without burning relay fallback.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        val win = RangeChunkedDataSource.PreRaceWin(
            "invalid.invalid",
            ByteArray(100) { 7 },
            null,
            emptyMap(),
            emptyList(),
        )
        val raceUrl = "http://asta.iwara.tv:${origin.port}/view/x"
        try {
            assertEquals(null, source.assembleFirstChunk(raceUrl, win, emptyMap(), CHUNK - 1))
        } finally {
            source.close()
        }
        assertFailsWith<IOException> {
            source.assembleFirstChunk(raceUrl, win, emptyMap(), CHUNK - 1)
        }
        assertEquals(null, factory.failoverSession.directOverride())
    }

    @Test
    fun relayRetryStaysBoundedDespiteConcurrentSuccess() {
        // Chunk 0 always 429s on the relay while concurrent prefetch chunks
        // succeed (resetting the shared relay counter): chunk 0's own fetch
        // must still switch to direct after its single relay retry instead
        // of looping on the relay forever.
        val inner =
            "http://asta.iwara.tv:${origin.port}/view/direct6?expires=1"
        val relayed =
            "http://relay.example:${origin.port}/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        origin.failStatusHosts["relay.example"] = 429
        origin.failStatusStarts.add(0L)
        val dns = Dns { hostname ->
            if (hostname.endsWith("iwara.tv") || hostname == "relay.example") {
                listOf(InetAddress.getByName("127.0.0.1"))
            } else {
                Dns.SYSTEM.lookup(hostname)
            }
        }
        val relayClient = OkHttpClient.Builder()
            .dns(dns)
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
    }

    @Test
    fun teardownPropagatesInsteadOfBurningFailover() {
        // Cancellation/interruption is teardown, never a relay/CDN failure:
        // closed instance, cancelled call, InterruptedIOException,
        // coroutine cancellation, and HTTP/2 CANCEL all propagate, while
        // timeouts, INTERNAL_ERROR resets, and plain IOExceptions stay
        // retryable.
        val factory = RangeChunkedDataSourceFactory(OkHttpClient())
        val source = factory.createDataSource()
        source.open(DataSpec(mockUri("$baseUrl/video"), 0L, 4096L))
        try {
            assertTrue(
                source.isTeardown(
                    IOException(
                        "canceled",
                        okhttp3.internal.http2.StreamResetException(
                            okhttp3.internal.http2.ErrorCode.CANCEL,
                        ),
                    ),
                ),
            )
            assertTrue(source.isTeardown(java.io.InterruptedIOException("interrupted")))
            assertTrue(source.isTeardown(kotlinx.coroutines.CancellationException("gone")))
            assertTrue(!source.isTeardown(java.net.SocketTimeoutException("timeout")))
            assertTrue(
                !source.isTeardown(
                    IOException(
                        "reset",
                        okhttp3.internal.http2.StreamResetException(
                            okhttp3.internal.http2.ErrorCode.INTERNAL_ERROR,
                        ),
                    ),
                ),
            )
            assertTrue(!source.isTeardown(IOException("boom")))
            assertEquals(null, factory.failoverSession.directOverride())
        } finally {
            source.close()
        }
        // A closed instance treats any failure as teardown.
        assertTrue(source.isTeardown(IOException("boom")))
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

    // Lane B — stall exclusion set: slow pinned A fails over to working B,
    // A is never auto-reselected, seeks and stale timers stay fenced,
    // exhausted alternatives give up, and a new session starts clean.

    @Test
    fun slowPinnedMirrorAbandonedForWorkingFallback() {
        val session = IwaraFailoverSession()
        session.setBaseHost("origin.iwara.tv")
        session.pinOverride("mikoto.iwara.tv")
        // Stall attributed to the pinned route: unpin + record.
        assertEquals("mikoto.iwara.tv", session.abandonSlowRoute())
        assertEquals(null, session.override())
        assertTrue(session.isExcluded("mikoto.iwara.tv"))
        // Untried-candidate selection skips the abandoned mirror.
        assertFalse("mikoto.iwara.tv" in session.untriedFallbacks())
        assertTrue("hime.iwara.tv" in session.untriedFallbacks())
        // A stale in-flight failure on the abandoned host retries the live
        // route without re-pinning the excluded mirror...
        assertEquals("origin.iwara.tv", session.tryAdvance("mikoto.iwara.tv"))
        assertEquals(null, session.override())
        // ...and the next failure on the live route advances to B.
        assertEquals("hime.iwara.tv", session.tryAdvance("origin.iwara.tv"))
    }

    @Test
    fun excludedMirrorIsNeverRepinned() {
        val session = IwaraFailoverSession()
        session.setBaseHost("origin.iwara.tv")
        assertTrue(session.excludeHost("mikoto.iwara.tv"))
        session.pinOverride("mikoto.iwara.tv")
        assertEquals(null, session.override())
        session.pinDirect("https://mikoto.iwara.tv/view?x=1")
        assertEquals(null, session.directOverride())
        // Untried, unexcluded mirrors still pin normally.
        session.pinOverride("hime.iwara.tv")
        assertEquals("hime.iwara.tv", session.override())
    }

    @Test
    fun excludedMirrorSkippedInFailoverAdvance() {
        val session = IwaraFailoverSession()
        session.setBaseHost("origin.iwara.tv")
        session.excludeHost("mikoto.iwara.tv")
        // Active origin fails over straight past the excluded node.
        assertEquals("hime.iwara.tv", session.tryAdvance("origin.iwara.tv"))
    }

    @Test
    fun exhaustedAlternativesReportNoRoute() {
        val session = IwaraFailoverSession()
        session.setBaseHost("origin.iwara.tv")
        session.excludeHost("mikoto.iwara.tv")
        session.excludeHost("hime.iwara.tv")
        assertFalse(session.hasUntriedFallback())
        assertEquals(emptyList(), session.untriedFallbacks())
        // Active attempt with nowhere to go gives up instead of looping
        // over the abandoned mirrors.
        assertEquals(null, session.tryAdvance("origin.iwara.tv"))
    }

    @Test
    fun exclusionSetIsBounded() {
        val session = IwaraFailoverSession()
        for (i in 0 until RangeChunkedDataSource.MAX_EXCLUDED_HOSTS + 4) {
            session.excludeHost("slow$i.iwara.tv")
        }
        assertEquals(
            RangeChunkedDataSource.MAX_EXCLUDED_HOSTS,
            session.excludedSnapshot().size,
        )
        // Oldest evicted first: slow0..slow3 are gone, slow4+ remain.
        assertFalse(session.isExcluded("slow0.iwara.tv"))
        assertTrue(session.isExcluded("slow4.iwara.tv"))
    }

    @Test
    fun exclusionsCarryAcrossRecoveryReloadButResetOnNewSession() {
        val first = RangeChunkedDataSourceFactory(OkHttpClient())
        first.failoverSession.setBaseHost("origin.iwara.tv")
        first.failoverSession.pinOverride("mikoto.iwara.tv")
        assertEquals("mikoto.iwara.tv", first.excludeSlowRoute())
        val carried = first.failoverSession.excludedSnapshot()
        val reloaded = RangeChunkedDataSourceFactory(
            OkHttpClient(),
            excludedHosts = carried,
        )
        assertTrue(reloaded.failoverSession.isExcluded("mikoto.iwara.tv"))
        assertTrue("hime.iwara.tv" in reloaded.failoverSession.untriedFallbacks())
        assertFalse("mikoto.iwara.tv" in reloaded.failoverSession.untriedFallbacks())
        // A genuinely new session starts with no ban.
        val fresh = RangeChunkedDataSourceFactory(OkHttpClient())
        assertTrue(fresh.failoverSession.excludedSnapshot().isEmpty())
        assertFalse(fresh.failoverSession.isExcluded("mikoto.iwara.tv"))
    }

    @Test
    fun abandonSlowRouteWithNoActiveRouteReturnsNull() {
        assertEquals(null, IwaraFailoverSession().abandonSlowRoute())
    }
}
