package id.nhasix.kuron_native.kuron_native

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Item 120 scope fix: the bounded range transport is Iwara-only — every
 * other progressive MP4 must stream via plain OkHttp with no synchronous
 * chunk-0 blocking in `open()`.
 */
internal class VideoPlayerRangeGateTest {

    @Test
    fun `iwara view urls use the range transport`() {
        assertTrue(
            VideoPlayerActivity.shouldUseRangeChunkedDataSource(
                "https://acheron.iwara.tv/view?filename=a_540.mp4&expires=1",
                null,
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldUseRangeChunkedDataSource(
                "https://mikoto.iwara.tv/view?filename=a_Source.mp4&expires=1",
                "something-else",
            ),
        )
    }

    @Test
    fun `relayed urls wrapping an iwara target use the range transport`() {
        val inner =
            "https://acheron.iwara.tv/view?filename=a_540.mp4&expires=1"
        val relayed =
            "https://ss.ixq.pp.ua/view?url=" +
                java.net.URLEncoder.encode(inner, "UTF-8")
        assertTrue(
            VideoPlayerActivity.shouldUseRangeChunkedDataSource(relayed, null),
        )
    }

    @Test
    fun `non-iwara mp4 urls stream without the range transport`() {
        assertFalse(
            VideoPlayerActivity.shouldUseRangeChunkedDataSource(
                "https://cdn.example.com/video.mp4?token=abc",
                null,
            ),
        )
        assertFalse(
            VideoPlayerActivity.shouldUseRangeChunkedDataSource(
                "https://cdn.example.com/video.mp4",
                "some-source",
            ),
        )
        // A relay wrapping a NON-iwara target is not an Iwara stream.
        val relayed =
            "https://ss.ixq.pp.ua/view?url=" +
                java.net.URLEncoder.encode("https://cdn.example.com/v.mp4", "UTF-8")
        assertFalse(
            VideoPlayerActivity.shouldUseRangeChunkedDataSource(relayed, null),
        )
    }

    @Test
    fun `iwara source id forces the range transport even for odd urls`() {
        assertTrue(
            VideoPlayerActivity.shouldUseRangeChunkedDataSource(
                "https://cdn.example.com/video.mp4",
                "iwara",
            ),
        )
        assertTrue(
            VideoPlayerActivity.shouldUseRangeChunkedDataSource(
                "https://cdn.example.com/video.mp4",
                " IwaraAI ",
            ),
        )
    }
}
