package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.okhttp.OkHttpDataSource
import id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSourceFactory
import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.jupiter.api.Test
import org.mockito.Mockito
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Collections
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Per-hop origin header policy (both player factories share the network
 * interceptor built by [SubtitleHeaderPolicy.interceptor]): entry headers
 * ride same-origin requests only, allowlisted headers always, Referer
 * degrades to origin-only cross-origin, credentials additionally survive
 * inside the Iwara family for handoff-no-subtitles entries only. Track
 * (`VideoSubtitleEntry.headers`) credentials are never applied anywhere.
 */
internal class SubtitleHeaderPolicyTest {

    private val entryHeaders = mapOf(
        "User-Agent" to "KuronTest/1.0",
        "Accept" to "text/vtt",
        "Referer" to "https://stream.example/watch/ep1?token=secret",
        "Origin" to "https://stream.example",
        "X-Custom" to "site-token",
        "Cookie" to "sess=abc",
        "Authorization" to "Bearer x",
        "Range" to "bytes=0-1",
    )

    private fun policy(
        requestUrl: String,
        allowFamily: Boolean = false,
        streamOrigin: String = "https://stream.example/v/master.m3u8",
    ): Map<String, String> =
        SubtitleHeaderPolicy.headersForRequest(
            streamOrigin = streamOrigin,
            entryHeaders = entryHeaders,
            requestUrl = requestUrl,
            allowFamilyCredentials = allowFamily,
        )

    @Test
    fun `same origin keeps entry headers except Range`() {
        val out = policy("https://stream.example:443/subs/en.vtt")
        assertEquals("site-token", out["X-Custom"])
        assertEquals("sess=abc", out["Cookie"])
        assertEquals(
            "https://stream.example/watch/ep1?token=secret",
            out["Referer"],
        )
        assertFalse(out.keys.any { it.equals("Range", ignoreCase = true) })
    }

    @Test
    fun `cross origin keeps only allowlist and origin-only referer`() {
        val out = policy("https://cdn.other.example/subs/en.vtt")
        assertEquals("KuronTest/1.0", out["User-Agent"])
        assertEquals("text/vtt", out["Accept"])
        assertEquals("https://stream.example", out["Referer"])
        assertFalse(out.containsKey("X-Custom"))
        assertFalse(out.containsKey("Cookie"))
        assertFalse(out.containsKey("Authorization"))
        assertFalse(out.containsKey("Origin"))
    }

    @Test
    fun `downgrade and port change are cross-origin`() {
        assertFalse(policy("http://stream.example/subs/en.vtt").containsKey("X-Custom"))
        assertFalse(policy("https://stream.example:8443/subs/en.vtt").containsKey("X-Custom"))
        assertFalse(policy("not a url").containsKey("X-Custom"))
    }

    @Test
    fun `userinfo request url fails closed beyond allowlist`() {
        val out = policy("https://user:pass@stream.example/subs/en.vtt")
        assertEquals("KuronTest/1.0", out["User-Agent"])
        assertFalse(out.containsKey("X-Custom"))
        assertFalse(out.containsKey("Cookie"))
    }

    @Test
    fun `CR LF values are dropped`() {
        val dirty = entryHeaders + ("X-Bad" to "a\r\nInjected: 1")
        val out = SubtitleHeaderPolicy.headersForRequest(
            streamOrigin = "https://stream.example/v/master.m3u8",
            entryHeaders = dirty,
            requestUrl = "https://stream.example/subs/en.vtt",
            allowFamilyCredentials = false,
        )
        assertFalse(out.containsKey("X-Bad"))
    }

    @Test
    fun `family credentials only when allowed and inside Iwara family`() {
        val iwara = "https://asta.iwara.tv/view/1"
        val kept = policy(
            requestUrl = "https://mikoto.iwara.tv/view/1",
            allowFamily = true,
            streamOrigin = iwara,
        )
        assertEquals("sess=abc", kept["Cookie"])
        assertFalse(kept.containsKey("X-Custom")) // non-credentials stay same-origin

        val stripped = policy(
            requestUrl = "https://mikoto.iwara.tv/view/1",
            allowFamily = false,
            streamOrigin = iwara,
        )
        assertFalse(stripped.containsKey("Cookie"))

        val offFamily = policy(
            requestUrl = "https://evil.example/view/1",
            allowFamily = true,
            streamOrigin = iwara,
        )
        assertFalse(offFamily.containsKey("Cookie"))
    }

    @Test
    fun `factory gate handoff entry without subtitles allows family only`() {
        val handoffNoSubs = VideoStreamEntry(
            id = VideoPlayerActivity.HANDOFF_SOURCE_ID_PREFIX,
            label = "handoff",
            url = "https://asta.iwara.tv/view/1",
            kind = "progressive",
            isTransientHandoff = true,
        )
        val handoffWithSubs = handoffNoSubs.copy(
            subtitles = listOf(VideoSubtitleEntry(url = "https://cdn.example/en.vtt")),
        )
        val tracked = handoffNoSubs.copy(id = "tracked-1")
        assertTrue(VideoPlayerActivity.subtitleAllowFamilyCredentials(handoffNoSubs))
        assertFalse(VideoPlayerActivity.subtitleAllowFamilyCredentials(handoffWithSubs))
        assertFalse(VideoPlayerActivity.subtitleAllowFamilyCredentials(tracked))

        // A Dart-parsed entry claiming the reserved handoff ID has no
        // locally-established provenance and must not qualify.
        val parsed = VideoPlaylistSessionStore.parseSources(
            listOf(
                mapOf(
                    "id" to VideoPlayerActivity.HANDOFF_SOURCE_ID_PREFIX,
                    "label" to "spoof",
                    "url" to "https://asta.iwara.tv/view/1",
                    "kind" to "progressive",
                ),
            ),
        ).single()
        assertFalse(parsed.isTransientHandoff)
        assertFalse(VideoPlayerActivity.subtitleAllowFamilyCredentials(parsed))
    }

    @Test
    fun `sanitize drops blanks controls bad names and Range`() {
        val dirty = mapOf(
            "User-Agent" to "KuronTest/1.0",
            "Bad Name" to "x",
            "X-Blank" to "   ",
            "X-Ctrl" to "a\u0001b",
            "X-Crlf" to "a\r\nB: 1",
            "X-NonAscii" to "café",
            "Range" to "bytes=0-1",
            " X-Trimmed " to "ok",
        )
        val clean = SubtitleHeaderPolicy.sanitizeEntryHeaders(dirty)
        assertEquals(
            mapOf("User-Agent" to "KuronTest/1.0", "X-Trimmed" to "ok"),
            clean,
        )
        // Policy output for a same-origin request matches the sanitized set.
        val out = SubtitleHeaderPolicy.headersForRequest(
            streamOrigin = "https://stream.example/v/master.m3u8",
            entryHeaders = dirty,
            requestUrl = "https://stream.example/subs/en.vtt",
            allowFamilyCredentials = false,
        )
        assertEquals(clean.keys, out.keys)
    }

    @Test
    fun `stream url with userinfo fails closed beyond allowlist`() {
        val out = policy(
            requestUrl = "https://stream.example/subs/en.vtt",
            streamOrigin = "https://user:pass@stream.example/v/master.m3u8",
        )
        assertEquals("KuronTest/1.0", out["User-Agent"])
        assertFalse(out.containsKey("X-Custom"))
        assertFalse(out.containsKey("Cookie"))
    }

    // --- On-wire loopback -------------------------------------------------

    private class Loopback(
        val content: ByteArray,
        var redirectTo: String? = null,
    ) {
        private val socket = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        val port: Int = socket.localPort
        val seen: MutableList<Pair<String, List<String>>> =
            Collections.synchronizedList(mutableListOf())
        @Volatile private var running = true

        init {
            thread(isDaemon = true) {
                while (running) {
                    try {
                        val client = socket.accept()
                        thread(isDaemon = true) { runCatching { serve(client) } }
                    } catch (_: Exception) {
                    }
                }
            }
        }

        private fun serve(client: Socket) {
            client.use { sock ->
                val reader = BufferedReader(InputStreamReader(sock.getInputStream()))
                val requestLine = reader.readLine() ?: return
                val headers = mutableListOf<String>()
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    headers += line
                }
                val path = requestLine.split(' ').getOrNull(1) ?: ""
                seen += path to headers.toList()
                val out = sock.getOutputStream()
                val target = redirectTo
                if (target != null && path.startsWith("/video")) {
                    val resp = "HTTP/1.1 302 Found\r\nLocation: $target\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    out.write(resp.toByteArray()); out.flush(); return
                }
                val range = headers.firstOrNull { it.startsWith("Range:", ignoreCase = true) }
                    ?.substringAfter(':')?.trim()
                val m = range?.let { Regex("""bytes=(\d+)-(\d*)""").find(it) }
                if (m != null) {
                    val start = m.groupValues[1].toLong().coerceIn(0L, content.size.toLong())
                    val endRaw = m.groupValues[2].toLongOrNull()
                    val end = (endRaw ?: (content.size - 1L)).coerceIn(start, content.size - 1L)
                    val body = content.copyOfRange(start.toInt(), (end + 1).toInt())
                    val head = "HTTP/1.1 206 Partial Content\r\n" +
                        "Content-Range: bytes $start-$end/${content.size}\r\n" +
                        "Content-Length: ${body.size}\r\nConnection: close\r\n\r\n"
                    out.write(head.toByteArray()); out.write(body); out.flush()
                } else {
                    val head = "HTTP/1.1 200 OK\r\nContent-Length: ${content.size}\r\nConnection: close\r\n\r\n"
                    out.write(head.toByteArray()); out.write(content); out.flush()
                }
            }
        }

        fun stop() {
            running = false
            runCatching { socket.close() }
        }

        fun headerPresent(pathPrefix: String, name: String): Boolean =
            seen.any { (p, hs) ->
                p.startsWith(pathPrefix) && hs.any { it.startsWith("$name:", ignoreCase = true) }
            }
    }

    private fun mockUri(url: String): Uri {
        val uri = Mockito.mock(Uri::class.java)
        Mockito.`when`(uri.toString()).thenReturn(url)
        return uri
    }

    @Test
    fun `range lane redirect hop strips custom and credentials but keeps Range`() {
        val content = ByteArray(4096) { (it % 251).toByte() }
        val second = Loopback(content)
        val first = Loopback(content, redirectTo = "http://127.0.0.1:${second.port}/target")
        try {
            val streamUrl = "http://127.0.0.1:${first.port}/video"
            val wireHeaders = entryHeaders - "Range"
            // Production wiring: the exact client factory VideoPlayerActivity
            // installs into the range transport.
            val entry = VideoStreamEntry(
                id = "tracked-1",
                label = "tracked",
                url = streamUrl,
                kind = "progressive",
            )
            val client = VideoPlayerActivity.policyClientFor(
                entry,
                wireHeaders,
                OkHttpClient.Builder()
                    .connectTimeout(5, TimeUnit.SECONDS)
                    .readTimeout(5, TimeUnit.SECONDS)
                    .followRedirects(true)
                    .build(),
            )
            val factory = RangeChunkedDataSourceFactory(
                client,
                wireHeaders,
                fallbackHosts = emptyList(),
            )
            val source = factory.createDataSource()
            val opened = source.open(
                DataSpec(mockUri(streamUrl), 0L, content.size.toLong()),
            )
            try {
                assertEquals(content.size.toLong(), opened)
            } finally {
                source.close()
            }
            // Hop 1 (same origin as stream): X-Custom retained.
            assertTrue(first.headerPresent("/video", "X-Custom"), "hop1: ${first.seen}")
            // Hop 2 (cross-origin): stripped; allowlist + Media3 Range survive.
            assertFalse(second.headerPresent("/target", "X-Custom"), "hop2: ${second.seen}")
            assertFalse(second.headerPresent("/target", "Cookie"), "hop2: ${second.seen}")
            assertTrue(second.headerPresent("/target", "User-Agent"), "hop2: ${second.seen}")
            assertTrue(second.headerPresent("/target", "Range"), "hop2: ${second.seen}")
        } finally {
            first.stop(); second.stop()
        }
    }

    @Test
    fun `plain OkHttpDataSource survives dirty entry headers and strips per hop`() {
        // Real plain-lane wiring: sanitized defaults installed on
        // OkHttpDataSource would throw at request-build time unsanitized;
        // the production policy client must also keep Media3 Range and
        // strip entry headers on the cross-origin redirect hop.
        val content = ByteArray(4096) { (it % 251).toByte() }
        val second = Loopback(content)
        val first = Loopback(content, redirectTo = "http://127.0.0.1:${second.port}/target")
        try {
            val streamUrl = "http://127.0.0.1:${first.port}/video"
            val dirty = entryHeaders + mapOf(
                "Bad Name" to "x",
                "X-Blank" to "  ",
                "X-Ctrl" to "a\u0001b",
                "X-NonAscii" to "café",
            )
            val clean = SubtitleHeaderPolicy.sanitizeEntryHeaders(dirty)
            val entry = VideoStreamEntry(
                id = "tracked-1",
                label = "tracked",
                url = streamUrl,
                kind = "hls",
                subtitles = listOf(
                    VideoSubtitleEntry(
                        url = "http://127.0.0.1:${second.port}/subs/en.vtt",
                        // Sentinel: track credentials must never be applied
                        // on the shared transport, same-origin or not.
                        headers = mapOf("X-Track-Secret" to "must-not-leak"),
                    ),
                ),
            )
            val client = VideoPlayerActivity.policyClientFor(
                entry,
                clean,
                OkHttpClient.Builder()
                    .connectTimeout(5, TimeUnit.SECONDS)
                    .readTimeout(5, TimeUnit.SECONDS)
                    .followRedirects(true)
                    .build(),
            )
            val factory = OkHttpDataSource.Factory(client).apply {
                setDefaultRequestProperties(clean)
            }
            // Ranged media open through the redirect chain.
            val media = factory.createDataSource()
            val opened = media.open(
                DataSpec(mockUri(streamUrl), 0L, content.size.toLong()),
            )
            try {
                assertEquals(content.size.toLong(), opened)
            } finally {
                media.close()
            }
            assertFalse(second.headerPresent("/target", "X-Custom"), "hop2: ${second.seen}")
            assertFalse(second.headerPresent("/target", "Cookie"), "hop2: ${second.seen}")
            assertFalse(second.headerPresent("/target", "Bad Name"), "hop2: ${second.seen}")
            assertTrue(second.headerPresent("/target", "Range"), "hop2: ${second.seen}")

            // No-Range subtitle-collision case: LENGTH_UNSET makes this a
            // plain GET (no Range) of a cross-origin track URL — it must
            // carry no entry credentials and no track-only headers.
            val sub = factory.createDataSource()
            sub.open(
                DataSpec(
                    mockUri("http://127.0.0.1:${second.port}/subs/en.vtt"),
                    0L,
                    C.LENGTH_UNSET.toLong(),
                ),
            )
            try {
                assertFalse(
                    second.headerPresent("/subs/en.vtt", "Range"),
                    "sub must be rangeless: ${second.seen}",
                )
                assertFalse(
                    second.headerPresent("/subs/en.vtt", "Cookie"),
                    "sub: ${second.seen}",
                )
                assertFalse(
                    second.headerPresent("/subs/en.vtt", "X-Custom"),
                    "sub: ${second.seen}",
                )
                assertFalse(
                    second.headerPresent("/subs/en.vtt", "X-Track-Secret"),
                    "track sentinel leaked: ${second.seen}",
                )
                assertTrue(
                    second.headerPresent("/subs/en.vtt", "User-Agent"),
                    "sub: ${second.seen}",
                )
            } finally {
                sub.close()
            }

            // Same-origin retention: a rangeless GET of a track URL on the
            // stream origin keeps normal entry headers — but still never
            // the track-only sentinel.
            val subSame = factory.createDataSource()
            subSame.open(
                DataSpec(
                    mockUri("http://127.0.0.1:${first.port}/subs/en.vtt"),
                    0L,
                    C.LENGTH_UNSET.toLong(),
                ),
            )
            try {
                assertFalse(
                    first.headerPresent("/subs/en.vtt", "Range"),
                    "subSame must be rangeless: ${first.seen}",
                )
                assertTrue(
                    first.headerPresent("/subs/en.vtt", "X-Custom"),
                    "same-origin entry headers retained: ${first.seen}",
                )
                assertFalse(
                    first.headerPresent("/subs/en.vtt", "X-Track-Secret"),
                    "track sentinel leaked same-origin: ${first.seen}",
                )
            } finally {
                subSame.close()
            }
        } finally {
            first.stop(); second.stop()
        }
    }

    @Test
    fun `plain lane second hop drops custom header`() {
        val content = ByteArray(64) { 65 }
        val second = Loopback(content)
        val first = Loopback(content, redirectTo = "http://127.0.0.1:${second.port}/target")
        try {
            val streamUrl = "http://127.0.0.1:${first.port}/video"
            val wireHeaders = entryHeaders - "Range"
            val client = OkHttpClient.Builder()
                .connectTimeout(5, TimeUnit.SECONDS)
                .readTimeout(5, TimeUnit.SECONDS)
                .followRedirects(true)
                .addNetworkInterceptor(
                    SubtitleHeaderPolicy.interceptor(
                        streamUrl,
                        wireHeaders,
                        allowFamilyCredentials = false,
                    ),
                )
                .build()
            val req = Request.Builder().url(streamUrl)
            for ((k, v) in wireHeaders) req.header(k, v)
            client.newCall(req.build()).execute().use { resp ->
                assertEquals(200, resp.code)
            }
            assertFalse(second.headerPresent("/target", "X-Custom"), "hop2: ${second.seen}")
            assertTrue(second.headerPresent("/target", "User-Agent"), "hop2: ${second.seen}")
        } finally {
            first.stop(); second.stop()
        }
    }
}
