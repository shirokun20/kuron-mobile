package id.nhasix.kuron_native.kuron_native.sourceengine

/**
 * Pure Kotlin HTML-to-part-list extractor for E-Hentai gallery detail pages.
 *
 * Parity reference: `packages/kuron_special/lib/src/ehentai/ehentai_scraper_adapter.dart`
 * (`fetchDetail`, `_estimateMaxGalleryPage`, `_extractExpectedPageCount`, `_extractGalleryWindow`,
 * `_extractReaderLinks`).
 *
 * Designed as an isolated seam for future native `SourceEngine` detail integration.
 */
object EhentaiPartHtmlExtractor {
    private val READER_LINK_REGEX = Regex(
        """(?:(?:https?:)?//(?:e-hentai|exhentai)\.org)?/s/[A-Za-z0-9_-]+/[0-9]+-[0-9]+""",
        RegexOption.IGNORE_CASE,
    )
    private val GDT2_PAGE_COUNT_REGEX = Regex(
        """<td[^>]*class=["'][^"']*\bgdt2\b[^"']*["'][^>]*>\s*(\d+)\s+pages?\s*</td>""",
        RegexOption.IGNORE_CASE,
    )
    private val FALLBACK_PAGE_COUNT_REGEX = Regex(
        """(\d+)\s+pages?""",
        RegexOption.IGNORE_CASE,
    )
    private val GALLERY_WINDOW_REGEX = Regex(
        """Showing\s+(\d+)\s*-\s*(\d+)\s+of\s+(\d+)\s+images""",
        RegexOption.IGNORE_CASE,
    )

    data class GalleryWindow(
        val itemsPerPage: Int,
        val totalImages: Int,
    )

    sealed class ExtractionResult {
        data class Success(
            val identity: EhentaiPartSemantics.GalleryIdentity,
            val parts: List<EhentaiPartSemantics.PartEntry>,
            val maxGalleryPage: Int,
            val expectedPageCount: Int,
            val firstPageLinkCount: Int,
            val isSinglePartFallback: Boolean,
        ) : ExtractionResult() {
            val resolvedPageCount: Int
                get() = if (expectedPageCount > 0) expectedPageCount else firstPageLinkCount

            fun toChapterWireMaps(): List<Map<String, Any?>> = parts.map { it.toWireMap() }
        }

        data class ParseFailure(
            val errorCode: String = SourceEngineErrorCode.PARSE_FAILURE,
            val reason: String,
        ) : ExtractionResult()
    }

    fun extractParts(
        galleryIdOrUrl: String,
        html: String,
    ): ExtractionResult {
        val identity = EhentaiPartSemantics.extractGalleryIdentity(galleryIdOrUrl)
            ?: return ExtractionResult.ParseFailure(
                reason = "Invalid E-Hentai gallery identity",
            )

        if (html.isBlank()) {
            return ExtractionResult.ParseFailure(
                reason = "Empty E-Hentai gallery detail HTML",
            )
        }

        val readerLinks = extractReaderLinks(html)
        val expectedPageCount = extractExpectedPageCount(html)
        val galleryWindow = extractGalleryWindow(html)
        val navMaxPage = EhentaiPartSemantics.extractMaxGalleryPageFromHtml(html)

        // Distinguish malformed/non-gallery HTML from a legitimate single-part gallery.
        val hasGallerySignals =
            readerLinks.isNotEmpty() || expectedPageCount > 0 || galleryWindow != null || navMaxPage > 0
        if (!hasGallerySignals) {
            return ExtractionResult.ParseFailure(
                reason = "Malformed or unrecognized E-Hentai gallery detail HTML",
            )
        }

        val maxGalleryPage = estimateMaxGalleryPage(
            firstPageLinkCount = readerLinks.size,
            expectedPageCount = expectedPageCount,
            galleryWindow = galleryWindow,
            navMaxPage = navMaxPage,
        )

        val parts = EhentaiPartSemantics.buildPartEntries(
            identity = identity,
            maxGalleryPage = maxGalleryPage,
        )

        return ExtractionResult.Success(
            identity = identity,
            parts = parts,
            maxGalleryPage = maxGalleryPage,
            expectedPageCount = expectedPageCount,
            firstPageLinkCount = readerLinks.size,
            isSinglePartFallback = maxGalleryPage == 0,
        )
    }

    fun extractReaderLinks(html: String): List<String> {
        val normalizedHtml = html.replace("""\/""", "/")
        val seen = LinkedHashSet<String>()
        val links = ArrayList<String>()
        for (match in READER_LINK_REGEX.findAll(normalizedHtml)) {
            val raw = match.value.replace("&amp;", "&").trim()
            if (seen.add(raw)) {
                links.add(raw)
            }
        }
        return links
    }

    fun extractExpectedPageCount(html: String): Int {
        val direct = GDT2_PAGE_COUNT_REGEX.find(html)?.groupValues?.getOrNull(1)?.toIntOrNull()
        if (direct != null) return direct
        return FALLBACK_PAGE_COUNT_REGEX.find(html)?.groupValues?.getOrNull(1)?.toIntOrNull() ?: 0
    }

    fun extractGalleryWindow(html: String): GalleryWindow? {
        val match = GALLERY_WINDOW_REGEX.find(html) ?: return null
        val start = match.groupValues[1].toIntOrNull() ?: return null
        val end = match.groupValues[2].toIntOrNull() ?: return null
        val total = match.groupValues[3].toIntOrNull() ?: return null
        if (end < start || total <= 0) return null
        return GalleryWindow(
            itemsPerPage = end - start + 1,
            totalImages = total,
        )
    }

    private fun estimateMaxGalleryPage(
        firstPageLinkCount: Int,
        expectedPageCount: Int,
        galleryWindow: GalleryWindow?,
        navMaxPage: Int,
    ): Int {
        val expectedTotal = maxOf(galleryWindow?.totalImages ?: 0, expectedPageCount)
        val perPage = when {
            galleryWindow != null && galleryWindow.itemsPerPage > 0 -> galleryWindow.itemsPerPage
            firstPageLinkCount > 0 -> firstPageLinkCount
            else -> 0
        }
        val expectedMaxPage = if (expectedTotal > 0 && perPage > 0) {
            (expectedTotal - 1) / perPage
        } else {
            0
        }
        return if (navMaxPage > 0) navMaxPage else expectedMaxPage
    }
}
