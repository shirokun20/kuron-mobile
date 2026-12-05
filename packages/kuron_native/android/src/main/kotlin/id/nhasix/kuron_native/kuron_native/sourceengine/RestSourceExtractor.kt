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
        val baseUrl = (api["url"] as? String)?.trim()?.trimEnd('/')?.takeIf { it.isNotEmpty() }
            ?: (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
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
        val rawTemplate = extractEndpointTemplate(endpoints, templateKey)
            ?: extractEndpointTemplate(endpoints, "search")
            ?: extractEndpointTemplate(endpoints, "allGalleries")
            ?: return unsupported(request)

        val paginationCfg = listCfg["pagination"] as? Map<*, *>
        val pageSize = (paginationCfg?.get("pageSize") as? Number)?.toInt()?.coerceAtLeast(1)
            ?: extractIntQueryParam(rawTemplate, "limit")?.coerceAtLeast(1)
            ?: extractIntQueryParam(rawTemplate, "perPage")?.coerceAtLeast(1)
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

        val itemsPath = (listCfg["items"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val dataArray = if (itemsPath != null) {
            resolveJsonArray(root, itemsPath)
        } else {
            root.optJSONArray("data")
        }
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Missing data array in REST list response",
            )

        @Suppress("UNCHECKED_CAST")
        val fieldsCfg = listCfg["fields"] as? Map<String, Any?> ?: emptyMap()
        val idCfg = fieldsCfg["id"] as? Map<*, *>
        val titleCfg = fieldsCfg["title"] as? Map<*, *>
        val coverCfg = fieldsCfg["coverUrl"] as? Map<*, *>
        val items = ArrayList<Map<String, Any?>>(dataArray.length())

        for (i in 0 until dataArray.length()) {
            val entry = dataArray.optJSONObject(i) ?: continue
            val id = extractConfiguredScalar(entry, idCfg)
                ?: entry.optString("id", "").trim()
            if (id.isEmpty()) continue
            val title = extractConfiguredTitle(entry, titleCfg) ?: continue
            val coverUrl = extractConfiguredCoverUrl(entry, coverCfg, baseUrl)
            val classifications = if (entry.has("attributes") || entry.has("relationships")) {
                ContentTaxonomyConfigMapper.extractFromRestDetail(
                    JSONObject().put("data", entry),
                )
            } else {
                extractRestListClassifications(entry, fieldsCfg)
            }

            val item = LinkedHashMap<String, Any?>(5).apply {
                put("id", id)
                put("sourceId", request.sourceId)
                put("title", title)
                if (coverUrl != null) put("coverUrl", coverUrl)
                put("classifications", classifications.map { it.toWireMap() })
            }
            items.add(item)
        }

        val paginationResult = resolveListPagination(
            root = root,
            paginationCfg = paginationCfg,
            requestedPage = page,
            defaultPageSize = pageSize,
            defaultOffset = offset,
            itemCount = items.size,
        )
        val nextToken = if (paginationResult.hasNext) {
            SourceContinuation.encode(
                sourceId = request.sourceId,
                configRevision = snapshot.configRevision,
                operation = request.operation,
                page = paginationResult.currentPage + 1,
                queryFingerprint = queryFingerprint,
            )
        } else {
            null
        }

        val paginationMap = LinkedHashMap<String, Any?>(6).apply {
            put("hasNext", paginationResult.hasNext)
            if (nextToken != null) put("nextToken", nextToken)
            put("currentPage", paginationResult.currentPage)
            if (paginationResult.totalPages != null) put("totalPages", paginationResult.totalPages)
            if (paginationResult.totalItems != null && paginationResult.totalItems >= 0) {
                put("totalItems", paginationResult.totalItems)
            }
            if (paginationResult.perPage != null && paginationResult.perPage > 0) {
                put("perPage", paginationResult.perPage)
            }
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
        val detailTemplate = extractEndpointTemplate(endpoints, "detail").orEmpty()
        val baseUrl = (api["url"] as? String)?.trim()?.trimEnd('/')?.takeIf { it.isNotEmpty() }
            ?: (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        if (detailTemplate.isEmpty() || baseUrl.isEmpty()) {
            return unsupported(request)
        }

        val encodedId = encodePathToken(contentId)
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

        val detailCfg = api["detail"] as? Map<*, *>
        @Suppress("UNCHECKED_CAST")
        val detailFields = detailCfg?.get("fields") as? Map<String, Any?> ?: emptyMap()
        val dataObj = root.optJSONObject("data")
        val isMangaDexShape = dataObj != null &&
            (dataObj.has("attributes") || dataObj.has("relationships")) &&
            (detailFields["title"] as? Map<*, *>)?.get("selector") == null

        if (isMangaDexShape && dataObj != null) {
            val id = dataObj.optString("id", "").trim().ifEmpty { contentId }
            val attrs = dataObj.optJSONObject("attributes") ?: JSONObject()
            val title = extractLocalizedText(attrs.opt("title"), attrs.optJSONArray("altTitles"))
                ?: return SourceEngineReply.error(
                    requestId = request.requestId,
                    code = SourceEngineErrorCode.PARSE_FAILURE,
                    retryable = false,
                    diagnostics = "REST detail missing title",
                )

            val coverCfg = detailFields["coverUrl"] as? Map<*, *>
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

        val id = extractConfiguredScalar(root, detailFields["id"] as? Map<*, *>) ?: contentId
        val title = extractConfiguredTitle(root, detailFields["title"] as? Map<*, *>)
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "REST detail missing title",
            )
        val coverUrl = extractConfiguredCoverUrl(root, detailFields["coverUrl"] as? Map<*, *>, baseUrl)
        val description = extractConfiguredScalar(root, detailFields["description"] as? Map<*, *>)
        val status = extractConfiguredScalar(root, detailFields["status"] as? Map<*, *>)
        val uploadDate = extractConfiguredScalar(root, detailFields["uploadDate"] as? Map<*, *>)
        val rawPageCount = extractConfiguredInt(root, detailFields["pageCount"] as? Map<*, *>)
        val classifications = extractRestListClassifications(root, detailFields)
        val embeddedChapters = extractEmbeddedDetailChapters(
            root = root,
            detailCfg = detailCfg,
            contentId = id,
        )
        val resolvedPageCount = if (embeddedChapters != null && embeddedChapters.isNotEmpty()) {
            embeddedChapters.size
        } else {
            rawPageCount
        }

        val payload = LinkedHashMap<String, Any?>(10).apply {
            put("id", id)
            put("sourceId", request.sourceId)
            put("title", title)
            if (coverUrl != null) put("coverUrl", coverUrl)
            if (description != null) put("description", description)
            if (status != null) put("status", status)
            if (uploadDate != null) put("uploadDate", uploadDate)
            if (resolvedPageCount != null) put("pageCount", resolvedPageCount)
            put("classifications", classifications.map { it.toWireMap() })
            if (embeddedChapters != null) put("chapters", embeddedChapters)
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
        requestedVolume: String? = null,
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
        val explicitVolume = requestedVolume?.trim()?.takeIf { it.isNotEmpty() }

        var resolvedUrl = rawEndpoint.replace("{id}", encodedId)
        if (explicitLang.isEmpty()) {
            resolvedUrl = replaceMultiValueParam(resolvedUrl, "translatedLanguage[]", emptyList())
        } else {
            resolvedUrl = resolvedUrl.replace(
                "{language}",
                URLEncoder.encode(explicitLang, StandardCharsets.UTF_8.name()),
            )
        }
        if (rawEndpoint.contains("{volume}")) {
            resolvedUrl = if (explicitVolume == null) {
                replaceMultiValueParam(resolvedUrl, "volume[]", emptyList())
                    .replace("{volume}", "")
            } else {
                resolvedUrl.replace(
                    "{volume}",
                    URLEncoder.encode(explicitVolume, StandardCharsets.UTF_8.name()),
                )
            }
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
        if (explicitVolume != null && !rawEndpoint.contains("{volume}")) {
            resolvedUrl = replaceMultiValueParam(
                resolvedUrl,
                paramName = "volume[]",
                values = listOf(explicitVolume),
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
            if (explicitVolume != null &&
                (volume == null || !volume.equals(explicitVolume, ignoreCase = true))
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
        beforeNextRequest: (EngineCancellationSignal) -> Unit = {},
    ): SourceEngineReply {
        val api = snapshot.config["api"] as? Map<*, *>
            ?: return unsupported(request)
        val imagesCfg = api["images"] as? Map<*, *>
            ?: return unsupported(request)
        val mode = (imagesCfg["mode"] as? String)?.trim().orEmpty()
        return when (mode) {
            "atHome" -> executeAtHomeReader(
                request = request,
                snapshot = snapshot,
                api = api,
                imagesCfg = imagesCfg,
                cancellationSignal = cancellationSignal,
                transport = transport,
                baseHeaders = baseHeaders,
                chapterId = chapterId,
            )
            "direct" -> executeDirectReader(
                request = request,
                snapshot = snapshot,
                api = api,
                imagesCfg = imagesCfg,
                cancellationSignal = cancellationSignal,
                transport = transport,
                baseHeaders = baseHeaders,
                chapterId = chapterId,
            )
            "schaleData" -> executeSchaleDataReader(
                request = request,
                snapshot = snapshot,
                api = api,
                imagesCfg = imagesCfg,
                cancellationSignal = cancellationSignal,
                transport = transport,
                baseHeaders = baseHeaders,
                chapterId = chapterId,
                beforeNextRequest = beforeNextRequest,
            )
            else -> unsupported(request)
        }
    }

    private fun executeAtHomeReader(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        api: Map<*, *>,
        imagesCfg: Map<*, *>,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseHeaders: Map<String, String>,
        chapterId: String,
    ): SourceEngineReply {
        val endpoint = (imagesCfg["atHomeEndpoint"] as? String)?.trim().orEmpty()
        val baseUrl = (api["url"] as? String)?.trim()?.trimEnd('/')?.takeIf { it.isNotEmpty() }
            ?: (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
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

    private fun executeSchaleDataReader(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        api: Map<*, *>,
        imagesCfg: Map<*, *>,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseHeaders: Map<String, String>,
        chapterId: String,
        beforeNextRequest: (EngineCancellationSignal) -> Unit,
    ): SourceEngineReply {
        val baseUrl = (api["url"] as? String)?.trim()?.trimEnd('/')?.takeIf { it.isNotEmpty() }
            ?: (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        if (baseUrl.isEmpty()) {
            return unsupported(request)
        }

        val cleanChapterId = chapterId.trim()
        val parts = cleanChapterId.split('/')
        if (parts.size < 2 || parts[0].isBlank() || parts[1].isBlank()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "schaleData requires chapterId in 'id/key' format",
            )
        }
        val bookId = URLEncoder.encode(parts[0].trim(), StandardCharsets.UTF_8.name())
        val bookKey = URLEncoder.encode(parts[1].trim(), StandardCharsets.UTF_8.name())

        val quality = (imagesCfg["quality"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: (imagesCfg["quality"] as? Number)?.toString()
            ?: "1280"
        val dataSelector = (imagesCfg["dataSelector"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: "$.data.$quality"

        // Ephemeral per-request session context (crt / Bearer / UA). Never
        // persisted in config, logged, or echoed in reply globalHeaders/diagnostics.
        val sessionContext = request.params["sessionContext"] as? Map<*, *>
        val clearanceToken = (sessionContext?.get("clearanceToken") as? String)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val sessionUserAgent = (sessionContext?.get("userAgent") as? String)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

        val outboundHeaders = LinkedHashMap<String, String>(baseHeaders)
        if (sessionUserAgent != null) {
            outboundHeaders["User-Agent"] = sessionUserAgent
        }
        val encodedCrt = if (clearanceToken != null) {
            outboundHeaders["Authorization"] = "Bearer $clearanceToken"
            URLEncoder.encode(clearanceToken, StandardCharsets.UTF_8.name())
        } else {
            null
        }

        if (cancellationSignal.isCancelled) {
            return cancelled(request.requestId)
        }

        // Step 1: POST /books/detail/{id}/{key} to obtain quality-level id/key.
        val detailBaseUrl = "$baseUrl/books/detail/$bookId/$bookKey"
        val detailUrl = if (encodedCrt != null) "$detailBaseUrl?crt=$encodedCrt" else detailBaseUrl
        val detailResponse = try {
            transport.post(SourceHttpRequest(detailUrl, outboundHeaders), cancellationSignal)
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val detailRoot = runCatching { JSONObject(detailResponse.body) }.getOrNull()
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Invalid JSON in schaleData detail response",
            )

        val qualityNode = resolveJsonValue(detailRoot, dataSelector) as? JSONObject
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Missing schaleData quality node at '$dataSelector'",
            )
        val qualId = if (qualityNode.has("id") && !qualityNode.isNull("id")) {
            qualityNode.opt("id")?.toString()?.trim().orEmpty()
        } else {
            ""
        }
        val qualKey = if (qualityNode.has("key") && !qualityNode.isNull("key")) {
            qualityNode.opt("key")?.toString()?.trim().orEmpty()
        } else {
            ""
        }
        if (qualId.isEmpty() || qualKey.isEmpty()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Missing schaleData quality id or key",
            )
        }

        beforeNextRequest(cancellationSignal)
        if (cancellationSignal.isCancelled) {
            return cancelled(request.requestId)
        }

        // Step 2: GET /books/data/{id}/{key}/{qualityId}/{qualityKey}/{quality}.
        val encodedQualId = URLEncoder.encode(qualId, StandardCharsets.UTF_8.name())
        val encodedQualKey = URLEncoder.encode(qualKey, StandardCharsets.UTF_8.name())
        val encodedQuality = URLEncoder.encode(quality, StandardCharsets.UTF_8.name())
        val pageBaseUrl = "$baseUrl/books/data/$bookId/$bookKey/$encodedQualId/$encodedQualKey/$encodedQuality"
        val pageUrl = if (encodedCrt != null) "$pageBaseUrl?crt=$encodedCrt" else pageBaseUrl
        val pageResponse = try {
            transport.get(SourceHttpRequest(pageUrl, outboundHeaders), cancellationSignal)
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val pageRoot = runCatching { JSONObject(pageResponse.body) }.getOrNull()
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Invalid JSON in schaleData pages response",
            )

        val cdnBase = if (!pageRoot.isNull("base")) {
            pageRoot.optString("base", "").trim().trimEnd('/')
        } else {
            ""
        }
        val cdnFallback = if (!pageRoot.isNull("fallback")) {
            pageRoot.optString("fallback", "").trim().trimEnd('/')
        } else {
            ""
        }
        val entries = pageRoot.optJSONArray("entries")
        if (cdnBase.isEmpty() || entries == null) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Missing base or entries in schaleData pages response",
            )
        }

        val effectiveReferer = baseHeaders.entries
            .firstOrNull { it.key.equals("Referer", ignoreCase = true) }
            ?.value
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: baseUrl

        val replyGlobalHeaders = LinkedHashMap<String, String>(baseHeaders).apply {
            if (sessionUserAgent != null) {
                put("User-Agent", sessionUserAgent)
            }
        }

        val pages = ArrayList<Map<String, Any?>>(entries.length())
        for (i in 0 until entries.length()) {
            val entry = entries.optJSONObject(i) ?: continue
            if (entry.isNull("path")) continue
            val cleanPath = entry.optString("path", "").trim().trimStart('/')
            if (cleanPath.isEmpty()) continue
            val primaryUrl = "$cdnBase/$cleanPath"
            val resolvedUrl = if (cdnFallback.isNotEmpty()) {
                "$primaryUrl|$cdnFallback/$cleanPath"
            } else {
                primaryUrl
            }
            pages.add(
                linkedMapOf<String, Any?>(
                    "pageNumber" to (pages.size + 1),
                    "url" to resolvedUrl,
                    "kind" to "directImage",
                ),
            )
        }

        if (pages.isEmpty()) {
            return SourceEngineReply.ok(
                requestId = request.requestId,
                data = mapOf(
                    "chapterId" to cleanChapterId,
                    "emptyPayload" to true,
                    "referer" to effectiveReferer,
                    "globalHeaders" to replyGlobalHeaders,
                    "pages" to emptyList<Map<String, Any?>>(),
                ),
            )
        }

        return SourceEngineReply.ok(
            requestId = request.requestId,
            data = mapOf(
                "chapterId" to cleanChapterId,
                "referer" to effectiveReferer,
                "globalHeaders" to replyGlobalHeaders,
                "pages" to pages,
            ),
        )
    }

    private fun executeDirectReader(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        api: Map<*, *>,
        imagesCfg: Map<*, *>,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseHeaders: Map<String, String>,
        chapterId: String,
    ): SourceEngineReply {
        val itemsSelector = (imagesCfg["items"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: ((imagesCfg["items"] as? Map<*, *>)?.get("selector") as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: return unsupported(request)
        val endpoints = api["endpoints"] as? Map<*, *>
            ?: return unsupported(request)
        val endpointTemplate = extractEndpointTemplate(endpoints, "images")
            ?: extractEndpointTemplate(endpoints, "pages")
            ?: (imagesCfg["endpoint"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: return unsupported(request)
        val baseUrl = (api["url"] as? String)?.trim()?.trimEnd('/')?.takeIf { it.isNotEmpty() }
            ?: (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        if (baseUrl.isEmpty()) {
            return unsupported(request)
        }

        val cleanChapterId = chapterId.trim()
        val slashIdx = cleanChapterId.indexOf('/')
        val hasCompositeId = slashIdx > 0 && slashIdx < cleanChapterId.length - 1
        val contentIdToken = if (hasCompositeId) cleanChapterId.substring(0, slashIdx) else cleanChapterId
        val chapterToken = if (hasCompositeId) cleanChapterId.substring(slashIdx + 1) else cleanChapterId

        val requestUrl = if (cleanChapterId.startsWith("http://") || cleanChapterId.startsWith("https://")) {
            cleanChapterId
        } else {
            if (endpointTemplate.contains("{id}") &&
                (endpointTemplate.contains("{chapter}") || endpointTemplate.contains("{chapterId}")) &&
                !hasCompositeId
            ) {
                return SourceEngineReply.error(
                    requestId = request.requestId,
                    code = SourceEngineErrorCode.INVALID_REQUEST,
                    retryable = false,
                    diagnostics = "Reader requires composite chapterId '{contentId}/{chapter}'",
                )
            }
            val resolvedPath = endpointTemplate
                .replace("{id}", encodePathToken(contentIdToken))
                .replace("{chapter}", encodePathToken(chapterToken))
                .replace("{chapterId}", encodePathToken(chapterToken))
                .replace("{chapterIdFull}", encodePathToken(cleanChapterId))
            qualifyUrl(resolvedPath, baseUrl)
        }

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
                diagnostics = "Invalid JSON in direct reader response",
            )

        val itemsArray = resolveJsonArray(root, itemsSelector)
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "Missing reader items array for '$itemsSelector'",
            )

        val pages = ArrayList<Map<String, Any?>>(itemsArray.length())
        for (i in 0 until itemsArray.length()) {
            val rawUrl = extractDirectPageUrl(itemsArray.opt(i))
            val sanitized = if (rawUrl.isNotEmpty() && !isPlaceholderDirectImage(rawUrl)) {
                HtmlHomeExtractor.sanitizeImageUrl(rawUrl, baseUrl)
            } else {
                ""
            }
            val isReady = sanitized.isNotEmpty()
            pages.add(
                linkedMapOf<String, Any?>(
                    "pageNumber" to (i + 1),
                    "url" to if (isReady) sanitized else null,
                    "kind" to if (isReady) "directImage" else "unresolved",
                ),
            )
        }

        val (prevChapterId, nextChapterId) = extractDirectReaderNav(
            root = root,
            imagesCfg = imagesCfg,
            contentIdToken = if (hasCompositeId) contentIdToken else null,
        )

        val resolvedCount = pages.count { it["kind"] == "directImage" }
        if (pages.isEmpty() || resolvedCount == 0) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.PARSE_FAILURE,
                retryable = false,
                diagnostics = "No reader images extracted for chapter '$cleanChapterId'",
            )
        }

        val data = LinkedHashMap<String, Any?>(6).apply {
            put("chapterId", cleanChapterId)
            put("referer", baseUrl)
            put("globalHeaders", baseHeaders)
            put("pages", pages)
            if (prevChapterId != null) put("prevChapterId", prevChapterId)
            if (nextChapterId != null) put("nextChapterId", nextChapterId)
        }

        val unresolvedCount = pages.size - resolvedCount
        if (unresolvedCount > 0) {
            return SourceEngineReply.partial(
                requestId = request.requestId,
                data = data,
                error = SourceEngineError(
                    code = SourceEngineErrorCode.PARSE_FAILURE,
                    retryable = false,
                    diagnostics = "Reader chapter '$cleanChapterId' has $unresolvedCount unresolved page(s)",
                ),
            )
        }

        return SourceEngineReply.ok(
            requestId = request.requestId,
            data = data,
        )
    }

    private fun encodePathToken(token: String): String =
        token.split('/').joinToString("/") { segment ->
            URLEncoder.encode(segment, StandardCharsets.UTF_8.name()).replace("+", "%20")
        }

    private fun extractDirectPageUrl(raw: Any?): String {
        if (raw == null || raw == JSONObject.NULL) return ""
        return when (raw) {
            is String -> raw.trim()
            is JSONObject -> {
                val candidate = listOf("url", "src", "image", "imageUrl")
                    .firstNotNullOfOrNull { key ->
                        raw.optString(key, "").trim().takeIf { it.isNotEmpty() }
                    }
                candidate.orEmpty()
            }
            else -> ""
        }
    }

    private fun isPlaceholderDirectImage(raw: String): Boolean {
        val trimmed = raw.trim()
        return trimmed.isEmpty() ||
            trimmed == "null" ||
            trimmed == "undefined" ||
            trimmed.startsWith("#") ||
            trimmed.startsWith("javascript:", ignoreCase = true) ||
            trimmed.startsWith("about:", ignoreCase = true) ||
            trimmed.startsWith("data:", ignoreCase = true)
    }

    private fun extractDirectReaderNav(
        root: JSONObject,
        imagesCfg: Map<*, *>,
        contentIdToken: String?,
    ): Pair<String?, String?> {
        val navCfg = imagesCfg["nav"] as? Map<*, *>
        val prevPaths = listOfNotNull(
            (navCfg?.get("prev") as? String)?.trim()?.takeIf { it.isNotEmpty() },
            (navCfg?.get("prevPath") as? String)?.trim()?.takeIf { it.isNotEmpty() },
            "$.data.prevChapter",
            "$.data.prevChapterId",
            "$.data.navigation.prev",
            "$.prevChapter",
        )
        val nextPaths = listOfNotNull(
            (navCfg?.get("next") as? String)?.trim()?.takeIf { it.isNotEmpty() },
            (navCfg?.get("nextPath") as? String)?.trim()?.takeIf { it.isNotEmpty() },
            "$.data.nextChapter",
            "$.data.nextChapterId",
            "$.data.navigation.next",
            "$.nextChapter",
        )

        val prev = prevPaths.firstNotNullOfOrNull { path ->
            normalizeNavChapterId(resolveJsonValue(root, path), contentIdToken)
        }
        val next = nextPaths.firstNotNullOfOrNull { path ->
            normalizeNavChapterId(resolveJsonValue(root, path), contentIdToken)
        }
        return prev to next
    }

    private fun normalizeNavChapterId(raw: Any?, contentIdToken: String?): String? {
        if (raw == null || raw == JSONObject.NULL) return null
        val token = when (raw) {
            is String -> raw.trim()
            is Number -> raw.toString()
            is JSONObject -> raw.optString("id", "").trim()
                .ifEmpty { raw.optString("number", "").trim() }
                .ifEmpty { raw.optString("slug", "").trim() }
            else -> ""
        }
        if (token.isEmpty() || token == "null") return null
        if (token.startsWith("http://") || token.startsWith("https://") || token.contains('/')) {
            return token
        }
        return if (!contentIdToken.isNullOrEmpty()) "$contentIdToken/$token" else token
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

    private data class RestListPagination(
        val hasNext: Boolean,
        val currentPage: Int,
        val totalPages: Int?,
        val totalItems: Int?,
        val perPage: Int?,
    )

    private fun extractEndpointTemplate(endpoints: Map<*, *>, key: String): String? {
        val raw = endpoints[key] ?: return null
        return when (raw) {
            is String -> raw.trim().takeIf { it.isNotEmpty() }
            is Map<*, *> -> (raw["path"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            else -> null
        }
    }

    private fun resolveListPagination(
        root: JSONObject,
        paginationCfg: Map<*, *>?,
        requestedPage: Int,
        defaultPageSize: Int,
        defaultOffset: Int,
        itemCount: Int,
    ): RestListPagination {
        val isOffsetMode = paginationCfg?.get("offsetMode") == true
        val hasPageNumberConfig = paginationCfg != null && !isOffsetMode && (
            paginationCfg.containsKey("currentPage") ||
                paginationCfg.containsKey("page") ||
                paginationCfg.containsKey("totalPages") ||
                paginationCfg.containsKey("total") ||
                paginationCfg.containsKey("totalItems") ||
                paginationCfg.containsKey("totalCount") ||
                paginationCfg.containsKey("limit") ||
                paginationCfg.containsKey("pageSize") ||
                paginationCfg.containsKey("perPage")
            )

        if (hasPageNumberConfig && paginationCfg != null) {
            val currentPage = extractPaginationInt(
                root,
                paginationCfg["currentPage"] ?: paginationCfg["page"],
            )?.coerceAtLeast(1) ?: requestedPage.coerceAtLeast(1)
            val totalItems = extractPaginationInt(
                root,
                paginationCfg["total"] ?: paginationCfg["totalItems"] ?: paginationCfg["totalCount"],
            )?.takeIf { it >= 0 }
            val perPage = extractPaginationInt(
                root,
                paginationCfg["limit"] ?: paginationCfg["pageSize"] ?: paginationCfg["perPage"],
            )?.takeIf { it > 0 }
            val explicitTotalPages = extractPaginationInt(root, paginationCfg["totalPages"])
                ?.takeIf { it >= 1 }
            val totalPages = explicitTotalPages ?: if (totalItems != null && perPage != null) {
                ceil(totalItems.toDouble() / perPage.toDouble()).toInt().coerceAtLeast(1)
            } else {
                null
            }
            val hasNext = when {
                totalPages != null -> currentPage < totalPages && itemCount > 0
                perPage != null -> itemCount >= perPage
                else -> itemCount > 0
            }
            return RestListPagination(
                hasNext = hasNext,
                currentPage = currentPage,
                totalPages = totalPages,
                totalItems = totalItems,
                perPage = perPage,
            )
        }

        val total = if (root.has("total") && !root.isNull("total")) root.optInt("total", -1) else -1
        val respLimit = if (root.has("limit") && !root.isNull("limit")) {
            root.optInt("limit", defaultPageSize).coerceAtLeast(1)
        } else {
            defaultPageSize
        }
        val respOffset = if (root.has("offset") && !root.isNull("offset")) {
            root.optInt("offset", defaultOffset).coerceAtLeast(0)
        } else {
            defaultOffset
        }
        val hasNext = if (total >= 0) {
            (respOffset + itemCount) < total && itemCount > 0
        } else {
            itemCount >= respLimit
        }
        val totalPages = if (total >= 0) {
            ceil(total.toDouble() / respLimit.toDouble()).toInt().coerceAtLeast(1)
        } else {
            null
        }
        return RestListPagination(
            hasNext = hasNext,
            currentPage = requestedPage,
            totalPages = totalPages,
            totalItems = total.takeIf { it >= 0 },
            perPage = null,
        )
    }

    private fun extractPaginationInt(root: JSONObject, spec: Any?): Int? {
        val path = when (spec) {
            is Map<*, *> -> (spec["path"] as? String)?.trim()
                ?: (spec["selector"] as? String)?.trim()
            is String -> spec.trim()
            else -> null
        }?.takeIf { it.isNotEmpty() } ?: return null

        return when (val raw = resolveJsonValue(root, path)) {
            is Number -> raw.toInt()
            is String -> raw.trim().toIntOrNull()
            else -> null
        }
    }

    private fun extractConfiguredScalar(entry: JSONObject, fieldDef: Map<*, *>?): String? {
        val selector = (fieldDef?.get("selector") as? String)?.trim()
            ?: (fieldDef?.get("path") as? String)?.trim()
        if (selector.isNullOrEmpty()) return null
        val raw = resolveJsonValue(entry, selector) ?: return null
        val text = when (raw) {
            is String -> raw
            is Number, is Boolean -> raw.toString()
            else -> null
        } ?: return null
        return text.trim().takeIf { it.isNotEmpty() }
    }

    private fun extractConfiguredInt(entry: JSONObject, fieldDef: Map<*, *>?): Int? {
        val selector = (fieldDef?.get("selector") as? String)?.trim()
            ?: (fieldDef?.get("path") as? String)?.trim()
        if (selector.isNullOrEmpty()) return null
        return when (val raw = resolveJsonValue(entry, selector)) {
            is Number -> raw.toInt()
            is String -> raw.trim().toIntOrNull()
            else -> null
        }
    }

    private fun extractEmbeddedDetailChapters(
        root: JSONObject,
        detailCfg: Map<*, *>?,
        contentId: String,
    ): List<Map<String, Any?>>? {
        val chaptersCfg = detailCfg?.get("chapters") as? Map<*, *> ?: return null
        val itemsPath = (chaptersCfg["items"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: return null
        val chaptersArray = resolveJsonArray(root, itemsPath) ?: return emptyList()
        val chFields = chaptersCfg["fields"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val composeWithContentId = chaptersCfg["composeIdWithContentId"] == true
        val idJoiner = (chaptersCfg["idJoiner"] as? String)?.takeIf { it.isNotEmpty() } ?: "/"

        val out = ArrayList<Map<String, Any?>>(chaptersArray.length())
        for (i in 0 until chaptersArray.length()) {
            val chObj = chaptersArray.optJSONObject(i) ?: continue
            val rawId = extractConfiguredScalar(chObj, chFields["id"] as? Map<*, *>) ?: continue
            val compositeId = if (
                composeWithContentId &&
                contentId.isNotEmpty() &&
                !rawId.startsWith("$contentId$idJoiner") &&
                !rawId.startsWith("http://") &&
                !rawId.startsWith("https://")
            ) {
                "$contentId$idJoiner$rawId"
            } else {
                rawId
            }
            val title = extractConfiguredTitle(chObj, chFields["title"] as? Map<*, *>)
                ?: "Ch. $rawId"
            val date = extractConfiguredScalar(chObj, chFields["date"] as? Map<*, *>)
            val pages = extractConfiguredInt(chObj, chFields["pages"] as? Map<*, *>)
                ?.takeIf { it >= 0 }

            out.add(
                LinkedHashMap<String, Any?>(6).apply {
                    put("id", compositeId)
                    put("rawId", rawId)
                    put("title", title)
                    put("url", compositeId)
                    if (date != null) put("date", date)
                    if (pages != null) put("pages", pages)
                },
            )
        }
        return out
    }

    private fun extractConfiguredTitle(entry: JSONObject, titleCfg: Map<*, *>?): String? {
        val selector = (titleCfg?.get("selector") as? String)?.trim()
            ?: (titleCfg?.get("path") as? String)?.trim()
        if (!selector.isNullOrEmpty()) {
            val raw = resolveJsonValue(entry, selector) ?: return null
            return extractLocalizedText(raw, null)
        }
        val attrs = entry.optJSONObject("attributes") ?: JSONObject()
        return extractLocalizedText(attrs.opt("title"), attrs.optJSONArray("altTitles"))
    }

    private fun extractConfiguredCoverUrl(
        entry: JSONObject,
        coverCfg: Map<*, *>?,
        baseUrl: String,
    ): String? {
        val type = (coverCfg?.get("type") as? String)?.trim()
        val selector = (coverCfg?.get("selector") as? String)?.trim()
            ?: (coverCfg?.get("path") as? String)?.trim()
        if (type != "coverBuilder" && !selector.isNullOrEmpty()) {
            val raw = extractConfiguredScalar(entry, coverCfg) ?: return null
            return qualifyUrl(raw, baseUrl)
        }
        return buildCoverUrl(entry, coverCfg)
    }

    private fun extractRestListClassifications(
        entry: JSONObject,
        fieldsCfg: Map<String, Any?>,
    ): List<ContentClassification> {
        if (fieldsCfg.isEmpty()) return emptyList()
        val rawInputs = ArrayList<RawClassificationInput>()

        for ((fieldKey, rawDef) in fieldsCfg) {
            @Suppress("UNCHECKED_CAST")
            val def = rawDef as? Map<String, Any?> ?: continue
            val explicitKind = ContentTaxonomyConfigMapper.explicitKindForField(fieldKey, def) ?: continue
            val selector = (def["selector"] as? String)?.trim()
                ?: (def["path"] as? String)?.trim()
                ?: continue
            if (selector.isEmpty()) continue

            val rawVal = resolveJsonValue(entry, selector) ?: continue
            val labelPath = (def["labelPath"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val keyPath = (def["keyPath"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val targetFilterKind = (def["targetFilterKind"] as? String)?.trim()?.takeIf { it.isNotEmpty() }

            when (rawVal) {
                is JSONArray -> {
                    for (i in 0 until rawVal.length()) {
                        when (val item = rawVal.opt(i)) {
                            is JSONObject -> {
                                val label = (labelPath?.let { resolveJsonValue(item, it) } ?: item.opt("name"))
                                    ?.toString()
                                    ?.trim()
                                    ?.takeIf { it.isNotEmpty() }
                                    ?: continue
                                val sourceKey = (keyPath?.let { resolveJsonValue(item, it) } ?: item.opt("id"))
                                    ?.toString()
                                    ?.trim()
                                    ?.takeIf { it.isNotEmpty() }
                                val target = if (targetFilterKind != null && sourceKey != null) {
                                    ClassificationTarget(filterKind = targetFilterKind, value = sourceKey)
                                } else {
                                    null
                                }
                                rawInputs.add(
                                    RawClassificationInput(
                                        explicitKind = explicitKind,
                                        label = label,
                                        sourceKey = sourceKey,
                                        target = target,
                                    ),
                                )
                            }
                            else -> {
                                val label = item?.toString()?.trim()?.takeIf { it.isNotEmpty() } ?: continue
                                rawInputs.add(
                                    RawClassificationInput(
                                        explicitKind = explicitKind,
                                        label = label,
                                    ),
                                )
                            }
                        }
                    }
                }
                else -> {
                    val label = rawVal.toString().trim()
                    if (label.isNotEmpty()) {
                        rawInputs.add(
                            RawClassificationInput(
                                explicitKind = explicitKind,
                                label = label,
                            ),
                        )
                    }
                }
            }
        }

        return ContentTaxonomyNormalizer.normalize(rawInputs)
    }

    private fun resolveJsonArray(root: JSONObject, path: String): JSONArray? =
        resolveJsonValue(root, path) as? JSONArray

    private fun resolveJsonValue(root: Any?, rawPath: String): Any? {
        var normalized = rawPath.trim()
        if (normalized.startsWith("$.")) {
            normalized = normalized.substring(2)
        } else if (normalized.startsWith("$")) {
            normalized = normalized.substring(1)
        }
        if (normalized.endsWith("[*]")) {
            normalized = normalized.removeSuffix("[*]")
        }
        if (normalized.isEmpty()) return root

        var current: Any? = root
        for (rawSegment in normalized.split('.')) {
            val segment = rawSegment.removeSuffix("[*]")
            if (segment.isEmpty()) continue
            current = when (current) {
                is JSONObject -> if (current.has(segment) && !current.isNull(segment)) current.get(segment) else null
                is JSONArray -> segment.toIntOrNull()?.let { idx ->
                    if (idx in 0 until current.length()) current.get(idx) else null
                }
                else -> null
            }
            if (current == null) return null
        }
        return current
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
