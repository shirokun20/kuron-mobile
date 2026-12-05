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
    private val browserFetcher: SourceBrowserSessionFetcher? = AndroidWebViewSessionFetcher(),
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
        extraQueryParams: Map<String, List<String>> = emptyMap(),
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
        val method = (pattern["method"] as? String)?.trim()?.uppercase()
        if (method == "POST") {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = "POST list pattern '$patternKey' is not supported on native engine",
            )
        }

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
        val resolvedPath = resolveTemplateAndExtraQuery(
            urlTemplate = urlTemplate,
            page = page,
            placeholders = effectivePlaceholders,
            extraQueryParams = extraQueryParams,
        ) ?: return SourceEngineReply.error(
            requestId = request.requestId,
            code = SourceEngineErrorCode.UNSUPPORTED,
            retryable = false,
            diagnostics = "Repeated values cannot target a single template placeholder",
        )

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

        val sessionContext = request.params["sessionContext"] as? Map<*, *>
        val sessionUserAgent = (sessionContext?.get("userAgent") as? String)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val effectiveHeaders = if (sessionUserAgent != null) {
            LinkedHashMap(headers).apply {
                keys.firstOrNull { it.equals("User-Agent", ignoreCase = true) }?.let { remove(it) }
                put("User-Agent", sessionUserAgent)
            }
        } else {
            headers
        }

        val capturedUrl = (sessionContext?.get("capturedUrl") as? String)?.trim()
        val capturedRevision = (sessionContext?.get("configRevision") as? String)?.trim()
        val capturedFingerprint = (sessionContext?.get("queryFingerprint") as? String)?.trim()
        val isStaleCapturedContext =
            (!capturedUrl.isNullOrEmpty() && capturedUrl != requestUrl) ||
                (!capturedRevision.isNullOrEmpty() && capturedRevision != snapshot.configRevision) ||
                (!capturedFingerprint.isNullOrEmpty() && capturedFingerprint != queryFingerprint)

        val capturedHtml = if (isStaleCapturedContext) {
            null
        } else {
            (sessionContext?.get("capturedHtml") as? String)
                ?.takeIf { it.isNotBlank() && it.length <= MAX_CAPTURED_SUBMIT_HTML_CHARS }
        }
        if (capturedHtml != null) {
            if (CloudflareSessionSupport.isChallengeHtml(capturedHtml)) {
                return SourceEngineReply.error(
                    requestId = request.requestId,
                    code = SourceEngineErrorCode.AUTH_REQUIRED,
                    retryable = false,
                    diagnostics = "Captured HTML is still a Cloudflare challenge",
                    recoveryUrl = safeRecoveryUrl(request.operation, requestUrl, baseUrl),
                )
            }
            return HtmlHomeExtractor.extract(
                requestId = request.requestId,
                sourceId = request.sourceId,
                configRevision = snapshot.configRevision,
                operation = request.operation,
                currentPage = page,
                effectiveBaseUrl = extractOrigin(requestUrl) ?: baseUrl,
                html = capturedHtml,
                config = snapshot.config,
                patternKey = patternKey,
                queryFingerprint = queryFingerprint,
            )
        }

        val response = try {
            transport.get(
                SourceHttpRequest(url = requestUrl, headers = effectiveHeaders),
                cancellationSignal,
            )
        } catch (e: SourceHttpException) {
            val canAttemptBrowserSession =
                e.errorCode == SourceEngineErrorCode.AUTH_REQUIRED &&
                    request.operation in BROWSER_SESSION_OPERATIONS &&
                    CloudflareSessionSupport.hasCloudflareBypassEnabled(snapshot.config) &&
                    CloudflareSessionSupport.isSameOriginUrl(requestUrl, baseUrl) &&
                    browserFetcher != null &&
                    browserFetcher.hasClearanceCookie(
                        url = requestUrl,
                        clearanceCookieName = CloudflareSessionSupport.resolveClearanceCookieName(snapshot.config),
                    )
            if (!canAttemptBrowserSession) {
                return SourceEngineReply.error(
                    requestId = request.requestId,
                    code = e.errorCode,
                    retryable = e.retryable,
                    diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
                    recoveryUrl = if (e.errorCode == SourceEngineErrorCode.AUTH_REQUIRED) {
                        safeRecoveryUrl(request.operation, requestUrl, baseUrl)
                    } else {
                        null
                    },
                )
            }
            try {
                browserFetcher!!.fetchPage(
                    url = requestUrl,
                    baseUrl = baseUrl,
                    userAgent = sessionUserAgent,
                    cancellationSignal = cancellationSignal,
                )
            } catch (browserError: SourceHttpException) {
                return SourceEngineReply.error(
                    requestId = request.requestId,
                    code = browserError.errorCode,
                    retryable = browserError.retryable,
                    diagnostics = SourceEngineCodec.safeDiagnostics(browserError.safeDiagnostics),
                    recoveryUrl = if (browserError.errorCode == SourceEngineErrorCode.AUTH_REQUIRED) {
                        safeRecoveryUrl(request.operation, requestUrl, baseUrl)
                    } else {
                        null
                    },
                )
            }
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

        val rawValues = request.params["values"] as? Map<*, *>
        if (rawValues != null && rawValues.isNotEmpty()) {
            val formCfg = resolveSearchFormConfig(snapshot.config)
            if (formCfg != null) {
                val parsed = parseFormParams(formCfg, rawValues, validate = false)
                if (parsed.unsupportedDiagnostics != null) {
                    return SourceEngineReply.error(
                        requestId = request.requestId,
                        code = SourceEngineErrorCode.UNSUPPORTED,
                        retryable = false,
                        diagnostics = parsed.unsupportedDiagnostics,
                    )
                }
                val urlPattern = (formCfg["urlPattern"] as? String)?.trim()?.ifEmpty { "search" } ?: "search"
                val fingerprint = "search:$query:$sort:$tagType:$tag:${buildFormFingerprint(parsed.orderedQueryParams)}"
                return executeListOperation(
                    request = request,
                    snapshot = snapshot,
                    cancellationSignal = cancellationSignal,
                    basePatternKey = urlPattern,
                    queryFingerprint = fingerprint,
                    placeholders = parsed.placeholders,
                    extraQueryParams = parsed.orderedQueryParams,
                )
            }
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
        val parsed = parseFormParams(formCfg, values, validate = true)
        if (parsed.unsupportedDiagnostics != null) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.UNSUPPORTED,
                retryable = false,
                diagnostics = parsed.unsupportedDiagnostics,
            )
        }

        if (parsed.fieldErrors.isNotEmpty()) {
            return SourceEngineReply.ok(
                requestId = request.requestId,
                data = mapOf(
                    "valid" to false,
                    "fieldErrors" to parsed.fieldErrors,
                ),
            )
        }

        val urlPattern = (formCfg["urlPattern"] as? String)?.trim()?.ifEmpty { "search" } ?: "search"
        val fingerprint = "submitForm:$urlPattern:${buildFormFingerprint(parsed.orderedQueryParams)}"
        return executeListOperation(
            request = request,
            snapshot = snapshot,
            cancellationSignal = cancellationSignal,
            basePatternKey = urlPattern,
            queryFingerprint = fingerprint,
            placeholders = parsed.placeholders,
            extraQueryParams = parsed.orderedQueryParams,
        )
    }

    private data class ParsedFormParams(
        val fieldErrors: Map<String, String>,
        val placeholders: Map<String, String>,
        val orderedQueryParams: Map<String, List<String>>,
        val unsupportedDiagnostics: String? = null,
    )

    private fun parseFormParams(
        formCfg: Map<String, Any?>,
        values: Map<*, *>,
        validate: Boolean,
    ): ParsedFormParams {
        @Suppress("UNCHECKED_CAST")
        val paramsCfg = formCfg["params"] as? Map<String, Any?> ?: emptyMap()
        val fieldErrors = LinkedHashMap<String, String>()
        val placeholders = LinkedHashMap<String, String>()
        val orderedQueryParams = LinkedHashMap<String, List<String>>()

        for ((fieldId, rawDef) in paramsCfg) {
            @Suppress("UNCHECKED_CAST")
            val def = rawDef as? Map<String, Any?> ?: continue
            val fieldType = (def["type"] as? String)?.trim()?.lowercase() ?: "text"
            if (fieldType == "page") continue

            val queryParam = (def["queryParam"] as? String)?.trim()
            val rawValue = when {
                values.containsKey(fieldId) -> values[fieldId]
                !queryParam.isNullOrEmpty() && values.containsKey(queryParam) -> values[queryParam]
                else -> null
            }

            var invalidElement = false
            val extractedValues: List<String> = when (rawValue) {
                null -> emptyList()
                is List<*> -> rawValue.mapNotNull { item ->
                    if (item is Map<*, *> || item is List<*>) {
                        invalidElement = true
                        null
                    } else {
                        item?.toString()?.trim()?.takeIf { it.isNotEmpty() }
                    }
                }
                is Map<*, *> -> {
                    invalidElement = true
                    emptyList()
                }
                else -> {
                    val str = rawValue.toString().trim()
                    if (str.isEmpty()) emptyList() else listOf(str)
                }
            }

            if (invalidElement) {
                fieldErrors[fieldId] = "Invalid field value"
                continue
            }

            val fieldPattern = (def["urlPattern"] as? String)?.trim()
            if (!fieldPattern.isNullOrEmpty() && extractedValues.isNotEmpty()) {
                return ParsedFormParams(
                    fieldErrors = emptyMap(),
                    placeholders = emptyMap(),
                    orderedQueryParams = emptyMap(),
                    unsupportedDiagnostics = "Field-level urlPattern '$fieldPattern' on '$fieldId' is not supported",
                )
            }

            if (validate) {
                if (def["required"] == true && extractedValues.isEmpty()) {
                    fieldErrors[fieldId] = "Required field"
                    continue
                }
                if (extractedValues.size > 1 && !supportsMultipleValues(def, fieldType, queryParam)) {
                    fieldErrors[fieldId] = "Multiple values are not supported for this field"
                    continue
                }
                if (extractedValues.isNotEmpty()) {
                    val minVal = (def["min"] as? Number)?.toDouble()
                    val maxVal = (def["max"] as? Number)?.toDouble()
                    if (minVal != null || maxVal != null) {
                        var numericError: String? = null
                        for (strValue in extractedValues) {
                            val num = strValue.toDoubleOrNull()
                            if (num == null) {
                                numericError = "Expected numeric value"
                                break
                            }
                            if (minVal != null && num < minVal) {
                                numericError = "Must be >= $minVal"
                                break
                            }
                            if (maxVal != null && num > maxVal) {
                                numericError = "Must be <= $maxVal"
                                break
                            }
                        }
                        if (numericError != null) {
                            fieldErrors[fieldId] = numericError
                            continue
                        }
                    }
                }
            }

            if (extractedValues.isNotEmpty()) {
                placeholders[fieldId] = extractedValues.first()
                if (!queryParam.isNullOrEmpty()) {
                    placeholders[queryParam] = extractedValues.first()
                    orderedQueryParams[queryParam] = extractedValues
                } else {
                    orderedQueryParams[fieldId] = extractedValues
                }
            }
        }

        return ParsedFormParams(
            fieldErrors = fieldErrors,
            placeholders = placeholders,
            orderedQueryParams = orderedQueryParams,
        )
    }

    private fun supportsMultipleValues(
        def: Map<String, Any?>,
        fieldType: String,
        queryParam: String?,
    ): Boolean {
        val joinMode = (def["joinMode"] as? String)?.trim()
        if (!joinMode.isNullOrEmpty()) return false
        if (fieldType == "checkbox" || fieldType == "tag") return true
        if (queryParam != null && queryParam.endsWith("[]")) return true
        val ui = def["ui"] as? Map<*, *>
        if (ui?.get("multi") == true) return true
        if (def["multiInput"] == true) return true
        return false
    }

    private fun buildFormFingerprint(orderedQueryParams: Map<String, List<String>>): String {
        return orderedQueryParams.entries
            .sortedBy { it.key }
            .joinToString("&") { (key, vals) ->
                val encodedVals = vals.joinToString(",") {
                    URLEncoder.encode(it, StandardCharsets.UTF_8.name())
                }
                "$key=[$encodedVals]"
            }
    }

    private fun resolveTemplateAndExtraQuery(
        urlTemplate: String,
        page: Int,
        placeholders: Map<String, String>,
        extraQueryParams: Map<String, List<String>>,
    ): String? {
        val qIdx = urlTemplate.indexOf('?')
        val templatePath = if (qIdx >= 0) urlTemplate.substring(0, qIdx) else urlTemplate
        val templateQuery = if (qIdx >= 0 && qIdx + 1 < urlTemplate.length) {
            urlTemplate.substring(qIdx + 1)
        } else {
            ""
        }

        val consumedKeys = HashSet<String>()
        val placeholderRegex = Regex("""\{([A-Za-z0-9_.-]+)\}""")

        for (match in placeholderRegex.findAll(templatePath)) {
            val key = match.groupValues[1]
            if (key != "page") {
                if ((extraQueryParams[key]?.size ?: 0) > 1) return null
                consumedKeys.add(key)
            }
        }
        if (templateQuery.isNotEmpty()) {
            for (pair in templateQuery.split('&')) {
                if (pair.isEmpty()) continue
                val eqIdx = pair.indexOf('=')
                val paramKey = if (eqIdx >= 0) pair.substring(0, eqIdx) else pair
                val rawVal = if (eqIdx >= 0) pair.substring(eqIdx + 1) else ""
                for (match in placeholderRegex.findAll(rawVal)) {
                    val placeholderKey = match.groupValues[1]
                    if (placeholderKey != "page") {
                        if ((extraQueryParams[paramKey]?.size ?: 0) > 1 ||
                            (extraQueryParams[placeholderKey]?.size ?: 0) > 1
                        ) {
                            return null
                        }
                        consumedKeys.add(placeholderKey)
                        if (paramKey.isNotEmpty()) consumedKeys.add(paramKey)
                    }
                }
            }
        }

        var resolvedPath = urlTemplate.replace("{page}", page.toString())
        for ((key, value) in placeholders) {
            val encoded = if (key == "tag") value else URLEncoder.encode(value, StandardCharsets.UTF_8.name())
            resolvedPath = resolvedPath.replace("{$key}", encoded)
        }
        // Avoid %7Bquery%7D / %7Btag%7D leaks when optional template slots are omitted.
        resolvedPath = resolvedPath.replace("{query}", "").replace("{tag}", "")

        if (extraQueryParams.isEmpty()) {
            return resolvedPath
        }

        val pageKeys = setOf("page", "paged", "p")
        val extraParts = ArrayList<String>()
        for ((rawKey, values) in extraQueryParams) {
            if (rawKey.isEmpty() || rawKey in consumedKeys || rawKey in pageKeys) continue
            for (i in values.indices) {
                val outKey = if (page > 1 && rawKey.endsWith("[]")) {
                    "${rawKey.dropLast(2)}[$i]"
                } else {
                    rawKey
                }
                val encodedVal = URLEncoder.encode(values[i], StandardCharsets.UTF_8.name())
                    .replace("+", "%20")
                extraParts.add("$outKey=$encodedVal")
            }
        }

        if (extraParts.isEmpty()) {
            return resolvedPath
        }
        val sep = if (resolvedPath.contains('?')) '&' else '?'
        return "$resolvedPath$sep${extraParts.joinToString("&")}"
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
            request.sourceId == "ehentai" &&
            !chaptersOnly &&
            transport != null &&
            baseUrl.isNotEmpty()
        ) {
            return executeEhentaiDetail(
                request = request,
                snapshot = snapshot,
                cancellationSignal = cancellationSignal,
                transport = transport,
                baseUrl = baseUrl,
                contentId = contentId,
                resolvedDetailUrl = detailUrl,
            )
        }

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
                    requestedVolume = volume.takeIf { it.isNotEmpty() },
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

        if (request.sourceId == "ehentai" && transport != null && baseUrl.isNotEmpty()) {
            val partId = EhentaiPartSemantics.parsePartId(chapterId)
            if (partId != null) {
                return executeEhentaiPartReader(
                    request = request,
                    snapshot = snapshot,
                    cancellationSignal = cancellationSignal,
                    transport = transport,
                    baseUrl = baseUrl,
                    partId = partId,
                )
            }
        }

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
                beforeNextRequest = { signal ->
                    applyRateLimitIfNeeded(request.sourceId, snapshot.config, signal)
                },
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
        val imageHeaders = extractImageHeaders(snapshot.config, headers)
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
            baseHeaders = imageHeaders,
            readerConfig = readerCfg,
            transport = transport,
            cancellationSignal = cancellationSignal,
            chapterUrlTemplate = HtmlReaderExtractor.resolveChapterTemplate(snapshot.config),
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

    private fun extractImageHeaders(
        config: Map<String, Any?>,
        baseHeaders: Map<String, String>,
    ): Map<String, String> {
        val network = config["network"] as? Map<*, *> ?: return baseHeaders
        val rawImageHeaders = network["imageHeaders"] as? Map<*, *> ?: return baseHeaders
        if (rawImageHeaders.isEmpty()) return baseHeaders
        val merged = LinkedHashMap<String, String>(baseHeaders)
        for ((k, v) in rawImageHeaders) {
            if (k is String && v is String && k.isNotBlank()) {
                merged[k] = v
            }
        }
        return merged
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

    private fun executeEhentaiPartReader(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseUrl: String,
        partId: EhentaiPartSemantics.PartId,
    ): SourceEngineReply {
        val galleryUrl = EhentaiPartSemantics.buildCanonicalRequestUrl(
            baseUrl = baseUrl,
            gid = partId.gid,
            token = partId.token,
            page = partId.page,
        )
        val headers = extractHeaders(snapshot.config)
        val imageHeaders = extractImageHeaders(snapshot.config, headers)
        applyRateLimitIfNeeded(request.sourceId, snapshot.config, cancellationSignal)
        if (cancellationSignal.isCancelled) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                diagnostics = "Request cancelled",
            )
        }

        val galleryHtml = try {
            transport.get(SourceHttpRequest(galleryUrl, headers), cancellationSignal).body
        } catch (e: SourceHttpException) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }

        return try {
            EhentaiPartReaderResolver.resolve(
                input = EhentaiPartReaderResolver.ResolveInput(
                    requestId = request.requestId,
                    partId = partId.encoded,
                    partHtml = galleryHtml,
                    baseUrl = baseUrl,
                    globalHeaders = imageHeaders,
                ),
                cancellationSignal = cancellationSignal,
                readPageHtml = { pageUrl ->
                    transport.get(SourceHttpRequest(pageUrl, headers), cancellationSignal).body
                },
            )
        } catch (e: SourceHttpException) {
            SourceEngineReply.error(
                requestId = request.requestId,
                code = e.errorCode,
                retryable = e.retryable,
                diagnostics = SourceEngineCodec.safeDiagnostics(e.safeDiagnostics),
            )
        }
    }

    private fun executeEhentaiDetail(
        request: SourceEngineRequest,
        snapshot: SourceConfigSnapshot,
        cancellationSignal: EngineCancellationSignal,
        transport: SourceHttpTransport,
        baseUrl: String,
        contentId: String,
        resolvedDetailUrl: String?,
    ): SourceEngineReply {
        val identity = EhentaiPartSemantics.extractGalleryIdentity(contentId)
        val detailUrl = resolvedDetailUrl ?: identity?.let {
            EhentaiPartSemantics.buildCanonicalRequestUrl(
                baseUrl = baseUrl,
                gid = it.gid,
                token = it.token,
                page = 0,
            )
        }
        if (detailUrl.isNullOrBlank()) {
            return SourceEngineReply.error(
                requestId = request.requestId,
                code = SourceEngineErrorCode.INVALID_REQUEST,
                retryable = false,
                diagnostics = "Invalid E-Hentai gallery identity",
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

        return when (val extracted = EhentaiPartHtmlExtractor.extractParts(contentId, response.body)) {
            is EhentaiPartHtmlExtractor.ExtractionResult.ParseFailure -> SourceEngineReply.error(
                requestId = request.requestId,
                code = extracted.errorCode,
                retryable = false,
                diagnostics = extracted.reason,
            )
            is EhentaiPartHtmlExtractor.ExtractionResult.Success -> {
                val title = extractEhentaiTitle(response.body) ?: contentId
                val coverUrl = extractEhentaiCoverUrl(response.body)
                val uploadDate = extractEhentaiUploadDate(response.body)
                val uploader = extractEhentaiUploader(response.body)
                val data = LinkedHashMap<String, Any?>(8).apply {
                    put("id", extracted.identity.pathKey)
                    put("sourceId", request.sourceId)
                    put("title", title)
                    if (!coverUrl.isNullOrBlank()) put("coverUrl", coverUrl)
                    if (!uploadDate.isNullOrBlank()) put("uploadDate", uploadDate)
                    if (!uploader.isNullOrBlank()) {
                        put(
                            "classifications",
                            listOf(
                                mapOf(
                                    "kind" to "uploader",
                                    "label" to uploader,
                                    "sourceKey" to uploader,
                                ),
                            ),
                        )
                    }
                    put("pageCount", extracted.resolvedPageCount)
                    put("chapters", extracted.toChapterWireMaps())
                }
                SourceEngineReply.ok(request.requestId, data)
            }
        }
    }

    private fun extractEhentaiTitle(html: String): String? {
        for (id in listOf("gn", "gj")) {
            val match = Regex(
                """<h1[^>]*id=["']$id["'][^>]*>(.*?)</h1>""",
                setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
            ).find(html)
            val text = match?.groupValues?.getOrNull(1)
                ?.replace(Regex("<[^>]+>"), "")
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
            if (text != null) return text
        }
        return null
    }

    private fun extractEhentaiCoverUrl(html: String): String? {
        val gd1Match = Regex(
            """id=["']gd1["'][^>]*>.*?url\((["']?)([^"')]+)\1\)""",
            setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
        ).find(html)?.groupValues?.getOrNull(2)?.trim()?.takeIf { it.isNotEmpty() }
        if (gd1Match != null) return gd1Match

        return Regex(
            """id=["']gd1["'][^>]*>.*?<img[^>]*src=["']([^"']+)["']""",
            setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
        ).find(html)?.groupValues?.getOrNull(1)?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun extractEhentaiUploadDate(html: String): String? {
        val match = Regex(
            """<td[^>]*class=["'][^"']*\bgdt2\b[^"']*["'][^>]*>\s*(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2})""",
            RegexOption.IGNORE_CASE,
        ).find(html) ?: return null
        val (y, m, d, hh, mm) = match.destructured
        return "$y-$m-${d}T$hh:$mm:00"
    }

    private fun extractEhentaiUploader(html: String): String? {
        val match = Regex(
            """<div[^>]*id=["']gdn["'][^>]*>\s*<a[^>]*>([\s\S]*?)</a>""",
            RegexOption.IGNORE_CASE,
        ).find(html) ?: return null
        return match.groupValues[1]
            .replace(Regex("<[^>]+>"), "")
            .trim()
            .takeIf { it.isNotEmpty() }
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

    private fun safeRecoveryUrl(
        operation: String,
        requestUrl: String,
        baseUrl: String,
    ): String? {
        if (operation !in BROWSER_SESSION_OPERATIONS) return null
        return if (CloudflareSessionSupport.isSameOriginUrl(requestUrl, baseUrl)) {
            requestUrl
        } else {
            null
        }
    }

    companion object {
        private const val MAX_CAPTURED_SUBMIT_HTML_CHARS = 8_000_000
        private val BROWSER_SESSION_OPERATIONS = setOf("submitForm", "search")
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
