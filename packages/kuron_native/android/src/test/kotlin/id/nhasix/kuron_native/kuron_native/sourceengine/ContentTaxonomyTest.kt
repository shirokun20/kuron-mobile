package id.nhasix.kuron_native.kuron_native.sourceengine

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.json.JSONObject
import org.jsoup.Jsoup

internal class ContentTaxonomyTest {

    private fun readFixture(name: String): String {
        val candidates = listOf(
            "packages/kuron_generic/test/fixtures/native_source_engine/$name",
            "../../kuron_generic/test/fixtures/native_source_engine/$name",
            "../../../packages/kuron_generic/test/fixtures/native_source_engine/$name",
            "../packages/kuron_generic/test/fixtures/native_source_engine/$name",
        )
        for (path in candidates) {
            val file = File(path)
            if (file.exists()) return file.readText()
        }
        error("Missing fixture $name")
    }

    @Test
    fun `nicomanga detail taxonomy preserves multi-authors, deduplicates genres, and never fabricates category or language`() {
        val doc = Jsoup.parse(readFixture("nicomanga_detail_taxonomy.html"))
        val authors = doc.select("article.ssr-seo-content meta[itemprop=author]")
            .map { RawClassificationInput(explicitKind = "author", label = it.attr("content")) }
        val artists = doc.select("article.ssr-seo-content meta[itemprop=artist]")
            .map { RawClassificationInput(explicitKind = "artist", label = it.attr("content")) }
        val genresText = doc.selectFirst("article.ssr-seo-content p:contains(Genres)")?.text().orEmpty()
        val genres = genresText.removePrefix("Genres:").split(",")
            .map { RawClassificationInput(explicitKind = "genre", label = it) }

        val normalized = ContentTaxonomyNormalizer.normalize(authors + artists + genres)

        assertEquals(
            listOf("Hanse", "Jungeon Studio"),
            normalized.filter { it.kind == ClassificationKind.AUTHOR }.map { it.label },
        )
        assertEquals(
            listOf("Jungeon"),
            normalized.filter { it.kind == ClassificationKind.ARTIST }.map { it.label },
        )
        assertEquals(
            listOf("Action", "Drama"),
            normalized.filter { it.kind == ClassificationKind.GENRE }.map { it.label },
        )
        assertTrue(normalized.none { it.kind == ClassificationKind.CATEGORY })
        assertTrue(normalized.none { it.kind == ClassificationKind.LANGUAGE })
    }

    @Test
    fun `mangadex detail taxonomy preserves UUID sourceKeys, cross-kind same labels, and omits absent category`() {
        val root = JSONObject(readFixture("mangadex_detail_taxonomy.json"))
        val data = root.getJSONObject("data")
        val attrs = data.getJSONObject("attributes")

        val inputs = mutableListOf<RawClassificationInput>()
        val origLang = attrs.optString("originalLanguage", "")
        if (origLang.isNotBlank()) {
            inputs.add(
                RawClassificationInput(
                    explicitKind = "language",
                    label = origLang,
                    sourceKey = origLang,
                    target = ClassificationTarget(filterKind = "language", value = origLang),
                ),
            )
        }

        val tags = attrs.getJSONArray("tags")
        for (i in 0 until tags.length()) {
            val tag = tags.getJSONObject(i)
            val id = tag.getString("id")
            val tagAttrs = tag.getJSONObject("attributes")
            val group = tagAttrs.optString("group", "")
            val kind = when (group) {
                "genre" -> "genre"
                "theme", "format", "content" -> "tag"
                else -> "unclassified"
            }
            val name = tagAttrs.getJSONObject("name").getString("en")
            inputs.add(
                RawClassificationInput(
                    explicitKind = kind,
                    label = name,
                    sourceKey = id,
                    target = ClassificationTarget(filterKind = kind, value = id),
                ),
            )
        }

        val rels = data.getJSONArray("relationships")
        for (i in 0 until rels.length()) {
            val rel = rels.getJSONObject(i)
            val relType = rel.getString("type")
            val relId = rel.getString("id")
            val relName = rel.getJSONObject("attributes").getString("name")
            inputs.add(
                RawClassificationInput(
                    explicitKind = relType,
                    label = relName,
                    sourceKey = relId,
                    target = ClassificationTarget(filterKind = relType, value = relId),
                ),
            )
        }

        val normalized = ContentTaxonomyNormalizer.normalize(inputs)

        // Same label "Action" across genre and tag remains distinct with separate UUIDs
        val actionEntries = normalized.filter { it.label == "Action" }
        assertEquals(2, actionEntries.size)
        assertEquals(ClassificationKind.GENRE, actionEntries[0].kind)
        assertEquals("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", actionEntries[0].sourceKey)
        assertEquals(ClassificationKind.TAG, actionEntries[1].kind)
        assertEquals("ffffffff-1111-2222-3333-444444444444", actionEntries[1].sourceKey)

        // Creators preserve UUID sourceKeys
        val author = normalized.first { it.kind == ClassificationKind.AUTHOR }
        assertEquals("Hanse", author.label)
        assertEquals("12345678-1234-1234-1234-123456789012", author.sourceKey)

        val artist = normalized.first { it.kind == ClassificationKind.ARTIST }
        assertEquals("Jungeon", artist.label)
        assertEquals("87654321-4321-4321-4321-210987654321", artist.sourceKey)

        // Absent category is never fabricated
        assertTrue(normalized.none { it.kind == ClassificationKind.CATEGORY })
    }

    @Test
    fun `same label with different sourceKeys within same kind are both preserved`() {
        val inputs = listOf(
            RawClassificationInput(
                explicitKind = "tag",
                label = "School Life",
                sourceKey = "uuid-1",
                target = ClassificationTarget("tag", "uuid-1"),
            ),
            RawClassificationInput(
                explicitKind = "tag",
                label = "School Life",
                sourceKey = "uuid-2",
                target = ClassificationTarget("tag", "uuid-2"),
            ),
            RawClassificationInput(
                explicitKind = "tag",
                label = "School Life",
                sourceKey = "uuid-1",
                target = ClassificationTarget("tag", "uuid-1"),
            ),
        )

        val normalized = ContentTaxonomyNormalizer.normalize(inputs)

        assertEquals(2, normalized.size)
        assertEquals("uuid-1", normalized[0].sourceKey)
        assertEquals("uuid-2", normalized[1].sourceKey)
    }

    @Test
    fun `unknown or missing kind stays unclassified without label guessing`() {
        val inputs = listOf(
            RawClassificationInput(explicitKind = null, label = "  English  "),
            RawClassificationInput(explicitKind = "mystery_bucket", label = "doujinshi"),
            RawClassificationInput(explicitKind = "genre", label = "   "),
        )

        val normalized = ContentTaxonomyNormalizer.normalize(inputs)

        assertEquals(2, normalized.size)
        assertEquals(ClassificationKind.UNCLASSIFIED, normalized[0].kind)
        assertEquals("English", normalized[0].label)
        assertNull(normalized[0].target)
        assertEquals(ClassificationKind.UNCLASSIFIED, normalized[1].kind)
        assertEquals("doujinshi", normalized[1].label)
    }

    @Test
    fun `sourceKey preserves exact case and punctuation while wire map omits absent optional fields`() {
        val inputs = listOf(
            RawClassificationInput(
                explicitKind = "publisher",
                label = "  Kadokawa   Comics  ",
                sourceKey = "Pub_ID-99.A",
                target = null,
            ),
            RawClassificationInput(
                explicitKind = "category",
                label = "Manga",
                sourceKey = "manga",
                target = ClassificationTarget("category", "manga"),
            ),
        )

        val normalized = ContentTaxonomyNormalizer.normalize(inputs)
        val wire = normalized.map { it.toWireMap() }

        assertEquals("publisher", wire[0]["kind"])
        assertEquals("Kadokawa Comics", wire[0]["label"])
        assertEquals("Pub_ID-99.A", wire[0]["sourceKey"])
        assertFalse(wire[0].containsKey("target"))

        assertEquals("category", wire[1]["kind"])
        assertEquals("Manga", wire[1]["label"])
        @Suppress("UNCHECKED_CAST")
        val targetMap = wire[1]["target"] as Map<String, Any?>
        assertEquals("category", targetMap["filterKind"])
        assertEquals("manga", targetMap["value"])
    }

    @Test
    fun `ContentTaxonomyConfigMapper extracts nicomanga HTML detail and mangadex REST detail fixtures`() {
        val doc = Jsoup.parse(readFixture("nicomanga_detail_taxonomy.html"))
        val htmlFields = mapOf(
            "author" to mapOf(
                "selector" to "article.ssr-seo-content meta[itemprop=author]",
                "attribute" to "content",
                "multi" to true,
            ),
            "artist" to mapOf(
                "selector" to "article.ssr-seo-content meta[itemprop=artist]",
                "attribute" to "content",
                "multi" to true,
            ),
            "genres" to mapOf(
                "selector" to "article.ssr-seo-content p:contains(Genres)",
                "regex" to """Genres:\s*(.+)""",
                "separator" to ",",
            ),
        )
        val htmlExtracted = ContentTaxonomyConfigMapper.extractFromHtml(doc, htmlFields)
        assertEquals(
            listOf("author:Hanse", "author:Jungeon Studio", "artist:Jungeon", "genre:Action", "genre:Drama"),
            htmlExtracted.map { "${it.kind.wireValue}:${it.label}" },
        )

        val restRoot = JSONObject(readFixture("mangadex_detail_taxonomy.json"))
        val restExtracted = ContentTaxonomyConfigMapper.extractFromRestDetail(restRoot)
        assertEquals(
            listOf(
                "language:ja",
                "genre:Action",
                "tag:Action",
                "genre:Drama",
                "author:Hanse",
                "artist:Jungeon",
            ),
            restExtracted.map { "${it.kind.wireValue}:${it.label}" },
        )
        assertEquals(
            "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            restExtracted.first { it.kind == ClassificationKind.GENRE && it.label == "Action" }.sourceKey,
        )
        assertEquals(
            "ffffffff-1111-2222-3333-444444444444",
            restExtracted.first { it.kind == ClassificationKind.TAG && it.label == "Action" }.sourceKey,
        )
    }
}
