package id.nhasix.kuron_native.kuron_native

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

internal class VideoPlayerYouTubeEmbedTest {

    @Test
    fun `standard youtube embed preserves url and list param with app referer`() {
        val sample =
            "https://www.youtube.com/embed/MnPf2ba4mB4?list=PLwJAwkKCGfFO71qKH-YZYLe5UjsEP9uVz"
        val resolved = VideoPlayerActivity.resolveYouTubeEmbedLoad(sample)
        assertNotNull(resolved)
        assertEquals(sample, resolved.url)
        assertEquals(VideoPlayerActivity.YOUTUBE_EMBED_REFERER, resolved.referer)
    }

    @Test
    fun `nocookie youtube embed preserves url and uses app referer`() {
        val sample =
            "https://www.youtube-nocookie.com/embed/MnPf2ba4mB4?list=PLwJAwkKCGfFO71qKH-YZYLe5UjsEP9uVz"
        val resolved = VideoPlayerActivity.resolveYouTubeEmbedLoad(sample)
        assertNotNull(resolved)
        assertEquals(sample, resolved.url)
        assertEquals(VideoPlayerActivity.YOUTUBE_EMBED_REFERER, resolved.referer)
    }

    @Test
    fun `youtu be short link normalizes to embed preserving list and timing params`() {
        val plain = VideoPlayerActivity.resolveYouTubeEmbedLoad("https://youtu.be/MnPf2ba4mB4")
        assertNotNull(plain)
        assertEquals("https://www.youtube.com/embed/MnPf2ba4mB4", plain.url)
        assertEquals(VideoPlayerActivity.YOUTUBE_EMBED_REFERER, plain.referer)

        val withParams = VideoPlayerActivity.resolveYouTubeEmbedLoad(
            "https://youtu.be/MnPf2ba4mB4?list=PLwJAwkKCGfFO71qKH-YZYLe5UjsEP9uVz&t=42&si=ignored",
        )
        assertNotNull(withParams)
        assertEquals(
            "https://www.youtube.com/embed/MnPf2ba4mB4?list=PLwJAwkKCGfFO71qKH-YZYLe5UjsEP9uVz&t=42",
            withParams.url,
        )
        assertEquals(VideoPlayerActivity.YOUTUBE_EMBED_REFERER, withParams.referer)
    }

    @Test
    fun `watch url normalizes to embed preserving list and start params`() {
        val resolved = VideoPlayerActivity.resolveYouTubeEmbedLoad(
            "https://www.youtube.com/watch?v=MnPf2ba4mB4&list=PLwJAwkKCGfFO71qKH-YZYLe5UjsEP9uVz&start=15&feature=share",
        )
        assertNotNull(resolved)
        assertEquals(
            "https://www.youtube.com/embed/MnPf2ba4mB4?list=PLwJAwkKCGfFO71qKH-YZYLe5UjsEP9uVz&start=15",
            resolved.url,
        )
        assertEquals(VideoPlayerActivity.YOUTUBE_EMBED_REFERER, resolved.referer)

        val mobile = VideoPlayerActivity.resolveYouTubeEmbedLoad(
            "https://m.youtube.com/watch?v=MnPf2ba4mB4&list=PL123",
        )
        assertNotNull(mobile)
        assertEquals("https://www.youtube.com/embed/MnPf2ba4mB4?list=PL123", mobile.url)
    }

    @Test
    fun `non youtube and malformed urls remain untouched`() {
        for (url in listOf(
            "https://www.dailymotion.com/embed/video/x8abcde",
            "https://morencius.com/embed/abc",
            "https://player.abyssplayer.com/embed/abc",
            "https://notyoutube.com/watch?v=MnPf2ba4mB4",
            "https://www.youtube.com/watch?list=PL123",
            "https://www.youtube.com/embed/",
            "ftp://www.youtube.com/embed/MnPf2ba4mB4",
            "not a url",
        )) {
            assertNull(
                VideoPlayerActivity.resolveYouTubeEmbedLoad(url),
                "must not intercept $url",
            )
        }
    }
}
