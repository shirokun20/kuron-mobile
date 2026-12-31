package id.nhasix.kuron_native.kuron_native

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.TrackGroup
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.Tracks
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * P0 in-activity WebView-to-native subtitle handoff (collector admission,
 * candidate field, capture/live merge) and P0b one-shot embedded-text
 * auto-select plan. The Activity-side wiring (scope fences, flag reset in
 * playNativeSource) is exercised through the same pure helpers the
 * production paths call.
 */
internal class HandoffSubtitleAutoSelectTest {

    // ---------- P0: collector admission ----------

    @Test
    fun `collector admits distinct urls in order and rejects duplicates`() {
        val collector = VideoPlayerActivity.HandoffSubtitleCollector()

        assertTrue(collector.admit("https://cdn.example/en.vtt"))
        assertTrue(collector.admit("https://cdn.example/id.srt"))
        assertFalse(collector.admit("https://cdn.example/en.vtt"))

        assertEquals(
            listOf("https://cdn.example/en.vtt", "https://cdn.example/id.srt"),
            collector.snapshot(),
        )
        assertEquals(2, collector.size())
    }

    @Test
    fun `collector stops at the shared sniff cap`() {
        val collector = VideoPlayerActivity.HandoffSubtitleCollector()

        repeat(ProxyWebViewHandler.MAX_COLLECTED_SUBTITLES + 4) { i ->
            collector.admit("https://cdn.example/s$i.vtt")
        }

        assertEquals(ProxyWebViewHandler.MAX_COLLECTED_SUBTITLES, collector.size())
        assertEquals(
            listOf("https://cdn.example/s0.vtt"),
            collector.snapshot().take(1),
        )
    }

    @Test
    fun `collector clear resets admission for the next page session`() {
        val collector = VideoPlayerActivity.HandoffSubtitleCollector()
        collector.admit("https://cdn.example/old.vtt")

        collector.clear()

        assertEquals(0, collector.size())
        assertTrue(collector.snapshot().isEmpty())
        // Same URL is admissible again after reset (new session scope).
        assertTrue(collector.admit("https://cdn.example/old.vtt"))
    }

    @Test
    fun `subtitle candidate filter reuses sniff rules including sprite rejection`() {
        assertTrue(ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/en.vtt"))
        assertTrue(ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/id.srt?token=1"))
        assertTrue(ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/cap.ass"))
        assertTrue(ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/subs/en"))
        // Sprite/storyboard sheets and non-subtitle media are not dialogue tracks.
        assertFalse(ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/preview.vtt"))
        assertFalse(
            ProxyWebViewHandler.isSubtitleCandidate(
                "https://cdn.example/sprites.vtt?xywh=0,0,160,90",
            ),
        )
        assertFalse(ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/master.m3u8"))
        assertFalse(ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/movie.mp4"))
        // Playlists/files under subtitle-looking paths are media, not
        // sidecars — the extensionless rule must not admit them.
        assertFalse(
            ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/subs/master.m3u8"),
        )
        assertFalse(
            ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/captions/manifest.mpd"),
        )
        // Classification is path-based: query text neither rejects a real
        // sidecar nor admits media through query-only subtitle paths.
        assertTrue(
            ProxyWebViewHandler.isSubtitleCandidate(
                "https://cdn.example/en.vtt?video=episode.mp4",
            ),
        )
        assertFalse(
            ProxyWebViewHandler.isSubtitleCandidate(
                "https://cdn.example/watch?next=/subs/en.vtt",
            ),
        )
        assertFalse(
            ProxyWebViewHandler.isSubtitleCandidate(
                "https://cdn.example/subs/master.m3u8?token=1",
            ),
        )
        // Authority is not path: a host literally named "subs" does not
        // make /en an extensionless subtitle route.
        assertFalse(
            ProxyWebViewHandler.isSubtitleCandidate("https://subs.example/en"),
        )
        assertTrue(
            ProxyWebViewHandler.isSubtitleCandidate("https://cdn.example/subs/en"),
        )
    }

    @Test
    fun `entry-captured generation fences pre-navigation callbacks after invalidation`() {
        // Production transition simulation (as invalidateHandoffScope does
        // on onPageStarted / in-page source click): bump generation, clear
        // both stores. A callback that captured the generation at intercept
        // entry from the prior document must not publish afterwards, while
        // post-transition callbacks capture the new generation and do.
        val scope = VideoPlayerActivity.NativeHandoffScope()
        val collector = VideoPlayerActivity.HandoffSubtitleCollector()
        val entryGeneration = scope.generation()
        assertTrue(
            VideoPlayerActivity.shouldPublishHandoff(scope, scope, entryGeneration),
        )

        scope.bump()
        collector.clear()

        assertFalse(
            VideoPlayerActivity.shouldPublishHandoff(scope, scope, entryGeneration),
        )
        assertTrue(collector.snapshot().isEmpty())
        assertTrue(
            VideoPlayerActivity.shouldPublishHandoff(scope, scope, scope.generation()),
        )
        // The -1 inactive-scope token never matches a live generation.
        assertFalse(VideoPlayerActivity.shouldPublishHandoff(scope, scope, -1L))
    }

    @Test
    fun `transition fence quarantines sidecars until probe-valid ownership`() {
        // Production transition simulation for an in-page source switch:
        // the boundary installs pending state with the prior source's
        // candidate URLs denied. Media from the new source admits (not
        // denied); every sidecar quarantines — including a shared
        // sidecar the new source requests once before its master
        // validates. Ownership keys admission to the confirming
        // manifest's declared subtitle renditions: declared sidecars
        // admit (shared URL, and a legitimate sidecar on a separate
        // captions CDN), undeclared late old-stream sidecars drop on
        // any origin, and with a declaring master the fence stays
        // keyed to the declared set afterwards.
        val fence = VideoPlayerActivity.HandoffTransitionFence()
        fence.installPending(
            deniedMediaUrls = listOf("https://old.example/master.m3u8"),
        )

        assertTrue(fence.isPending())
        assertTrue(fence.isDeniedMedia("https://old.example/master.m3u8"))
        assertFalse(fence.isDeniedMedia("https://new.example/master.m3u8"))

        fence.quarantineSubtitle("https://cdn.example/shared.vtt")
        fence.quarantineSubtitle("https://caps.example/en.vtt")
        fence.quarantineSubtitle("https://old.example/late.vtt")
        fence.quarantineSubtitle("https://cdn.example/undeclared.vtt")
        assertEquals(
            listOf(
                "https://cdn.example/shared.vtt",
                "https://caps.example/en.vtt",
                "https://old.example/late.vtt",
                "https://cdn.example/undeclared.vtt",
            ),
            fence.quarantineSnapshot(),
        )

        val admitted = fence.confirmOwnership(
            candidateUrl = "https://cdn.example/master.m3u8",
            declaredSubtitleUrls = setOf(
                "https://cdn.example/shared.vtt",
                "https://caps.example/en.vtt",
            ),
            restrictToDeclared = true,
        )

        assertEquals(
            listOf(
                "https://cdn.example/shared.vtt",
                "https://caps.example/en.vtt",
            ),
            admitted,
        )
        assertFalse(fence.isPending())
        assertTrue(fence.isConfirmed())
        assertTrue(fence.isDeclaredSubtitle("https://cdn.example/shared.vtt"))
        assertFalse(fence.isDeclaredSubtitle("https://old.example/late.vtt"))
        // Prior-media deny survives ownership: the old playlist stays
        // unselectable on this page until reset (scope/source change).
        assertTrue(fence.isDeniedMedia("https://old.example/master.m3u8"))
        // Undeclared evidence is retained (bounded), not consumed by the
        // first master: a concurrent second master can still claim its
        // own declared subset from the same quarantine.
        assertEquals(
            listOf(
                "https://old.example/late.vtt",
                "https://cdn.example/undeclared.vtt",
            ),
            fence.quarantineSnapshot(),
        )
        val secondAdmitted = fence.confirmOwnership(
            candidateUrl = "https://old.example/other-master.m3u8",
            declaredSubtitleUrls = setOf("https://old.example/late.vtt"),
            restrictToDeclared = true,
        )
        assertEquals(listOf("https://old.example/late.vtt"), secondAdmitted)
        assertEquals(
            setOf(
                "https://cdn.example/shared.vtt",
                "https://caps.example/en.vtt",
            ),
            fence.captureState().confirmedByCandidate["https://cdn.example/master.m3u8"],
        )
        assertEquals(
            setOf("https://old.example/late.vtt"),
            fence.captureState().confirmedByCandidate["https://old.example/other-master.m3u8"],
        )
        assertEquals(
            listOf("https://cdn.example/undeclared.vtt"),
            fence.quarantineSnapshot(),
        )
        fence.reset()
        assertFalse(fence.isDeniedMedia("https://old.example/master.m3u8"))
        assertFalse(fence.isConfirmed())
    }

    @Test
    fun `transition fence settle retains evidence for later master ownership`() {
        // Non-master routes settle explicitly: quarantine-all ends but
        // evidence survives for a later master confirmation or tap-time
        // assembly instead of being lost with an empty declaration set.
        val fence = VideoPlayerActivity.HandoffTransitionFence()
        fence.installPending(deniedMediaUrls = listOf("https://old.example/m.m3u8"))
        fence.quarantineSubtitle("https://cdn.example/en.vtt")

        fence.settleWithoutOwnership()

        // Settlement alone never attributes anything: pending ends, but
        // the single routing rule still quarantines every post-switch
        // sidecar until a master declares it — an old VTT arriving a
        // moment later stays evidence, never collector content.
        assertFalse(fence.isPending())
        assertFalse(fence.isConfirmed())
        assertEquals(
            VideoPlayerActivity.HandoffTransitionFence.Route.QUARANTINE,
            fence.routeSubtitle("https://old.example/late.vtt"),
        )
        assertEquals(
            listOf("https://cdn.example/en.vtt"),
            fence.quarantineSnapshot(),
        )
        fence.quarantineSubtitle("https://old.example/late.vtt")
        assertEquals(
            listOf(
                "https://cdn.example/en.vtt",
                "https://old.example/late.vtt",
            ),
            fence.quarantineSnapshot(),
        )
        // A later master with NO declarations changes nothing: routing
        // stays quarantine and retained evidence is not consumed.
        val noneAdmitted = fence.confirmOwnership(
            candidateUrl = "https://cdn.example/bare-master.m3u8",
            declaredSubtitleUrls = emptySet(),
            restrictToDeclared = false,
        )
        assertTrue(noneAdmitted.isEmpty())
        assertEquals(
            VideoPlayerActivity.HandoffTransitionFence.Route.QUARANTINE,
            fence.routeSubtitle("https://old.example/late.vtt"),
        )
        assertEquals(2, fence.quarantineSnapshot().size)
        val admitted = fence.confirmOwnership(
            candidateUrl = "https://cdn.example/master.m3u8",
            declaredSubtitleUrls = setOf("https://cdn.example/en.vtt"),
            restrictToDeclared = true,
        )
        assertEquals(listOf("https://cdn.example/en.vtt"), admitted)
        // Undeclared evidence stays retained for tap-time resolution.
        assertEquals(
            listOf("https://old.example/late.vtt"),
            fence.quarantineSnapshot(),
        )
    }

    @Test
    fun `assemble handoff subtitles keys strictly to the chosen candidate`() {
        // Switched route, declaring master chosen: collector sidecars
        // time-associated to the live source flow, ambiguous evidence
        // needs the chosen candidate's own declaration, and declared
        // rendition playlists (extensionless included) never externalize.
        val declaring = VideoPlayerActivity.assembleHandoffSubtitles(
            candidateSubtitles = emptyList(),
            liveSubtitles = listOf(
                "https://cdn.example/external.vtt",
                "https://cdn.example/subs/en",
            ),
            fenceEvidenceSubtitles = listOf("https://cdn.example/evidence.vtt"),
            chosenDeclaredUrls = setOf("https://cdn.example/subs/en"),
            otherDeclaredUrls = emptySet(),
            allDeclaredRenditionUrls = setOf("https://cdn.example/subs/en"),
            routeSwitched = true,
        )
        assertEquals(listOf("https://cdn.example/external.vtt"), declaring)

        // Switched route, no-declaration stream chosen: unowned evidence
        // is omitted (never declared by the chosen candidate) and other
        // masters' declared subs never leak in.
        val undeclaredChosen = VideoPlayerActivity.assembleHandoffSubtitles(
            candidateSubtitles = emptyList(),
            liveSubtitles = listOf(
                "https://cdn.example/keep.vtt",
                "https://other.example/theirs.vtt",
            ),
            fenceEvidenceSubtitles = listOf("https://cdn.example/evidence.vtt"),
            chosenDeclaredUrls = emptySet(),
            otherDeclaredUrls = setOf("https://other.example/theirs.vtt"),
            allDeclaredRenditionUrls = setOf("https://other.example/theirs.vtt"),
            routeSwitched = true,
        )
        assertEquals(listOf("https://cdn.example/keep.vtt"), undeclaredChosen)

        // Ordinary no-switch handoff of a master WITH native renditions:
        // legitimate external dialogue sidecars are preserved (no
        // declaration intersection), only known rendition URLs excluded.
        val noSwitch = VideoPlayerActivity.assembleHandoffSubtitles(
            candidateSubtitles = listOf("https://cdn.example/a.vtt"),
            liveSubtitles = listOf(
                "https://cdn.example/external.vtt",
                "https://cdn.example/subs/en.m3u8",
            ),
            fenceEvidenceSubtitles = emptyList(),
            chosenDeclaredUrls = setOf("https://cdn.example/subs/en.m3u8"),
            otherDeclaredUrls = setOf("https://other.example/theirs.vtt"),
            allDeclaredRenditionUrls = setOf(
                "https://cdn.example/subs/en.m3u8",
                "https://other.example/theirs.vtt",
            ),
            routeSwitched = false,
        )
        assertEquals(
            listOf(
                "https://cdn.example/a.vtt",
                "https://cdn.example/external.vtt",
            ),
            noSwitch,
        )

        // Native rendition segments are fragments of the embedded track:
        // membership comes from the fetched rendition playlist contents,
        // so a referenced sibling/cross-origin segment externalizes
        // never, while an unreferenced sidecar — even under the guessed
        // segment directory — is retained.
        val withSegment = VideoPlayerActivity.assembleHandoffSubtitles(
            candidateSubtitles = emptyList(),
            liveSubtitles = listOf(
                "https://cdn.example/subs/en/seg-001.vtt",
                "https://cdn.example/subs/en/dialogue.vtt",
                "https://cdn.example/subs/en.m3u8",
            ),
            fenceEvidenceSubtitles = emptyList(),
            chosenDeclaredUrls = setOf("https://cdn.example/subs/en.m3u8"),
            otherDeclaredUrls = emptySet(),
            allDeclaredRenditionUrls = setOf(
                "https://cdn.example/subs/en.m3u8",
                "https://cdn.example/subs/en/seg-001.vtt",
            ),
            routeSwitched = false,
        )
        assertEquals(listOf("https://cdn.example/subs/en/dialogue.vtt"), withSegment)

        // Incomplete evidence: every external sidecar is ambiguous, so
        // assembly omits them all (native renditions still play via
        // the master stream itself).
        val incomplete = VideoPlayerActivity.assembleHandoffSubtitles(
            candidateSubtitles = listOf("https://cdn.example/a.vtt"),
            liveSubtitles = listOf("https://cdn.example/b.vtt"),
            fenceEvidenceSubtitles = emptyList(),
            chosenDeclaredUrls = setOf("https://cdn.example/subs/en.m3u8"),
            otherDeclaredUrls = emptySet(),
            allDeclaredRenditionUrls = setOf("https://cdn.example/subs/en.m3u8"),
            routeSwitched = false,
            chosenEvidenceIncomplete = true,
        )
        assertTrue(incomplete.isEmpty())
    }

    @Test
    fun `rendition segment parser resolves sibling subpath and cross-origin references`() {
        val playlist = """
            #EXTM3U
            #EXTINF:4.0,
            seg-001.vtt
            #EXTINF:4.0,
            nested/seg-002.vtt
            #EXTINF:4.0,
            https://caps.example/x/seg-003.vtt?token=1
            #EXT-X-ENDLIST
        """.trimIndent()

        assertEquals(
            setOf(
                "https://cdn.example/subs/seg-001.vtt",
                "https://cdn.example/subs/nested/seg-002.vtt",
                "https://caps.example/x/seg-003.vtt?token=1",
            ),
            StreamCandidateScorer.parseRenditionSegmentUrls(
                "https://cdn.example/subs/en.m3u8",
                playlist,
            ),
        )
        assertTrue(
            StreamCandidateScorer.parseRenditionSegmentUrls(
                "https://cdn.example/subs/en.m3u8",
                "not a playlist",
            ).isEmpty(),
        )
    }

    @Test
    fun `rendition completeness gate rejects oversize and non-playlist bodies`() {
        val playlist =
            "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:0\nseg-001.vtt\n#EXT-X-ENDLIST\n"
        val bytes = playlist.toByteArray(Charsets.UTF_8)

        // Exactly at the cap with a valid playlist: complete.
        assertEquals(
            setOf("https://cdn.example/subs/seg-001.vtt"),
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                bytes,
                capBytes = bytes.size.toLong(),
            ),
        )
        // One byte past the cap (truncation sentinel tripped): incomplete.
        assertNull(
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                bytes,
                capBytes = (bytes.size - 1).toLong(),
            ),
        )
        // Successful HTTP but non-playlist payload: incomplete, not an
        // empty-but-complete segment set.
        assertNull(
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                "<html>not a playlist</html>".toByteArray(Charsets.UTF_8),
                capBytes = 1024L,
            ),
        )
        assertNull(
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                null,
                capBytes = 1024L,
            ),
        )
        // Live sliding-window playlist (no ENDLIST): segments sniffed
        // earlier may have fallen out of the window before this fetch,
        // so coverage is incomplete even though the body is whole.
        assertNull(
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                "#EXTM3U\nseg-002.vtt\nseg-003.vtt\n".toByteArray(Charsets.UTF_8),
                capBytes = 1024L,
            ),
        )
        // A master playlist is not a rendition: unsupported structure.
        assertNull(
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nseg-001.vtt\n#EXT-X-ENDLIST\n"
                    .toByteArray(Charsets.UTF_8),
                capBytes = 1024L,
            ),
        )
        // An unresolvable segment reference breaks completeness instead
        // of being silently dropped.
        assertNull(
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\nbad uri.vtt\n#EXT-X-ENDLIST\n"
                    .toByteArray(Charsets.UTF_8),
                capBytes = 1024L,
            ),
        )
        // Final window of a formerly-live playlist: ENDLIST after the
        // window slid (MEDIA-SEQUENCE > 0) does NOT prove coverage — a
        // previously sniffed segment (seg-001) is absent from this
        // snapshot and must not be treated as classified.
        assertNull(
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                ("#EXTM3U\n#EXT-X-PLAYLIST-TYPE:EVENT\n#EXT-X-MEDIA-SEQUENCE:42\n" +
                    "seg-042.vtt\nseg-043.vtt\n#EXT-X-ENDLIST\n")
                    .toByteArray(Charsets.UTF_8),
                capBytes = 1024L,
            ),
        )
        // Ended append-only EVENT from sequence 0 retains full history.
        assertEquals(
            setOf("https://cdn.example/subs/seg-001.vtt"),
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                ("#EXTM3U\n#EXT-X-PLAYLIST-TYPE:EVENT\n#EXT-X-MEDIA-SEQUENCE:0\n" +
                    "seg-001.vtt\n#EXT-X-ENDLIST\n").toByteArray(Charsets.UTF_8),
                capBytes = 1024L,
            ),
        )
        // VOD with nonzero starting sequence is not immutable-from-0.
        assertNull(
            StreamCandidateScorer.parseCompleteRenditionSegments(
                "https://cdn.example/subs/en.m3u8",
                ("#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:7\n" +
                    "seg-007.vtt\n#EXT-X-ENDLIST\n").toByteArray(Charsets.UTF_8),
                capBytes = 1024L,
            ),
        )
    }

    @Test
    fun `declared subtitle renditions are excluded from video ranking`() {
        // A rendition playlist sniffed before its master probed must not
        // stay offerable once the master declares it: Media3 owns those
        // text tracks natively.
        val store = VideoPlayerActivity.NativeHandoffCandidates()
        val renditionUrl = "https://cdn.example/subs/en.m3u8"
        val master = StreamCandidateScorer.StreamCandidate(
            url = "https://cdn.example/master.m3u8",
            referer = null,
            kind = "hls",
            capturedAtMs = 0L,
            probed = true,
            isHlsMaster = true,
            subtitleRenditionUrls = setOf(renditionUrl),
            renditionEvidenceResolved = true,
        )
        val rendition = StreamCandidateScorer.StreamCandidate(
            url = renditionUrl,
            referer = null,
            kind = "hls",
            capturedAtMs = 0L,
            probed = true,
        )
        store.addCandidate(rendition)
        store.addCandidate(master)

        assertEquals(
            listOf("https://cdn.example/master.m3u8"),
            store.ranked().map { it.url },
        )
        assertTrue(store.isDeclaredSubtitleRendition(renditionUrl))
        assertFalse(store.isDeclaredSubtitleRendition("https://cdn.example/master.m3u8"))

        // Eligibility consistency: a declaring master whose rendition
        // evidence has not resolved yet is not offerable — no tap can
        // attach a partial segment before membership commits.
        val pendingStore = VideoPlayerActivity.NativeHandoffCandidates()
        pendingStore.addCandidate(master.copy(renditionEvidenceResolved = false))
        assertTrue(pendingStore.ranked().isEmpty())

        // Children of a pending master are suppressed too (a variant
        // must not surface around its parent's unresolved evidence);
        // an INCOMPLETE master becomes playable again (tap assembly
        // omits its ambiguous external sidecars instead).
        val variantUrl = "https://cdn.example/variant.m3u8"
        val variant = StreamCandidateScorer.StreamCandidate(
            url = variantUrl,
            referer = null,
            kind = "hls",
            capturedAtMs = 0L,
            probed = true,
        )
        pendingStore.addCandidate(
            master.copy(
                renditionEvidenceResolved = false,
                childPlaylistUrls = setOf(variantUrl),
            ),
        )
        pendingStore.addCandidate(variant)
        assertTrue(pendingStore.ranked().isEmpty())

        val incompleteStore = VideoPlayerActivity.NativeHandoffCandidates()
        incompleteStore.addCandidate(
            master.copy(
                renditionEvidenceResolved = false,
                renditionEvidenceIncomplete = true,
                childPlaylistUrls = setOf(variantUrl),
            ),
        )
        incompleteStore.addCandidate(variant)
        // Master playable again; scorer still folds its variant child
        // into the master entry as before.
        assertEquals(
            listOf("https://cdn.example/master.m3u8"),
            incompleteStore.ranked().map { it.url },
        )
    }

    @Test
    fun `hls probe resolves declared subtitle renditions for ownership keys`() {
        val master = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",URI="subs/en.m3u8"
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="JP",URI="audio/jp.m3u8"
            #EXT-X-MEDIA:URI="https://caps.example/id.vtt",TYPE=SUBTITLES,GROUP-ID="subs",NAME="Indonesian"
            #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,SUBTITLES="subs"
            video.m3u8
        """.trimIndent()

        val info = StreamCandidateScorer.parseHlsProbe(
            "https://cdn.example/hls/master.m3u8",
            master,
        )

        assertEquals(
            setOf(
                "https://cdn.example/hls/subs/en.m3u8",
                "https://caps.example/id.vtt",
            ),
            info?.subtitleRenditionUrls,
        )
    }

    @Test
    fun `transition fence state capture and restore round-trips pending quarantine`() {
        val fence = VideoPlayerActivity.HandoffTransitionFence()
        fence.installPending(
            deniedMediaUrls = listOf("https://old.example/master.m3u8"),
        )
        fence.quarantineSubtitle("https://old.example/id.vtt")
        val captured = fence.captureState()

        fence.reset()
        assertFalse(fence.isPending())

        fence.restoreState(captured)

        assertTrue(fence.isPending())
        assertTrue(fence.isDeniedMedia("https://old.example/master.m3u8"))
        assertEquals(
            listOf("https://old.example/id.vtt"),
            fence.quarantineSnapshot(),
        )
    }

    @Test
    fun `transition fence rollback returns quarantined sidecars and clears pending`() {
        // Failed-click rollback path: sidecars quarantined during the
        // attempt belong to the still-live prior source and return to
        // the collector via rollbackQuarantine.
        val fence = VideoPlayerActivity.HandoffTransitionFence()
        fence.installPending(
            deniedMediaUrls = listOf("https://old.example/master.m3u8"),
        )
        fence.quarantineSubtitle("https://old.example/id.vtt")

        val restored = fence.rollbackQuarantine()

        assertEquals(listOf("https://old.example/id.vtt"), restored)
        assertFalse(fence.isPending())
        assertTrue(fence.quarantineSnapshot().isEmpty())
    }

    // ---------- P0: candidate field + merge ----------

    @Test
    fun `stream candidate carries subtitles with empty default`() {
        val bare = StreamCandidateScorer.StreamCandidate(
            url = "https://cdn.example/master.m3u8",
            referer = null,
            kind = "hls",
            capturedAtMs = 0L,
        )
        assertTrue(bare.subtitles.isEmpty())

        val subs = listOf("https://cdn.example/en.vtt")
        val withSubs = bare.copy(subtitles = subs)
        assertEquals(subs, withSubs.subtitles)
    }

    @Test
    fun `merge keeps capture order then live order deduped and capped`() {
        val merged = VideoPlayerActivity.mergeHandoffSubtitles(
            candidateSubtitles = listOf("https://cdn.example/a.vtt", "https://cdn.example/b.vtt"),
            liveSubtitles = listOf(
                "https://cdn.example/b.vtt",
                "https://cdn.example/c.vtt",
            ),
        )
        assertEquals(
            listOf(
                "https://cdn.example/a.vtt",
                "https://cdn.example/b.vtt",
                "https://cdn.example/c.vtt",
            ),
            merged,
        )

        val crowded = VideoPlayerActivity.mergeHandoffSubtitles(
            candidateSubtitles = (0 until 10).map { "https://cdn.example/c$it.vtt" },
            liveSubtitles = (10 until 20).map { "https://cdn.example/l$it.vtt" },
        )
        assertEquals(ProxyWebViewHandler.MAX_COLLECTED_SUBTITLES, crowded.size)
        assertEquals("https://cdn.example/c0.vtt", crowded.first())

        assertTrue(
            VideoPlayerActivity.mergeHandoffSubtitles(emptyList(), emptyList()).isEmpty(),
        )
    }

    @Test
    fun `collector snapshot flows into candidate subtitles then entry mapping`() {
        val collector = VideoPlayerActivity.HandoffSubtitleCollector()
        collector.admit("https://cdn.example/en.vtt")
        collector.admit("https://cdn.example/id.vtt")

        val candidate = StreamCandidateScorer.StreamCandidate(
            url = "https://cdn.example/master.m3u8",
            referer = null,
            kind = "hls",
            capturedAtMs = 0L,
            subtitles = collector.snapshot(),
        )
        val entry = VideoStreamEntry(
            id = VideoPlayerActivity.HANDOFF_SOURCE_ID_PREFIX,
            label = "Play Native",
            url = candidate.url,
            kind = candidate.kind,
            subtitles = VideoPlayerActivity.assembleHandoffSubtitles(
                candidateSubtitles = candidate.subtitles,
                liveSubtitles = emptyList(),
                fenceEvidenceSubtitles = emptyList(),
                chosenDeclaredUrls = emptySet(),
                otherDeclaredUrls = emptySet(),
                allDeclaredRenditionUrls = emptySet(),
                routeSwitched = false,
            ).map { VideoSubtitleEntry(url = it) },
            isTransientHandoff = true,
        )

        assertEquals(
            listOf("https://cdn.example/en.vtt", "https://cdn.example/id.vtt"),
            entry.subtitles.map { it.url },
        )
        // Subtitle-bearing handoff entries lose the family-credential
        // allowance by existing policy (SubtitleHeaderPolicy wiring).
        assertFalse(VideoPlayerActivity.subtitleAllowFamilyCredentials(entry))
    }

    // ---------- P0b: auto-select plan ----------

    private fun textGroup(
        vararg tracks: Triple<String?, Int, Boolean>,
        supported: Boolean = true,
    ): Tracks.Group {
        val formats = tracks.mapIndexed { index, (language, flags, _) ->
            Format.Builder()
                .setId("text-track-$index")
                .setSampleMimeType(MimeTypes.TEXT_VTT)
                .setLanguage(language)
                .setSelectionFlags(flags)
                .build()
        }
        return Tracks.Group(
            TrackGroup(*formats.toTypedArray()),
            false,
            IntArray(formats.size) {
                if (supported) C.FORMAT_HANDLED else C.FORMAT_UNSUPPORTED_TYPE
            },
            BooleanArray(formats.size) { tracks[it].third },
        )
    }

    private fun plan(
        tracks: Tracks,
        params: TrackSelectionParameters = TrackSelectionParameters.Builder().build(),
        preferredLanguage: String? = null,
        alreadyFired: Boolean = false,
    ): TrackSelectionOverride? = VideoPlayerActivity.planAutoSelectTextTrack(
        tracks = tracks,
        params = params,
        preferredLanguage = preferredLanguage,
        alreadyFired = alreadyFired,
    )

    @Test
    fun `default-flagged track wins over earlier unflagged track`() {
        val plain = textGroup(Triple("en", 0, false))
        val flagged = textGroup(Triple("en", C.SELECTION_FLAG_DEFAULT, false))
        val tracks = Tracks(listOf(plain, flagged))

        val pick = plan(tracks)

        assertEquals(flagged.mediaTrackGroup, pick?.mediaTrackGroup)
        assertEquals(listOf(0), pick?.trackIndices?.toList())
    }

    @Test
    fun `default flag beats preferred language when both present`() {
        val flagged = textGroup(Triple("en", C.SELECTION_FLAG_DEFAULT, false))
        val preferred = textGroup(Triple("id", 0, false))
        val tracks = Tracks(listOf(preferred, flagged))

        val pick = plan(tracks, preferredLanguage = "id")

        assertEquals(flagged.mediaTrackGroup, pick?.mediaTrackGroup)
    }

    @Test
    fun `preferred language wins over first when no default flag`() {
        val indonesian = textGroup(Triple("ind", 0, false))
        val english = textGroup(Triple("en", 0, false))
        val tracks = Tracks(listOf(indonesian, english))

        val pick = plan(tracks, preferredLanguage = "en")

        assertEquals(english.mediaTrackGroup, pick?.mediaTrackGroup)
    }

    @Test
    fun `first supported text track is the fallback`() {
        // One TrackGroup per rendition (HLS shape): multiple languages in
        // a single group would trip TrackGroup language-uniformity checks.
        val indonesian = textGroup(Triple("id", 0, false))
        val english = textGroup(Triple("en", 0, false))
        val tracks = Tracks(listOf(indonesian, english))

        val pick = plan(tracks)

        assertEquals(indonesian.mediaTrackGroup, pick?.mediaTrackGroup)
        assertEquals(listOf(0), pick?.trackIndices?.toList())
    }

    @Test
    fun `already selected text track leaves plan empty`() {
        val group = textGroup(Triple("en", 0, true))
        val tracks = Tracks(listOf(group))

        assertNull(plan(tracks))
    }

    @Test
    fun `one-shot fired flag blocks re-planning until reset`() {
        val group = textGroup(Triple("en", 0, false))
        val tracks = Tracks(listOf(group))

        assertTrue(plan(tracks, alreadyFired = false) != null)
        assertNull(plan(tracks, alreadyFired = true))
        // playNativeSource resets the gate on a fresh source load, so a
        // later source with the same shape plans again.
        assertTrue(plan(tracks, alreadyFired = false) != null)
    }

    @Test
    fun `production gate drives the one-shot across fire and source-change reset`() {
        val gate = VideoPlayerActivity.TextAutoSelectGate()
        val group = textGroup(Triple("en", 0, false))
        val tracks = Tracks(listOf(group))

        // First tracks update for a source: planner proposes, gate fires.
        assertTrue(plan(tracks, alreadyFired = gate.isFired()) != null)
        gate.markFired()
        // Later tracks updates for the SAME source load: no re-plan.
        assertNull(plan(tracks, alreadyFired = gate.isFired()))
        // playNativeSource resets the gate when the entry changes...
        gate.reset()
        assertTrue(plan(tracks, alreadyFired = gate.isFired()) != null)
        // ...but a same-entry rebuild (refreshNativeSource) does not call
        // reset, so the gate stays fired across the re-prepare.
        gate.markFired()
        assertNull(plan(tracks, alreadyFired = gate.isFired()))
    }

    @Test
    fun `user text off detection backs both planner and prepare-time language restore`() {
        val defaults = TrackSelectionParameters.Builder().build()
        assertFalse(VideoPlayerActivity.isUserTextOff(defaults))

        // Exact state Media3 "None" installs.
        val none = defaults.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setIgnoredTextSelectionFlags(-3)
            .setPreferredTextLanguage(null)
            .setPreferredTextRoleFlags(0)
            .build()
        assertTrue(VideoPlayerActivity.isUserTextOff(none))

        val disabled = defaults.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            .build()
        assertTrue(VideoPlayerActivity.isUserTextOff(disabled))

        // A lone preferred language is NOT an off state: restoring it at
        // prepare time is the pre-existing session-preference behavior.
        val languageOnly = defaults.buildUpon()
            .setPreferredTextLanguage("en")
            .build()
        assertFalse(VideoPlayerActivity.isUserTextOff(languageOnly))
    }

    @Test
    fun `stale text override for an absent group does not block auto-select`() {
        val live = textGroup(Triple("en", 0, false))
        val stale = textGroup(Triple("id", 0, false))
        val tracks = Tracks(listOf(live))
        val params = TrackSelectionParameters.Builder()
            .setOverrideForType(TrackSelectionOverride(stale.mediaTrackGroup, 0))
            .build()

        val pick = plan(tracks, params = params)

        assertEquals(live.mediaTrackGroup, pick?.mediaTrackGroup)
    }

    @Test
    fun `explicit user off via ignored selection flags is never overridden`() {
        val group = textGroup(Triple("en", C.SELECTION_FLAG_DEFAULT, false))
        val tracks = Tracks(listOf(group))
        // Exact state Media3's text "None" action installs.
        val params = TrackSelectionParameters.Builder()
            .setIgnoredTextSelectionFlags(-3)
            .build()

        assertNull(plan(tracks, params = params))
    }

    @Test
    fun `disabled text track type is never overridden`() {
        val group = textGroup(Triple("en", C.SELECTION_FLAG_DEFAULT, false))
        val tracks = Tracks(listOf(group))
        val params = TrackSelectionParameters.Builder()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            .build()

        assertNull(plan(tracks, params = params))
    }

    @Test
    fun `existing text override from a user pick is never overridden`() {
        val group = textGroup(Triple("en", 0, false))
        val tracks = Tracks(listOf(group))
        val params = TrackSelectionParameters.Builder()
            .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, 0))
            .build()

        assertNull(plan(tracks, params = params))
    }

    @Test
    fun `unsupported or absent text tracks plan nothing`() {
        val unsupported = textGroup(Triple("en", 0, false), supported = false)
        assertNull(plan(Tracks(listOf(unsupported))))

        val videoOnly = Tracks.Group(
            TrackGroup(
                Format.Builder().setSampleMimeType(MimeTypes.VIDEO_H264).build(),
            ),
            false,
            intArrayOf(C.FORMAT_HANDLED),
            booleanArrayOf(true),
        )
        assertNull(plan(Tracks(listOf(videoOnly))))
        assertNull(plan(Tracks.EMPTY))
    }
}
