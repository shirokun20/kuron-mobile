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
    fun `word forms normalize to canonical codes`() {
        assertEquals("en", VideoPlayerActivity.normalizeSubtitleLanguageTag("english"))
        assertEquals("id", VideoPlayerActivity.normalizeSubtitleLanguageTag("indonesian"))
        assertEquals("ja", VideoPlayerActivity.normalizeSubtitleLanguageTag("Japanese"))
        assertEquals("vi", VideoPlayerActivity.normalizeSubtitleLanguageTag("vietnamese"))
    }

    @Test
    fun `language inferred from filename stem tokens`() {
        val infer = VideoPlayerActivity::inferSubtitleLanguageFromUrl
        assertEquals("en", infer("https://cdn.example/en.vtt"))
        assertEquals("en", infer("https://cdn.example/track_en.vtt"))
        assertEquals("en", infer("https://cdn.example/subtitles-en.vtt"))
        assertEquals("en", infer("https://cdn.example/movie.en.vtt"))
        assertEquals("en", infer("https://cdn.example/EN.VTT"))
        assertEquals("en", infer("https://cdn.example/english.vtt"))
        assertEquals("en", infer("https://cdn.example/eng.srt"))
        assertEquals("id", infer("https://cdn.example/id.srt"))
        assertEquals("id", infer("https://cdn.example/indonesian.ass"))
        assertEquals("ja", infer("https://cdn.example/track_%6a%61.vtt"))
        assertEquals(null, infer(null))
        assertEquals(null, infer(" "))
        assertEquals(null, infer("https://cdn.example/track.vtt"))
    }

    @Test
    fun `language inferred from directory segments and query keys`() {
        val infer = VideoPlayerActivity::inferSubtitleLanguageFromUrl
        assertEquals("en", infer("https://cdn.example/en/track.vtt"))
        assertEquals("id", infer("https://cdn.example/id/track.vtt"))
        assertEquals("en", infer("https://cdn.example/eng/track.vtt"))
        assertEquals("en", infer("https://cdn.example/english/subs/track.vtt"))
        assertEquals("ja", infer("https://cdn.example/subs/track.vtt?lang=ja"))
        assertEquals("id", infer("https://cdn.example/subs/track.vtt?token=x&language=ind"))
        assertEquals("en", infer("https://cdn.example/subs/track.vtt?srclang=english"))
        // Query text outside explicit keys and the host never count.
        assertEquals(null, infer("https://cdn.example/subs/track.vtt?token=en"))
        assertEquals(null, infer("https://en.example.com/subs/track.vtt"))
        assertEquals(null, infer("https://cdn.example/subs-en/track.vtt"))
    }

    @Test
    fun `ambiguous or substring clues never guess a language`() {
        val infer = VideoPlayerActivity::inferSubtitleLanguageFromUrl
        assertEquals(null, infer("https://cdn.example/track-en-id.vtt"))
        assertEquals(null, infer("https://cdn.example/en/track-id.vtt?lang=ja"))
        assertEquals(null, infer("https://cdn.example/open.vtt"))
        assertEquals(null, infer("https://cdn.example/scene.vtt"))
        assertEquals(null, infer("https://cdn.example/video.vtt"))
        assertEquals(null, infer("https://cdn.example/index.vtt"))
        assertEquals(null, infer("https://cdn.example/content/opening.vtt"))
        assertEquals(null, infer("https://cdn.example/xx.vtt"))
        // Conflicting explicit query keys are ambiguous, not first-wins.
        assertEquals(
            null,
            infer("https://cdn.example/subs/track.vtt?lang=en&srclang=id"),
        )
        // Malformed/opaque scheme: the apparent host is not a path clue.
        assertEquals(null, infer("https:/english.example/track.vtt"))
        assertEquals(null, infer("https:english/track.vtt"))
        assertEquals("en", infer("//cdn.example/en/track.vtt"))
        // Empty authority and opaque-with-query are untrusted entirely.
        assertEquals(null, infer("https:///english/track.vtt"))
        assertEquals(null, infer("https:track.vtt?lang=en"))
        assertEquals("en", infer("https://cdn.example?lang=en"))
        // Query conflicts merge with path evidence, never first-wins.
        assertEquals(
            null,
            infer("https://cdn.example/en/track.vtt?lang=en&srclang=id"),
        )
    }

    @Test
    fun `explicit label only tracks skip URL inference`() {
        val labelled = VideoSubtitleEntry(
            url = "https://cdn.example/movie_id.vtt",
            label = "English CC",
        )
        assertEquals(
            null,
            VideoPlayerActivity.withInferredSubtitleLanguage(labelled).language,
        )
    }

    @Test
    fun `und and unknown codes fall back to label`() {
        val hasDisplay = VideoPlayerActivity::subtitleLanguageHasDisplayName
        assertEquals(true, hasDisplay("en"))
        assertEquals(true, hasDisplay("id"))
        assertEquals(false, hasDisplay("und"))
        assertEquals(false, hasDisplay("xx"))
        assertEquals(false, hasDisplay(""))
        val resolve = VideoPlayerActivity::resolveSubtitleLabel
        assertEquals(
            "Subtitle 1",
            resolve("und", null, "https://cdn.example/a1b2c3d4e5f6a7b8.vtt", 0),
        )
        assertEquals(
            "my movie",
            resolve("xx", null, "https://cdn.example/my-movie.vtt", 0),
        )
    }

    @Test
    fun `whole UUID stems and decoded controls never reach labels`() {
        assertEquals(
            null,
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/deadbeef-abcd-4abc-babc-abcdefabcdef.vtt",
            ),
        )
        assertEquals(
            "Subtitle 1",
            VideoPlayerActivity.resolveSubtitleLabel(
                "",
                null,
                "https://cdn.example/deadbeef-abcd-4abc-babc-abcdefabcdef.vtt",
                0,
            ),
        )
        assertEquals(
            "movie",
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/%01%02movie%07.vtt",
            ),
        )
    }

    @Test
    fun `short hex words stay readable and truncation keeps surrogate pairs`() {
        assertEquals(
            "Cafe",
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/Cafe.vtt",
            ),
        )
        assertEquals(
            "Face",
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/Face.vtt",
            ),
        )
        // Emoji starts at index 47: a naive take(48) would keep only its
        // high surrogate; the cap must back off to the boundary instead.
        assertEquals(
            "z".repeat(47),
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/" + "z".repeat(47) + "🎬movie.vtt",
            ),
        )
    }

    @Test
    fun `percent decoding preserves supplementary unicode in labels`() {
        assertEquals(
            "🎬 movie night",
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/🎬-movie%20night.vtt",
            ),
        )
        assertEquals(
            "%zz track",
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/%zz-track.vtt",
            ),
        )
    }

    @Test
    fun `all letter hex hashes are not readable labels`() {
        assertEquals(
            "Subtitle 1",
            VideoPlayerActivity.resolveSubtitleLabel(
                "",
                null,
                "https://cdn.example/deadbeefcafe.vtt",
                0,
            ),
        )
        assertEquals(
            null,
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/abcdef.vtt",
            ),
        )
    }

    @Test
    fun `real metadata wins over URL inference`() {
        val urlOnly = VideoSubtitleEntry(url = "https://cdn.example/movie_en.vtt")
        assertEquals(
            "en",
            VideoPlayerActivity.withInferredSubtitleLanguage(urlOnly).language,
        )
        val explicit = VideoSubtitleEntry(
            url = "https://cdn.example/movie_en.vtt",
            language = "id",
            label = "Bahasa",
        )
        val enriched = VideoPlayerActivity.withInferredSubtitleLanguage(explicit)
        assertEquals("id", enriched.language)
        assertEquals("Bahasa", enriched.label)
        val wordForm = explicit.copy(language = "english")
        assertEquals(
            "english",
            VideoPlayerActivity.withInferredSubtitleLanguage(wordForm).language,
        )
    }

    @Test
    fun `label fallback prefers explicit label then readable stem`() {
        val resolve = VideoPlayerActivity::resolveSubtitleLabel
        assertEquals(
            "English CC",
            resolve("", "English CC", "https://cdn.example/a1b2c3d4e5.vtt", 0),
        )
        assertEquals("my movie", resolve("", null, "https://cdn.example/my-movie.vtt", 0))
        assertEquals("my movie", resolve("", "  ", "https://cdn.example/my_movie.vtt", 0))
        // A known language renders its display name; no label is forced.
        assertEquals(null, resolve("en", null, "https://cdn.example/en.vtt", 0))
    }

    @Test
    fun `hashed or UUID stems fall back to numbered subtitle label`() {
        val resolve = VideoPlayerActivity::resolveSubtitleLabel
        assertEquals(
            "Subtitle 1",
            resolve("", null, "https://cdn.example/a1b2c3d4e5f6a7b8.vtt", 0),
        )
        assertEquals(
            "Subtitle 2",
            resolve(
                "",
                null,
                "https://cdn.example/550e8400-e29b-41d4-a716-446655440000.vtt",
                1,
            ),
        )
        assertEquals(
            null,
            VideoPlayerActivity.readableSubtitleStemLabel(
                "https://cdn.example/a1b2c3d4e5f6a7b8.vtt",
            ),
        )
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
