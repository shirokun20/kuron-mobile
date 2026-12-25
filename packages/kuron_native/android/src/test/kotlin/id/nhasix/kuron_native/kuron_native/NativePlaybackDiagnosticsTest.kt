package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.source.LoadEventInfo
import androidx.media3.exoplayer.source.MediaLoadData
import okhttp3.OkHttpClient
import androidx.media3.datasource.okhttp.OkHttpDataSource
import org.mockito.Mockito
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(androidx.media3.common.util.UnstableApi::class)
class NativePlaybackDiagnosticsTest {

    private data class Captured(
        val event: String,
        val fields: Map<String, Any?>,
        val group: NativeDiagnosticBudget.Group,
    )

    private fun diagnostics(
        captured: MutableList<Captured>,
        active: () -> Boolean = { true },
    ): NativePlaybackDiagnostics = NativePlaybackDiagnostics(
        emit = { event, fields, _, group -> captured.add(Captured(event, fields, group)) },
        isActive = active,
    )

    private fun mockUri(url: String): Uri {
        val uri = Mockito.mock(Uri::class.java)
        Mockito.`when`(uri.toString()).thenReturn(url)
        return uri
    }

    // --- Route sanitization -------------------------------------------------

    @Test
    fun approvedHostSurvivesCredentialsPathQueryFragment() {
        val route = NativePlaybackRoutes.sanitize(
            "https://user:SECRET@mikoto.iwara.tv/view/x.m3u8?token=SECRET#frag",
        )
        assertEquals("https", route.scheme)
        assertEquals("mikoto.iwara.tv", route.host)
        val rendered = "${route.scheme}|${route.host}"
        assertFalse(rendered.contains("SECRET"))
        assertFalse(rendered.contains("/view"))
        assertFalse(rendered.contains("token"))
        assertFalse(rendered.contains("user"))
    }

    @Test
    fun approvedIwaraHostsAllowedExactly() {
        for (host in listOf("iwara.tv", "api.iwara.tv", "mikoto.iwara.tv", "hime.iwara.tv")) {
            assertEquals(host, NativePlaybackRoutes.sanitize("https://$host/a?b=1").host)
        }
    }

    @Test
    fun unknownAndDeceptiveHostsSuppressed() {
        val cases = listOf(
            "https://relay.example.com/view?url=x",
            "https://evil.iwara.tv/x",
            "https://iwara.tv.evil.test/x",
            "https://api.iwara.tv.evil.test/x",
            "http://127.0.0.1:8080/playlist-denied",
            "http://[::1]/x",
            "https://iwara%0a.tv/x",
            "https://mikoto.iwara.tv%2e.evil.test/x",
            "not a url",
            "",
            null,
        )
        for (url in cases) {
            assertNull(NativePlaybackRoutes.sanitize(url).host, "host leaked for: $url")
        }
    }

    @Test
    fun schemeLabelsAreClosedEnum() {
        assertEquals("https", NativePlaybackRoutes.sanitize("https://iwara.tv/x").scheme)
        assertEquals("http", NativePlaybackRoutes.sanitize("http://127.0.0.1/x").scheme)
        assertEquals("file", NativePlaybackRoutes.sanitize("file:///sdcard/a.mp4").scheme)
        assertEquals("content", NativePlaybackRoutes.sanitize("content://media/1").scheme)
        assertEquals("other", NativePlaybackRoutes.sanitize("ftp://iwara.tv/x").scheme)
        assertEquals("other", NativePlaybackRoutes.sanitize("garbage").scheme)
        assertEquals("other", NativePlaybackRoutes.sanitize(null).scheme)
        // file/content never carry a host label.
        assertNull(NativePlaybackRoutes.sanitize("file://iwara.tv/a.mp4").host)
    }

    // --- Stage mapping -------------------------------------------------------

    @Test
    fun stageMappingPerPlan() {
        val s = NativeLoadMapping.stageFor(
            dataType = C.DATA_TYPE_MANIFEST, trackType = C.TRACK_TYPE_VIDEO,
            sourceType = "hls", isHttpError = true, sameDataSpec = false,
        )
        assertEquals("playlist", s)
        assertEquals(
            "playlist",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MANIFEST, C.TRACK_TYPE_VIDEO, "dash", true, false),
        )
        assertEquals(
            "init",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MEDIA_INITIALIZATION, C.TRACK_TYPE_VIDEO, "dash", true, false),
        )
        assertEquals(
            "segment",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MEDIA, C.TRACK_TYPE_VIDEO, "dash", true, false),
        )
        assertEquals(
            "segment",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MEDIA, C.TRACK_TYPE_VIDEO, "hls", true, true),
        )
    }

    @Test
    fun ambiguousHlsInitAndOthersStayOther() {
        // HLS private init DataSpec / resumed-read replacement: a distinct
        // object can never establish the segment stage.
        assertEquals(
            "other",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MEDIA, C.TRACK_TYPE_VIDEO, "hls", true, false),
        )
        // Non-HTTP HLS media failure: no typed same-object evidence.
        assertEquals(
            "other",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MEDIA, C.TRACK_TYPE_VIDEO, "hls", false, true),
        )
        // Progressive streams and text tracks are never segment/playlist.
        assertEquals(
            "other",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MEDIA, C.TRACK_TYPE_VIDEO, "progressive", true, true),
        )
        assertEquals(
            "other",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MEDIA, C.TRACK_TYPE_TEXT, "dash", true, true),
        )
        assertEquals(
            "other",
            NativeLoadMapping.stageFor(C.DATA_TYPE_MANIFEST, C.TRACK_TYPE_VIDEO, "progressive", true, false),
        )
        assertEquals(
            "other",
            NativeLoadMapping.stageFor(C.DATA_TYPE_DRM, C.TRACK_TYPE_VIDEO, "dash", true, true),
        )
    }

    // --- Typed status extraction --------------------------------------------

    private fun invalidResponse(
        code: Int,
        spec: DataSpec,
        message: String = "denied",
    ): HttpDataSource.InvalidResponseCodeException =
        HttpDataSource.InvalidResponseCodeException(
            code, message, null, mapOf("X-Secret" to listOf("SECRET")), spec,
            "SECRET-body".toByteArray(),
        )

    @Test
    fun statusWalkIsBoundedAndTyped() {
        val spec = DataSpec(mockUri("https://mikoto.iwara.tv/x.m3u8"))
        val direct = invalidResponse(403, spec)
        assertEquals(403, NativeLoadMapping.httpStatusOf(direct))

        val wrapped = IOException("wrap", IOException("wrap2", direct))
        assertEquals(403, NativeLoadMapping.httpStatusOf(wrapped))

        // Five links deep: outside the 4-link walk — absent, never guessed.
        var deep: Throwable = direct
        repeat(5) { deep = IOException("layer$it", deep) }
        assertNull(NativeLoadMapping.httpStatusOf(deep))

        assertNull(NativeLoadMapping.httpStatusOf(IOException("SECRET-no-code")))
        assertNull(NativeLoadMapping.httpStatusOf(null))
    }

    @Test
    fun rangeTypedStatusExtractedWithoutRetrySemanticsChange() {
        // NoFailover (protocol refusal) carries its status; the retryable
        // range subtype is a plain IOException (never NoFailover), so the
        // existing catch order in fetchChunk keeps refusal vs retry apart.
        val refusal = id.nhasix.kuron_native.kuron_native.download
            .RangeChunkedDataSource.NoFailoverException("unexpected range response 404", 404)
        assertEquals(404, NativeLoadMapping.httpStatusOf(refusal))

        val retryable = id.nhasix.kuron_native.kuron_native.download
            .RangeChunkedDataSource.RangeStatusException("range response 503", 503)
        assertEquals(503, NativeLoadMapping.httpStatusOf(retryable))
        assertTrue(retryable is IOException)
        assertEquals(
            id.nhasix.kuron_native.kuron_native.download
                .RangeChunkedDataSource.RangeStatusException::class.java,
            retryable.javaClass,
        )
    }

    @Test
    fun loadTimeBuckets() {
        assertEquals("lt1s", NativeLoadMapping.loadTimeBucket(0))
        assertEquals("lt1s", NativeLoadMapping.loadTimeBucket(999))
        assertEquals("1to5s", NativeLoadMapping.loadTimeBucket(1000))
        assertEquals("1to5s", NativeLoadMapping.loadTimeBucket(4999))
        assertEquals("5to15s", NativeLoadMapping.loadTimeBucket(5000))
        assertEquals("5to15s", NativeLoadMapping.loadTimeBucket(14999))
        assertEquals("gte15s", NativeLoadMapping.loadTimeBucket(15000))
        assertNull(NativeLoadMapping.loadTimeBucket(-1))
    }

    @Test
    fun sourceTypeResolution() {
        assertEquals("hls", NativeLoadMapping.resolveSourceType(C.CONTENT_TYPE_HLS, "page"))
        assertEquals("dash", NativeLoadMapping.resolveSourceType(C.CONTENT_TYPE_DASH, null))
        assertEquals(
            "progressive",
            NativeLoadMapping.resolveSourceType(C.CONTENT_TYPE_OTHER, "progressive"),
        )
        assertEquals("progressive", NativeLoadMapping.resolveSourceType(C.CONTENT_TYPE_OTHER, "mp4"))
        assertEquals("other", NativeLoadMapping.resolveSourceType(C.CONTENT_TYPE_OTHER, "page"))
        assertEquals("other", NativeLoadMapping.resolveSourceType(C.CONTENT_TYPE_OTHER, null))
    }

    // --- Correlation state machine ------------------------------------------

    @Test
    fun sequenceSharesOnePlaybackAndPlayerStageCopiesLoadStage() {
        val captured = mutableListOf<Captured>()
        val diag = diagnostics(captured)
        val ref = diag.begin("playlist")
        assertTrue(ref != null && ref.isNotBlank())
        val attempt0 = diag.onSourceSelected(
            0, "hls", NativePlaybackRoutes.sanitize("https://mikoto.iwara.tv/a.m3u8?token=SECRET"),
        )
        val spec = DataSpec(mockUri("https://mikoto.iwara.tv/a.m3u8?token=SECRET"))
        val error = invalidResponse(403, spec, message = "SECRET-denied")
        assertTrue(
            diag.onLoadError(attempt0, error, C.DATA_TYPE_MANIFEST, C.TRACK_TYPE_VIDEO, spec, 120L, false),
        )
        // The player error wraps the very same load exception object:
        // the decision row copies the playlist stage from the snapshot.
        diag.onPlayerDecision("next_native", 2004, IOException("player", error), nextSourceIndex = 1)
        val attempt1 = diag.onSourceSelected(
            1, "hls", NativePlaybackRoutes.sanitize("https://hime.iwara.tv/b.m3u8"),
        )
        diag.onWebSelected(NativePlaybackRoutes.sanitize("https://example.com/page?token=SECRET"))

        assertEquals(0, attempt0)
        assertEquals(1, attempt1)
        assertEquals(
            listOf("native-handoff", "native-selected", "native-load-error", "native-player-error", "native-selected", "native-selected"),
            captured.map { it.event },
        )
        assertTrue(captured.all { it.fields["playback"] == ref })
        val load = captured[2].fields
        assertEquals("playlist", load["stage"])
        assertEquals(403, load["statusCode"])
        assertEquals("load_only", load["decision"])
        assertEquals(false, load["wasCanceled"])
        assertEquals("mikoto.iwara.tv", load["host"])
        assertEquals("https", load["scheme"])
        val decision = captured[3].fields
        assertEquals("next_native", decision["decision"])
        assertEquals(1, decision["nextSourceIndex"])
        assertEquals(2004, decision["errorCode"])
        assertEquals("playlist", decision["stage"])
        assertEquals("hls", decision["sourceType"])
        assertEquals(0, decision["sourceIndex"])
        // Web selection: no source index, scheme kept, unknown host dropped.
        val web = captured[5].fields
        assertEquals("web", web["sourceType"])
        assertFalse(web.containsKey("sourceIndex"))
        assertFalse(web.containsKey("host"))
        // No sentinel anywhere in any payload.
        val rendered = captured.joinToString("|") { it.fields.values.joinToString(",") }
        assertFalse(rendered.contains("SECRET"))
        assertFalse(rendered.contains("/a.m3u8"))
    }

    @Test
    fun nonMatchingPlayerCauseKeepsDecisionWithOtherStage() {
        val captured = mutableListOf<Captured>()
        val diag = diagnostics(captured)
        diag.begin("single")
        val attempt = diag.onSourceSelected(0, "hls", NativePlaybackRoutes.sanitize("https://iwara.tv/a.m3u8"))
        val spec = DataSpec(mockUri("https://iwara.tv/a.m3u8"))
        diag.onLoadError(attempt, invalidResponse(403, spec), C.DATA_TYPE_MANIFEST, C.TRACK_TYPE_VIDEO, spec, 10L, false)
        // Different exception object (callback ordering / identity lost):
        // decision row still emits, stage stays other. No 2004 is invented.
        diag.onPlayerDecision("terminal", null, IOException("unrelated-SECRET"), nextSourceIndex = null)
        val decision = captured.last()
        assertEquals("native-player-error", decision.event)
        assertEquals("other", decision.fields["stage"])
        assertEquals("terminal", decision.fields["decision"])
        assertFalse(decision.fields.containsKey("errorCode"))
        assertFalse(decision.fields.values.joinToString().contains("SECRET"))
    }

    @Test
    fun canceledLoadEmitsNothingButCanceledOnErrorLoadDoes() {
        val captured = mutableListOf<Captured>()
        val diag = diagnostics(captured)
        diag.begin("single")
        val attempt = diag.onSourceSelected(0, "progressive", NativePlaybackRoutes.sanitize("https://iwara.tv/a.mp4"))
        diag.onLoadCanceled()
        assertEquals(2, captured.size) // handoff + selected only

        val spec = DataSpec(mockUri("https://iwara.tv/a.mp4"))
        assertTrue(
            diag.onLoadError(attempt, invalidResponse(403, spec), C.DATA_TYPE_MEDIA, C.TRACK_TYPE_VIDEO, spec, 5L, true),
        )
        val load = captured.last().fields
        assertEquals(true, load["wasCanceled"])
        assertEquals(403, load["statusCode"])
    }

    @Test
    fun staleAttemptAndClosedDiagnosticsEmitNothing() {
        val captured = mutableListOf<Captured>()
        val diag = diagnostics(captured)
        diag.begin("playlist")
        val a0 = diag.onSourceSelected(0, "hls", NativePlaybackRoutes.sanitize("https://iwara.tv/a.m3u8"))
        diag.onSourceSelected(1, "hls", NativePlaybackRoutes.sanitize("https://iwara.tv/b.m3u8"))
        val spec = DataSpec(mockUri("https://iwara.tv/a.m3u8"))
        // Delayed callback captured under the replaced source's attempt.
        assertFalse(
            diag.onLoadError(a0, invalidResponse(403, spec), C.DATA_TYPE_MANIFEST, C.TRACK_TYPE_VIDEO, spec, 1L, false),
        )
        diag.close()
        diag.onPlayerDecision("terminal", 2004, null, null)
        diag.onSourceSelected(2, "hls", NativePlaybackRoutes.sanitize("https://iwara.tv/c.m3u8"))
        assertEquals(listOf("native-handoff", "native-selected", "native-selected"), captured.map { it.event })
    }

    @Test
    fun newSourceClearsLastLoadSnapshot() {
        val captured = mutableListOf<Captured>()
        val diag = diagnostics(captured)
        diag.begin("playlist")
        val a0 = diag.onSourceSelected(0, "hls", NativePlaybackRoutes.sanitize("https://iwara.tv/a.m3u8"))
        val spec = DataSpec(mockUri("https://iwara.tv/a.m3u8"))
        val error = invalidResponse(403, spec)
        diag.onLoadError(a0, error, C.DATA_TYPE_MANIFEST, C.TRACK_TYPE_VIDEO, spec, 1L, false)
        diag.onSourceSelected(1, "hls", NativePlaybackRoutes.sanitize("https://iwara.tv/b.m3u8"))
        diag.onPlayerDecision("terminal", 2004, error, null)
        assertEquals("other", captured.last().fields["stage"])
    }

    @Test
    fun inactiveDiagnosticsGenerateNoRefAndEmitNothing() {
        val captured = mutableListOf<Captured>()
        val diag = diagnostics(captured) { false }
        assertNull(diag.begin("playlist"))
        diag.onSourceSelected(0, "hls", NativePlaybackRoutes.sanitize("https://iwara.tv/a.m3u8"))
        assertTrue(captured.isEmpty())
        assertNull(diag.playbackRef)
    }

    @Test
    fun groupsBudgetIndependently() {
        val budget = NativeDiagnosticBudget()
        repeat(8) { i ->
            assertTrue(budget.admit(NativeDiagnosticBudget.Group.LOAD, "native-load-error", "k$i"))
        }
        assertFalse(budget.admit(NativeDiagnosticBudget.Group.LOAD, "native-load-error", "k9"))
        // Load exhaustion cannot consume decision/info slots.
        assertTrue(budget.admit(NativeDiagnosticBudget.Group.DECISION, "native-player-error", "d0"))
        assertTrue(budget.admit(NativeDiagnosticBudget.Group.INFO, "native-selected", "i0"))
        // Dedupe within a group.
        assertFalse(budget.admit(NativeDiagnosticBudget.Group.DECISION, "native-player-error", "d0"))
        budget.reset()
        assertTrue(budget.admit(NativeDiagnosticBudget.Group.LOAD, "native-load-error", "k0"))
    }

    // --- Loopback integration through the real OkHttp data source -----------

    private fun serve403Once(): Pair<Int, Thread> {
        val server = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
        val serverThread = thread {
            server.accept().use { socket ->
                val reader = socket.getInputStream().bufferedReader()
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                }
                val body = "nope".toByteArray(Charsets.UTF_8)
                val head = "HTTP/1.1 403 Forbidden\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n"
                socket.getOutputStream().write(head.toByteArray(Charsets.US_ASCII) + body)
                socket.getOutputStream().flush()
            }
            server.close()
        }
        return server.localPort to serverThread
    }

    @Test
    fun loopbackOkHttp403MapsPlaylistAndSegmentStages() {
        // Case A: the playlist-denied request itself.
        val (portA, threadA) = serve403Once()
        val specA = DataSpec(mockUri("http://127.0.0.1:$portA/playlist-denied"))
        val dsA = OkHttpDataSource.Factory(OkHttpClient()).createDataSource()
        val exA = assertFailsWith<HttpDataSource.InvalidResponseCodeException> { dsA.open(specA) }
        threadA.join(5_000)

        val captured = mutableListOf<Captured>()
        val diag = diagnostics(captured)
        diag.begin("playlist")
        val attempt = diag.onSourceSelected(
            0, "hls", NativePlaybackRoutes.sanitize("http://127.0.0.1:$portA/playlist-denied"),
        )
        val infoA = LoadEventInfo(1L, specA, 0L)
        val dataA = MediaLoadData(C.DATA_TYPE_MANIFEST)
        assertTrue(diag.onLoadError(attempt, exA, dataA.dataType, dataA.trackType, infoA.dataSpec, infoA.loadDurationMs, false))
        val loadA = captured.last().fields
        assertEquals("playlist", loadA["stage"])
        assertEquals(403, loadA["statusCode"])
        assertEquals("http", loadA["scheme"])
        assertFalse(loadA.containsKey("host")) // loopback host never leaves

        // Case B: ordinary segment failure — same DataSpec object in the
        // load event and the typed exception, DATA_TYPE_MEDIA.
        val (portB, threadB) = serve403Once()
        val specB = DataSpec(mockUri("http://127.0.0.1:$portB/segment-denied"))
        val dsB = OkHttpDataSource.Factory(OkHttpClient()).createDataSource()
        val exB = assertFailsWith<HttpDataSource.InvalidResponseCodeException> { dsB.open(specB) }
        threadB.join(5_000)
        assertTrue(exB.dataSpec === specB)

        val infoB = LoadEventInfo(2L, specB, 0L)
        val dataB = MediaLoadData(C.DATA_TYPE_MEDIA)
        assertTrue(diag.onLoadError(attempt, exB, dataB.dataType, dataB.trackType, infoB.dataSpec, infoB.loadDurationMs, false))
        val loadB = captured.last().fields
        assertEquals("segment", loadB["stage"])
        assertEquals(403, loadB["statusCode"])

        // Ambiguous: a distinct (but equal-looking) DataSpec object cannot
        // establish the segment stage — stays other.
        val specB2 = DataSpec(mockUri("http://127.0.0.1:$portB/segment-denied"))
        assertTrue(diag.onLoadError(attempt, exB, dataB.dataType, dataB.trackType, specB2, 0L, false))
        assertEquals("other", captured.last().fields["stage"])

        // Explicit init stage from the typed data type.
        assertTrue(diag.onLoadError(attempt, exB, C.DATA_TYPE_MEDIA_INITIALIZATION, C.TRACK_TYPE_VIDEO, specB, 0L, false))
        assertEquals("init", captured.last().fields["stage"])

        // Nothing raw ever leaked: loopback address/port/path absent.
        val rendered = captured.joinToString("|") { it.fields.values.joinToString(",") }
        assertNotEquals(-1, rendered.indexOf("playlist")) // stage label only
        assertFalse(rendered.contains("127.0.0.1"))
        assertFalse(rendered.contains("playlist-denied"))
        assertFalse(rendered.contains("segment-denied"))
        assertFalse(rendered.contains("$portA"))
    }
}
