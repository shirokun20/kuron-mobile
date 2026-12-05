package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

/**
 * Hermetic JVM tests for [EhentaiPartHtmlExtractor] using the inline gallery detail fixtures
 * from `packages/kuron_special/test/ehentai/ehentai_scraper_adapter_test.dart`.
 */
internal class EhentaiPartHtmlExtractorTest {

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
    fun `extractParts derives ordered Part 1 through Part 3 and counts from paginated detail HTML`() {
        val result = EhentaiPartHtmlExtractor.extractParts(
            galleryIdOrUrl = "123/abc",
            html = partModeDetailPage0Html,
        )

        val success = assertIs<EhentaiPartHtmlExtractor.ExtractionResult.Success>(result)
        assertEquals("123", success.identity.gid)
        assertEquals("abc", success.identity.token)
        assertEquals(2, success.maxGalleryPage)
        assertEquals(6, success.expectedPageCount)
        assertEquals(6, success.resolvedPageCount)
        assertEquals(2, success.firstPageLinkCount)
        assertFalse(success.isSinglePartFallback)

        assertEquals(listOf("Part 1", "Part 2", "Part 3"), success.parts.map { it.title })
        assertEquals(
            listOf(
                "__ehpart__:123:abc:0",
                "__ehpart__:123:abc:1",
                "__ehpart__:123:abc:2",
            ),
            success.parts.map { it.id },
        )
        assertEquals(
            listOf(
                "/g/123/abc/?p=0",
                "/g/123/abc/?p=1",
                "/g/123/abc/?p=2",
            ),
            success.toChapterWireMaps().map { it["url"] },
        )
    }

    @Test
    fun `extractParts computes pagination count from gallery window and expected pages when ptt links are absent`() {
        val windowHtml = """
            <html><body>
              <h1 id="gn">Window Pagination Sample</h1>
              <td class="gdt2">6 pages</td>
              <p class="gpc">Showing 1 - 2 of 6 images</p>
              <div id="gdt">
                <a href="/s/hash-a/555-1">p1</a>
                <a href="/s/hash-b/555-2">p2</a>
              </div>
            </body></html>
        """.trimIndent()

        val result = EhentaiPartHtmlExtractor.extractParts(
            galleryIdOrUrl = "https://e-hentai.org/g/555/tok99/",
            html = windowHtml,
        )

        val success = assertIs<EhentaiPartHtmlExtractor.ExtractionResult.Success>(result)
        assertEquals(2, success.maxGalleryPage)
        assertEquals(3, success.parts.size)
        assertFalse(success.isSinglePartFallback)
        assertEquals(
            listOf(
                "__ehpart__:555:tok99:0",
                "__ehpart__:555:tok99:1",
                "__ehpart__:555:tok99:2",
            ),
            success.parts.map { it.id },
        )
    }

    @Test
    fun `extractParts falls back to legitimate single part when no pagination exists`() {
        val result = EhentaiPartHtmlExtractor.extractParts(
            galleryIdOrUrl = "321/xyz",
            html = singlePartDetailHtml,
        )

        val success = assertIs<EhentaiPartHtmlExtractor.ExtractionResult.Success>(result)
        assertEquals(0, success.maxGalleryPage)
        assertEquals(2, success.expectedPageCount)
        assertEquals(2, success.resolvedPageCount)
        assertEquals(2, success.firstPageLinkCount)
        assertTrue(success.isSinglePartFallback)
        assertEquals(1, success.parts.size)
        assertEquals("__ehpart__:321:xyz:0", success.parts.single().id)
        assertEquals("Part 1", success.parts.single().title)
        assertEquals("/g/321/xyz/?p=0", success.parts.single().url)
    }

    @Test
    fun `extractParts distinguishes malformed or empty HTML from legitimate single part`() {
        val emptyResult = EhentaiPartHtmlExtractor.extractParts(
            galleryIdOrUrl = "321/xyz",
            html = "   ",
        )
        val emptyFailure = assertIs<EhentaiPartHtmlExtractor.ExtractionResult.ParseFailure>(emptyResult)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, emptyFailure.errorCode)

        val malformedHtml = """
            <html><body>
              <div class="error">Gallery not found or HTML truncated</div>
            </body></html>
        """.trimIndent()
        val malformedResult = EhentaiPartHtmlExtractor.extractParts(
            galleryIdOrUrl = "321/xyz",
            html = malformedHtml,
        )
        val malformedFailure =
            assertIs<EhentaiPartHtmlExtractor.ExtractionResult.ParseFailure>(malformedResult)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, malformedFailure.errorCode)

        val badIdentityResult = EhentaiPartHtmlExtractor.extractParts(
            galleryIdOrUrl = "not-a-gallery-id",
            html = singlePartDetailHtml,
        )
        val badIdentityFailure =
            assertIs<EhentaiPartHtmlExtractor.ExtractionResult.ParseFailure>(badIdentityResult)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, badIdentityFailure.errorCode)
    }
}
