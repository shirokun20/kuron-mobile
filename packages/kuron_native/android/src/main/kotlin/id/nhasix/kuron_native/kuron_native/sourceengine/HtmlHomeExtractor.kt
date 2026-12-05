package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.URI
import org.jsoup.Jsoup
import org.jsoup.nodes.Element

/**
 * Extracts and normalizes Home list responses from HTML using the source's
 * configured selectors (`scraper.urlPatterns.home.list`), matching Dart's
 * `html_field_extract.dart` and `GenericHtmlParser` semantics.
 */
object HtmlHomeExtractor {

    private val IMAGE_FALLBACK_ATTRIBUTES = listOf(
        "data-default-src",
        "data-src",
        "data-lazy-src",
        "data-pagespeed-lazy-src",
        "src",
    )

    private val PLACEHOLDER_SRC_REGEX = Regex(
        """(/pagespeed_static/|[-_]result\.(?:jpe?g|png|webp|gif|svg)(?:\?.*)?$|/(?:dflazy|blank|transparent|pixel|placeholder|loading|grey|gray|1x1)[-_]?\.(?:jpe?g|png|webp|gif|svg)(?:\?.*)?$)""",
        RegexOption.IGNORE_CASE,
    )

    private val SCHEME_REGEX = Regex("""^[a-zA-Z][a-zA-Z0-9+.-]*:""")
    private val BROKEN_IMAGE_HOST_REGEX = Regex("""//([^./]+)/((?:imgbox|imgbb|pixhost|ibucket|imagebam)\.com/)""")
    private val WHITESPACE_REGEX = Regex("""\s+""")

    fun extract(
        requestId: String,
        sourceId: String,
        configRevision: String,
        operation: String,
        currentPage: Int,
        effectiveBaseUrl: String,
        html: String,
        config: Map<String, Any?>,
        patternKey: String = "home",
        queryFingerprint: String = "",
    ): SourceEngineReply {
        val pattern = resolvePattern(config, patternKey)
            ?: return SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "Missing scraper.urlPatterns.$patternKey config",
            )

        @Suppress("UNCHECKED_CAST")
        val listConfig = pattern["list"] as? Map<String, Any?>
            ?: return SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "Missing list config for $patternKey",
            )

        val containerSelector = (listConfig["container"] as? String)?.trim().orEmpty()
        if (containerSelector.isEmpty()) {
            return SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "Missing list container selector",
            )
        }

        @Suppress("UNCHECKED_CAST")
        val fieldsConfig = listConfig["fields"] as? Map<String, Any?> ?: emptyMap()
        @Suppress("UNCHECKED_CAST")
        val paginationConfig = listConfig["pagination"] as? Map<String, Any?> ?: emptyMap()

        val doc = Jsoup.parse(html, effectiveBaseUrl)

        val nextSelector = (paginationConfig["next"] as? String)?.trim().orEmpty()
        val hasNext = nextSelector.isNotEmpty() && doc.selectFirst(nextSelector) != null

        val linksSelector = (paginationConfig["links"] as? String)?.trim().orEmpty()
        val totalPages = if (linksSelector.isNotEmpty()) {
            doc.select(linksSelector)
                .mapNotNull { it.text().trim().toIntOrNull() }
                .filter { it > 0 }
                .maxOrNull()
        } else {
            null
        }

        val cards = doc.select(containerSelector)
        if (cards.isEmpty()) {
            if (hasNext) {
                return SourceEngineReply.error(
                    requestId = requestId,
                    code = SourceEngineErrorCode.PARSE_FAILURE,
                    retryable = false,
                    diagnostics = "List container missing while pagination next exists",
                )
            }
            val containerRootPresent = isContainerRootPresent(doc, containerSelector)
            val emptyIndicatorPresent = doc.selectFirst(".manga-empty, .empty, .no-results") != null
            if (!containerRootPresent && !emptyIndicatorPresent) {
                return SourceEngineReply.error(
                    requestId = requestId,
                    code = SourceEngineErrorCode.PARSE_FAILURE,
                    retryable = false,
                    diagnostics = "Expected list container missing from document",
                )
            }
            val emptyPagination = buildPaginationMap(
                hasNext = false,
                nextToken = null,
                currentPage = currentPage,
                totalPages = totalPages,
            )
            return SourceEngineReply.ok(
                requestId = requestId,
                data = mapOf(
                    "items" to emptyList<Map<String, Any?>>(),
                    "pagination" to emptyPagination,
                ),
            )
        }

        val normalizedBase = effectiveBaseUrl.trimEnd('/')
        val items = ArrayList<Map<String, Any?>>(cards.size)
        var skippedCount = 0

        for (card in cards) {
            val id = extractField(card, fieldsConfig["id"], normalizedBase, isImage = false, resolveRelativeHref = true)
            val title = extractField(card, fieldsConfig["title"], normalizedBase, isImage = false, resolveRelativeHref = false)
            if (id.isNullOrBlank() || title.isNullOrBlank()) {
                skippedCount++
                continue
            }
            val coverUrl = extractField(card, fieldsConfig["coverUrl"], normalizedBase, isImage = true, resolveRelativeHref = false)
            val classifications = ContentTaxonomyConfigMapper.extractFromHtml(card, fieldsConfig)
            val item = LinkedHashMap<String, Any?>(5).apply {
                put("id", id)
                put("title", title)
                if (!coverUrl.isNullOrBlank()) {
                    put("coverUrl", coverUrl)
                }
                put("sourceId", sourceId)
                if (classifications.isNotEmpty()) {
                    put("classifications", classifications.map { it.toWireMap() })
                }
            }
            items.add(item)
        }

        if (items.isEmpty()) {
            return SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "All matched cards missing required fields",
            )
        }

        val nextToken = if (hasNext) {
            SourceContinuation.encode(
                sourceId = sourceId,
                configRevision = configRevision,
                operation = operation,
                page = currentPage + 1,
                queryFingerprint = queryFingerprint,
            )
        } else {
            null
        }

        val data = LinkedHashMap<String, Any?>(2).apply {
            put("items", items)
            put(
                "pagination",
                buildPaginationMap(
                    hasNext = hasNext,
                    nextToken = nextToken,
                    currentPage = currentPage,
                    totalPages = totalPages,
                ),
            )
        }

        return if (skippedCount > 0) {
            SourceEngineReply.partial(
                requestId = requestId,
                data = data,
                error = SourceEngineError(
                    code = SourceEngineErrorCode.PARSE_FAILURE,
                    retryable = false,
                    diagnostics = "Skipped $skippedCount malformed cards",
                ),
            )
        } else {
            SourceEngineReply.ok(requestId = requestId, data = data)
        }
    }

    @Suppress("UNCHECKED_CAST")
    fun resolveHomePattern(config: Map<String, Any?>): Map<String, Any?>? =
        resolvePattern(config, "home")

    @Suppress("UNCHECKED_CAST")
    fun resolvePattern(config: Map<String, Any?>, patternKey: String): Map<String, Any?>? {
        val scraper = config["scraper"] as? Map<String, Any?> ?: return null
        val urlPatterns = scraper["urlPatterns"] as? Map<String, Any?> ?: return null
        val raw = urlPatterns[patternKey] as? Map<String, Any?> ?: return null
        val visited = HashSet<String>()
        visited.add(patternKey)

        var resolvedList = raw["list"] as? Map<String, Any?>
        var resolvedTagTransform = raw["tagTransform"] as? String
        var inheritsKey = raw["inherits"] as? String
        while (inheritsKey != null && visited.add(inheritsKey)) {
            val parent = urlPatterns[inheritsKey] as? Map<String, Any?> ?: break
            if (resolvedList == null) {
                resolvedList = parent["list"] as? Map<String, Any?>
            }
            if (resolvedTagTransform == null) {
                resolvedTagTransform = parent["tagTransform"] as? String
            }
            inheritsKey = parent["inherits"] as? String
        }
        if (resolvedTagTransform == null && patternKey.endsWith("Page")) {
            val baseKey = patternKey.removeSuffix("Page")
            val basePattern = urlPatterns[baseKey] as? Map<String, Any?>
            resolvedTagTransform = basePattern?.get("tagTransform") as? String
        }

        val merged = LinkedHashMap<String, Any?>(raw)
        if (resolvedList != null) {
            merged["list"] = resolvedList
        }
        if (resolvedTagTransform != null) {
            merged["tagTransform"] = resolvedTagTransform
        }
        return merged
    }

    private fun isContainerRootPresent(doc: org.jsoup.nodes.Document, containerSelector: String): Boolean {
        val parts = containerSelector.trim().split(WHITESPACE_REGEX)
        if (parts.size < 2) return false
        val rootSelector = parts.dropLast(1).joinToString(" ").trimEnd('>', '+', '~', ' ')
        if (rootSelector.isBlank()) return false
        return runCatching { doc.selectFirst(rootSelector) != null }.getOrDefault(false)
    }

    private fun buildPaginationMap(
        hasNext: Boolean,
        nextToken: String?,
        currentPage: Int,
        totalPages: Int?,
    ): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>(4)
        map["hasNext"] = hasNext
        if (nextToken != null) {
            map["nextToken"] = nextToken
        }
        map["currentPage"] = currentPage
        if (totalPages != null) {
            map["totalPages"] = totalPages
        }
        return map
    }

    private fun extractField(
        card: Element,
        rawFieldDef: Any?,
        baseUrl: String,
        isImage: Boolean,
        resolveRelativeHref: Boolean,
    ): String? {
        @Suppress("UNCHECKED_CAST")
        val def = when (rawFieldDef) {
            is Map<*, *> -> rawFieldDef as Map<String, Any?>
            is String -> mapOf("selector" to rawFieldDef)
            else -> return null
        }
        val selector = (def["selector"] as? String)?.trim().orEmpty()
        if (selector.isEmpty()) return null
        val target = card.selectFirst(selector) ?: return null

        val rawAttr = def["attribute"]
        val attrChain: List<String> = when (rawAttr) {
            is List<*> -> rawAttr.mapNotNull { it?.toString()?.trim()?.takeIf(String::isNotEmpty) }
            is String -> rawAttr.trim().takeIf { it.isNotEmpty() }?.let { listOf(it) } ?: emptyList()
            else -> emptyList()
        }

        var value: String? = if (attrChain.isNotEmpty()) {
            resolveAttributeChain(target, attrChain, isImage)
        } else {
            target.text()
        }

        if (value == null) return null

        val regex = def["regex"] as? String
        if (!regex.isNullOrEmpty()) {
            value = applyRegex(value, regex) ?: return null
        }

        val transform = def["transform"] as? String
        value = when (transform) {
            "cleanText" -> value.trim().replace(WHITESPACE_REGEX, " ")
            else -> value.trim()
        }

        val prefix = def["prefix"] as? String ?: ""
        val suffix = def["suffix"] as? String ?: ""
        if (prefix.isNotEmpty() || suffix.isNotEmpty()) {
            value = "$prefix$value$suffix"
        }

        if (isImage && value.isNotEmpty()) {
            value = sanitizeImageUrl(value, baseUrl)
        } else if (resolveRelativeHref && value.isNotEmpty()) {
            value = resolveUrl(value, baseUrl)
        }

        return value.takeIf { it.isNotBlank() }
    }

    private fun resolveAttributeChain(
        element: Element,
        chain: List<String>,
        isImage: Boolean,
    ): String? {
        val treatAsImg = isImage || element.tagName().equals("img", ignoreCase = true)
        var firstValue = ""
        for (attr in chain) {
            val value = element.attr(attr).trim()
            if (attr == chain.first()) firstValue = value
            if (value.isEmpty()) continue
            if (treatAsImg && (value.startsWith("data:", ignoreCase = true) || isPlaceholderSrc(value))) {
                continue
            }
            return value
        }
        if (!treatAsImg) {
            return firstValue.ifEmpty { null }
        }
        for (fallbackAttr in IMAGE_FALLBACK_ATTRIBUTES) {
            if (fallbackAttr in chain) continue
            val fallbackValue = element.attr(fallbackAttr).trim()
            if (fallbackValue.isEmpty() ||
                fallbackValue.startsWith("data:", ignoreCase = true) ||
                isPlaceholderSrc(fallbackValue)
            ) {
                continue
            }
            return fallbackValue
        }
        return firstValue.ifEmpty { null }
    }

    private fun isPlaceholderSrc(value: String): Boolean {
        if (PLACEHOLDER_SRC_REGEX.containsMatchIn(value)) return true
        if (!value.contains('/')) {
            return PLACEHOLDER_SRC_REGEX.containsMatchIn("/$value")
        }
        return false
    }

    private fun applyRegex(input: String, pattern: String): String? {
        return try {
            val match = Regex(pattern).find(input) ?: return null
            if (match.groupValues.size > 1) match.groupValues[1] else match.value
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveUrl(value: String, baseUrl: String): String {
        val cleaned = value.trim()
        if (cleaned.startsWith("//")) return "https:$cleaned"
        if (cleaned.startsWith("/") && !baseUrl.startsWith("/")) {
            return "$baseUrl$cleaned"
        }
        if (cleaned.isNotEmpty() && !SCHEME_REGEX.containsMatchIn(cleaned) && !baseUrl.startsWith("/")) {
            return "$baseUrl/$cleaned"
        }
        return cleaned
    }

    internal fun sanitizeImageUrl(value: String, baseUrl: String): String {
        var cleaned = value.trim()
        if (cleaned.length >= 2 &&
            ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
                (cleaned.startsWith('\'') && cleaned.endsWith('\'')))
        ) {
            cleaned = cleaned.substring(1, cleaned.length - 1)
        }
        cleaned = cleaned
            .replace("\\/", "/")
            .replace("\\n", "")
            .replace("\\r", "")
            .replace("\n", "")
            .replace("\r", "")
            .trim()

        cleaned = BROKEN_IMAGE_HOST_REGEX.replace(cleaned) { m ->
            "//${m.groupValues[1]}.${m.groupValues[2]}"
        }

        cleaned = resolveUrl(cleaned, baseUrl)

        if (cleaned.startsWith("http://") && baseUrl.startsWith("https://")) {
            val baseHost = runCatching { URI(baseUrl).host }.getOrNull().orEmpty()
            val imgHost = runCatching { URI(cleaned).host }.getOrNull().orEmpty()
            if (baseHost.isNotEmpty() && baseHost == imgHost) {
                cleaned = "https://${cleaned.removePrefix("http://")}"
            }
        }
        return cleaned
    }
}
