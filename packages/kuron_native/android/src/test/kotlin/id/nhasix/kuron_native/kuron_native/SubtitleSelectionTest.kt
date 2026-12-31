package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals

/**
 * Single-default subtitle selection: preferred-language match with ISO
 * 639-2/T synonyms, else first track, empty -> -1. Competing-track cases
 * only (fallback-to-0 cannot fake a match).
 */
internal class SubtitleSelectionTest {

    private fun tracks(vararg languages: String?): List<VideoSubtitleEntry> =
        languages.map { VideoSubtitleEntry(url = "https://cdn.example/s.vtt", language = it) }

    private fun select(langs: List<String?>, pref: String?): Int =
        VideoPlayerActivity.selectDefaultSubtitleIndex(tracks(*langs.toTypedArray()), pref)

    @Test
    fun `synonym matches pick the competing track`() {
        assertEquals(1, select(listOf("eng", "id"), "ind"))
        assertEquals(1, select(listOf("id", "eng"), "en"))
        assertEquals(0, select(listOf("eng", "en-US"), "en"))
        assertEquals(1, select(listOf("en", "zh"), "chi"))
        assertEquals(0, select(listOf("zh", "en"), "chi"))
        assertEquals(1, select(listOf("en", "ja"), "jpn"))
        assertEquals(1, select(listOf("en", "ko-KR"), "kor"))
    }

    @Test
    fun `unmatched or unset preference falls back to first`() {
        assertEquals(0, select(listOf("id", "en"), "fr"))
        assertEquals(0, select(listOf("id", "en"), null))
        assertEquals(0, select(listOf("id", "en"), "  "))
        // Null-language tracks never match; the real "en" track still wins.
        assertEquals(1, select(listOf(null, "en"), "en"))
    }

    @Test
    fun `empty tracks give minus one`() {
        assertEquals(-1, VideoPlayerActivity.selectDefaultSubtitleIndex(emptyList(), "en"))
        assertEquals(-1, VideoPlayerActivity.selectDefaultSubtitleIndex(emptyList(), null))
    }

    @Test
    fun `normalization shares one table for tracks and preference`() {
        assertEquals("en", VideoPlayerActivity.normalizeSubtitleLanguageTag("eng"))
        assertEquals("en", VideoPlayerActivity.normalizeSubtitleLanguageTag("EN-us"))
        assertEquals("id", VideoPlayerActivity.normalizeSubtitleLanguageTag("ind_ID"))
        assertEquals("zh", VideoPlayerActivity.normalizeSubtitleLanguageTag("zho"))
        assertEquals("", VideoPlayerActivity.normalizeSubtitleLanguageTag(null))
        assertEquals("", VideoPlayerActivity.normalizeSubtitleLanguageTag(" "))
    }
}
