package id.nhasix.kuron_native.kuron_native.sourceengine

/**
 * Pure composition of [EhentaiPartPageLinks], [EhentaiReaderImageHtml], and
 * [EhentaiPartResultMapper] for one selected E-Hentai gallery part.
 *
 * Page fetching stays caller-supplied via [readPageHtml] (a fake map lookup
 * in tests, a transport read in future integration), so this helper performs
 * no network, auth, retry, session, or persistence work and knows nothing
 * about [SourceEngine], DI, or download policy.
 *
 * Cancellation cooperates with the existing [EngineCancellationSignal]
 * contract: a cancelled signal short-circuits to a non-retryable
 * `cancelled` error before link extraction and immediately after every page
 * read, including the last one.
 *
 * When the part HTML declares a gallery window (`Showing X-Y of Z images`,
 * via [EhentaiPartHtmlExtractor.extractGalleryWindow]), the expected image
 * positions for this part page derive from that window instead of the
 * observed link count, so a truncated part can never look complete:
 * numbers missing from the range surface as unresolved pages, while
 * duplicate or out-of-window links are dropped with the expectation
 * inflated to keep the part partial. Without a usable window the resolver
 * falls back to the observed links. Either way the reply data preserves
 * exactly the ordered valid pages, and any partial blocks download.
 */
object EhentaiPartReaderResolver {

    data class ResolveInput(
        val requestId: String,
        val partId: String,
        val partHtml: String,
        val baseUrl: String = "https://e-hentai.org",
        val globalHeaders: Map<String, String> = emptyMap(),
    )

    private fun expectedPositionRange(
        partPage: Int,
        window: EhentaiPartHtmlExtractor.GalleryWindow?,
    ): IntRange? {
        if (window == null || window.itemsPerPage <= 0 || window.totalImages <= 0) return null
        val start = partPage * window.itemsPerPage + 1
        val end = minOf((partPage + 1) * window.itemsPerPage, window.totalImages)
        if (start > end) return null
        return start..end
    }

    private fun imageNumber(pageUrl: String): Int? =
        pageUrl.substringBefore("?").substringAfterLast("-").toIntOrNull()

    private fun mapObservedPages(
        input: ResolveInput,
        cancellationSignal: EngineCancellationSignal,
        maxGalleryPage: Int,
        links: List<EhentaiPartPageLinks.PageLink>,
        readPageHtml: (pageUrl: String) -> String?,
    ): SourceEngineReply {
        val parsed = EhentaiPartSemantics.parsePartId(input.partId)
            ?: return SourceEngineReply.error(
                requestId = input.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "Invalid E-Hentai part identifier",
            )
        val pages = ArrayList<EhentaiPartResultMapper.PreResolvedPageInput>(links.size)
        for (link in links) {
            val pageHtml = readPageHtml(link.url)
            if (cancellationSignal.isCancelled) return cancelledReply(input.requestId)
            val imageUrl = pageHtml?.let { html ->
                when (val image = EhentaiReaderImageHtml.extractImageUrl(
                    readerHtml = html,
                    canonicalReaderUrl = link.url,
                )) {
                    is EhentaiReaderImageHtml.ReaderImageResult.Success -> image.imageUrl
                    is EhentaiReaderImageHtml.ReaderImageResult.Failure -> null
                }
            }
            pages.add(
                EhentaiPartResultMapper.PreResolvedPageInput(
                    pageNumber = imageNumber(link.url) ?: link.index,
                    url = imageUrl,
                ),
            )
        }

        return EhentaiPartResultMapper.map(
            EhentaiPartResultMapper.SelectedPartInput(
                requestId = input.requestId,
                partId = parsed.encoded,
                maxGalleryPage = maxGalleryPage,
                pages = pages,
                expectedPageCount = links.size,
                baseUrl = input.baseUrl,
                globalHeaders = input.globalHeaders,
            ),
        )
    }

    private fun cancelledReply(requestId: String): SourceEngineReply =
        SourceEngineReply.error(
            requestId = requestId,
            code = SourceEngineErrorCode.CANCELLED,
            retryable = false,
            diagnostics = "Request cancelled",
        )

    fun resolve(
        input: ResolveInput,
        cancellationSignal: EngineCancellationSignal,
        readPageHtml: (pageUrl: String) -> String?,
    ): SourceEngineReply {
        if (cancellationSignal.isCancelled) return cancelledReply(input.requestId)

        val parsed = EhentaiPartSemantics.parsePartId(input.partId)
            ?: return SourceEngineReply.error(
                requestId = input.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "Invalid E-Hentai part identifier",
            )
        val canonicalGalleryUrl = EhentaiPartSemantics.buildCanonicalRequestUrl(
            baseUrl = input.baseUrl,
            gid = parsed.gid,
            token = parsed.token,
            page = parsed.page,
        )

        when (val linkResult = EhentaiPartPageLinks.extractPageLinks(
            partHtml = input.partHtml,
            canonicalGalleryUrl = canonicalGalleryUrl,
            expectedGalleryId = parsed.galleryIdentity.pathKey,
        )) {
            is EhentaiPartPageLinks.PageLinksResult.Failure -> return SourceEngineReply.error(
                requestId = input.requestId,
                code = linkResult.errorCode,
                retryable = false,
                diagnostics = linkResult.reason,
            )
            is EhentaiPartPageLinks.PageLinksResult.Success -> {
                if (cancellationSignal.isCancelled) return cancelledReply(input.requestId)

                val maxGalleryPage =
                    EhentaiPartSemantics.extractMaxGalleryPageFromHtml(input.partHtml)
                val expectedRange = expectedPositionRange(
                    partPage = parsed.page,
                    window = EhentaiPartHtmlExtractor.extractGalleryWindow(input.partHtml),
                )

                if (expectedRange == null) {
                    return mapObservedPages(
                        input = input,
                        cancellationSignal = cancellationSignal,
                        maxGalleryPage = maxGalleryPage,
                        links = linkResult.pageLinks,
                        readPageHtml = readPageHtml,
                    )
                }

                val firstUrlByNumber = LinkedHashMap<Int, String>()
                var droppedExtras = 0
                for (link in linkResult.pageLinks) {
                    val number = imageNumber(link.url)
                    if (number == null || number !in expectedRange ||
                        firstUrlByNumber.containsKey(number)
                    ) {
                        droppedExtras += 1
                        continue
                    }
                    firstUrlByNumber[number] = link.url
                }

                val pages = ArrayList<EhentaiPartResultMapper.PreResolvedPageInput>(
                    expectedRange.count(),
                )
                for (number in expectedRange) {
                    val pageUrl = firstUrlByNumber[number]
                    val imageUrl = if (pageUrl == null) {
                        null
                    } else {
                        val pageHtml = readPageHtml(pageUrl)
                        if (cancellationSignal.isCancelled) return cancelledReply(input.requestId)
                        pageHtml?.let { html ->
                            when (val image = EhentaiReaderImageHtml.extractImageUrl(
                                readerHtml = html,
                                canonicalReaderUrl = pageUrl,
                            )) {
                                is EhentaiReaderImageHtml.ReaderImageResult.Success -> image.imageUrl
                                is EhentaiReaderImageHtml.ReaderImageResult.Failure -> null
                            }
                        }
                    }
                    pages.add(
                        EhentaiPartResultMapper.PreResolvedPageInput(
                            pageNumber = number,
                            url = imageUrl,
                        ),
                    )
                }

                return EhentaiPartResultMapper.map(
                    EhentaiPartResultMapper.SelectedPartInput(
                        requestId = input.requestId,
                        partId = parsed.encoded,
                        maxGalleryPage = maxGalleryPage,
                        pages = pages,
                        // Dropped duplicates/out-of-window links inflate the
                        // expectation so the part stays partial (download not
                        // ready) while the data keeps exactly the valid pages.
                        expectedPageCount = expectedRange.count() + droppedExtras,
                        baseUrl = input.baseUrl,
                        globalHeaders = input.globalHeaders,
                    ),
                )
            }
        }
    }
}
