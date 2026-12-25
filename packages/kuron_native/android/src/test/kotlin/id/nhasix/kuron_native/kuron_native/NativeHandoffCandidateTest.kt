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
    private fun withParsedUri(block: () -> Unit) {
        Mockito.mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(Mockito.anyString()) }
                .thenAnswer { invocation ->
                    val raw = invocation.getArgument<String>(0)
                    val parsed = java.net.URI(raw)
                    Mockito.mock(Uri::class.java).also { uri ->
                        Mockito.`when`(uri.toString()).thenReturn(raw)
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
            // Ad/probe path tokens are rejected on allowed hosts.
            for (url in listOf(
                "https://cdn.example.com/vast/master.m3u8",
                "https://cdn.example.com/ads/clip.mp4",
                "https://cdn.example.com/probe/ping.m3u8",
            )) {
                assertFalse(
                    VideoPlayerActivity.isNativeHandoffCandidate(url, allowed),
                    url,
                )
            }
        }
    }

    @Test
    fun `kind mapping follows the media extension`() {
        assertEquals(
            "hls",
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/master.m3u8"),
        )
        assertEquals(
            "progressive",
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/4294.mp4/?t=1"),
        )
        assertNull(
            VideoPlayerActivity.nativeHandoffStreamKind("https://h/seg.ts"),
        )
        assertNull(VideoPlayerActivity.nativeHandoffStreamKind(null))
        assertNull(VideoPlayerActivity.nativeHandoffStreamKind("  "))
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
