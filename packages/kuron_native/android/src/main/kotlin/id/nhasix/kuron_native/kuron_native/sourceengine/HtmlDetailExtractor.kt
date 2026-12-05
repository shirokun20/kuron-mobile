package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.URI
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import org.json.JSONArray
import org.json.JSONObject
import org.jsoup.Jsoup
import org.jsoup.nodes.Element

/**
 * Extracts normalized Detail metadata, taxonomy classifications, and chapters
 * from `secondaryFetch` (`chaotic_payload`) or static HTML selectors.
 */
object HtmlDetailExtractor {

    private const val DEFAULT_TOKEN_PATTERN = """payloadKey\D{0,8}([lmc]_[a-f0-9]+)"""
    private val WHITESPACE_REGEX = Regex("""\s+""")

    fun resolveDetailUrl(config: Map<String, Any?>, contentId: String, baseUrl: String): String? {
        val scraper = config["scraper"] as? Map<*, *> ?: return null
        val urlPatterns = scraper["urlPatterns"] as? Map<*, *> ?: return null
        val rawDetail = urlPatterns["detail"]
        val template = when (rawDetail) {
            is String -> rawDetail.trim()
            is Map<*, *> -> (rawDetail["url"] as? String)?.trim().orEmpty()
            else -> ""
        }
        if (template.isEmpty()) return null

        val cleanId = contentId.trimStart('/')
        val resolved = template.replace("{id}", cleanId)
        return when {
            resolved.startsWith("http://") || resolved.startsWith("https://") -> resolved
            resolved.startsWith("/") -> "$baseUrl$resolved"
            else -> "$baseUrl/$resolved"
        }
    }

    fun tryExtractSecondary(
        requestId: String,
        sourceId: String,
        contentId: String,
        pageUrl: String,
        effectiveBaseUrl: String,
        pageBody: String,
        baseHeaders: Map<String, String>,
        detailConfig: Map<String, Any?>,
        transport: SourceHttpTransport,
        cancellationSignal: EngineCancellationSignal,
    ): SourceEngineReply? {
        @Suppress("UNCHECKED_CAST")
        val spec = detailConfig["secondaryFetch"] as? Map<String, Any?> ?: return null
        if (spec["enabled"] == false) return null

        val urlTemplate = ((spec["url"] as? String) ?: (spec["secondaryUrlTemplate"] as? String))
            ?.trim()
            .orEmpty()
        if (urlTemplate.isEmpty()) return null

        val tokenPattern = ((spec["tokenPattern"] as? String) ?: (spec["tokenRegex"] as? String))
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: DEFAULT_TOKEN_PATTERN

        val token = Regex(tokenPattern).find(pageBody)?.let {
            if (it.groupValues.size > 1) it.groupValues[1] else it.value
        } ?: return null
        if (cancellationSignal.isCancelled) {
            return SourceEngineReply.error(requestId, SourceEngineErrorCode.CANCELLED, false, "Request cancelled")
        }

        val origin = effectiveBaseUrl.trimEnd('/')
        val encodedKey = URLEncoder.encode(token, StandardCharsets.UTF_8.name())
        var targetUrl = urlTemplate
            .replace("{key}", encodedKey)
            .replace("{origin}", origin)
            .replace("{pageUrl}", pageUrl)
        if (!targetUrl.startsWith("http://") && !targetUrl.startsWith("https://")) {
            targetUrl = "$origin$targetUrl"
        }

        val refererMode = (spec["referer"] as? String)?.trim().orEmpty()
        val refererValue = when (refererMode.lowercase()) {
            "", "page" -> pageUrl
            "origin" -> origin
            else -> refererMode
        }
        val headers = LinkedHashMap<String, String>(baseHeaders).apply {
            put("Referer", refererValue)
        }

        val response = try {
            transport.get(SourceHttpRequest(targetUrl, headers), cancellationSignal)
        } catch (e: SourceHttpException) {
            if (e.errorCode == SourceEngineErrorCode.CANCELLED || cancellationSignal.isCancelled) {
                return SourceEngineReply.error(requestId, SourceEngineErrorCode.CANCELLED, false, "Request cancelled")
            }
            return null
        }

        val payloadPath = (spec["payloadPath"] as? String)?.trim().orEmpty()
        val decodeKey = (spec["decodeKey"] as? String)?.takeIf { it.isNotEmpty() }
        val root = runCatching { JSONObject(response.body) }.getOrNull() ?: return null
        val payloadObj: JSONObject = if (payloadPath.isEmpty()) {
            root
        } else {
            val raw = root.opt(payloadPath) ?: return null
            when (raw) {
                is JSONObject -> raw
                is String -> {
                    val decoded = if (decodeKey != null) SecondaryFetchHome.decodeObfuscated(raw.trim(), decodeKey) else raw.trim()
                    runCatching { JSONObject(decoded) }.getOrNull() ?: return null
                }
                else -> return null
            }
        }

        val manga = payloadObj.optJSONObject("manga")
        val title = manga?.optString("n", "")?.trim()?.replace(WHITESPACE_REGEX, " ")?.takeIf { it.isNotEmpty() }
        val rawCover = manga?.optString("c", "")?.trim()?.takeIf { it.isNotEmpty() }
        val coverUrl = rawCover?.let { HtmlHomeExtractor.sanitizeImageUrl(it, origin) }
        val description = manga?.optString("description", "")?.trim()?.takeIf { it.isNotEmpty() }
        val status = manga?.optString("status_text", "")?.trim()?.takeIf { it.isNotEmpty() }

        val rawInputs = ArrayList<RawClassificationInput>()
        val author = manga?.optString("a", "")?.trim().orEmpty()
        if (author.isNotEmpty()) {
            rawInputs.add(RawClassificationInput(explicitKind = "author", label = author))
        }
        val genresList = manga?.optJSONArray("genres_list")
        if (genresList != null) {
            for (i in 0 until genresList.length()) {
                val entry = genresList.optJSONObject(i) ?: continue
                val name = entry.optString("n", "").trim()
                val ur = entry.optString("ur", "").trim()
                if (name.isEmpty()) continue
                val (kind, slug) = parseKindAndSlugFromUrl(ur)
                rawInputs.add(
                    RawClassificationInput(
                        explicitKind = kind,
                        label = name,
                        sourceKey = slug,
                        target = slug?.let { ClassificationTarget(kind, it) },
                    ),
                )
            }
        } else {
            val genresStr = manga?.optString("genres", "")?.trim().orEmpty()
            if (genresStr.isNotEmpty()) {
                for (g in genresStr.split(',')) {
                    rawInputs.add(RawClassificationInput(explicitKind = "genre", label = g))
                }
            }
        }
        val classifications = ContentTaxonomyNormalizer.normalize(rawInputs)

        val chapters = extractChaoticChapters(payloadObj.optJSONArray("chapters_list"), origin)
        if (title == null && chapters.isEmpty()) {
            return null
        }

        val data = LinkedHashMap<String, Any?>().apply {
            put("id", contentId)
            put("sourceId", sourceId)
            if (title != null) put("title", title)
            if (coverUrl != null) put("coverUrl", coverUrl)
            if (description != null) put("description", description)
            if (status != null) put("status", status)
            if (classifications.isNotEmpty()) {
                put("classifications", classifications.map { it.toWireMap() })
            }
            put("chapters", chapters)
        }
        return SourceEngineReply.ok(requestId, data)
    }

    fun extractStatic(
        requestId: String,
        sourceId: String,
        configRevision: String,
        contentId: String,
        effectiveBaseUrl: String,
        html: String,
        detailConfig: Map<String, Any?>,
        requestedLanguage: String? = null,
        requestedScanGroup: String? = null,
        requestedVolume: String? = null,
        currentPage: Int = 1,
        chaptersOnly: Boolean = false,
        queryFingerprint: String = "",
    ): SourceEngineReply {
        val normalizedBase = effectiveBaseUrl.trimEnd('/')
        val doc = Jsoup.parse(html, normalizedBase)

        @Suppress("UNCHECKED_CAST")
        val fieldsConfig = detailConfig["fields"] as? Map<String, Any?> ?: emptyMap()
        val title = extractDomField(doc, fieldsConfig["title"], normalizedBase, isImage = false)
        val coverUrl = extractDomField(doc, fieldsConfig["coverUrl"], normalizedBase, isImage = true)
        val description = extractDomField(doc, fieldsConfig["description"], normalizedBase, isImage = false)
        val status = extractDomField(doc, fieldsConfig["status"], normalizedBase, isImage = false)

        val classifications = if (chaptersOnly) {
            emptyList()
        } else {
            ContentTaxonomyConfigMapper.extractFromHtml(doc, fieldsConfig)
        }

        @Suppress("UNCHECKED_CAST")
        val chaptersCfg = detailConfig["chapters"] as? Map<String, Any?>
        val allChapters = extractDomChapters(doc, chaptersCfg, normalizedBase)
        val filteredChapters = filterChaptersByLane(
            chapters = allChapters,
            language = requestedLanguage,
            scanGroup = requestedScanGroup,
            volume = requestedVolume,
        )

        if (!chaptersOnly && title.isNullOrBlank() && filteredChapters.isEmpty()) {
            return SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Detail title and chapters missing from document",
            )
        }

        @Suppress("UNCHECKED_CAST")
        val paginationCfg = chaptersCfg?.get("pagination") as? Map<String, Any?> ?: emptyMap()
        val nextSelector = (paginationCfg["next"] as? String)?.trim().orEmpty()
        val hasNext = nextSelector.isNotEmpty() && doc.selectFirst(nextSelector) != null
        val nextToken = if (hasNext) {
            SourceContinuation.encode(
                sourceId = sourceId,
                configRevision = configRevision,
                operation = "chapters",
                page = currentPage + 1,
                queryFingerprint = queryFingerprint,
            )
        } else {
            null
        }

        val data = LinkedHashMap<String, Any?>()
        if (chaptersOnly) {
            data["chapters"] = filteredChapters
            data["pagination"] = LinkedHashMap<String, Any?>(3).apply {
                put("hasNext", hasNext)
                if (nextToken != null) put("nextToken", nextToken)
                put("currentPage", currentPage)
            }
        } else {
            data["id"] = contentId
            data["sourceId"] = sourceId
            if (!title.isNullOrBlank()) data["title"] = title
            if (!coverUrl.isNullOrBlank()) data["coverUrl"] = coverUrl
            if (!description.isNullOrBlank()) data["description"] = description
            if (!status.isNullOrBlank()) data["status"] = status
            if (classifications.isNotEmpty()) {
                data["classifications"] = classifications.map { it.toWireMap() }
            }
            data["chapters"] = filteredChapters
        }
        return SourceEngineReply.ok(requestId, data)
    }

    private fun extractChaoticChapters(
        rawList: JSONArray?,
        baseUrl: String,
    ): List<Map<String, Any?>> {
        if (rawList == null || rawList.length() == 0) return emptyList()
        val out = ArrayList<Map<String, Any?>>(rawList.length())
        for (i in 0 until rawList.length()) {
            val entry = rawList.optJSONObject(i) ?: continue
            val rawUrl = entry.optString("ur", "").trim()
            val title = entry.optString("n", "").trim().replace(WHITESPACE_REGEX, " ")
            if (rawUrl.isEmpty() || title.isEmpty()) continue
            val url = resolveHref(rawUrl, baseUrl)
            out.add(
                LinkedHashMap<String, Any?>(3).apply {
                    put("id", url)
                    put("title", title)
                    put("url", url)
                },
            )
        }
        return out
    }

    private fun extractDomChapters(
        doc: Element,
        chaptersCfg: Map<String, Any?>?,
        baseUrl: String,
    ): List<Map<String, Any?>> {
        if (chaptersCfg == null) return emptyList()
        val container = (chaptersCfg["container"] as? String)?.trim().orEmpty()
        if (container.isEmpty()) return emptyList()
        @Suppress("UNCHECKED_CAST")
        val fields = chaptersCfg["fields"] as? Map<String, Any?> ?: emptyMap()
        val elements = doc.select(container)
        if (elements.isEmpty()) return emptyList()

        val out = ArrayList<Map<String, Any?>>(elements.size)
        for (el in elements) {
            val id = extractDomField(el, fields["id"], baseUrl, isImage = false, resolveHref = true)
            val title = extractDomField(el, fields["title"], baseUrl, isImage = false)
            if (id.isNullOrBlank() || title.isNullOrBlank()) continue
            val date = extractDomField(el, fields["date"], baseUrl, isImage = false)
            val language = extractDomField(el, fields["language"], baseUrl, isImage = false)
            val scanGroup = extractDomField(el, fields["scanGroup"], baseUrl, isImage = false)
            val volume = extractDomField(el, fields["volume"], baseUrl, isImage = false)
            out.add(
                LinkedHashMap<String, Any?>(6).apply {
                    put("id", id)
                    put("title", title)
                    put("url", id)
                    if (!date.isNullOrBlank()) put("date", date)
                    if (!language.isNullOrBlank()) put("language", language)
                    if (!scanGroup.isNullOrBlank()) put("scanGroup", scanGroup)
                    if (!volume.isNullOrBlank()) put("volume", volume)
                },
            )
        }
        return out
    }

    private fun filterChaptersByLane(
        chapters: List<Map<String, Any?>>,
        language: String?,
        scanGroup: String?,
        volume: String?,
    ): List<Map<String, Any?>> {
        if (language.isNullOrBlank() && scanGroup.isNullOrBlank() && volume.isNullOrBlank()) {
            return chapters
        }
        return chapters.filter { ch ->
            val langOk = language.isNullOrBlank() ||
                (ch["language"] as? String)?.equals(language, ignoreCase = true) != false
            val groupOk = scanGroup.isNullOrBlank() ||
                (ch["scanGroup"] as? String)?.equals(scanGroup, ignoreCase = true) != false
            val volOk = volume.isNullOrBlank() ||
                (ch["volume"] as? String)?.equals(volume, ignoreCase = true) != false
            langOk && groupOk && volOk
        }
    }

    private fun extractDomField(
        root: Element,
        rawDef: Any?,
        baseUrl: String,
        isImage: Boolean,
        resolveHref: Boolean = false,
    ): String? {
        @Suppress("UNCHECKED_CAST")
        val def = when (rawDef) {
            is Map<*, *> -> rawDef as Map<String, Any?>
            is String -> mapOf("selector" to rawDef)
            else -> return null
        }
        val selector = (def["selector"] as? String)?.trim().orEmpty()
        if (selector.isEmpty()) return null
        val target = if (selector == "self") root else root.selectFirst(selector) ?: return null
        val attr = (def["attribute"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        var value = if (attr != null) target.attr(attr) else target.text()

        val regex = def["regex"] as? String
        if (!regex.isNullOrEmpty()) {
            value = runCatching {
                val match = Regex(regex).find(value) ?: return null
                if (match.groupValues.size > 1) match.groupValues[1] else match.value
            }.getOrNull() ?: return null
        }

        val transform = def["transform"] as? String
        value = when (transform) {
            "cleanText" -> value.trim().replace(WHITESPACE_REGEX, " ")
            else -> value.trim()
        }
        if (isImage && value.isNotEmpty()) {
            value = HtmlHomeExtractor.sanitizeImageUrl(value, baseUrl)
        } else if (resolveHref && value.isNotEmpty()) {
            value = resolveHref(value, baseUrl)
        }
        return value.takeIf { it.isNotBlank() }
    }

    private fun resolveHref(raw: String, baseUrl: String): String {
        val cleaned = raw.trim()
        return when {
            cleaned.startsWith("http://") || cleaned.startsWith("https://") -> cleaned
            cleaned.startsWith("//") -> "https:$cleaned"
            cleaned.startsWith("/") -> "$baseUrl$cleaned"
            else -> "$baseUrl/$cleaned"
        }
    }

    private fun parseKindAndSlugFromUrl(ur: String): Pair<String, String?> {
        if (ur.isBlank()) return "tag" to null
        val segments = runCatching { URI(ur).path.split('/').filter { it.isNotBlank() } }
            .getOrDefault(emptyList())
        return when {
            segments.size >= 2 -> segments[segments.size - 2].lowercase() to segments.last()
            segments.size == 1 -> "tag" to segments.last()
            else -> "tag" to null
        }
    }
}
