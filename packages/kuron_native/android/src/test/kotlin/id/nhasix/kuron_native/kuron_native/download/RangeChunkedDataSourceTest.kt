package id.nhasix.kuron_native.kuron_native.download

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import okhttp3.OkHttpClient
import org.mockito.Mockito
import java.io.BufferedReader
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
import kotlin.test.assertTrue

/**
 * RangeChunkedDataSource regression tests with zero external deps — the HTTP
 * origin is a minimal [ServerSocket] loopback server.
 *
 * Covers the review findings: strictly aligned chunk fetches on unaligned
 * opens (incl. a `moov`-style tail read), plain-streaming fallback + idempotent
 * double-close without NPE, and prompt cancellation without deadlock.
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

        @Volatile
        private var running = true
        private val acceptThread = thread(isDaemon = true, name = "fake-origin") {
            while (running) {
                try {
                    val client = socket.accept()
                    thread(isDaemon = true) { serve(client) }
                } catch (_: Exception) {
                    // Closed during stop().
                }
            }
        }

        private fun serve(client: Socket) {
            client.use { sock ->
                val reader: BufferedReader =
                    BufferedReader(InputStreamReader(sock.getInputStream()))
                val requestLine = reader.readLine() ?: return
                val path = requestLine.split(" ").getOrNull(1).orEmpty()
                var range: String? = null
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    if (line.startsWith("Range:", ignoreCase = true)) {
                        range = line.substringAfter(':').trim()
                    }
                }
                val match = Regex("""bytes=(\d+)-(\d+)""").find(range.orEmpty())
                val response = if (honorRange && path == "/video" && match != null) {
                    val start = match.groupValues[1].toLong().coerceAtMost(content.size - 1L)
                    val end = match.groupValues[2].toLong().coerceAtMost(content.size - 1L)
                    rangesSeen.add("$start-$end")
                    val slice = content.copyOfRange(start.toInt(), (end + 1).toInt())
                    FakeResponse(
                        206,
                        "Partial Content",
                        mapOf(
                            "Accept-Ranges" to "bytes",
                            "Content-Range" to "bytes $start-$end/${content.size}",
                        ),
                        slice,
                    )
                } else {
                    // No Range (or range-ignoring origin): 200 + full body.
                    FakeResponse(200, "OK", emptyMap(), content)
                }
                val out = sock.getOutputStream()
                val head = buildString {
                    append("HTTP/1.1 ${response.code} ${response.reason}\r\n")
                    append("Content-Length: ${response.body.size}\r\n")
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

    private fun newSource(): RangeChunkedDataSource =
        RangeChunkedDataSource(OkHttpClient())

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
        // Every stored fetch is chunk-aligned (probe excepted): the 1-byte
        // total probe is the only request allowed to start off-alignment,
        // and no request may span more than one chunk.
        val dataRanges = requestedRanges.toList().filterNot { it == "$pos-$pos" }
        assertTrue(dataRanges.isNotEmpty(), "expected aligned chunk fetch, saw none")
        for (range in dataRanges) {
            val (start, end) = range.split("-").map(String::toLong)
            assertEquals(0L, start % CHUNK, "unaligned fetch start: $range")
            assertTrue(end - start + 1 <= CHUNK, "unbounded fetch: $range")
        }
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
        val dataRanges = requestedRanges.toList().filterNot { it == "$pos-$pos" }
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
