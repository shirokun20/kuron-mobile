package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.URI
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import org.json.JSONArray
import org.json.JSONObject
import org.jsoup.Jsoup
import org.jsoup.nodes.Document

/**
 * Extracts normalized Reader pages, request context, and chapter navigation
 * (`prevChapterId` / `nextChapterId`) from `secondaryFetch` (`chaotic_payload`),
 * inline `chaoticPayload`, or static HTML selectors.
 */
object HtmlReaderExtractor {

    private const val DEFAULT_TOKEN_PATTERN = """payloadKey\D{0,8}([lmc]_[a-f0-9]+)"""
    private val CHAOTIC_STRING_REGEX = Regex("""self\.__next_f\.push\(\[1,"((?:[^"\\]|\\.)*)"\]\)""")
    private val NON_HEX_WHITESPACE = Regex("""\s+""")

    fun resolveChapterUrl(
        config: Map<String, Any?>,
        chapterId: String,
        baseUrl: String,
    ): String? {
        val scraper = config["scraper"] as? Map<*, *> ?: return null
        val urlPatterns = scraper["urlPatterns"] as? Map<*, *> ?: return null
        val rawPattern = urlPatterns["chapter"] ?: urlPatterns["reader"]
        val template = when (rawPattern) {
            is String -> rawPattern.trim()
            is Map<*, *> -> (rawPattern["url"] as? String)?.trim().orEmpty()
            else -> ""
        }
        if (template.isEmpty()) return null

        val cleanId = chapterId.trimStart('/')
        val resolved = if (chapterId.startsWith("http://") || chapterId.startsWith("https://")) {
            chapterId
        } else {
            template.replace("{id}", cleanId)
        }
        return when {
            resolved.startsWith("http://") || resolved.startsWith("https://") -> resolved
            resolved.startsWith("/") -> "$baseUrl$resolved"
            else -> "$baseUrl/$resolved"
        }
    }

    fun extract(
        requestId: String,
        chapterId: String,
        pageUrl: String,
        effectiveBaseUrl: String,
        pageBody: String,
        baseHeaders: Map<String, String>,
        readerConfig: Map<String, Any?>,
        transport: SourceHttpTransport,
        cancellationSignal: EngineCancellationSignal,
    ): SourceEngineReply {
        val doc = Jsoup.parse(pageBody, pageUrl)
        val (navPrev, navNext) = extractNav(doc, readerConfig["nav"] as? Map<*, *>, effectiveBaseUrl)

        val secondary = tryExtractSecondary(
            requestId = requestId,
            chapterId = chapterId,
            pageUrl = pageUrl,
            effectiveBaseUrl = effectiveBaseUrl,
            pageBody = pageBody,
            baseHeaders = baseHeaders,
            readerConfig = readerConfig,
            transport = transport,
            cancellationSignal = cancellationSignal,
            fallbackPrev = navPrev,
            fallbackNext = navNext,
        )
        if (secondary != null) return secondary

        if (cancellationSignal.isCancelled) {
            return SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                diagnostics = "Request cancelled",
            )
        }

        val rawUrls = ArrayList<String>()
        if (readerConfig["mode"] == "chaoticPayload") {
            val chaoticKey = (readerConfig["chaoticKey"] as? String)?.trim().orEmpty()
            val payloadJson = extractInlineChaoticJson(pageBody, chaoticKey)
            if (payloadJson != null) {
                val imagesPath = (readerConfig["imagesPath"] as? String)?.trim()?.ifEmpty { "images" } ?: "images"
                collectImageStrings(resolveJsonPath(payloadJson, imagesPath) as? JSONArray, rawUrls)
            }
        }

        if (rawUrls.isEmpty()) {
            collectDomImages(doc, readerConfig, rawUrls)
        }

        val pages = buildPageEntries(rawUrls, effectiveBaseUrl)
        if (pages.isEmpty()) {
            return SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "No reader images extracted for chapter '$chapterId'",
            )
        }

        return buildOkReply(
            requestId = requestId,
            chapterId = chapterId,
            referer = pageUrl,
            globalHeaders = baseHeaders,
            pages = pages,
            prevChapterId = navPrev,
            nextChapterId = navNext,
        )
    }

    private fun tryExtractSecondary(
        requestId: String,
        chapterId: String,
        pageUrl: String,
        effectiveBaseUrl: String,
        pageBody: String,
        baseHeaders: Map<String, String>,
        readerConfig: Map<String, Any?>,
        transport: SourceHttpTransport,
        cancellationSignal: EngineCancellationSignal,
        fallbackPrev: String?,
        fallbackNext: String?,
    ): SourceEngineReply? {
        @Suppress("UNCHECKED_CAST")
        val spec = readerConfig["secondaryFetch"] as? Map<String, Any?> ?: return null
        if (spec["enabled"] == false) return null

        val urlTemplate = ((spec["url"] as? String) ?: (spec["secondaryUrlTemplate"] as? String))
            ?.trim()
            .orEmpty()
        if (urlTemplate.isEmpty()) return null

        val tokenPattern = ((spec["tokenPattern"] as? String) ?: (spec["tokenRegex"] as? String))
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: DEFAULT_TOKEN_PATTERN

        val token = try {
            val match = Regex(tokenPattern).find(pageBody) ?: return null
            if (match.groupValues.size > 1) match.groupValues[1] else match.value
        } catch (_: Exception) {
            return null
        }

        if (cancellationSignal.isCancelled) {
            return SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                diagnostics = "Request cancelled",
            )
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
                return SourceEngineReply.error(
                    requestId = requestId,
                    code = SourceEngineErrorCode.CANCELLED,
                    retryable = false,
                    diagnostics = "Request cancelled",
                )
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
                    val decoded = if (decodeKey != null) {
                        SecondaryFetchHome.decodeObfuscated(raw.trim(), decodeKey)
                    } else {
                        raw.trim()
                    }
                    runCatching { JSONObject(decoded) }.getOrNull() ?: return null
                }
                else -> return null
            }
        }

        val imagesPath = (spec["imagesPath"] as? String)?.trim()?.ifEmpty { "images" } ?: "images"
        val imagesArray = resolveJsonPath(payloadObj, imagesPath) as? JSONArray ?: return null
        val rawUrls = ArrayList<String>(imagesArray.length())
        collectImageStrings(imagesArray, rawUrls)
        val pages = buildPageEntries(rawUrls, origin)
        if (pages.isEmpty()) return null

        val prevId = normalizeChapterHref(
            payloadObj.optString("prev_chapter", "")
                .ifEmpty { payloadObj.optString("prevChapterId", "") },
            origin,
        ) ?: fallbackPrev
        val nextId = normalizeChapterHref(
            payloadObj.optString("next_chapter", "")
                .ifEmpty { payloadObj.optString("nextChapterId", "") },
            origin,
        ) ?: fallbackNext

        return buildOkReply(
            requestId = requestId,
            chapterId = chapterId,
            referer = pageUrl,
            globalHeaders = baseHeaders,
            pages = pages,
            prevChapterId = prevId,
            nextChapterId = nextId,
        )
    }

    private fun collectImageStrings(array: JSONArray?, out: MutableList<String>) {
        if (array == null) return
        for (i in 0 until array.length()) {
            val value = array.opt(i)
            when (value) {
                is String -> out.add(value.trim())
                is JSONObject -> {
                    val url = value.optString("url", "").trim()
                        .ifEmpty { value.optString("src", "").trim() }
                    out.add(url)
                }
                else -> out.add("")
            }
        }
    }

    private fun collectDomImages(
        doc: Document,
        readerConfig: Map<String, Any?>,
        out: MutableList<String>,
    ) {
        val containerSelector = (readerConfig["container"] as? String)?.trim().orEmpty()
        val imagesCfg = readerConfig["images"] as? Map<*, *>
        val imgSelector = (imagesCfg?.get("selector") as? String)?.trim().orEmpty()
        val attr = (imagesCfg?.get("attribute") as? String)?.trim()?.ifEmpty { "src" } ?: "src"

        val scope = if (containerSelector.isNotEmpty()) {
            doc.select(containerSelector)
        } else {
            null
        }
        val elements = when {
            scope != null && scope.isNotEmpty() && imgSelector.isNotEmpty() -> scope.select(imgSelector)
            imgSelector.isNotEmpty() -> doc.select(imgSelector)
            scope != null && scope.isNotEmpty() -> scope.select("img")
            else -> doc.select("img")
        }

        for (el in elements) {
            val candidate = el.attr(attr).trim()
                .ifEmpty { el.attr("data-src").trim() }
                .ifEmpty { el.attr("src").trim() }
            if (candidate.isNotEmpty()) {
                out.add(candidate)
            }
        }
    }

    private fun buildPageEntries(
        rawUrls: List<String>,
        baseUrl: String,
    ): List<Map<String, Any?>> {
        val pages = ArrayList<Map<String, Any?>>(rawUrls.size)
        for ((index, raw) in rawUrls.withIndex()) {
            val sanitized = if (raw.isNotEmpty()) {
                HtmlHomeExtractor.sanitizeImageUrl(raw, baseUrl)
            } else {
                ""
            }
            val isReady = sanitized.isNotEmpty()
            pages.add(
                linkedMapOf<String, Any?>(
                    "pageNumber" to (index + 1),
                    "url" to if (isReady) sanitized else null,
                    "kind" to if (isReady) "directImage" else "unresolved",
                ),
            )
        }
        return pages
    }

    private fun extractNav(
        doc: Document,
        navCfg: Map<*, *>?,
        baseUrl: String,
    ): Pair<String?, String?> {
        if (navCfg == null) return null to null
        val prevSelector = (navCfg["prev"] as? String)?.trim().orEmpty()
        val nextSelector = (navCfg["next"] as? String)?.trim().orEmpty()
        val prev = if (prevSelector.isNotEmpty()) {
            normalizeChapterHref(doc.selectFirst(prevSelector)?.attr("href"), baseUrl)
        } else {
            null
        }
        val next = if (nextSelector.isNotEmpty()) {
            normalizeChapterHref(doc.selectFirst(nextSelector)?.attr("href"), baseUrl)
        } else {
            null
        }
        return prev to next
    }

    private fun normalizeChapterHref(rawHref: String?, baseUrl: String): String? {
        val href = rawHref?.trim().orEmpty()
        if (href.isEmpty() || href == "#" || href.startsWith("javascript:", ignoreCase = true)) {
            return null
        }
        val cleanBase = baseUrl.trimEnd('/')
        val path = when {
            href.startsWith(cleanBase) -> href.substring(cleanBase.length)
            href.startsWith("http://") || href.startsWith("https://") -> {
                runCatching { URI(href).path }.getOrNull().orEmpty()
            }
            else -> href
        }
        return path.trimStart('/').takeIf { it.isNotEmpty() }
    }

    private fun extractInlineChaoticJson(html: String, key: String): JSONObject? {
        for (match in CHAOTIC_STRING_REGEX.findAll(html)) {
            val rawChunk = match.groupValues.getOrNull(1) ?: continue
            val unescaped = rawChunk
                .replace("""\"""", "\"")
                .replace("""\\""", "\\")
            if (!unescaped.contains("chaotic_payload")) continue
            val payloadMarker = Regex(""""chaotic_payload"\s*:\s*"\$?([^"]+)"""")
                .find(unescaped)
                ?.groupValues
                ?.getOrNull(1)
                ?: continue
            val candidate = if (payloadMarker.length > 20) payloadMarker else null
            if (candidate != null) {
                val decoded = SecondaryFetchHome.decodeObfuscated(candidate, key)
                val parsed = runCatching { JSONObject(decoded) }.getOrNull()
                if (parsed != null) return parsed
            }
        }
        return null
    }

    private fun resolveJsonPath(root: JSONObject, path: String): Any? {
        var current: Any? = root
        for (segment in path.split('.')) {
            val key = segment.trim()
            if (key.isEmpty()) continue
            current = (current as? JSONObject)?.opt(key) ?: return null
        }
        return current
    }

    private fun buildOkReply(
        requestId: String,
        chapterId: String,
        referer: String,
        globalHeaders: Map<String, String>,
        pages: List<Map<String, Any?>>,
        prevChapterId: String?,
        nextChapterId: String?,
    ): SourceEngineReply {
        val data = LinkedHashMap<String, Any?>(6).apply {
            put("chapterId", chapterId)
            put("referer", referer)
            put("globalHeaders", globalHeaders)
            put("pages", pages)
            if (prevChapterId != null) put("prevChapterId", prevChapterId)
            if (nextChapterId != null) put("nextChapterId", nextChapterId)
        }
        return SourceEngineReply.ok(requestId = requestId, data = data)
    }
}
