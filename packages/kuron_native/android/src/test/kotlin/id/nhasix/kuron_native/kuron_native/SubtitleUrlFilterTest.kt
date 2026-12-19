package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

// Item 154 — WebVTT sprite/thumbnail sheets must not be attached as dialogue
// subtitles (they render "thumbnail.jpg#xywh=..." as captions in Media3).
internal class SubtitleUrlFilterTest {

    private val rejected = listOf(
        "sprite.vtt",
        "https://cdn.example.com/subtitles/sprite.vtt",
        "https://cdn.example.com/media/thumbnails.vtt",
        "https://cdn.example.com/media/thumbnail.vtt",
        "https://cdn.example.com/media/thumb.vtt",
        "https://cdn.example.com/media/preview.vtt",
        "https://cdn.example.com/media/storyboard.vtt",
        "https://cdn.example.com/media/poster.vtt",
        "https://cdn.example.com/subtitles/en.vtt#xywh=300,0,100,56",
        "https://cdn.example.com/subtitles/en.vtt?xywh=300,0,100,56",
    )

    @Test
    fun `rejects sprite thumbnail preview and storyboard tracks`() {
        rejected.forEach { url ->
            assertTrue(
                SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl(url),
                "Expected preview track to be rejected: $url",
            )
        }
    }

    @Test
    fun `matching is case insensitive`() {
        assertTrue(SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl("https://x/SPRITES.VTT"))
        assertTrue(SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl("https://x/StoryBoard.vtt"))
        assertTrue(SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl("https://x/en.vtt#XYWH=1,2,3,4"))
    }

    private val accepted = listOf(
        "/subs/en.vtt",
        "/captions/id.srt",
        "/track/jp.ass",
        "/subtitles/eng.vtt?token=abc",
        "https://cdn.example.com/subtitles/english.vtt",
        "https://cdn.example.com/caption.vtt",
        "https://cdn.example.com/subtitles/preview-eng.vtt",
    )

    @Test
    fun `accepts legitimate dialogue subtitle urls`() {
        accepted.forEach { url ->
            assertFalse(
                SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl(url),
                "Expected dialogue subtitle to be accepted: $url",
            )
        }
    }
}
