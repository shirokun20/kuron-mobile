package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue

/**
 * Hermetic JVM tests for [EhentaiReaderImageHtml].
 *
 * Selector and attribute order mirror the Dart baseline
 * (`lib/core/utils/reader_image_repair_utils.dart`: default image selector
 * `#img`, attributes `src`, `data-src`, `data-lazy-src`, `data-original`,
 * then first `srcset` value, resolved with `toAbsoluteRepairUrl`).
 */
internal class EhentaiReaderImageHtmlTest {

    private val absoluteImgHtml = """
        <html><body>
          <div id="i3"><img id="img" src="https://cdn.e-hentai.org/img/abc123.jpg" alt="page 3"></div>
        </body></html>
    """.trimIndent()

    @Test
    fun `absolute https image url is returned as-is`() {
        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = absoluteImgHtml,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val success = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Success>(result)
        assertEquals("https://cdn.e-hentai.org/img/abc123.jpg", success.imageUrl)
    }

    @Test
    fun `data-src is used when src is blank`() {
        val html = """
            <html><body>
              <img id="img" src="" data-src="https://cdn.e-hentai.org/img/abc124.jpg">
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val success = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Success>(result)
        assertEquals("https://cdn.e-hentai.org/img/abc124.jpg", success.imageUrl)
    }

    @Test
    fun `relative src resolves against the canonical reader url`() {
        val html = """
            <html><body>
              <img id="img" src="/img/abc125.jpg">
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val success = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Success>(result)
        assertEquals("https://e-hentai.org/img/abc125.jpg", success.imageUrl)
    }

    @Test
    fun `first srcset value is used when no direct attribute is present`() {
        val html = """
            <html><body>
              <img id="img" srcset="https://cdn.e-hentai.org/img/abc126.jpg 1x, https://cdn.e-hentai.org/img/abc126@2x.jpg 2x">
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val success = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Success>(result)
        assertEquals("https://cdn.e-hentai.org/img/abc126.jpg", success.imageUrl)
    }

    @Test
    fun `http image url upgrades to https`() {
        val html = """
            <html><body>
              <img id="img" src="http://cdn.e-hentai.org/img/abc127.jpg">
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val success = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Success>(result)
        assertEquals("https://cdn.e-hentai.org/img/abc127.jpg", success.imageUrl)
    }

    @Test
    fun `protocol-relative src upgrades to https`() {
        val html = """
            <html><body>
              <img id="img" src="//cdn.e-hentai.org/img/abc128.jpg">
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val success = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Success>(result)
        assertEquals("https://cdn.e-hentai.org/img/abc128.jpg", success.imageUrl)
    }

    @Test
    fun `img attributes win over a wrapping fullimg anchor`() {
        val html = """
            <html><body>
              <a href="https://e-hentai.org/fullimg/abc129.jpg"><img id="img" src="https://cdn.e-hentai.org/img/abc129.jpg"></a>
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val success = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Success>(result)
        assertEquals("https://cdn.e-hentai.org/img/abc129.jpg", success.imageUrl)
    }

    @Test
    fun `fullimg anchor alone is not classified as a ready direct image`() {
        val html = """
            <html><body>
              <a href="https://e-hentai.org/fullimg/abc130.jpg">Original</a>
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val failure = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }

    @Test
    fun `missing img element reports parse failure`() {
        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = "<html><body><p>No image here</p></body></html>",
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val failure = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }

    @Test
    fun `data url src reports parse failure`() {
        val html = """
            <html><body>
              <img id="img" src="data:image/gif;base64,R0lGODlhAQABAAAAACw=">
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val failure = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }

    @Test
    fun `non-http scheme reports parse failure`() {
        val html = """
            <html><body>
              <img id="img" src="javascript:alert(1)">
            </body></html>
        """.trimIndent()

        val result = EhentaiReaderImageHtml.extractImageUrl(
            readerHtml = html,
            canonicalReaderUrl = "https://e-hentai.org/s/hash-c/123-3",
        )

        val failure = assertIs<EhentaiReaderImageHtml.ReaderImageResult.Failure>(result)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, failure.errorCode)
        assertTrue(failure.reason.isNotBlank())
    }
}
