package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import org.junit.jupiter.api.Test
import org.mockito.Mockito
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class NativeHandoffCandidateTest {

    // android.jar stubs Uri.parse in unit tests; AdBlocker (called by the
    // handoff gate) parses through it, so answer with a mock mirroring
    // java.net.URI (same pattern as StreamAdFilterTest).
    private fun <T> withParsedUri(block: () -> T): T {
        return Mockito.mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(Mockito.anyString()) }
                .thenAnswer { invocation ->
                    val raw = invocation.getArgument<String>(0)
                    val parsed = java.net.URI(raw)
                    Mockito.mock(Uri::class.java).also { uri ->
                        Mockito.`when`(uri.toString()).thenReturn(raw)
                        Mockito.`when`(uri.scheme).thenReturn(parsed.scheme)
                        Mockito.`when`(uri.authority).thenReturn(parsed.authority)
                        Mockito.`when`(uri.host).thenReturn(parsed.host)
                        Mockito.`when`(uri.path).thenReturn(parsed.path)
                    }
                }
            block()
        }
    }

    private val allowed = setOf("acek-cdn.com", "cdn.example.com")

    @Test
    fun `accepts allowlisted m3u8 and mp4 including subdomains`() {
        withParsedUri {
            assertTrue(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://edge1.acek-cdn.com/master.m3u8?token=1", allowed,
                ),
            )
            assertTrue(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://cdn.example.com/v/4294.mp4/?v-acctoken=xyz", allowed,
                ),
            )
            assertTrue(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "http://cdn.example.com/clip.mp4", allowed,
                ),
            )
        }
    }

    @Test
    fun `rejects segments thumbnails and non-media paths`() {
        withParsedUri {
            for (url in listOf(
                "https://cdn.example.com/hls/seg42.ts",
                "https://cdn.example.com/hls/init.m4s",
                "https://cdn.example.com/thumb/1.jpeg",
                "https://cdn.example.com/clip.mp4.html",
                "https://cdn.example.com/vtt/captions.vtt",
                "https://cdn.example.com/page.html",
            )) {
                assertFalse(
                    VideoPlayerActivity.isNativeHandoffCandidate(url, allowed),
                    url,
                )
            }
        }
    }

    @Test
    fun `rejects non-http schemes userinfo and non-allowlisted hosts`() {
        withParsedUri {
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "blob:https://cdn.example.com/1.m3u8", allowed,
                ),
            )
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "ftp://cdn.example.com/master.m3u8", allowed,
                ),
            )
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://cdn.example.com@evil.example/master.m3u8", allowed,
                ),
            )
            // Empty userinfo must also be rejected.
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://@cdn.example.com/master.m3u8", allowed,
                ),
            )
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://evil.example/master.m3u8", allowed,
                ),
            )
            // Lookalike suffix host must not match the allow-list entry.
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://evilexample.com/master.m3u8", allowed,
                ),
            )
            // Empty allow-list fails closed.
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://cdn.example.com/master.m3u8", emptySet(),
                ),
            )
        }
    }

    @Test
    fun `rejects ads even on allowlisted hosts`() {
        withParsedUri {
            // Built-in ad host stays blocked even when allow-listed.
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://www.mgid.com/master.m3u8", setOf("mgid.com"),
                ),
            )
            // Explicit extra ad host wins over the allow-list.
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://cdn.example.com/master.m3u8",
                    allowed,
                    setOf("cdn.example.com"),
                ),
            )
            // Ad/probe/judol path patterns are rejected on allowed hosts.
            for (url in listOf(
                "https://cdn.example.com/vast/master.m3u8",
                "https://cdn.example.com/ads/clip.mp4",
                "https://cdn.example.com/probe/ping.m3u8",
                "https://cdn.example.com/assets/kw-mid-ag-v1.mp4",
                "https://cdn.example.com/kw-pr123.mp4",
                "https://cdn.example.com/preroll/spot.webm",
            )) {
                assertFalse(
                    VideoPlayerActivity.isNativeHandoffCandidate(url, allowed),
                    url,
                )
            }
            // Universal mode allows clean unknown CDN hosts while still
            // blocking ad hosts and pre-roll paths.
            assertTrue(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://edge.unknown-cdn.net/stream/master.m3u8",
                    allowed,
                    requireAllowedHost = false,
                ),
            )
            assertFalse(
                VideoPlayerActivity.isNativeHandoffCandidate(
                    "https://edge.unknown-cdn.net/assets/kw-mid-ag-v1.mp4",
                    allowed,
                    requireAllowedHost = false,
                ),
            )
        }
    }

    @Test
    fun `kind mapping follows the media extension`() {
        assertEquals(
            "hls",
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/master.m3u8"),
        )
        assertEquals(
            "dash",
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/manifest.mpd?t=1"),
        )
        assertEquals(
            "progressive",
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/4294.mp4/?t=1"),
        )
        assertEquals(
            "progressive",
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/clip.webm"),
        )
        assertNull(
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/seg.ts"),
        )
        assertNull(
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/clip.mp4.html"),
        )
        assertNull(VideoPlayerActivity.nativeHandoffStreamKind(null))
        assertNull(VideoPlayerActivity.nativeHandoffStreamKind("  "))
    }

    @Test
    fun `handoff headers preserve WebView UA and skip synthetic Origin on same-origin`() {
        val webViewUa = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/128.0.0.0 Mobile Safari/537.36"
        val sameOriginHeaders = VideoPlayerActivity.buildHandoffHeaders(
            streamUrl = "https://nekopoirn.com/media/episode.mp4",
            referer = "https://nekopoirn.com/watch/1",
            userAgent = webViewUa,
            cookie = "sid=abc",
        )
        assertEquals(webViewUa, sameOriginHeaders["User-Agent"])
        assertEquals("https://nekopoirn.com/watch/1", sameOriginHeaders["Referer"])
        assertEquals("sid=abc", sameOriginHeaders["Cookie"])
        assertFalse(sameOriginHeaders.containsKey("Origin"))

        val crossOriginHeaders = withParsedUri {
            VideoPlayerActivity.buildHandoffHeaders(
                streamUrl = "https://cdn.example.net/hls/master.m3u8",
                referer = "https://nekopoirn.com/watch/1",
                userAgent = webViewUa,
            )
        }
        assertEquals(webViewUa, crossOriginHeaders["User-Agent"])
        assertEquals("https://nekopoirn.com", crossOriginHeaders["Origin"])
    }

    @Test
    fun `pill visibility allows brief flash window when toolbar is hidden`() {
        assertTrue(
            VideoPlayerActivity.shouldShowNativeHandoffPill(
                hasCandidate = true,
                webPageActive = true,
                customViewActive = false,
                toolbarVisible = false,
                flashVisible = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldShowNativeHandoffPill(
                hasCandidate = true,
                webPageActive = true,
                customViewActive = true,
                toolbarVisible = false,
                flashVisible = true,
            ),
        )
    }

    @Test
    fun `store is bounded deduped latest-wins and clears on navigation`() {
        val store = VideoPlayerActivity.NativeHandoffCandidates(capacity = 16)
        for (i in 0 until 20) {
            store.add("https://cdn.example.com/$i/master.m3u8", "ref-$i")
        }
        assertEquals(16, store.size())
        assertEquals(
            "https://cdn.example.com/19/master.m3u8",
            store.latest()?.first,
        )
        // Re-adding moves the candidate to the latest slot.
        store.add("https://cdn.example.com/10/master.m3u8", "ref-10b")
        assertEquals(16, store.size())
        assertEquals(
            "https://cdn.example.com/10/master.m3u8",
            store.latest()?.first,
        )
        assertEquals("ref-10b", store.latest()?.second)
        store.clear()
        assertEquals(0, store.size())
        assertNull(store.latest())
    }

    @Test
    fun `scope generation fences stale callbacks across navigation`() {
        val scope = VideoPlayerActivity.NativeHandoffScope()
        val captured = scope.generation()
        assertEquals(captured, scope.generation())
        // Main-frame navigation bumps the scope generation; a callback
        // that captured the old generation now mismatches and must not
        // publish (enforced by the synchronized recheck in the activity).
        scope.bump()
        assertEquals(captured + 1, scope.generation())
        // A superseded client's scope is a different instance entirely.
        val freshScope = VideoPlayerActivity.NativeHandoffScope()
        assertEquals(0L, freshScope.generation())
    }

    @Test
    fun `publish fence rejects bumped and replaced scopes (interleaving)`() {
        val scope = VideoPlayerActivity.NativeHandoffScope()
        val captured = scope.generation()
        // Happy path: same scope active, generation untouched.
        assertTrue(
            VideoPlayerActivity.shouldPublishHandoff(scope, scope, captured),
        )
        // Interleaving 1: navigation bumps generation after capture.
        scope.bump()
        assertFalse(
            VideoPlayerActivity.shouldPublishHandoff(scope, scope, captured),
        )
        // Interleaving 2: a new page replaced the active scope.
        val freshScope = VideoPlayerActivity.NativeHandoffScope()
        assertFalse(
            VideoPlayerActivity.shouldPublishHandoff(
                freshScope, scope, scope.generation(),
            ),
        )
        // Detached (null active) never publishes.
        assertFalse(
            VideoPlayerActivity.shouldPublishHandoff(
                null, freshScope, freshScope.generation(),
            ),
        )
    }

    @Test
    fun `scope probe registration enforces generation detach and cap`() {
        val scope = VideoPlayerActivity.NativeHandoffScope(maxActiveProbes = 2)
        val gen = scope.generation()
        val c1 = Mockito.mock(okhttp3.Call::class.java)
        val c2 = Mockito.mock(okhttp3.Call::class.java)
        val c3 = Mockito.mock(okhttp3.Call::class.java)

        assertTrue(scope.tryRegisterProbeCall(gen, c1))
        assertTrue(scope.tryRegisterProbeCall(gen, c2))
        // Cap of 2 enforced.
        assertFalse(scope.tryRegisterProbeCall(gen, c3))
        assertEquals(2, scope.activeProbeCount())

        // Stale generation cannot register.
        scope.bump()
        assertFalse(scope.tryRegisterProbeCall(gen, c3))

        // Unregister frees a slot for the new generation.
        scope.unregisterProbeCall(c1)
        assertEquals(1, scope.activeProbeCount())
        assertTrue(scope.tryRegisterProbeCall(scope.generation(), c3))

        // Detach rejects further registrations and cancels active calls.
        scope.detach()
        assertFalse(scope.tryRegisterProbeCall(scope.generation(), c1))
        scope.cancelAllProbes()
        // Reservations are retained until callbacks invoke unregisterProbeCall.
        assertEquals(2, scope.activeProbeCount())
        Mockito.verify(c2).cancel()
        Mockito.verify(c3).cancel()
        scope.unregisterProbeCall(c2)
        scope.unregisterProbeCall(c3)
        assertEquals(0, scope.activeProbeCount())
    }

    @Test
    fun `updateProbe ignores stale sequence after candidate re-add`() {
        val store = VideoPlayerActivity.NativeHandoffCandidates(capacity = 16)
        val url = "https://cdn.example.com/movie.mp4"
        val first = store.addCandidate(
            StreamCandidateScorer.StreamCandidate(
                url = url,
                referer = "https://example.com/",
                kind = "progressive",
                capturedAtMs = 0L,
                inAllowedHosts = true,
            ),
        )
        val second = store.addCandidate(
            StreamCandidateScorer.StreamCandidate(
                url = url,
                referer = "https://example.com/new",
                kind = "progressive",
                capturedAtMs = 0L,
                inAllowedHosts = true,
            ),
        )
        // Old probe completion for `first` must NOT clobber `second`.
        assertFalse(
            store.updateProbe(url, first.capturedAtMs) {
                it.copy(probed = true, rejectedReason = "stale-error")
            },
        )
        // Unprobed entry is not surfaced yet; stale rejection must not apply.
        assertNull(store.top())
        // Match candidate identity on updateProbe AND removeIfSequenceMatches.
        assertTrue(
            store.updateProbe(url, second.capturedAtMs) {
                it.copy(probed = true, contentLengthBytes = 10_000_000L)
            },
        )
        assertEquals(10_000_000L, store.top()?.contentLengthBytes)
        assertFalse(store.removeIfSequenceMatches(url, first.capturedAtMs))
        assertEquals(1, store.size())
        assertTrue(store.removeIfSequenceMatches(url, second.capturedAtMs))
        assertEquals(0, store.size())
    }

    @Test
    fun `snapshotCallsBefore cancels only older generation and retains reservation`() {
        val scope = VideoPlayerActivity.NativeHandoffScope(maxActiveProbes = 2)
        val gen0 = scope.generation()
        val oldCall = Mockito.mock(okhttp3.Call::class.java)
        val newCall = Mockito.mock(okhttp3.Call::class.java)

        assertTrue(scope.tryRegisterProbeCall(gen0, oldCall))
        scope.bump()
        val gen1 = scope.generation()
        assertTrue(scope.tryRegisterProbeCall(gen1, newCall))

        val toCancel = scope.snapshotCallsBefore(gen1)
        assertEquals(listOf(oldCall), toCancel)
        scope.cancelCalls(toCancel)
        Mockito.verify(oldCall).cancel()
        Mockito.verify(newCall, Mockito.never()).cancel()
        // Reservation is retained until unregisterProbeCall runs in callback finally.
        assertEquals(2, scope.activeProbeCount())
        scope.unregisterProbeCall(oldCall)
        assertEquals(1, scope.activeProbeCount())
        scope.unregisterProbeCall(newCall)
        assertEquals(0, scope.activeProbeCount())
    }

    @Test
    fun `ranked waits for probed candidates even on allowlisted hosts`() {
        val store = VideoPlayerActivity.NativeHandoffCandidates(capacity = 16)
        val url = "https://cdn.example.com/movie.mp4"
        val added = store.addCandidate(
            StreamCandidateScorer.StreamCandidate(
                url = url,
                referer = "https://example.com/",
                kind = "progressive",
                capturedAtMs = 0L,
                probed = false,
                inAllowedHosts = true,
            ),
        )
        assertEquals(0, store.ranked().size)
        store.updateProbe(url, added.capturedAtMs) {
            it.copy(probed = true, contentLengthBytes = 15_000_000L)
        }
        assertEquals(1, store.ranked().size)
    }

    @Test
    fun `shared probe budget enforces activity-wide cap across replaced scopes`() {
        val shared = java.util.concurrent.atomic.AtomicInteger(0)
        val scope1 = VideoPlayerActivity.NativeHandoffScope(maxActiveProbes = 2, sharedActiveProbes = shared)
        val scope2 = VideoPlayerActivity.NativeHandoffScope(maxActiveProbes = 2, sharedActiveProbes = shared)
        val c1 = Mockito.mock(okhttp3.Call::class.java)
        val c2 = Mockito.mock(okhttp3.Call::class.java)
        val c3 = Mockito.mock(okhttp3.Call::class.java)

        assertTrue(scope1.tryRegisterProbeCall(scope1.generation(), c1))
        assertTrue(scope1.tryRegisterProbeCall(scope1.generation(), c2))
        // Replacing with a fresh scope must NOT bypass the shared cap while callbacks still finish.
        scope1.detach()
        assertFalse(scope2.tryRegisterProbeCall(scope2.generation(), c3))
        // Releasing one finishing callback frees a slot for the new scope.
        scope1.unregisterProbeCall(c1)
        assertTrue(scope2.tryRegisterProbeCall(scope2.generation(), c3))
        scope1.unregisterProbeCall(c2)
        scope2.unregisterProbeCall(c3)
        assertEquals(0, shared.get())
    }

    @Test
    fun `store capacity is capped at 16`() {
        val store = VideoPlayerActivity.NativeHandoffCandidates(capacity = 64)
        for (i in 0 until 20) {
            store.add("https://cdn.example.com/$i/master.m3u8", "ref-$i")
        }
        assertEquals(16, store.size())
    }

    @Test
    fun `ui post coalescing is scoped per scope and generation`() {
        val oldScope = VideoPlayerActivity.NativeHandoffScope()
        val oldGen = oldScope.generation()
        assertTrue(oldScope.tryScheduleUiPost(oldGen))
        // Duplicate post for the same (scope, generation) is coalesced.
        assertFalse(oldScope.tryScheduleUiPost(oldGen))
        // Navigation bumps generation: new generation is NOT suppressed.
        oldScope.bump()
        val nextGen = oldScope.generation()
        assertTrue(oldScope.tryScheduleUiPost(nextGen))
        // A new scope is NOT suppressed by oldScope's pending post.
        val newScope = VideoPlayerActivity.NativeHandoffScope()
        assertTrue(newScope.tryScheduleUiPost(newScope.generation()))
        // Clearing an old generation does not clobber a newer one.
        oldScope.clearUiPost(oldGen)
        assertFalse(oldScope.tryScheduleUiPost(nextGen))
        oldScope.clearUiPost(nextGen)
        assertTrue(oldScope.tryScheduleUiPost(nextGen))
    }

    @Test
    fun `handoff credential policy blocks cross-origin and scheme downgrade`() {
        val entry = "https://cdn.example.com/master.m3u8"
        assertTrue(
            VideoPlayerActivity.shouldKeepHandoffCredential(
                entry, "https://cdn.example.com/seg1.ts",
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldKeepHandoffCredential(
                entry, "https://other-cdn.example.net/seg1.ts",
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldKeepHandoffCredential(
                entry, "http://cdn.example.com/seg1.ts",
            ),
        )
    }

    @Test
    fun `pill visibility requires candidate web page and visible toolbar`() {
        assertTrue(
            VideoPlayerActivity.shouldShowNativeHandoffPill(
                hasCandidate = true,
                webPageActive = true,
                customViewActive = false,
                toolbarVisible = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldShowNativeHandoffPill(
                hasCandidate = false,
                webPageActive = true,
                customViewActive = false,
                toolbarVisible = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldShowNativeHandoffPill(
                hasCandidate = true,
                webPageActive = false,
                customViewActive = false,
                toolbarVisible = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldShowNativeHandoffPill(
                hasCandidate = true,
                webPageActive = true,
                customViewActive = true,
                toolbarVisible = true,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldShowNativeHandoffPill(
                hasCandidate = true,
                webPageActive = true,
                customViewActive = false,
                toolbarVisible = false,
            ),
        )
    }
}
