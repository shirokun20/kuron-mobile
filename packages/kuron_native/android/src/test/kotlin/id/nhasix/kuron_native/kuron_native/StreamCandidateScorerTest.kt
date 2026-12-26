package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import org.junit.jupiter.api.Test
import org.mockito.Mockito
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class StreamCandidateScorerTest {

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

    @Test
    fun `blocks same-origin judol pre-roll paths even when host is allowlisted`() {
        val blockedUrls = listOf(
            "https://nekopoirn.com/assets/kw-mid-ag-v1.mp4",
            "https://nekopoirn.com/kw-pr123.mp4",
            "https://nekopoirn.com/preroll/banner.mp4",
            "https://nekopoirn.com/pre-roll/spot.webm",
            "https://nekopoirn.com/vast/video.mp4",
            "https://nekopoirn.com/vast.xml",
            "https://nekopoirn.com/vpaid/clip.mp4",
            "https://nekopoirn.com/ads/intro.mp4",
            "https://nekopoirn.com/promo/slot.mp4",
            "https://nekopoirn.com/banner/video.webm",
        )
        withParsedUri {
            for (url in blockedUrls) {
                assertTrue(StreamCandidateScorer.isBlockedMediaPath(url), "scorer: $url")
                assertTrue(
                    AdBlocker.isStreamAd(url, allowedHosts = setOf("nekopoirn.com")),
                    "adblocker: $url",
                )
            }
        }
    }

    @Test
    fun `does not false-block legitimate movie slugs containing ad or pop`() {
        val allowedUrls = listOf(
            "https://nekopoirn.com/media/bad-apple.mp4",
            "https://nekopoirn.com/episodes/popular-show/master.m3u8",
            "https://cdn.example.com/videos/shadow-garden-01.mp4",
            "https://cdn.example.com/dash/adapted-stream.mpd",
        )
        withParsedUri {
            for (url in allowedUrls) {
                assertFalse(StreamCandidateScorer.isBlockedMediaPath(url), "scorer: $url")
                assertFalse(
                    AdBlocker.isStreamAd(url, allowedHosts = setOf("nekopoirn.com", "cdn.example.com")),
                    "adblocker: $url",
                )
            }
        }
    }

    @Test
    fun `custom excludeMediaPatterns are sanitized and block matching paths`() {
        val raw = listOf("  /Custom-Ad/ ", "", "a".repeat(200), "/CUSTOM-AD/")
        val sanitized = StreamCandidateScorer.sanitizeExcludePatterns(raw)
        assertEquals(listOf("/custom-ad/"), sanitized)
        assertTrue(
            StreamCandidateScorer.isBlockedMediaPath(
                "https://cdn.example.com/custom-ad/spot.mp4",
                sanitized,
            ),
        )
        assertFalse(
            StreamCandidateScorer.isBlockedMediaPath(
                "https://cdn.example.com/episodes/ep1.mp4",
                sanitized,
            ),
        )
    }

    @Test
    fun `parseHlsProbe detects master playlist height and child urls`() {
        val manifest = """
            #EXTM3U
            #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=854x480
            480p/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=2800000,RESOLUTION=1920x1080
            1080p/index.m3u8
        """.trimIndent()
        val info = StreamCandidateScorer.parseHlsProbe(
            "https://cdn.example.com/hls/master.m3u8",
            manifest,
        )
        assertNotNull(info)
        assertTrue(info.isMaster)
        assertEquals(1080, info.maxHeight)
        assertEquals(
            setOf(
                "https://cdn.example.com/hls/480p/index.m3u8",
                "https://cdn.example.com/hls/1080p/index.m3u8",
            ),
            info.childPlaylistUrls,
        )
    }

    @Test
    fun `parseHlsProbe sums media playlist duration and rejects html`() {
        val shortVod = """
            #EXTM3U
            #EXTINF:5.0,
            seg0.ts
            #EXTINF:5.1,
            seg1.ts
            #EXT-X-ENDLIST
        """.trimIndent()
        val info = StreamCandidateScorer.parseHlsProbe("https://cdn.example.com/ad.m3u8", shortVod)
        assertNotNull(info)
        assertFalse(info.isMaster)
        assertTrue(info.hasEndList)
        assertEquals(10.1, info.totalDurationSec, 0.001)
        assertEquals(
            "short-hls-vod",
            StreamCandidateScorer.probeRejectionReason(
                kind = "hls",
                contentType = "application/vnd.apple.mpegurl",
                contentLengthBytes = null,
                bodySnippet = shortVod,
                hlsInfo = info,
            ),
        )

        val html = "<!doctype html><html><body>blocked</body></html>"
        assertNull(StreamCandidateScorer.parseHlsProbe("https://cdn.example.com/master.m3u8", html))
        assertEquals(
            "non-media-mime",
            StreamCandidateScorer.probeRejectionReason(
                kind = "progressive",
                contentType = "text/html; charset=utf-8",
                contentLengthBytes = 5_000_000L,
                bodySnippet = html,
                hlsInfo = null,
            ),
        )
    }

    @Test
    fun `probeRejectionReason blocks tiny mp4 and accepts valid progressive or dash`() {
        assertEquals(
            "tiny-media",
            StreamCandidateScorer.probeRejectionReason(
                kind = "progressive",
                contentType = "video/mp4",
                contentLengthBytes = 120_000L,
                bodySnippet = null,
                hlsInfo = null,
            ),
        )
        assertNull(
            StreamCandidateScorer.probeRejectionReason(
                kind = "progressive",
                contentType = "video/webm",
                contentLengthBytes = 25_000_000L,
                bodySnippet = null,
                hlsInfo = null,
            ),
        )
        assertNull(
            StreamCandidateScorer.probeRejectionReason(
                kind = "dash",
                contentType = "application/dash+xml",
                contentLengthBytes = 2048L,
                bodySnippet = "<?xml version=\"1.0\"?><MPD></MPD>",
                hlsInfo = null,
            ),
        )
        assertEquals(
            "invalid-dash-manifest",
            StreamCandidateScorer.probeRejectionReason(
                kind = "dash",
                contentType = "application/dash+xml",
                contentLengthBytes = 2048L,
                bodySnippet = "<html>not a manifest</html>",
                hlsInfo = null,
            ),
        )
        assertEquals(
            "probe-read-failed",
            StreamCandidateScorer.probeRejectionReason(
                kind = "hls",
                contentType = "application/vnd.apple.mpegurl",
                contentLengthBytes = null,
                bodySnippet = null,
                hlsInfo = null,
            ),
        )
        assertEquals(
            "probe-read-failed",
            StreamCandidateScorer.probeRejectionReason(
                kind = "dash",
                contentType = "application/dash+xml",
                contentLengthBytes = null,
                bodySnippet = null,
                hlsInfo = null,
            ),
        )
        assertEquals(
            "non-media-mime",
            StreamCandidateScorer.probeRejectionReason(
                kind = "progressive",
                contentType = "image/jpeg",
                contentLengthBytes = 1_500_000L,
                bodySnippet = null,
                hlsInfo = null,
            ),
        )
    }

    @Test
    fun `media-only patterns do not false-block non-media HTML pages`() {
        assertFalse(
            StreamCandidateScorer.isBlockedPath(
                rawPath = "/promo/spring-event",
                includeMediaOnlyPatterns = false,
            ),
        )
        assertFalse(
            StreamCandidateScorer.isBlockedPath(
                rawPath = "/banner/info",
                includeMediaOnlyPatterns = false,
            ),
        )
        assertTrue(
            StreamCandidateScorer.isBlockedPath(
                rawPath = "/promo/slot.mp4",
                includeMediaOnlyPatterns = false,
            ),
        )
        assertTrue(
            StreamCandidateScorer.isBlockedPath(
                rawPath = "/assets/kw-mid-ag-v1.mp4",
                includeMediaOnlyPatterns = false,
            ),
        )
        assertTrue(
            StreamCandidateScorer.isBlockedPath(
                rawPath = "/ad/clip.mp4",
                includeMediaOnlyPatterns = false,
            ),
        )
        assertTrue(
            StreamCandidateScorer.isBlockedPath(
                rawPath = "/tracking.mp4",
                includeMediaOnlyPatterns = false,
            ),
        )
    }

    @Test
    fun `hasProgressiveVideoSignature validates real MP4 and WebM headers`() {
        val mp4Header = byteArrayOf(0x00, 0x00, 0x00, 0x18, 'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte())
        val webmHeader = byteArrayOf(0x1A, 0x45, 0xDF.toByte(), 0xA3.toByte(), 0x01, 0x00, 0x00, 0x00)
        val htmlHeader = "<!doctype html>".toByteArray()
        assertTrue(StreamCandidateScorer.hasProgressiveVideoSignature(mp4Header))
        assertTrue(StreamCandidateScorer.hasProgressiveVideoSignature(webmHeader))
        assertFalse(StreamCandidateScorer.hasProgressiveVideoSignature(htmlHeader))
        assertFalse(StreamCandidateScorer.hasProgressiveVideoSignature(byteArrayOf(0x00, 0x01)))
        assertFalse(StreamCandidateScorer.hasProgressiveVideoSignature(null))
        assertEquals(
            "invalid-media-signature",
            StreamCandidateScorer.probeRejectionReason(
                kind = "progressive",
                contentType = "video/mp4",
                contentLengthBytes = 10_000_000L,
                bodySnippet = null,
                hlsInfo = null,
                progressivePrefixBytes = htmlHeader,
                requireProgressiveSignature = true,
            ),
        )
        assertNull(
            StreamCandidateScorer.probeRejectionReason(
                kind = "progressive",
                contentType = "video/mp4",
                contentLengthBytes = 10_000_000L,
                bodySnippet = null,
                hlsInfo = null,
                progressivePrefixBytes = mp4Header,
                requireProgressiveSignature = true,
            ),
        )
    }

    @Test
    fun `parseTotalContentLength prefers Content-Range total`() {
        assertEquals(
            42_000_000L,
            StreamCandidateScorer.parseTotalContentLength(
                contentLengthHeader = "65536",
                contentRangeHeader = "bytes 0-65535/42000000",
            ),
        )
        assertEquals(
            12_345_678L,
            StreamCandidateScorer.parseTotalContentLength(
                contentLengthHeader = "12345678",
                contentRangeHeader = null,
            ),
        )
    }

    @Test
    fun `rankCandidates prefers HLS master and real movie over short pre-roll and child playlist`() {
        val child480 = StreamCandidateScorer.StreamCandidate(
            url = "https://unknown-cdn.net/hls/480p/index.m3u8",
            referer = "https://example.com/",
            kind = "hls",
            capturedAtMs = 300L,
            probed = true,
            isHlsMaster = false,
            durationSec = 720.0,
            maxHeight = 480,
        )
        val master = StreamCandidateScorer.StreamCandidate(
            url = "https://unknown-cdn.net/hls/master.m3u8",
            referer = "https://example.com/",
            kind = "hls",
            capturedAtMs = 100L,
            probed = true,
            isHlsMaster = true,
            maxHeight = 1080,
            childPlaylistUrls = setOf(child480.url),
        )
        val preRollMp4 = StreamCandidateScorer.StreamCandidate(
            url = "https://unknown-cdn.net/bumper.mp4",
            referer = "https://example.com/",
            kind = "progressive",
            capturedAtMs = 400L,
            probed = true,
            contentLengthBytes = 1_200_000L,
            durationSec = 10.1,
        )
        val realMovieMp4 = StreamCandidateScorer.StreamCandidate(
            url = "https://unknown-cdn.net/movie.mp4",
            referer = "https://example.com/",
            kind = "progressive",
            capturedAtMs = 200L,
            probed = true,
            contentLengthBytes = 45_000_000L,
            durationSec = 1200.0,
            maxHeight = 720,
        )

        val ranked = StreamCandidateScorer.rankCandidates(
            listOf(preRollMp4, child480, realMovieMp4, master),
        )
        // Child playlist referenced by master is deduplicated out.
        assertFalse(child480.url in ranked.map { it.url })
        assertEquals(3, ranked.size)
        // Both real 20-minute movie MP4 and 1080p HLS master outrank 10.1s pre-roll.
        assertEquals(preRollMp4.url, ranked.last().url)
        assertTrue(master.url in ranked.take(2).map { it.url })
        assertTrue(realMovieMp4.url in ranked.take(2).map { it.url })
        // Standalone master outranks child 480p directly by score as well.
        assertTrue(
            StreamCandidateScorer.scoreCandidate(master) >
                StreamCandidateScorer.scoreCandidate(child480, setOf(child480.url)),
        )
        assertEquals("Play Native (3)", StreamCandidateScorer.formatPillLabel(ranked))
        assertEquals("Play Native · 1080p", StreamCandidateScorer.formatPillLabel(listOf(master)))
        assertEquals("Play Native", StreamCandidateScorer.formatPillLabel(listOf(preRollMp4)))
    }
}
