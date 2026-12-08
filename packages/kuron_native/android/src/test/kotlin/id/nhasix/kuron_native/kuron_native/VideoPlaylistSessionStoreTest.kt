package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class VideoPlaylistSessionStoreTest {
    @Test
    fun `put get and remove manage session lifecycle`() {
        val session = VideoPlaylistSession(
            sources = listOf(
                VideoStreamEntry(
                    id = "p6-720",
                    label = "Server 6 - Audinifer",
                    url = "https://audinifer.com/master.m3u8",
                    kind = "hls",
                    referer = "https://audinifer.com/",
                )
            ),
            selectedSourceId = "p6-720",
            fallbackPageUrl = "https://lk21layarkaca21.cam/eps/sample/",
        )

        val token = VideoPlaylistSessionStore.put(session)
        val restored = VideoPlaylistSessionStore.get(token)
        assertNotNull(restored)
        assertEquals("p6-720", restored.selectedSourceId)
        assertEquals(1, restored.sources.size)

        VideoPlaylistSessionStore.remove(token)
        assertNull(VideoPlaylistSessionStore.get(token))
    }

    @Test
    fun `parseSources skips malformed entries and keeps valid http streams`() {
        val parsed = VideoPlaylistSessionStore.parseSources(
            listOf(
                mapOf("url" to "javascript:alert(1)", "label" to "Bad"),
                mapOf("url" to "", "label" to "Empty"),
                mapOf(
                    "id" to "hanime-720p",
                    "label" to "720p",
                    "url" to "https://hanime.tv/hls/abc/opaque",
                    "kind" to "hls",
                    "mimeType" to "application/x-mpegURL",
                    "qualityHeight" to 720,
                    "subtitles" to listOf(
                        mapOf("url" to "https://cdn.example/sub.vtt", "mimeType" to "text/vtt")
                    ),
                ),
            )
        )

        assertEquals(1, parsed.size)
        assertEquals("hanime-720p", parsed.single().id)
        assertTrue(parsed.single().isNativePlayable)
        assertEquals(1, parsed.single().subtitles.size)
    }

    @Test
    fun `VideoProgressSanitizer handles C TIME_UNSET, clamping, and live streams`() {
        val timeUnset = Long.MIN_VALUE + 1
        assertNull(VideoProgressSanitizer.normalizeDuration(timeUnset))
        assertNull(VideoProgressSanitizer.normalizeDuration(0L))
        assertEquals(1440000L, VideoProgressSanitizer.normalizeDuration(1440000L))

        assertEquals(0L, VideoProgressSanitizer.clampPosition(-10L, 1440000L))
        assertEquals(734000L, VideoProgressSanitizer.clampPosition(734000L, 1440000L))
        assertEquals(1440000L, VideoProgressSanitizer.clampPosition(2000000L, 1440000L))

        // Live or unseekable ignores initial seek
        assertNull(
            VideoProgressSanitizer.resolveInitialSeekMs(
                requestedMs = 734000L,
                durationMs = 1440000L,
                isSeekable = false,
                isLive = false,
            )
        )
        assertNull(
            VideoProgressSanitizer.resolveInitialSeekMs(
                requestedMs = 734000L,
                durationMs = 1440000L,
                isSeekable = true,
                isLive = true,
            )
        )
        assertEquals(
            734000L,
            VideoProgressSanitizer.resolveInitialSeekMs(
                requestedMs = 734000L,
                durationMs = 1440000L,
                isSeekable = true,
                isLive = false,
            ),
        )
    }
}
