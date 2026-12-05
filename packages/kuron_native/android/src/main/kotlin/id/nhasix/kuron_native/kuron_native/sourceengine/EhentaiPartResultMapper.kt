package id.nhasix.kuron_native.kuron_native.sourceengine

/**
 * Pure Kotlin result mapper for pre-resolved pages of a single selected E-Hentai part.
 *
 * Maps typed page inputs and [EhentaiPartSemantics] navigation into the canonical
 * [SourceEngineReply] contract (`ok`, `partial`, or `error`), preserving page positions
 * and repeated URLs without deduplication.
 *
 * Designed as an isolated seam for future native `SourceEngine` reader/download integration.
 */
object EhentaiPartResultMapper {

    data class PreResolvedPageInput(
        val pageNumber: Int,
        val url: String?,
    )

    data class SelectedPartInput(
        val requestId: String,
        val partId: String,
        val maxGalleryPage: Int,
        val pages: List<PreResolvedPageInput>,
        val expectedPageCount: Int? = null,
        val baseUrl: String = "https://e-hentai.org",
        val globalHeaders: Map<String, String> = emptyMap(),
    )

    fun map(input: SelectedPartInput): SourceEngineReply {
        val nav = EhentaiPartSemantics.resolveNavigation(
            chapterOrPartId = input.partId,
            maxGalleryPage = input.maxGalleryPage,
            baseUrl = input.baseUrl,
        ) ?: return SourceEngineReply.error(
            requestId = input.requestId,
            code = SourceEngineErrorCode.INVALID_REQUEST,
            retryable = false,
            diagnostics = "Invalid E-Hentai part identifier",
        )

        if (input.pages.isEmpty()) {
            return SourceEngineReply.error(
                requestId = input.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "No pages resolved for ${nav.currentPartId}",
            )
        }

        val mappedPages = ArrayList<Map<String, Any?>>(input.pages.size)
        var resolvedCount = 0
        var unresolvedCount = 0

        for (page in input.pages) {
            val cleanUrl = page.url?.trim()?.takeIf { it.isNotEmpty() }
            if (cleanUrl != null) {
                resolvedCount += 1
            } else {
                unresolvedCount += 1
            }
            mappedPages.add(
                LinkedHashMap<String, Any?>(3).apply {
                    put("pageNumber", page.pageNumber)
                    put("url", cleanUrl)
                    put("kind", if (cleanUrl != null) "directImage" else "unresolved")
                },
            )
        }

        if (resolvedCount == 0) {
            return SourceEngineReply.error(
                requestId = input.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "All ${input.pages.size} page(s) unresolved for ${nav.currentPartId}",
            )
        }

        val missingExpectedCount = (input.expectedPageCount ?: 0) - resolvedCount
        val isIncomplete = unresolvedCount > 0 || missingExpectedCount > 0
        val downloadReady = !isIncomplete

        val data = LinkedHashMap<String, Any?>(10).apply {
            put("chapterId", nav.currentPartId)
            put("chapterTitle", nav.currentPartTitle)
            put("referer", nav.canonicalRequestUrl)
            put("globalHeaders", input.globalHeaders)
            put("pages", mappedPages)
            put("downloadReady", downloadReady)
            if (nav.prevPartId != null) put("prevChapterId", nav.prevPartId)
            if (nav.prevPartTitle != null) put("prevChapterTitle", nav.prevPartTitle)
            if (nav.nextPartId != null) put("nextChapterId", nav.nextPartId)
            if (nav.nextPartTitle != null) put("nextChapterTitle", nav.nextPartTitle)
        }

        if (isIncomplete) {
            val missingTotal = maxOf(unresolvedCount, missingExpectedCount.coerceAtLeast(0))
            return SourceEngineReply.partial(
                requestId = input.requestId,
                data = data,
                error = SourceEngineError(
                    code = SourceEngineErrorCode.PARSE_FAILURE,
                    retryable = true,
                    diagnostics = "Part ${nav.currentPartId} missing $missingTotal required page(s)",
                ),
            )
        }

        return SourceEngineReply.ok(
            requestId = input.requestId,
            data = data,
        )
    }
}
