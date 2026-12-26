package id.nhasix.kuron_native.kuron_native

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class VideoPlayerOriginHeaderTest {

    @Test
    fun `same-origin https skips synthetic origin header`() {
        assertFalse(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "https://nekopoirn.com/media/teldrive/fea8be44-6e8f-4186-bff3-5d419441eefb/files/01a1392b-2eea-7364-8102-5447d73e6fa7/episode-67170-0acff4a9b7.mp4",
                referer = "https://nekopoirn.com/",
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "https://NEKOPOIRN.COM/media/teldrive/episode.mp4",
                referer = "https://nekopoirn.com/nonton/sample/",
            ),
        )
    }

    @Test
    fun `same-origin default ports normalize to equal origin`() {
        assertFalse(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "https://nekopoirn.com:443/media/teldrive/episode.mp4",
                referer = "https://nekopoirn.com/",
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "http://example.com:80/video.mp4",
                referer = "http://example.com/watch/1",
            ),
        )
    }

    @Test
    fun `cross-origin hosts synthesize origin header`() {
        assertTrue(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "https://cdn.example.com/hls/master.m3u8",
                referer = "https://source.example.com/watch/1",
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "https://sub.nekopoirn.com/video.mp4",
                referer = "https://nekopoirn.com/",
            ),
        )
    }

    @Test
    fun `different scheme or non-default port synthesizes origin header`() {
        assertTrue(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "http://nekopoirn.com/media/video.mp4",
                referer = "https://nekopoirn.com/",
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "https://nekopoirn.com:8443/media/video.mp4",
                referer = "https://nekopoirn.com/",
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldSynthesizeOriginHeader(
                streamUrl = "https://nekopoirn.com:80/media/video.mp4",
                referer = "http://nekopoirn.com:80/",
            ),
        )
    }

    @Test
    fun `malformed empty or userinfo urls safely skip synthesis`() {
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader(null, "https://nekopoirn.com/"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://nekopoirn.com/v.mp4", null))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("", "https://nekopoirn.com/"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://nekopoirn.com/v.mp4", "   "))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("not a url", "https://nekopoirn.com/"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://nekopoirn.com/v.mp4", "javascript:alert(1)"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://user:pass@cdn.example.com/v.mp4", "https://source.example.com/"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://cdn.example.com/v.mp4", "https://user:pass@source.example.com/"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://source.example.com:65536/v.mp4", "https://cdn.example.com/"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://cdn.example.com/v.mp4", "https://source.example.com:65536/watch"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://source.example.com:0/v.mp4", "https://cdn.example.com/"))
        assertFalse(VideoPlayerActivity.shouldSynthesizeOriginHeader("https://cdn.example.com/v.mp4", "https://source.example.com:0/watch"))
    }
}
