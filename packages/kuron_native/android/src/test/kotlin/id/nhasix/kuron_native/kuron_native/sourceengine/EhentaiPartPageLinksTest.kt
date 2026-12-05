package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue

/**
 * Hermetic JVM tests for [EhentaiPartPageLinks].
 *
 * The gallery-part HTML below is the Part 2 fixture from
 * `packages/kuron_special/test/ehentai/ehentai_scraper_adapter_test.dart`
 * (`partModeDetailPage1Html`: /s/ image pages 3 and 4 of gallery 123/abc).
 * Ordering/dedupe semantics mirror the Dart baseline
 * (`_extractReaderLinks`: document order, first occurrence wins on the raw
 * match); resolution to absolute same-origin URLs is the documented
 * extension of this helper.
 */
internal class EhentaiPartPageLinksTest {

    private val part2FixtureHtml = """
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

    @Test
    fun `part 2 fixture resolves ordered same-origin links with gallery page index 1`() {
        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = part2FixtureHtml,
            canonicalGalleryUrl = "https://e-hentai.org/g/123/abc/?p=1",
            expectedGalleryId = "123/abc",
        )

        val success = assertIs<EhentaiPartPageLinks.PageLinksResult.Success>(result)
        assertEquals("123", success.identity.gid)
        assertEquals("abc", success.identity.token)
        assertEquals(1, success.galleryPageIndex)
        assertEquals(
            listOf(
                EhentaiPartPageLinks.PageLink(
                    index = 0,
                    url = "https://e-hentai.org/s/hash-c/123-3",
                ),
                EhentaiPartPageLinks.PageLink(
                    index = 1,
                    url = "https://e-hentai.org/s/hash-d/123-4",
                ),
            ),
            success.pageLinks,
        )
    }

    @Test
    fun `ignores duplicates foreign hosts and other-gallery links while preserving order`() {
        val html = """
            <html><body>
              <div id="gdt">
                <a href="/s/hash-c/123-3">p3</a>
                <a href="/s/hash-c/123-3">p3 again</a>
                <a href="/s/other-gid/999-1">foreign gallery</a>
                <a href="https://exhentai.org/s/hash-x/123-9">foreign host</a>
                <a href="/g/123/abc/?p=1">not a page link</a>
                <a href="https://e-hentai.org/s/hash-d/123-4">p4 absolute</a>
              </div>
            </body></html>
        """.trimIndent()

        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = html,
            canonicalGalleryUrl = "https://e-hentai.org/g/123/abc/?p=1",
            expectedGalleryId = "123/abc",
        )

        val success = assertIs<EhentaiPartPageLinks.PageLinksResult.Success>(result)
        assertEquals(
            listOf(
                "https://e-hentai.org/s/hash-c/123-3",
                "https://e-hentai.org/s/hash-d/123-4",
            ),
            success.pageLinks.map { it.url },
        )
        assertEquals(listOf(0, 1), success.pageLinks.map { it.index })
    }

    @Test
    fun `wrong expected gallery id reports failure when no links match`() {
        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = part2FixtureHtml,
            canonicalGalleryUrl = "https://e-hentai.org/g/999/zzz/?p=0",
            expectedGalleryId = "999/zzz",
        )

        val failure = assertIs<EhentaiPartPageLinks.PageLinksResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }

    @Test
    fun `markup without gallery links reports failure`() {
        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = "<html><body><h1>Not a gallery</h1></body></html>",
            canonicalGalleryUrl = "https://e-hentai.org/g/123/abc/",
            expectedGalleryId = "123/abc",
        )

        val failure = assertIs<EhentaiPartPageLinks.PageLinksResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }

    @Test
    fun `foreign-host href with same gid is never resolved against canonical origin`() {
        val html = """
            <html><body>
              <div id="gdt">
                <a href="/s/hash-c/123-3">p3</a>
                <a href="https://other.example/s/hash-z/123-9">same gid, foreign host</a>
                <a href="//other.example/s/hash-y/123-8">same gid, foreign protocol-relative host</a>
              </div>
            </body></html>
        """.trimIndent()

        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = html,
            canonicalGalleryUrl = "https://e-hentai.org/g/123/abc/?p=1",
            expectedGalleryId = "123/abc",
        )

        val success = assertIs<EhentaiPartPageLinks.PageLinksResult.Success>(result)
        assertEquals(
            listOf("https://e-hentai.org/s/hash-c/123-3"),
            success.pageLinks.map { it.url },
        )
    }

    @Test
    fun `unrelated inline text mentioning a reader path is ignored`() {
        val html = """
            <html><body>
              <p>See /s/hash-c/123-3 for details and /s/hash-d/123-4 next.</p>
              <div id="gdt">
                <a href="/s/hash-c/123-3">p3</a>
              </div>
            </body></html>
        """.trimIndent()

        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = html,
            canonicalGalleryUrl = "https://e-hentai.org/g/123/abc/?p=1",
            expectedGalleryId = "123/abc",
        )

        val success = assertIs<EhentaiPartPageLinks.PageLinksResult.Success>(result)
        assertEquals(
            listOf("https://e-hentai.org/s/hash-c/123-3"),
            success.pageLinks.map { it.url },
        )
    }

    @Test
    fun `cross-scheme url fails the origin check`() {
        val html = """
            <html><body>
              <div id="gdt">
                <a href="/s/hash-c/123-3">p3</a>
                <a href="http://e-hentai.org/s/hash-e/123-5">same host, wrong scheme</a>
              </div>
            </body></html>
        """.trimIndent()

        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = html,
            canonicalGalleryUrl = "https://e-hentai.org/g/123/abc/?p=1",
            expectedGalleryId = "123/abc",
        )

        val success = assertIs<EhentaiPartPageLinks.PageLinksResult.Success>(result)
        assertEquals(
            listOf("https://e-hentai.org/s/hash-c/123-3"),
            success.pageLinks.map { it.url },
        )
    }

    @Test
    fun `canonical gallery path disagreeing with expected identity reports invalid request`() {
        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = part2FixtureHtml,
            canonicalGalleryUrl = "https://e-hentai.org/g/123/abc/?p=0",
            expectedGalleryId = "999/zzz",
        )

        val failure = assertIs<EhentaiPartPageLinks.PageLinksResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }

    @Test
    fun `invalid expected gallery id reports invalid request`() {
        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = part2FixtureHtml,
            canonicalGalleryUrl = "https://e-hentai.org/g/123/abc/?p=1",
            expectedGalleryId = "not-a-gallery-id",
        )

        val failure = assertIs<EhentaiPartPageLinks.PageLinksResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }

    @Test
    fun `relative canonical gallery url reports invalid request`() {
        val result = EhentaiPartPageLinks.extractPageLinks(
            partHtml = part2FixtureHtml,
            canonicalGalleryUrl = "/g/123/abc/?p=1",
            expectedGalleryId = "123/abc",
        )

        val failure = assertIs<EhentaiPartPageLinks.PageLinksResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }
}
