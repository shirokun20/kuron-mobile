package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import kotlin.math.ceil
import org.json.JSONArray
import org.json.JSONObject

/**
 * Config-driven REST extractor for JSON API sources (representative: MangaDex)
 * covering `home`, `search`, `tagFeed`, and `detail` with offset pagination,
 * canonical taxonomy (`sourceKey` + typed creator metadata), and typed errors.
 */
object RestSourceExtractor {

    private val WHITESPACE_REGEX = Regex("""\s+""")

    fun hasApiBlock(config: Map<String, Any?>): Boolean =
        config["api"] is Map<*, *>

    fun executeList(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseHeaders: Map<String, String>,
        page: Int,
        queryFingerprint: String,
        query: String = "",
        tagValue: String = "",
        tagType: String = "",
    ): SourceEngineReply {
        val api = snapshot.config["api"] as? Map<*, *>
            ?: return unsupported(request)
        val endpoints = api["endpoints"] as? Map<*, *>
            ?: return unsupported(request)
        val listCfg = api["list"] as? Map<*, *>
            ?: return unsupported(request)
        val baseUrl = (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        if (baseUrl.isEmpty()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "Missing baseUrl in source config",
            )
        }

        val templateKey = when (request.operation) {
            "search" -> "search"
            "tagFeed" -> resolveTagEndpointKey(endpoints, tagType)
            else -> "allGalleries"
        }
        val rawTemplate = (endpoints[templateKey] as? String)?.trim()
            ?: (endpoints["search"] as? String)?.trim()
            ?: (endpoints["allGalleries"] as? String)?.trim()
            ?: return unsupported(request)

        val paginationCfg = listCfg["pagination"] as? Map<*, *>
        val pageSize = (paginationCfg?.get("pageSize") as? Number)?.toInt()?.coerceAtLeast(1)
            ?: extractIntQueryParam(rawTemplate, "limit")?.coerceAtLeast(1)
            ?: 30
        val offset = ((page - 1).coerceAtLeast(0)) * pageSize

        var resolvedUrl = rawTemplate
            .replace("{offset}", offset.toString())
            .replace("{limit}", pageSize.toString())
            .replace("{page}", page.toString())
            .replace("{query}", URLEncoder.encode(query, StandardCharsets.UTF_8.name()))
            .replace("{tag}", URLEncoder.encode(tagValue, StandardCharsets.UTF_8.name()))
            .replace("{id}", URLEncoder.encode(tagValue, StandardCharsets.UTF_8.name()))

        if (request.operation == "tagFeed" &&
            templateKey == "allGalleries" &&
            tagValue.isNotEmpty()
        ) {
            val sep = if (resolvedUrl.contains("?")) "&" else "?"
            val encodedTag = URLEncoder.encode(tagValue, StandardCharsets.UTF_8.name())
            val param = when (tagType.lowercase()) {
                "author" -> "authors[]=$encodedTag"
                "artist" -> "artists[]=$encodedTag"
                else -> "includedTags[]=$encodedTag"
            }
            resolvedUrl = "$resolvedUrl$sep$param"
        }

        resolvedUrl = appendQueryRules(resolvedUrl, api, request.operation)
        val requestUrl = qualifyUrl(resolvedUrl, baseUrl)

        if (cancellationSignal.isCancelled) {
            return cancelled(request.requestId)
        }

        val response = try {
            transport.get(SourceHttpRequest(requestUrl, baseHeaders), cancellationSignal)
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val root = runCatching { JSONObject(response.body) }.getOrNull()
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Invalid JSON in REST list response",
            )

        val dataArray = root.optJSONArray("data")
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Missing data array in REST list response",
            )

        @Suppress("UNCHECKED_CAST")
        val fieldsCfg = listCfg["fields"] as? Map<String, Any?> ?: emptyMap()
        val coverCfg = fieldsCfg["coverUrl"] as? Map<*, *>
        val items = ArrayList<Map<String, Any?>>(dataArray.length())

        for (i in 0 until dataArray.length()) {
            val entry = dataArray.optJSONObject(i) ?: continue
            val id = entry.optString("id", "").trim()
            if (id.isEmpty()) continue
            val attrs = entry.optJSONObject("attributes") ?: JSONObject()
            val title = extractLocalizedText(attrs.opt("title"), attrs.optJSONArray("altTitles"))
                ?: continue
            val coverUrl = buildCoverUrl(entry, coverCfg)
            val classifications = ContentTaxonomyConfigMapper.extractFromRestDetail(
                JSONObject().put("data", entry),
            )

            val item = LinkedHashMap<String, Any?>(5).apply {
                put("id", id)
                put("sourceId", request.sourceId)
                put("title", title)
                if (coverUrl != null) put("coverUrl", coverUrl)
                put("classifications", classifications.map { it.toWireMap() })
            }
            items.add(item)
        }

        val total = if (root.has("total") && !root.isNull("total")) root.optInt("total", -1) else -1
        val respLimit = if (root.has("limit") && !root.isNull("limit")) {
            root.optInt("limit", pageSize).coerceAtLeast(1)
        } else {
            pageSize
        }
        val respOffset = if (root.has("offset") && !root.isNull("offset")) {
            root.optInt("offset", offset).coerceAtLeast(0)
        } else {
            offset
        }
        val hasNext = if (total >= 0) {
            (respOffset + items.size) < total && items.isNotEmpty()
        } else {
            items.size >= respLimit
        }
        val totalPages = if (total >= 0) {
            ceil(total.toDouble() / respLimit.toDouble()).toInt().coerceAtLeast(1)
        } else {
            null
        }
        val nextToken = if (hasNext) {
            SourceContinuation.encode(
                sourceId = request.sourceId,
                configRevision = snapshot.configRevision,
                operation = request.operation,
                page = page + 1,
                queryFingerprint = queryFingerprint,
            )
        } else {
            null
        }

        val paginationMap = LinkedHashMap<String, Any?>(5).apply {
            put("hasNext", hasNext)
            if (nextToken != null) put("nextToken", nextToken)
            put("currentPage", page)
            if (totalPages != null) put("totalPages", totalPages)
            if (total >= 0) put("totalItems", total)
        }

        return SourceEngineReply.ok(
            requestId = request.requestId,
            data = mapOf(
                "items" to items,
                "pagination" to paginationMap,
            ),
        )
    }

    fun executeDetail(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseHeaders: Map<String, String>,
        contentId: String,
    ): SourceEngineReply {
        val api = snapshot.config["api"] as? Map<*, *>
            ?: return unsupported(request)
        val endpoints = api["endpoints"] as? Map<*, *>
            ?: return unsupported(request)
        val detailTemplate = (endpoints["detail"] as? String)?.trim().orEmpty()
        val baseUrl = (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        if (detailTemplate.isEmpty() || baseUrl.isEmpty()) {
            return unsupported(request)
        }

        val encodedId = URLEncoder.encode(contentId, StandardCharsets.UTF_8.name())
        val resolvedPath = detailTemplate.replace("{id}", encodedId)
        val requestUrl = qualifyUrl(resolvedPath, baseUrl)

        if (cancellationSignal.isCancelled) {
            return cancelled(request.requestId)
        }

        val response = try {
            transport.get(SourceHttpRequest(requestUrl, baseHeaders), cancellationSignal)
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val root = runCatching { JSONObject(response.body) }.getOrNull()
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Invalid JSON in REST detail response",
            )

        val dataObj = root.optJSONObject("data")
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Missing data object in REST detail response",
            )

        val id = dataObj.optString("id", "").trim().ifEmpty { contentId }
        val attrs = dataObj.optJSONObject("attributes") ?: JSONObject()
        val title = extractLocalizedText(attrs.opt("title"), attrs.optJSONArray("altTitles"))
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "REST detail missing title",
            )

        val detailCfg = api["detail"] as? Map<*, *>
        val detailFields = detailCfg?.get("fields") as? Map<*, *>
        val coverCfg = detailFields?.get("coverUrl") as? Map<*, *>
        val coverUrl = buildCoverUrl(dataObj, coverCfg)
        val description = extractLocalizedText(attrs.opt("description"), null)
        val status = attrs.optString("status", "").trim().takeIf { it.isNotEmpty() }
        val classifications = ContentTaxonomyConfigMapper.extractFromRestDetail(root)

        val payload = LinkedHashMap<String, Any?>(7).apply {
            put("id", id)
            put("sourceId", request.sourceId)
            put("title", title)
            if (coverUrl != null) put("coverUrl", coverUrl)
            if (description != null) put("description", description)
            if (status != null) put("status", status)
            put("classifications", classifications.map { it.toWireMap() })
        }

        return SourceEngineReply.ok(requestId = request.requestId, data = payload)
    }

    fun executeChapters(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseHeaders: Map<String, String>,
        contentId: String,
        page: Int,
        queryFingerprint: String,
        requestedLanguage: String? = null,
        requestedScanGroup: String? = null,
    ): SourceEngineReply {
        val api = snapshot.config["api"] as? Map<*, *>
            ?: return unsupported(request)
        val detailCfg = api["detail"] as? Map<*, *>
        val chaptersCfg = (detailCfg?.get("chapters") as? Map<*, *>)
            ?: (api["chapters"] as? Map<*, *>)
            ?: return unsupported(request)
        val baseUrl = (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        val rawEndpoint = (chaptersCfg["endpoint"] as? String)?.trim().orEmpty()
        if (baseUrl.isEmpty() || rawEndpoint.isEmpty()) {
            return unsupported(request)
        }

        val explicitLimit = (request.params["limit"] as? Number)?.toInt()?.coerceAtLeast(1)
        val pageSize = explicitLimit
            ?: (chaptersCfg["limit"] as? Number)?.toInt()?.coerceAtLeast(1)
            ?: extractIntQueryParam(rawEndpoint, "limit")?.coerceAtLeast(1)
            ?: 100
        val explicitOffset = (request.params["offset"] as? Number)?.toInt()?.coerceAtLeast(0)
        val offset = explicitOffset ?: (((page - 1).coerceAtLeast(0)) * pageSize)

        val encodedId = URLEncoder.encode(contentId, StandardCharsets.UTF_8.name())
        val explicitLang = requestedLanguage?.trim()?.lowercase().orEmpty()

        var resolvedUrl = rawEndpoint.replace("{id}", encodedId)
        if (explicitLang.isEmpty()) {
            resolvedUrl = replaceMultiValueParam(resolvedUrl, "translatedLanguage[]", emptyList())
        } else {
            resolvedUrl = resolvedUrl.replace(
                "{language}",
                URLEncoder.encode(explicitLang, StandardCharsets.UTF_8.name()),
            )
        }

        resolvedUrl = upsertQueryParam(resolvedUrl, "offset", offset.toString())
        resolvedUrl = upsertQueryParam(resolvedUrl, "limit", pageSize.toString())

        if (!requestedLanguage.isNullOrBlank() && !rawEndpoint.contains("{language}")) {
            resolvedUrl = replaceMultiValueParam(
                resolvedUrl,
                paramName = "translatedLanguage[]",
                values = listOf(requestedLanguage.trim()),
            )
        }

        resolvedUrl = appendQueryRules(resolvedUrl, api, "chapters")
        val requestUrl = qualifyUrl(resolvedUrl, baseUrl)

        if (cancellationSignal.isCancelled) {
            return cancelled(request.requestId)
        }

        val response = try {
            transport.get(SourceHttpRequest(requestUrl, baseHeaders), cancellationSignal)
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val root = runCatching { JSONObject(response.body) }.getOrNull()
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Invalid JSON in REST chapters response",
            )

        val dataArray = root.optJSONArray("data")
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Missing data array in REST chapters response",
            )

        val effectiveScanGroup = requestedScanGroup
            ?.trim()
            ?.takeIf {
                it.isNotEmpty() &&
                    !it.equals("Chapter", ignoreCase = true) &&
                    !it.equals("Volume", ignoreCase = true)
            }
        val chapters = ArrayList<Map<String, Any?>>(dataArray.length())
        for (i in 0 until dataArray.length()) {
            val entry = dataArray.optJSONObject(i) ?: continue
            val id = entry.optString("id", "").trim()
            if (id.isEmpty()) continue
            val attrs = entry.optJSONObject("attributes") ?: JSONObject()

            val translatedLang = attrs.optString("translatedLanguage", "").trim()
                .takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }
            val scanGroup = extractScanlationGroup(entry)
            val volume = attrs.optString("volume", "").trim()
                .takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }
            val chapterNum = attrs.optString("chapter", "").trim()
                .takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }
            val rawTitle = attrs.optString("title", "").trim()
                .takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }
            val displayTitle = when {
                rawTitle != null && chapterNum != null -> "Ch. $chapterNum - $rawTitle"
                rawTitle != null -> rawTitle
                chapterNum != null -> "Ch. $chapterNum"
                else -> "Oneshot"
            }
            val date = attrs.optString("readableAt", "").trim()
                .ifEmpty { attrs.optString("publishAt", "").trim() }
                .ifEmpty { attrs.optString("createdAt", "").trim() }
                .takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }
            val externalUrl = attrs.optString("externalUrl", "").trim()
                .takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }
            val pagesCount = if (attrs.has("pages") && !attrs.isNull("pages")) {
                attrs.optInt("pages", -1).takeIf { it >= 0 }
            } else {
                null
            }
            val isUnavailable = attrs.optBoolean("isUnavailable", false)

            if (explicitLang.isNotEmpty() &&
                translatedLang != null &&
                !translatedLang.equals(explicitLang, ignoreCase = true)
            ) {
                continue
            }
            if (effectiveScanGroup != null &&
                (scanGroup == null || !scanGroup.equals(effectiveScanGroup, ignoreCase = true))
            ) {
                continue
            }

            val chapterMap = LinkedHashMap<String, Any?>(10).apply {
                put("id", id)
                put("title", displayTitle)
                put("url", externalUrl ?: id)
                if (chapterNum != null) put("chapterNum", chapterNum)
                if (date != null) put("date", date)
                if (translatedLang != null) put("language", translatedLang)
                if (scanGroup != null) put("scanGroup", scanGroup)
                if (volume != null) put("volume", volume)
                if (externalUrl != null) {
                    put("externalUrl", externalUrl)
                    put("isExternal", true)
                }
                if (pagesCount != null) put("pages", pagesCount)
                if (isUnavailable) put("isUnavailable", true)
            }
            chapters.add(chapterMap)
        }

        val total = if (root.has("total") && !root.isNull("total")) root.optInt("total", -1) else -1
        val respLimit = if (root.has("limit") && !root.isNull("limit")) {
            root.optInt("limit", pageSize).coerceAtLeast(1)
        } else {
            pageSize
        }
        val respOffset = if (root.has("offset") && !root.isNull("offset")) {
            root.optInt("offset", offset).coerceAtLeast(0)
        } else {
            offset
        }
        val hasNext = if (total >= 0) {
            (respOffset + dataArray.length()) < total && dataArray.length() > 0
        } else {
            dataArray.length() >= respLimit
        }
        val totalPages = if (total >= 0) {
            ceil(total.toDouble() / respLimit.toDouble()).toInt().coerceAtLeast(1)
        } else {
            null
        }
        val nextToken = if (hasNext) {
            SourceContinuation.encode(
                sourceId = request.sourceId,
                configRevision = snapshot.configRevision,
                operation = "chapters",
                page = page + 1,
                queryFingerprint = queryFingerprint,
            )
        } else {
            null
        }

        val paginationMap = LinkedHashMap<String, Any?>(5).apply {
            put("hasNext", hasNext)
            if (nextToken != null) put("nextToken", nextToken)
            put("currentPage", page)
            if (totalPages != null) put("totalPages", totalPages)
            if (total >= 0) put("totalItems", total)
        }

        return SourceEngineReply.ok(
            requestId = request.requestId,
            data = mapOf(
                "chapters" to chapters,
                "pagination" to paginationMap,
            ),
        )
    }

    fun executeReader(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseHeaders: Map<String, String>,
        chapterId: String,
    ): SourceEngineReply {
        val api = snapshot.config["api"] as? Map<*, *>
            ?: return unsupported(request)
        val imagesCfg = api["images"] as? Map<*, *>
            ?: return unsupported(request)
        val mode = (imagesCfg["mode"] as? String)?.trim().orEmpty()
        if (mode != "atHome") {
            return unsupported(request)
        }
        val endpoint = (imagesCfg["atHomeEndpoint"] as? String)?.trim().orEmpty()
        val baseUrl = (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        if (endpoint.isEmpty() || baseUrl.isEmpty()) {
            return unsupported(request)
        }

        if (chapterId.startsWith("http://") || chapterId.startsWith("https://")) {
            return SourceEngineReply.ok(
                requestId = request.requestId,
                data = mapOf(
                    "chapterId" to chapterId,
                    "isExternal" to true,
                    "externalUrl" to chapterId,
                    "globalHeaders" to baseHeaders,
                    "pages" to emptyList<Map<String, Any?>>(),
                ),
            )
        }

        val fullPath = if (endpoint.startsWith("/")) endpoint else "/$endpoint"
        val encodedChapterId = URLEncoder.encode(chapterId, StandardCharsets.UTF_8.name())
        val requestUrl = qualifyUrl(fullPath.replace("{chapterId}", encodedChapterId), baseUrl)

        if (cancellationSignal.isCancelled) {
            return cancelled(request.requestId)
        }

        val response = try {
            transport.get(SourceHttpRequest(requestUrl, baseHeaders), cancellationSignal)
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val root = runCatching { JSONObject(response.body) }.getOrNull()
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Invalid JSON in atHome reader response",
            )

        val atHomeBaseUrl = root.optString("baseUrl", "").trim().trimEnd('/')
        val chapterObj = root.optJSONObject("chapter")
        val hash = chapterObj?.optString("hash", "")?.trim().orEmpty()
        val dataFiles = jsonStringList(chapterObj?.optJSONArray("data"))
        val dataSaverFiles = jsonStringList(chapterObj?.optJSONArray("dataSaver"))
        val useDataSaver = dataFiles.isEmpty() && dataSaverFiles.isNotEmpty()
        val fileNames = if (useDataSaver) dataSaverFiles else dataFiles

        if (atHomeBaseUrl.isEmpty() || hash.isEmpty() || fileNames.isEmpty()) {
            return SourceEngineReply.ok(
                requestId = request.requestId,
                data = mapOf(
                    "chapterId" to chapterId,
                    "emptyPayload" to true,
                    "referer" to baseUrl,
                    "globalHeaders" to baseHeaders,
                    "pages" to emptyList<Map<String, Any?>>(),
                ),
            )
        }

        val segment = if (useDataSaver) "data-saver" else "data"
        val pages = ArrayList<Map<String, Any?>>(fileNames.size)
        for ((index, fn) in fileNames.withIndex()) {
            val cleanFn = fn.trimStart('/')
            pages.add(
                linkedMapOf<String, Any?>(
                    "pageNumber" to (index + 1),
                    "url" to "$atHomeBaseUrl/$segment/$hash/$cleanFn",
                    "kind" to "directImage",
                ),
            )
        }

        return SourceEngineReply.ok(
            requestId = request.requestId,
            data = mapOf(
                "chapterId" to chapterId,
                "referer" to baseUrl,
                "globalHeaders" to baseHeaders,
                "pages" to pages,
            ),
        )
    }

    private fun jsonStringList(array: JSONArray?): List<String> {
        if (array == null) return emptyList()
        val out = ArrayList<String>(array.length())
        for (i in 0 until array.length()) {
            val v = array.optString(i, "").trim()
            if (v.isNotEmpty()) out.add(v)
        }
        return out
    }

    private fun extractScanlationGroup(entry: JSONObject): String? {
        val rels = entry.optJSONArray("relationships") ?: return null
        val groups = ArrayList<String>(1)
        for (i in 0 until rels.length()) {
            val rel = rels.optJSONObject(i) ?: continue
            if (rel.optString("type", "") == "scanlation_group") {
                val name = rel.optJSONObject("attributes")?.optString("name", "")?.trim()
                if (!name.isNullOrEmpty()) {
                    groups.add(name)
                }
            }
        }
        return if (groups.isEmpty()) null else groups.joinToString(", ")
    }

    private fun extractIntQueryParam(url: String, key: String): Int? {
        val qIdx = url.indexOf('?')
        if (qIdx < 0) return null
        val query = url.substring(qIdx + 1)
        for (part in query.split('&')) {
            val eq = part.indexOf('=')
            if (eq <= 0) continue
            if (part.substring(0, eq) == key) {
                return part.substring(eq + 1).toIntOrNull()
            }
        }
        return null
    }

    private fun upsertQueryParam(url: String, key: String, value: String): String {
        val encodedVal = URLEncoder.encode(value, StandardCharsets.UTF_8.name())
        val qIdx = url.indexOf('?')
        if (qIdx < 0) return "$url?$key=$encodedVal"
        val base = url.substring(0, qIdx)
        val parts = url.substring(qIdx + 1).split('&').filter { it.isNotEmpty() }.toMutableList()
        var replaced = false
        for (i in parts.indices) {
            val eq = parts[i].indexOf('=')
            val k = if (eq >= 0) parts[i].substring(0, eq) else parts[i]
            if (k == key) {
                parts[i] = "$key=$encodedVal"
                replaced = true
            }
        }
        if (!replaced) parts.add("$key=$encodedVal")
        return "$base?${parts.joinToString("&")}"
    }

    private fun replaceMultiValueParam(
        url: String,
        paramName: String,
        values: List<String>,
    ): String {
        val qIdx = url.indexOf('?')
        val base = if (qIdx >= 0) url.substring(0, qIdx) else url
        val encodedName = URLEncoder.encode(paramName, StandardCharsets.UTF_8.name())
        val existing = if (qIdx >= 0) {
            url.substring(qIdx + 1).split('&').filter { part ->
                if (part.isEmpty()) return@filter false
                val eq = part.indexOf('=')
                val k = if (eq >= 0) part.substring(0, eq) else part
                k != paramName && k != encodedName
            }
        } else {
            emptyList()
        }
        val additions = values.map { v ->
            "$paramName=${URLEncoder.encode(v, StandardCharsets.UTF_8.name())}"
        }
        val all = existing + additions
        return if (all.isEmpty()) base else "$base?${all.joinToString("&")}"
    }

    private fun resolveTagEndpointKey(endpoints: Map<*, *>, tagType: String): String {
        val normalized = tagType.trim().lowercase()
        val candidates = when (normalized) {
            "author" -> listOf("author", "tag", "allGalleries")
            "artist" -> listOf("artist", "tag", "allGalleries")
            "genre" -> listOf("genre", "tag", "allGalleries")
            else -> listOf("tag", "genre", "allGalleries")
        }
        return candidates.firstOrNull { endpoints.containsKey(it) } ?: "allGalleries"
    }

    private fun appendQueryRules(
        url: String,
        api: Map<*, *>,
        operation: String,
    ): String {
        val queryRules = api["queryRules"] as? Map<*, *> ?: return url
        val ruleKey = when (operation) {
            "home" -> "allGalleries"
            else -> operation
        }
        val opRules = queryRules[ruleKey] as? Map<*, *> ?: return url
        var out = url

        val enforceMulti = opRules["enforceMultiValueParams"] as? Map<*, *>
        if (enforceMulti != null) {
            for ((k, v) in enforceMulti) {
                val key = k?.toString()?.trim().orEmpty()
                val values = (v as? Iterable<*>)?.mapNotNull { it?.toString()?.trim()?.takeIf(String::isNotEmpty) }.orEmpty()
                if (key.isEmpty() || values.isEmpty()) continue
                out = replaceMultiValueParam(out, paramName = key, values = values)
            }
        }

        val ensureParams = opRules["ensureParams"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        for ((k, v) in ensureParams) {
            val key = k?.toString()?.trim().orEmpty()
            val valStr = v?.toString()?.trim().orEmpty()
            if (key.isEmpty() || valStr.isEmpty()) continue
            if (!out.contains("$key=")) {
                val sep = if (out.contains("?")) "&" else "?"
                out = "$out$sep${URLEncoder.encode(key, StandardCharsets.UTF_8.name())}=${URLEncoder.encode(valStr, StandardCharsets.UTF_8.name())}"
            }
        }

        val ensureMultiIfMissing = opRules["ensureMultiValueParamsIfMissing"] as? Map<*, *>
        if (ensureMultiIfMissing != null) {
            for ((k, v) in ensureMultiIfMissing) {
                val key = k?.toString()?.trim().orEmpty()
                val values = (v as? Iterable<*>)?.mapNotNull { it?.toString()?.trim()?.takeIf(String::isNotEmpty) }.orEmpty()
                if (key.isEmpty() || values.isEmpty()) continue
                val encodedKey = URLEncoder.encode(key, StandardCharsets.UTF_8.name())
                if (!out.contains("$key=") && !out.contains("$encodedKey=")) {
                    out = replaceMultiValueParam(out, paramName = key, values = values)
                }
            }
        }
        return out
    }

    private fun buildCoverUrl(entry: JSONObject, coverCfg: Map<*, *>?): String? {
        val mangaId = entry.optString("id", "").trim()
        if (mangaId.isEmpty()) return null
        val rels = entry.optJSONArray("relationships") ?: return null
        var fileName: String? = null
        for (i in 0 until rels.length()) {
            val rel = rels.optJSONObject(i) ?: continue
            if (rel.optString("type", "") == "cover_art") {
                val fn = rel.optJSONObject("attributes")?.optString("fileName", "")?.trim()
                if (!fn.isNullOrEmpty()) {
                    fileName = fn
                    break
                }
            }
        }
        if (fileName == null) return null
        val template = (coverCfg?.get("template") as? String)?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: "https://mangadex.org/covers/{mangaId}/{fileName}.512.jpg"
        return template
            .replace("{mangaId}", mangaId)
            .replace("{fileName}", fileName)
    }

    private fun extractLocalizedText(primary: Any?, altTitles: JSONArray?): String? {
        val preferredOrder = listOf("en", "ko-ro", "ja-ro", "ja", "ko")
        if (primary is String) {
            val clean = primary.trim().replace(WHITESPACE_REGEX, " ")
            if (clean.isNotEmpty()) return clean
        }
        if (primary is JSONObject) {
            for (lang in preferredOrder) {
                val candidate = primary.optString(lang, "").trim().replace(WHITESPACE_REGEX, " ")
                if (candidate.isNotEmpty()) return candidate
            }
            for (key in primary.keys()) {
                val candidate = primary.optString(key, "").trim().replace(WHITESPACE_REGEX, " ")
                if (candidate.isNotEmpty()) return candidate
            }
        }
        if (altTitles != null) {
            for (lang in preferredOrder) {
                for (i in 0 until altTitles.length()) {
                    val alt = altTitles.optJSONObject(i) ?: continue
                    val candidate = alt.optString(lang, "").trim().replace(WHITESPACE_REGEX, " ")
                    if (candidate.isNotEmpty()) return candidate
                }
            }
        }
        return null
    }

    private fun qualifyUrl(path: String, baseUrl: String): String = when {
        path.startsWith("http://") || path.startsWith("https://") -> path
        path.startsWith("/") -> "$baseUrl$path"
        else -> "$baseUrl/$path"
    }

    private fun unsupported(request: SourceEngineRequest) = SourceEngineReply.error(
        requestId = request.requestId,
        code = SourceEngineErrorCode.UNSUPPORTED,
        retryable = false,
        diagnostics = "Operation '${request.operation}' is not enrolled on native engine",
    )

    private fun cancelled(requestId: String) = SourceEngineReply.error(
        requestId = requestId,
        code = SourceEngineErrorCode.CANCELLED,
        retryable = false,
        diagnostics = "Request cancelled",
    )
}
