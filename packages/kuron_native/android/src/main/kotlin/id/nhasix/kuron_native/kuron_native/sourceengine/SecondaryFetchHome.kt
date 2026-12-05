package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import org.json.JSONArray
import org.json.JSONObject

/**
 * Config-driven two-step fetch (`secondaryFetch`) for Home list surfaces,
 * matching `packages/kuron_generic/lib/src/parsers/secondary_fetch.dart` and
 * `generic_scraper_adapter.dart`.
 */
object SecondaryFetchHome {

    private const val DEFAULT_TOKEN_PATTERN = """payloadKey\D{0,8}([lmc]_[a-f0-9]+)"""
    private val WHITESPACE_REGEX = Regex("""\s+""")

    fun tryFetchAndExtract(
        requestId: String,
        sourceId: String,
        configRevision: String,
        operation: String,
        currentPage: Int,
        pageUrl: String,
        effectiveBaseUrl: String,
        pageBody: String,
        baseHeaders: Map<String, String>,
        listConfig: Map<String, Any?>,
        transport: SourceHttpTransport,
        cancellationSignal: EngineCancellationSignal,
        queryFingerprint: String = "",
        extra: Map<String, String> = emptyMap(),
    ): SourceEngineReply? {
        @Suppress("UNCHECKED_CAST")
        val spec = listConfig["secondaryFetch"] as? Map<String, Any?> ?: return null
        if (spec["enabled"] == false) return null

        val urlTemplate = ((spec["url"] as? String) ?: (spec["secondaryUrlTemplate"] as? String))
            ?.trim()
            .orEmpty()
        if (urlTemplate.isEmpty()) return null

        val tokenPattern = ((spec["tokenPattern"] as? String) ?: (spec["tokenRegex"] as? String))
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: DEFAULT_TOKEN_PATTERN

        val token = extractToken(pageBody, tokenPattern) ?: return null
        if (cancellationSignal.isCancelled) return cancelledReply(requestId)

        val origin = effectiveBaseUrl.trimEnd('/')
        val encodedKey = URLEncoder.encode(token, StandardCharsets.UTF_8.name())
        var targetUrl = urlTemplate
        for ((k, v) in extra) {
            targetUrl = targetUrl.replace("{$k}", v)
        }
        targetUrl = targetUrl
            .replace("{page}", currentPage.toString())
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
            transport.get(
                SourceHttpRequest(url = targetUrl, headers = headers),
                cancellationSignal,
            )
        } catch (e: SourceHttpException) {
            if (e.errorCode == SourceEngineErrorCode.CANCELLED || cancellationSignal.isCancelled) {
                return cancelledReply(requestId)
            }
            // Expired key / 404 / transient secondary failure falls back to static DOM.
            return null
        }

        val payloadPath = (spec["payloadPath"] as? String)?.trim().orEmpty()
        val decodeKey = (spec["decodeKey"] as? String)?.takeIf { it.isNotEmpty() }
        val rootJson = decodeBody(response.body, payloadPath, decodeKey) ?: return null

        val itemsPath = (spec["itemsPath"] as? String)?.trim() ?: "items"
        @Suppress("UNCHECKED_CAST")
        val itemFields = spec["itemFields"] as? Map<String, Any?> ?: emptyMap()
        val items = extractItems(
            root = rootJson,
            payloadPath = payloadPath,
            itemsPath = itemsPath,
            itemFields = itemFields,
            sourceId = sourceId,
            effectiveBaseUrl = origin,
        )

        @Suppress("UNCHECKED_CAST")
        val paginationPaths = spec["pagination"] as? Map<String, Any?> ?: emptyMap()
        val pagination = extractPagination(rootJson, payloadPath, paginationPaths)

        if (items.isEmpty() && !pagination.containsKey("total")) {
            return null
        }

        val page = pagination["page"] ?: currentPage
        val totalPages = pagination["lastPage"] ?: pagination["totalPages"]
        val hasNext = if (totalPages != null) page < totalPages else items.isNotEmpty()
        val nextToken = if (hasNext) {
            SourceContinuation.encode(
                sourceId = sourceId,
                configRevision = configRevision,
                operation = operation,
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
            pagination["total"]?.let { put("totalItems", it) }
        }

        return SourceEngineReply.ok(
            requestId = requestId,
            data = mapOf(
                "items" to items,
                "pagination" to paginationMap,
            ),
        )
    }

    internal fun decodeObfuscated(body: String, key: String): String {
        if (key.isEmpty()) return body
        val out = StringBuilder(body.length)
        for (i in body.indices) {
            val code = body[i].code - 0x4E00
            if (code < 0) continue
            out.append((code xor key[i % key.length].code).toChar())
        }
        return out.toString()
    }

    private fun extractToken(body: String, pattern: String): String? {
        return try {
            val match = Regex(pattern).find(body) ?: return null
            if (match.groupValues.size > 1) match.groupValues[1] else match.value
        } catch (_: Exception) {
            null
        }
    }

    private fun decodeBody(
        body: String,
        payloadPath: String,
        decodeKey: String?,
    ): JSONObject? {
        val root = runCatching { JSONObject(body) }.getOrNull() ?: return null
        if (payloadPath.isEmpty()) return root

        val target = resolvePath(root, payloadPath) ?: return null
        if (target is JSONObject || target is JSONArray) return root
        if (target !is String) return null

        var payload = target.trim()
        if (payload.isEmpty()) return null
        if (decodeKey != null) {
            payload = decodeObfuscated(payload, decodeKey)
        }
        val inner: Any = runCatching { JSONObject(payload) }.getOrNull()
            ?: runCatching { JSONArray(payload) }.getOrNull()
            ?: return null
        assignPath(root, payloadPath, inner)
        return root
    }

    private fun extractItems(
        root: JSONObject,
        payloadPath: String,
        itemsPath: String,
        itemFields: Map<String, Any?>,
        sourceId: String,
        effectiveBaseUrl: String,
    ): List<Map<String, Any?>> {
        val base = baseFor(root, payloadPath, itemsPath)
        val raw = when {
            base is JSONArray -> base
            itemsPath.isEmpty() -> base
            else -> resolvePath(base, itemsPath) ?: (payloadOf(root) as? JSONArray)
        }
        val array = (raw as? JSONArray) ?: return emptyList()
        val items = ArrayList<Map<String, Any?>>(array.length())
        for (i in 0 until array.length()) {
            val entry = array.optJSONObject(i) ?: continue
            val id = extractJsonField(entry, itemFields["id"])
            val title = extractJsonField(entry, itemFields["title"])
            if (id.isNullOrBlank() || title.isNullOrBlank()) continue
            val rawCover = extractJsonField(entry, itemFields["coverUrl"])
            val coverUrl = rawCover?.takeIf { it.isNotBlank() }?.let {
                HtmlHomeExtractor.sanitizeImageUrl(it, effectiveBaseUrl)
            }
            val classifications = ContentTaxonomyConfigMapper.extractFromJson(entry, itemFields)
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
        return items
    }

    private fun extractJsonField(entry: JSONObject, rawDef: Any?): String? {
        @Suppress("UNCHECKED_CAST")
        val def = rawDef as? Map<String, Any?> ?: return null
        val path = (def["path"] as? String)?.trim().orEmpty()
        if (path.isEmpty()) return null
        var value = resolvePath(entry, path)?.toString() ?: return null

        val regex = def["regex"] as? String
        if (!regex.isNullOrEmpty()) {
            value = try {
                val match = Regex(regex).find(value) ?: return null
                if (match.groupValues.size > 1) match.groupValues[1] else match.value
            } catch (_: Exception) {
                return null
            }
        }
        val transform = def["transform"] as? String
        value = when (transform) {
            "cleanText" -> value.trim().replace(WHITESPACE_REGEX, " ")
            else -> value.trim()
        }
        return value.takeIf { it.isNotBlank() }
    }

    private fun extractPagination(
        root: JSONObject,
        payloadPath: String,
        paginationPaths: Map<String, Any?>,
    ): Map<String, Int> {
        val result = LinkedHashMap<String, Int>()
        for ((key, rawPath) in paginationPaths) {
            val path = (rawPath as? String)?.trim().orEmpty()
            if (path.isEmpty()) continue
            val base = baseFor(root, payloadPath, path)
            val value = resolvePath(base, path)
            val intVal = when (value) {
                is Number -> value.toInt()
                is String -> value.toIntOrNull()
                else -> null
            }
            if (intVal != null) {
                result[key] = intVal
            }
        }
        return result
    }

    private fun payloadOf(root: JSONObject, payloadPath: String): Any {
        if (payloadPath.isEmpty()) return root
        return resolvePath(root, payloadPath) ?: root
    }

    private fun payloadOf(root: JSONObject): Any = root

    private fun baseFor(root: JSONObject, payloadPath: String, path: String): Any {
        if (path.isEmpty()) return root
        val rootVal = resolvePath(root, path)
        if (rootVal != null && (rootVal !is JSONObject || path != payloadPath)) {
            return root
        }
        val inner = payloadOf(root, payloadPath)
        if (inner !== root && resolvePath(inner, path) != null) {
            return inner
        }
        return root
    }

    private fun resolvePath(root: Any?, dotPath: String): Any? {
        var current: Any? = root
        for (segment in dotPath.split('.')) {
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

    private fun assignPath(root: JSONObject, dotPath: String, value: Any) {
        val segments = dotPath.split('.').filter { it.isNotEmpty() }
        if (segments.isEmpty()) return
        var current: JSONObject = root
        for (i in 0 until segments.size - 1) {
            current = current.optJSONObject(segments[i]) ?: return
        }
        current.put(segments.last(), value)
    }

    private fun cancelledReply(requestId: String): SourceEngineReply =
        SourceEngineReply.error(
            requestId = requestId,
            code = SourceEngineErrorCode.CANCELLED,
            retryable = false,
            diagnostics = "Request cancelled",
        )
}
