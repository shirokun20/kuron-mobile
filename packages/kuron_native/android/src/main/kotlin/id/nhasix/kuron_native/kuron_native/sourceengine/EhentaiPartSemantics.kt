package id.nhasix.kuron_native.kuron_native.sourceengine

/**
 * Pure Kotlin E-Hentai part-mode identity, ordering, and navigation semantics.
 *
 * Parity reference: `packages/kuron_special/lib/src/ehentai/ehentai_scraper_adapter.dart`
 * and `openspec/specs/ehentai-part-mode-navigation/spec.md`.
 *
 * Kept decoupled from [SourceEngine] and HTML extractors as a self-contained seam for
 * future native E-Hentai detail/reader integration.
 */
object EhentaiPartSemantics {
    const val PART_PREFIX = "__ehpart__"
    const val LEGACY_CHUNK_PREFIX = "__ehchunk__"

    private val PART_ID_REGEX =
        Regex("^${Regex.escape(PART_PREFIX)}:(\\d+):([A-Za-z0-9_-]+):(\\d+)$")
    private val CHUNK_ID_REGEX =
        Regex("^${Regex.escape(LEGACY_CHUNK_PREFIX)}:(\\d+):([A-Za-z0-9_-]+):(\\d+)$")
    private val GALLERY_IDENTITY_REGEX =
        Regex("(\\d+)/([A-Za-z0-9_-]+)")
    private val PAGINATION_PAGE_REGEX =
        Regex("""href\s*=\s*["'][^"']*[?&]p=(\d+)[^"']*["']""", RegexOption.IGNORE_CASE)

    data class GalleryIdentity(
        val gid: String,
        val token: String,
    ) {
        val pathKey: String
            get() = "$gid/$token"
    }

    data class PartId(
        val gid: String,
        val token: String,
        val page: Int,
    ) {
        init {
            require(gid.isNotEmpty() && gid.all { it.isDigit() }) { "gid must be numeric" }
            require(token.isNotEmpty()) { "token must be non-empty" }
            require(page >= 0) { "page must be >= 0" }
        }

        val galleryIdentity: GalleryIdentity
            get() = GalleryIdentity(gid = gid, token = token)

        val partNumber: Int
            get() = page + 1

        val encoded: String
            get() = buildPartId(gid = gid, token = token, page = page)

        val label: String
            get() = buildPartLabel(partNumber)
    }

    data class PartEntry(
        val id: String,
        val title: String,
        val url: String,
        val page: Int,
        val partNumber: Int,
    ) {
        fun toWireMap(): Map<String, Any?> = LinkedHashMap<String, Any?>(3).apply {
            put("id", id)
            put("title", title)
            put("url", url)
        }
    }

    data class PartNavigation(
        val currentPartId: String,
        val currentPartTitle: String,
        val page: Int,
        val canonicalRequestUrl: String,
        val prevPartId: String?,
        val prevPartTitle: String?,
        val nextPartId: String?,
        val nextPartTitle: String?,
    ) {
        fun toWireNavMap(): Map<String, Any?> = LinkedHashMap<String, Any?>(4).apply {
            if (prevPartId != null) put("prevChapterId", prevPartId)
            if (prevPartTitle != null) put("prevChapterTitle", prevPartTitle)
            if (nextPartId != null) put("nextChapterId", nextPartId)
            if (nextPartTitle != null) put("nextChapterTitle", nextPartTitle)
        }
    }

    fun buildPartId(gid: String, token: String, page: Int): String {
        val safePage = page.coerceAtLeast(0)
        return "$PART_PREFIX:$gid:$token:$safePage"
    }

    fun buildPartLabel(partNumber: Int): String = "Part $partNumber"

    fun parsePartId(value: String): PartId? {
        val match = PART_ID_REGEX.matchEntire(value.trim()) ?: return null
        val page = match.groupValues[3].toIntOrNull() ?: return null
        return PartId(
            gid = match.groupValues[1],
            token = match.groupValues[2],
            page = page,
        )
    }

    fun parsePartOrLegacyChunkId(value: String): PartId? {
        parsePartId(value)?.let { return it }
        val match = CHUNK_ID_REGEX.matchEntire(value.trim()) ?: return null
        val page = match.groupValues[3].toIntOrNull() ?: return null
        return PartId(
            gid = match.groupValues[1],
            token = match.groupValues[2],
            page = page,
        )
    }

    fun extractGalleryIdentity(value: String): GalleryIdentity? {
        val trimmed = value.trim()
        parsePartOrLegacyChunkId(trimmed)?.let { return it.galleryIdentity }
        val match = GALLERY_IDENTITY_REGEX.find(trimmed) ?: return null
        return GalleryIdentity(
            gid = match.groupValues[1],
            token = match.groupValues[2],
        )
    }

    fun extractMaxGalleryPageFromHtml(html: String): Int {
        var maxPage = 0
        for (match in PAGINATION_PAGE_REGEX.findAll(html)) {
            val page = match.groupValues[1].toIntOrNull() ?: continue
            if (page > maxPage) {
                maxPage = page
            }
        }
        return maxPage
    }

    fun buildPartEntries(
        identity: GalleryIdentity,
        maxGalleryPage: Int,
    ): List<PartEntry> {
        val normalizedMaxPage = maxGalleryPage.coerceAtLeast(0)
        return (0..normalizedMaxPage).map { page ->
            val partNumber = page + 1
            PartEntry(
                id = buildPartId(gid = identity.gid, token = identity.token, page = page),
                title = buildPartLabel(partNumber),
                url = "/g/${identity.gid}/${identity.token}/?p=$page",
                page = page,
                partNumber = partNumber,
            )
        }
    }

    fun buildPartEntriesFromHtml(
        galleryIdOrUrl: String,
        html: String,
    ): List<PartEntry>? {
        val identity = extractGalleryIdentity(galleryIdOrUrl) ?: return null
        val maxPage = extractMaxGalleryPageFromHtml(html)
        return buildPartEntries(identity = identity, maxGalleryPage = maxPage)
    }

    fun buildCanonicalPagePath(gid: String, token: String, page: Int): String {
        val safePage = page.coerceAtLeast(0)
        return if (safePage == 0) {
            "/g/$gid/$token/"
        } else {
            "/g/$gid/$token/?p=$safePage"
        }
    }

    fun buildCanonicalRequestUrl(
        baseUrl: String,
        gid: String,
        token: String,
        page: Int,
    ): String {
        val normalizedBase = baseUrl.trim().trimEnd('/')
        val path = buildCanonicalPagePath(gid = gid, token = token, page = page)
        return if (normalizedBase.isEmpty()) path else "$normalizedBase$path"
    }

    fun resolveNavigation(
        chapterOrPartId: String,
        maxGalleryPage: Int,
        baseUrl: String = "",
    ): PartNavigation? {
        val parsed = parsePartOrLegacyChunkId(chapterOrPartId) ?: return null
        val normalizedMaxPage = maxGalleryPage.coerceAtLeast(0)
        val currentPage = parsed.page.coerceAtLeast(0)

        val prevId = if (currentPage > 0) {
            buildPartId(gid = parsed.gid, token = parsed.token, page = currentPage - 1)
        } else {
            null
        }
        val prevTitle = if (currentPage > 0) {
            buildPartLabel(currentPage)
        } else {
            null
        }

        val nextId = if (currentPage < normalizedMaxPage) {
            buildPartId(gid = parsed.gid, token = parsed.token, page = currentPage + 1)
        } else {
            null
        }
        val nextTitle = if (currentPage < normalizedMaxPage) {
            buildPartLabel(currentPage + 2)
        } else {
            null
        }

        return PartNavigation(
            currentPartId = parsed.encoded,
            currentPartTitle = parsed.label,
            page = currentPage,
            canonicalRequestUrl = buildCanonicalRequestUrl(
                baseUrl = baseUrl,
                gid = parsed.gid,
                token = parsed.token,
                page = currentPage,
            ),
            prevPartId = prevId,
            prevPartTitle = prevTitle,
            nextPartId = nextId,
            nextPartTitle = nextTitle,
        )
    }
}
