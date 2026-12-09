package id.nhasix.kuron_native.kuron_native.download

import okhttp3.HttpUrl.Companion.toHttpUrl
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class HlsMediaPlaylistTest {
    private val finalUrl = "https://cdn.example.com/vod/video.m3u8".toHttpUrl()
    private val playlist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:10
        #EXT-X-MAP:URI="../init,custom.bin",BYTERANGE="12@5"
        #EXTINF:9.0,
        #EXT-X-BYTERANGE:20@100
        video.bin
        #EXTINF:9.0,
        #EXT-X-BYTERANGE:30
        video.bin
        #EXT-X-ENDLIST
    """.trimIndent()

    @Test
    fun resolvesMapsAndConsecutiveByteRanges() {
        val parsed = HlsMediaPlaylist.parse(playlist, finalUrl)
        assertEquals(
            HlsResource(finalUrl.resolve("../init,custom.bin")!!, HlsByteRange(5, 12)),
            parsed.parts.filterIsInstance<HlsPart.Map>().single().resource,
        )
        assertEquals(
            listOf(HlsByteRange(100, 20), HlsByteRange(120, 30)),
            parsed.parts.filterIsInstance<HlsPart.Segment>().map { it.resource.range },
        )
    }

    @Test
    fun refusesEncryptionLiveAndInvalidImplicitOffset() {
        val encrypted = playlist.replace("#EXTINF:9.0,", "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF:9.0,")
        assertEquals("HLS_ENCRYPTED", assertFailsWith<HlsFailure> {
            HlsMediaPlaylist.parse(encrypted, finalUrl)
        }.code)
        for (invalid in listOf(
            playlist.replace("#EXT-X-ENDLIST", ""),
            playlist.replace("20@100", "20"),
            playlist.replace("video.bin\n#EXT-X-ENDLIST", "other.bin\n#EXT-X-ENDLIST"),
        )) {
            assertEquals("HLS_UNSUPPORTED", assertFailsWith<HlsFailure> {
                HlsMediaPlaylist.parse(invalid, finalUrl)
            }.code)
        }
    }
}
