package id.nhasix.kuron_native.kuron_native

import kotlin.test.Test
import kotlin.test.assertEquals

class VideoPlaylistSessionStoreLocalUriTest {
    @Test
    fun parseSourcesAcceptsFileAndContentUris() {
        val parsed = VideoPlaylistSessionStore.parseSources(
            listOf(
                mapOf(
                    "id" to "local-file",
                    "label" to "Local MP4",
                    "url" to "file:///storage/emulated/0/Download/Kuron/video.mp4",
                ),
                mapOf(
                    "id" to "local-content",
                    "label" to "MediaStore MP4",
                    "url" to "content://media/external/downloads/42",
                ),
                mapOf(
                    "id" to "invalid-scheme",
                    "label" to "Bad",
                    "url" to "javascript:alert(1)",
                ),
            ),
        )

        assertEquals(2, parsed.size)
        assertEquals("progressive", parsed[0].kind)
        assertEquals("progressive", parsed[1].kind)
    }
}
