package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/**
 * Hermetic JVM tests for [EhentaiPartSemantics] using the inline fixtures from
 * `packages/kuron_special/test/ehentai/ehentai_scraper_adapter_test.dart`.
 */
internal class EhentaiPartSemanticsTest {

    private val partModeDetailPage0Html = """
        <html><body>
          <h1 id="gn">Part Mode Sample</h1>
          <td class="gdt2">6 pages</td>
          <div id="gdt">
            <a href="/s/hash-a/123-1">p1</a>
            <a href="/s/hash-b/123-2">p2</a>
          </div>
          <div class="ptt">
            <a href="/g/123/abc/?p=0">1</a>
            <a href="/g/123/abc/?p=1">2</a>
            <a href="/g/123/abc/?p=2">3</a>
          </div>
        </body></html>
    """.trimIndent()

    private val partModeDetailPage1Html = """
        <html><body>
          <h1 id="gn">Part Mode Sample</h1>
          <td class="gdt2">6 pages</td>
          <div id="gdt">
            <a href="/s/hash-c/123-3">p3</a>
            <a href="/s/hash-d/123-4">p4</a>
          </div>
          <div class="ptt">
            <a href="/g/123/abc/?p=0">1</a>
            <a href="/g/123/abc/?p=1">2</a>
            <a href="/g/123/abc/?p=2">3</a>
          </div>
        </body></html>
    """.trimIndent()

    private val partModeDetailPage2Html = """
        <html><body>
          <h1 id="gn">Part Mode Sample</h1>
          <td class="gdt2">6 pages</td>
          <div id="gdt">
            <a href="/s/hash-e/123-5">p5</a>
            <a href="/s/hash-f/123-6">p6</a>
          </div>
          <div class="ptt">
            <a href="/g/123/abc/?p=0">1</a>
            <a href="/g/123/abc/?p=1">2</a>
            <a href="/g/123/abc/?p=2">3</a>
          </div>
        </body></html>
    """.trimIndent()

    private val singlePartDetailHtml = """
        <html><body>
          <h1 id="gn">Single Part Sample</h1>
          <td class="gdt2">2 pages</td>
          <div id="gdt">
            <a href="/s/hash-x/321-1">p1</a>
            <a href="/s/hash-y/321-2">p2</a>
          </div>
        </body></html>
    """.trimIndent()

    @Test
    fun `buildPartEntriesFromHtml exposes ordered Part 1 through Part 3 with stable IDs`() {
        val parts = EhentaiPartSemantics.buildPartEntriesFromHtml(
            galleryIdOrUrl = "123/abc",
            html = partModeDetailPage0Html,
        )

        assertNotNull(parts)
        assertEquals(3, parts.size)
        assertEquals(listOf("Part 1", "Part 2", "Part 3"), parts.map { it.title })
        assertEquals(
            listOf(
                "__ehpart__:123:abc:0",
                "__ehpart__:123:abc:1",
                "__ehpart__:123:abc:2",
            ),
            parts.map { it.id },
        )
        assertEquals(
            listOf(
                "/g/123/abc/?p=0",
                "/g/123/abc/?p=1",
                "/g/123/abc/?p=2",
            ),
            parts.map { it.url },
        )
        assertEquals(listOf(0, 1, 2), parts.map { it.page })
        assertEquals(listOf(1, 2, 3), parts.map { it.partNumber })
    }

    @Test
    fun `buildPartEntriesFromHtml falls back to single Part 1 when no pagination exists`() {
        val parts = EhentaiPartSemantics.buildPartEntriesFromHtml(
            galleryIdOrUrl = "321/xyz",
            html = singlePartDetailHtml,
        )

        assertNotNull(parts)
        assertEquals(1, parts.size)
        val onlyPart = parts.single()
        assertEquals("__ehpart__:321:xyz:0", onlyPart.id)
        assertEquals("Part 1", onlyPart.title)
        assertEquals("/g/321/xyz/?p=0", onlyPart.url)
    }

    @Test
    fun `resolveNavigation maps first middle and last parts accurately`() {
        val baseUrl = "https://e-hentai.org"

        val firstMax = EhentaiPartSemantics.extractMaxGalleryPageFromHtml(partModeDetailPage0Html)
        val first = EhentaiPartSemantics.resolveNavigation(
            chapterOrPartId = "__ehpart__:123:abc:0",
            maxGalleryPage = firstMax,
            baseUrl = baseUrl,
        )
        assertNotNull(first)
        assertEquals("__ehpart__:123:abc:0", first.currentPartId)
        assertEquals("Part 1", first.currentPartTitle)
        assertEquals("https://e-hentai.org/g/123/abc/", first.canonicalRequestUrl)
        assertNull(first.prevPartId)
        assertNull(first.prevPartTitle)
        assertEquals("__ehpart__:123:abc:1", first.nextPartId)
        assertEquals("Part 2", first.nextPartTitle)

        val middleMax = EhentaiPartSemantics.extractMaxGalleryPageFromHtml(partModeDetailPage1Html)
        val middle = EhentaiPartSemantics.resolveNavigation(
            chapterOrPartId = "__ehpart__:123:abc:1",
            maxGalleryPage = middleMax,
            baseUrl = baseUrl,
        )
        assertNotNull(middle)
        assertEquals("__ehpart__:123:abc:1", middle.currentPartId)
        assertEquals("Part 2", middle.currentPartTitle)
        assertEquals("https://e-hentai.org/g/123/abc/?p=1", middle.canonicalRequestUrl)
        assertEquals("__ehpart__:123:abc:0", middle.prevPartId)
        assertEquals("Part 1", middle.prevPartTitle)
        assertEquals("__ehpart__:123:abc:2", middle.nextPartId)
        assertEquals("Part 3", middle.nextPartTitle)

        val lastMax = EhentaiPartSemantics.extractMaxGalleryPageFromHtml(partModeDetailPage2Html)
        val last = EhentaiPartSemantics.resolveNavigation(
            chapterOrPartId = "__ehpart__:123:abc:2",
            maxGalleryPage = lastMax,
            baseUrl = baseUrl,
        )
        assertNotNull(last)
        assertEquals("__ehpart__:123:abc:2", last.currentPartId)
        assertEquals("Part 3", last.currentPartTitle)
        assertEquals("https://e-hentai.org/g/123/abc/?p=2", last.canonicalRequestUrl)
        assertEquals("__ehpart__:123:abc:1", last.prevPartId)
        assertEquals("Part 2", last.prevPartTitle)
        assertNull(last.nextPartId)
        assertNull(last.nextPartTitle)
    }

    @Test
    fun `resolveNavigation handles single part without previous or next navigation`() {
        val singleMax = EhentaiPartSemantics.extractMaxGalleryPageFromHtml(singlePartDetailHtml)
        val single = EhentaiPartSemantics.resolveNavigation(
            chapterOrPartId = "__ehpart__:321:xyz:0",
            maxGalleryPage = singleMax,
            baseUrl = "https://e-hentai.org",
        )

        assertNotNull(single)
        assertEquals("__ehpart__:321:xyz:0", single.currentPartId)
        assertEquals("Part 1", single.currentPartTitle)
        assertEquals("https://e-hentai.org/g/321/xyz/", single.canonicalRequestUrl)
        assertNull(single.prevPartId)
        assertNull(single.prevPartTitle)
        assertNull(single.nextPartId)
        assertNull(single.nextPartTitle)
    }

    @Test
    fun `stable existing IDs parse round-trip, normalize legacy chunk IDs, and reject malformed IDs`() {
        val parsed = EhentaiPartSemantics.parsePartId("__ehpart__:123:abc-DEF_9:0")
        assertNotNull(parsed)
        assertEquals("123", parsed.gid)
        assertEquals("abc-DEF_9", parsed.token)
        assertEquals(0, parsed.page)
        assertEquals(1, parsed.partNumber)
        assertEquals("__ehpart__:123:abc-DEF_9:0", parsed.encoded)

        val legacyNav = EhentaiPartSemantics.resolveNavigation(
            chapterOrPartId = "__ehchunk__:123:abc:1",
            maxGalleryPage = 2,
            baseUrl = "https://e-hentai.org",
        )
        assertNotNull(legacyNav)
        assertEquals("__ehpart__:123:abc:1", legacyNav.currentPartId)
        assertEquals("__ehpart__:123:abc:0", legacyNav.prevPartId)
        assertEquals("__ehpart__:123:abc:2", legacyNav.nextPartId)

        assertNull(EhentaiPartSemantics.parsePartId("__ehchunk__:123:abc:1"))
        assertNull(EhentaiPartSemantics.parsePartId("__ehpart__:notdigits:abc:0"))
        assertNull(EhentaiPartSemantics.parsePartId("__ehpart__:123:abc:-1"))
        assertNull(EhentaiPartSemantics.parsePartId("123/abc"))
        assertNull(EhentaiPartSemantics.resolveNavigation("invalid-id", maxGalleryPage = 2))
    }
}
