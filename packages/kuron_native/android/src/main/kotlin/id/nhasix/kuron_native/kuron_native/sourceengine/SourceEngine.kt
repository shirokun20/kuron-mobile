package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.URI
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Thread-safe cooperative cancellation token passed into [SourceEngine.execute].
 */
class EngineCancellationSignal {
    private val cancelled = AtomicBoolean(false)
    private val listeners = ConcurrentLinkedQueue<() -> Unit>()

    val isCancelled: Boolean
        get() = cancelled.get()

    fun cancel() {
        if (!cancelled.compareAndSet(false, true)) return
        while (true) {
            val listener = listeners.poll() ?: break
            runCatching { listener() }
        }
    }

    fun onCancel(listener: () -> Unit) {
        if (cancelled.get()) {
            runCatching { listener() }
            return
        }
        listeners.add(listener)
        if (cancelled.get()) {
            if (listeners.remove(listener)) {
                runCatching { listener() }
            }
        }
    }
}

/**
 * Injectable seam for source configuration and operation execution.
 */
interface SourceEngine {
    fun configureSource(snapshot: SourceConfigSnapshot): Boolean

    fun execute(
        request: SourceEngineRequest,
        configuredSnapshot: SourceConfigSnapshot?,
        cancellationSignal: EngineCancellationSignal,
    ): SourceEngineReply
}

/**
 * Source engine implementation storing immutable per-source config snapshots
 * and executing configured `home`, `tagFeed`, `search`, `searchForm`, and
 * `submitForm` operations via [SourceHttpTransport].
 */
class DefaultSourceEngine(
    private val httpTransport: SourceHttpTransport? = null,
) : SourceEngine {

    private val configuredSources = ConcurrentHashMap<String, SourceConfigSnapshot>()
    private val lastRequestTimestampMs = ConcurrentHashMap<String, Long>()

    override fun configureSource(snapshot: SourceConfigSnapshot): Boolean {
        configuredSources[snapshot.sourceId] = snapshot
        return true
    }

    fun getConfiguredSource(sourceId: String): SourceConfigSnapshot? = configuredSources[sourceId]

    override fun execute(
        request: SourceEngineRequest,
        configuredSnapshot: SourceConfigSnapshot?,
        cancellationSignal: EngineCancellationSignal,
    ): SourceEngineReply {
        if (cancellationSignal.isCancelled) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                diagnostics = "Request cancelled",
            )
        }

        if (request.operation !in SUPPORTED_OPERATIONS) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "Operation '${request.operation}' is not enrolled on native engine",
            )
        }

        val snapshot = configuredSnapshot ?: configuredSources[request.sourceId]
        if (snapshot == null || snapshot.configRevision != request.configRevision) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "Source config not installed for requested revision",
            )
        }

        return when (request.operation) {
            "searchForm" -> executeSearchForm(request, snapshot)
            "submitForm" -> executeSubmitForm(request, snapshot, cancellationSignal)
            "home" -> executeListOperation(request, snapshot, cancellationSignal)
            "tagFeed" -> executeTagFeed(request, snapshot, cancellationSignal)
            "search" -> executeSearch(request, snapshot, cancellationSignal)
            "detail" -> executeDetail(request, snapshot, cancellationSignal, chaptersOnly = false)
            "chapters" -> executeDetail(request, snapshot, cancellationSignal, chaptersOnly = true)
            "reader" -> executeReader(request, snapshot, cancellationSignal)
            else -> SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "Operation '${request.operation}' is not enrolled on native engine",
            )
        }
    }

    private fun executeListOperation(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
        basePatternKey: String = "home",
        queryFingerprint: String = "",
        placeholders: Map<String, String> = emptyMap(),
    ): SourceEngineReply {
        val transport = httpTransport
        val baseCheck = HtmlHomeExtractor.resolvePattern(snapshot.config, basePatternKey)
        if (baseCheck == null && transport != null && RestSourceExtractor.hasApiBlock(snapshot.config)) {
            val page = resolvePage(request, queryFingerprint) ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_CONTINUATION,
                retryable = false,
                diagnostics = "Stale or invalid continuation token",
            )
            val headers = extractHeaders(snapshot.config)
            applyRateLimitIfNeeded(request.sourceId, snapshot.config, cancellationSignal)
            return RestSourceExtractor.executeList(
                request = request,
                snapshot = snapshot,
                cancellationSignal = cancellationSignal,
                transport = transport,
                baseHeaders = headers,
                page = page,
                queryFingerprint = queryFingerprint,
                query = placeholders["query"].orEmpty(),
                tagValue = placeholders["tag"].orEmpty(),
                tagType = placeholders["tagType"].orEmpty(),
            )
        }
        if (baseCheck == null || transport == null) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "Operation '${request.operation}' is not enrolled on native engine",
            )
        }

        val page = resolvePage(request, queryFingerprint) ?: return SourceEngineReply.error(
            requestId = request.requestId,
            code = SourceEngineErrorCode.INVALID_CONTINUATION,
            retryable = false,
            diagnostics = "Stale or invalid continuation token",
        )

        val pagedKey = "${basePatternKey}Page"
        val patternKey = if (page > 1 && HtmlHomeExtractor.resolvePattern(snapshot.config, pagedKey) != null) {
            pagedKey
        } else {
            basePatternKey
        }
        val pattern = HtmlHomeExtractor.resolvePattern(snapshot.config, patternKey) ?: baseCheck
        @Suppress("UNCHECKED_CAST")
        val listConfig = pattern["list"] as? Map<String, Any?>
        if (listConfig == null) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "Missing list config for $patternKey",
            )
        }

        val baseUrl = (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        if (baseUrl.isEmpty()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "Missing baseUrl in source config",
            )
        }

        val urlTemplate = (pattern["url"] as? String)?.trim().orEmpty()
        if (urlTemplate.isEmpty()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "Missing url pattern for $patternKey",
            )
        }

        var resolvedPath = urlTemplate.replace("{page}", page.toString())
        val effectivePlaceholders = LinkedHashMap<String, String>(placeholders)
        val rawTag = placeholders["tag"]
        if (rawTag != null) {
            val tagTransform = (pattern["tagTransform"] as? String)?.trim().orEmpty()
            val encodedTag = when (tagTransform) {
                "base64" -> Base64.getEncoder().encodeToString(rawTag.toByteArray(StandardCharsets.UTF_8))
                else -> URLEncoder.encode(rawTag, StandardCharsets.UTF_8.name())
            }
            effectivePlaceholders["tag"] = encodedTag
        }
        for ((key, value) in effectivePlaceholders) {
            val encoded = if (key == "tag") value else URLEncoder.encode(value, StandardCharsets.UTF_8.name())
            resolvedPath = resolvedPath.replace("{$key}", encoded)
        }

        val requestUrl = if (resolvedPath.startsWith("http://") || resolvedPath.startsWith("https://")) {
            resolvedPath
        } else if (resolvedPath.startsWith("/")) {
            "$baseUrl$resolvedPath"
        } else {
            "$baseUrl/$resolvedPath"
        }

        val headers = extractHeaders(snapshot.config)
        applyRateLimitIfNeeded(request.sourceId, snapshot.config, cancellationSignal)
        if (cancellationSignal.isCancelled) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                diagnostics = "Request cancelled",
            )
        }

        val response = try {
            transport.get(
                SourceHttpRequest(url = requestUrl, headers = headers),
                cancellationSignal,
            )
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val effectiveBaseUrl = extractOrigin(response.finalUrl) ?: baseUrl
        val secondaryReply = SecondaryFetchHome.tryFetchAndExtract(
            requestId = request.requestId,
            sourceId = request.sourceId,
            configRevision = request.configRevision,
            operation = request.operation,
            currentPage = page,
            pageUrl = response.finalUrl,
            effectiveBaseUrl = effectiveBaseUrl,
            pageBody = response.body,
            baseHeaders = headers,
            listConfig = listConfig,
            transport = transport,
            cancellationSignal = cancellationSignal,
            queryFingerprint = queryFingerprint,
            extra = effectivePlaceholders,
        )
        if (secondaryReply != null) {
            return secondaryReply
        }
        return HtmlHomeExtractor.extract(
            requestId = request.requestId,
            sourceId = request.sourceId,
            configRevision = request.configRevision,
            operation = request.operation,
            currentPage = page,
            effectiveBaseUrl = effectiveBaseUrl,
            html = response.body,
            config = snapshot.config,
            patternKey = patternKey,
            queryFingerprint = queryFingerprint,
        )
    }

    private fun executeTagFeed(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
    ): SourceEngineReply {
        val rawTag = (request.params["targetValue"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: (request.params["sourceKey"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            ?: (request.params["tag"] as? String)?.trim().orEmpty()
        if (rawTag.isEmpty()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "tagFeed requires non-empty tag",
            )
        }
        val tagType = ((request.params["targetFilterKind"] as? String)
            ?: (request.params["tagType"] as? String))
            ?.trim()
            ?.lowercase()
            .orEmpty()

        val basePattern = resolveTagPatternKey(snapshot.config, tagType)
        val fingerprint = "tagFeed:$tagType:$rawTag"
        return executeListOperation(
            request = request,
            snapshot = snapshot,
            cancellationSignal = cancellationSignal,
            basePatternKey = basePattern,
            queryFingerprint = fingerprint,
            placeholders = mapOf("tag" to rawTag, "tagType" to tagType),
        )
    }

    private fun executeSearch(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
    ): SourceEngineReply {
        val query = (request.params["query"] as? String)?.trim().orEmpty()
        val sort = (request.params["sort"] as? String)?.trim()?.lowercase().orEmpty()
        val tag = (request.params["tag"] as? String)?.trim().orEmpty()
        val tagType = (request.params["tagType"] as? String)?.trim()?.lowercase().orEmpty()

        val placeholders = LinkedHashMap<String, String>()
        val basePattern = when {
            query.isNotEmpty() -> {
                placeholders["query"] = query
                "search"
            }
            tag.isNotEmpty() -> {
                placeholders["tag"] = tag
                placeholders["tagType"] = tagType
                resolveTagPatternKey(snapshot.config, tagType)
            }
            sort == "popular" && HtmlHomeExtractor.resolvePattern(snapshot.config, "popular") != null -> "popular"
            sort == "latest" && HtmlHomeExtractor.resolvePattern(snapshot.config, "latest") != null -> "latest"
            else -> "home"
        }

        val fingerprint = "search:$query:$sort:$tagType:$tag"
        return executeListOperation(
            request = request,
            snapshot = snapshot,
            cancellationSignal = cancellationSignal,
            basePatternKey = basePattern,
            queryFingerprint = fingerprint,
            placeholders = placeholders,
        )
    }

    private fun executeSearchForm(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
    ): SourceEngineReply {
        val formCfg = resolveSearchFormConfig(snapshot.config)
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "searchForm is not configured for source",
            )

        @Suppress("UNCHECKED_CAST")
        val paramsCfg = formCfg["params"] as? Map<String, Any?> ?: emptyMap()
        val fields = ArrayList<Map<String, Any?>>(paramsCfg.size)
        for ((fieldId, rawDef) in paramsCfg) {
            @Suppress("UNCHECKED_CAST")
            val def = rawDef as? Map<String, Any?> ?: continue
            val fieldMap = LinkedHashMap<String, Any?>()
            fieldMap["id"] = fieldId
            fieldMap["kind"] = (def["type"] as? String)?.trim()?.ifEmpty { "text" } ?: "text"
            (def["label"] as? String)?.takeIf { it.isNotBlank() }?.let { fieldMap["label"] = it }
            (def["placeholder"] as? String)?.takeIf { it.isNotBlank() }?.let { fieldMap["placeholder"] = it }
            (def["queryParam"] as? String)?.takeIf { it.isNotBlank() }?.let { fieldMap["queryParam"] = it }
            val defaultVal = def["defaultValue"] ?: def["default"]
            if (defaultVal != null) fieldMap["defaultValue"] = defaultVal
            val options = def["options"]
            if (options != null) fieldMap["options"] = options

            val constraints = LinkedHashMap<String, Any?>()
            if (def["required"] == true) constraints["required"] = true
            def["min"]?.let { constraints["min"] = it }
            def["max"]?.let { constraints["max"] = it }
            def["operators"]?.let { constraints["operators"] = it }
            if (constraints.isNotEmpty()) {
                fieldMap["constraints"] = constraints
            }
            fields.add(fieldMap)
        }

        val urlPattern = (formCfg["urlPattern"] as? String)?.trim()?.ifEmpty { "search" } ?: "search"
        return SourceEngineReply.ok(
            requestId = request.requestId,
            data = mapOf(
                "urlPattern" to urlPattern,
                "fields" to fields,
            ),
        )
    }

    private fun executeSubmitForm(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
    ): SourceEngineReply {
        val formCfg = resolveSearchFormConfig(snapshot.config)
            ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "searchForm is not configured for source",
            )

        @Suppress("UNCHECKED_CAST")
        val values = request.params["values"] as? Map<String, Any?> ?: emptyMap()
        @Suppress("UNCHECKED_CAST")
        val paramsCfg = formCfg["params"] as? Map<String, Any?> ?: emptyMap()

        val fieldErrors = LinkedHashMap<String, String>()
        val placeholders = LinkedHashMap<String, String>()

        for ((fieldId, rawDef) in paramsCfg) {
            @Suppress("UNCHECKED_CAST")
            val def = rawDef as? Map<String, Any?> ?: continue
            val fieldType = (def["type"] as? String)?.trim()?.lowercase() ?: "text"
            if (fieldType == "page") continue

            val queryParam = (def["queryParam"] as? String)?.trim()
            val rawValue = values[fieldId] ?: (queryParam?.let { values[it] })
            val strValue = rawValue?.toString()?.trim().orEmpty()

            if (def["required"] == true && strValue.isEmpty()) {
                fieldErrors[fieldId] = "Required field"
                continue
            }

            if (strValue.isNotEmpty()) {
                val minVal = (def["min"] as? Number)?.toDouble()
                val maxVal = (def["max"] as? Number)?.toDouble()
                if (minVal != null || maxVal != null) {
                    val num = strValue.toDoubleOrNull()
                    if (num == null) {
                        fieldErrors[fieldId] = "Expected numeric value"
                        continue
                    }
                    if (minVal != null && num < minVal) {
                        fieldErrors[fieldId] = "Must be >= $minVal"
                        continue
                    }
                    if (maxVal != null && num > maxVal) {
                        fieldErrors[fieldId] = "Must be <= $maxVal"
                        continue
                    }
                }
                placeholders[fieldId] = strValue
                if (!queryParam.isNullOrEmpty()) {
                    placeholders[queryParam] = strValue
                }
            }
        }

        if (fieldErrors.isNotEmpty()) {
            return SourceEngineReply.ok(
                requestId = request.requestId,
                data = mapOf(
                    "valid" to false,
                    "fieldErrors" to fieldErrors,
                ),
            )
        }

        val urlPattern = (formCfg["urlPattern"] as? String)?.trim()?.ifEmpty { "search" } ?: "search"
        val fingerprint = "submitForm:$urlPattern:" +
            placeholders.entries.sortedBy { it.key }.joinToString("&") { "${it.key}=${it.value}" }

        return executeListOperation(
            request = request,
            snapshot = snapshot,
            cancellationSignal = cancellationSignal,
            basePatternKey = urlPattern,
            queryFingerprint = fingerprint,
            placeholders = placeholders,
        )
    }

    private fun executeDetail(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
        chaptersOnly: Boolean,
    ): SourceEngineReply {
        val contentId = (request.params["contentId"] as? String)?.trim().orEmpty()
        if (contentId.isEmpty()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "${request.operation} requires non-empty contentId",
            )
        }

        val language = (request.params["language"] as? String)?.trim().orEmpty()
        val scanGroup = (request.params["scanGroup"] as? String)?.trim().orEmpty()
        val volume = (request.params["volume"] as? String)?.trim().orEmpty()
        val fingerprint = if (chaptersOnly) "chapters:$contentId:$language:$scanGroup:$volume" else ""
        val page = if (chaptersOnly) {
            resolvePage(request, fingerprint) ?: return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_CONTINUATION,
                retryable = false,
                diagnostics = "Stale or lane-mismatched continuation token",
            )
        } else {
            1
        }

        val transport = httpTransport
        val baseUrl = (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        val detailUrl = HtmlDetailExtractor.resolveDetailUrl(snapshot.config, contentId, baseUrl)
        @Suppress("UNCHECKED_CAST")
        val detailCfg = ((snapshot.config["scraper"] as? Map<*, *>)
            ?.get("selectors") as? Map<*, *>)
            ?.get("detail") as? Map<String, Any?>

        if (detailCfg == null &&
            transport != null &&
            RestSourceExtractor.hasApiBlock(snapshot.config)
        ) {
            val headers = extractHeaders(snapshot.config)
            applyRateLimitIfNeeded(request.sourceId, snapshot.config, cancellationSignal)
            return if (chaptersOnly) {
                RestSourceExtractor.executeChapters(
                    request = request,
                    snapshot = snapshot,
                    cancellationSignal = cancellationSignal,
                    transport = transport,
                    baseHeaders = headers,
                    contentId = contentId,
                    page = page,
                    queryFingerprint = fingerprint,
                    requestedLanguage = language.takeIf { it.isNotEmpty() },
                    requestedScanGroup = scanGroup.takeIf { it.isNotEmpty() },
                )
            } else {
                RestSourceExtractor.executeDetail(
                    request = request,
                    snapshot = snapshot,
                    cancellationSignal = cancellationSignal,
                    transport = transport,
                    baseHeaders = headers,
                    contentId = contentId,
                )
            }
        }

        if (transport == null || baseUrl.isEmpty() || detailUrl == null || detailCfg == null) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "Operation '${request.operation}' is not enrolled on native engine",
            )
        }

        val headers = extractHeaders(snapshot.config)
        applyRateLimitIfNeeded(request.sourceId, snapshot.config, cancellationSignal)
        if (cancellationSignal.isCancelled) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                diagnostics = "Request cancelled",
            )
        }

        val response = try {
            transport.get(SourceHttpRequest(detailUrl, headers), cancellationSignal)
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val effectiveBaseUrl = extractOrigin(response.finalUrl) ?: baseUrl
        if (!chaptersOnly) {
            val secondaryReply = HtmlDetailExtractor.tryExtractSecondary(
                requestId = request.requestId,
                sourceId = request.sourceId,
                contentId = contentId,
                pageUrl = response.finalUrl,
                effectiveBaseUrl = effectiveBaseUrl,
                pageBody = response.body,
                baseHeaders = headers,
                detailConfig = detailCfg,
                transport = transport,
                cancellationSignal = cancellationSignal,
            )
            if (secondaryReply != null) {
                return secondaryReply
            }
        }

        return HtmlDetailExtractor.extractStatic(
            requestId = request.requestId,
            sourceId = request.sourceId,
            configRevision = request.configRevision,
            contentId = contentId,
            effectiveBaseUrl = effectiveBaseUrl,
            html = response.body,
            detailConfig = detailCfg,
            requestedLanguage = language.takeIf { it.isNotEmpty() },
            requestedScanGroup = scanGroup.takeIf { it.isNotEmpty() },
            requestedVolume = volume.takeIf { it.isNotEmpty() },
            currentPage = page,
            chaptersOnly = chaptersOnly,
            queryFingerprint = fingerprint,
        )
    }

    private fun executeReader(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
    ): SourceEngineReply {
        val chapterId = (request.params["chapterId"] as? String)?.trim().orEmpty()
        if (chapterId.isEmpty()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "reader requires non-empty chapterId",
            )
        }

        val transport = httpTransport
        val baseUrl = (snapshot.config["baseUrl"] as? String)?.trim()?.trimEnd('/').orEmpty()
        val chapterUrl = HtmlReaderExtractor.resolveChapterUrl(snapshot.config, chapterId, baseUrl)
        @Suppress("UNCHECKED_CAST")
        val readerCfg = ((snapshot.config["scraper"] as? Map<*, *>)
            ?.get("selectors") as? Map<*, *>)
            ?.get("reader") as? Map<String, Any?>

        if (readerCfg == null &&
            transport != null &&
            RestSourceExtractor.hasApiBlock(snapshot.config)
        ) {
            val headers = extractHeaders(snapshot.config)
            applyRateLimitIfNeeded(request.sourceId, snapshot.config, cancellationSignal)
            return RestSourceExtractor.executeReader(
                request = request,
                snapshot = snapshot,
                cancellationSignal = cancellationSignal,
                transport = transport,
                baseHeaders = headers,
                chapterId = chapterId,
            )
        }

        if (transport == null || baseUrl.isEmpty() || chapterUrl == null || readerCfg == null) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "Operation 'reader' is not enrolled on native engine",
            )
        }

        val headers = extractHeaders(snapshot.config)
        applyRateLimitIfNeeded(request.sourceId, snapshot.config, cancellationSignal)
        if (cancellationSignal.isCancelled) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                diagnostics = "Request cancelled",
            )
        }

        val response = try {
            transport.get(SourceHttpRequest(chapterUrl, headers), cancellationSignal)
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        val effectiveBaseUrl = extractOrigin(response.finalUrl) ?: baseUrl
        return HtmlReaderExtractor.extract(
            requestId = request.requestId,
            chapterId = chapterId,
            pageUrl = response.finalUrl,
            effectiveBaseUrl = effectiveBaseUrl,
            pageBody = response.body,
            baseHeaders = headers,
            readerConfig = readerCfg,
            transport = transport,
            cancellationSignal = cancellationSignal,
        )
    }

    private fun resolveTagPatternKey(config: Map<String, Any?>, tagType: String): String {
        return when (tagType) {
            "genre" -> if (HtmlHomeExtractor.resolvePattern(config, "genreSearch") != null) "genreSearch" else "tagSearch"
            "author" -> if (HtmlHomeExtractor.resolvePattern(config, "authorSearch") != null) "authorSearch" else "tagSearch"
            "artist" -> if (HtmlHomeExtractor.resolvePattern(config, "artistSearch") != null) "artistSearch" else "tagSearch"
            else -> "tagSearch"
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun resolveSearchFormConfig(config: Map<String, Any?>): Map<String, Any?>? {
        val top = config["searchForm"] as? Map<String, Any?>
        if (top != null) return top
        val scraper = config["scraper"] as? Map<String, Any?> ?: return null
        return scraper["searchForm"] as? Map<String, Any?>
    }

    private fun resolvePage(request: SourceEngineRequest, expectedQueryFingerprint: String): Int? {
        val rawToken = request.params["pageToken"]
        if (rawToken != null) {
            val tokenStr = rawToken as? String ?: return null
            val cursor = SourceContinuation.decodeAndValidate(
                token = tokenStr,
                expectedSourceId = request.sourceId,
                expectedRevision = request.configRevision,
                expectedOperation = request.operation,
                expectedQueryFingerprint = expectedQueryFingerprint,
            ) ?: return null
            return cursor.page
        }
        val rawPage = request.params["page"]
        if (rawPage is Number) {
            val p = rawPage.toInt()
            if (p >= 1) return p
        }
        return 1
    }

    private fun extractHeaders(config: Map<String, Any?>): Map<String, String> {
        val network = config["network"] as? Map<*, *> ?: return emptyMap()
        val rawHeaders = network["headers"] as? Map<*, *> ?: return emptyMap()
        val result = LinkedHashMap<String, String>(rawHeaders.size)
        for ((k, v) in rawHeaders) {
            if (k is String && v is String && k.isNotBlank()) {
                result[k] = v
            }
        }
        return result
    }

    private fun applyRateLimitIfNeeded(
        sourceId: String,
        config: Map<String, Any?>,
        cancellationSignal: EngineCancellationSignal,
    ) {
        val network = config["network"] as? Map<*, *> ?: return
        val rateLimit = network["rateLimit"] as? Map<*, *> ?: return
        if (rateLimit["enabled"] != true) return
        val rps = (rateLimit["requestsPerSecond"] as? Number)?.toDouble() ?: return
        if (rps <= 0.0) return

        val minIntervalMs = (1000.0 / rps).toLong().coerceAtLeast(1L)
        while (!cancellationSignal.isCancelled) {
            val now = System.currentTimeMillis()
            val prev = lastRequestTimestampMs[sourceId] ?: 0L
            val waitMs = (prev + minIntervalMs) - now
            if (waitMs <= 0L) {
                if (prev == 0L) {
                    if (lastRequestTimestampMs.putIfAbsent(sourceId, now) == null) return
                } else {
                    if (lastRequestTimestampMs.replace(sourceId, prev, now)) return
                }
            } else {
                try {
                    Thread.sleep(waitMs.coerceAtMost(250L))
                } catch (_: InterruptedException) {
                    return
                }
            }
        }
    }

    private fun extractOrigin(url: String): String? {
        return runCatching {
            val uri = URI(url)
            val scheme = uri.scheme ?: return null
            val host = uri.host ?: return null
            if (uri.port > 0) "$scheme://$host:${uri.port}" else "$scheme://$host"
        }.getOrNull()
    }

    companion object {
        private val SUPPORTED_OPERATIONS = setOf(
            "home",
            "tagFeed",
            "search",
            "searchForm",
            "submitForm",
            "detail",
            "chapters",
            "reader",
        )
    }
}
