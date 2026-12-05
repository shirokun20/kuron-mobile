package id.nhasix.kuron_native.kuron_native.sourceengine

import org.json.JSONArray
import org.json.JSONObject
import org.jsoup.nodes.Element

/**
 * Shared config-driven taxonomy extractor for HTML and JSON source payloads.
 * Reusable across Home, Tag, Search, and Detail without label-based guessing
 * or extra network fetches.
 */
object ContentTaxonomyConfigMapper {

    private val FIELD_TO_EXPLICIT_KIND = mapOf(
        "genre" to "genre",
        "genres" to "genre",
        "category" to "category",
        "categories" to "category",
        "tag" to "tag",
        "tags" to "tag",
        "language" to "language",
        "languages" to "language",
        "author" to "author",
        "authors" to "author",
        "artist" to "artist",
        "artists" to "artist",
        "publisher" to "publisher",
        "publishers" to "publisher",
        "group" to "group",
        "groups" to "group",
        "character" to "character",
        "characters" to "character",
        "parody" to "parody",
        "parodies" to "parody",
    )

    fun explicitKindForField(fieldKey: String, fieldDef: Map<String, Any?>): String? {
        val explicit = (fieldDef["kind"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        if (explicit != null) return explicit
        return FIELD_TO_EXPLICIT_KIND[fieldKey.trim().lowercase()]
    }

    fun extractFromHtml(
        root: Element,
        fieldsConfig: Map<String, Any?>,
    ): List<ContentClassification> {
        if (fieldsConfig.isEmpty()) return emptyList()
        val rawInputs = ArrayList<RawClassificationInput>()

        for ((fieldKey, rawDef) in fieldsConfig) {
            @Suppress("UNCHECKED_CAST")
            val def = rawDef as? Map<String, Any?> ?: continue
            val explicitKind = explicitKindForField(fieldKey, def) ?: continue
            val selector = (def["selector"] as? String)?.trim().orEmpty()
            if (selector.isEmpty()) continue

            val multi = def["multi"] == true
            val elements = if (multi) {
                root.select(selector)
            } else {
                root.selectFirst(selector)?.let { listOf(it) } ?: emptyList()
            }
            if (elements.isEmpty()) continue

            val attr = (def["attribute"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val keyAttr = (def["keyAttribute"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val targetFilterKind = (def["targetFilterKind"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val regex = (def["regex"] as? String)?.takeIf { it.isNotEmpty() }
            val separator = (def["separator"] as? String)?.takeIf { it.isNotEmpty() }

            for (el in elements) {
                var text = if (attr != null) el.attr(attr) else el.text()
                if (regex != null) {
                    text = applyRegex(text, regex) ?: continue
                }
                val sourceKey = keyAttr?.let { el.attr(it).takeIf(String::isNotBlank) }
                val values = if (separator != null) {
                    text.split(separator)
                } else {
                    listOf(text)
                }
                for (value in values) {
                    val target = if (targetFilterKind != null && sourceKey != null) {
                        ClassificationTarget(filterKind = targetFilterKind, value = sourceKey)
                    } else {
                        null
                    }
                    rawInputs.add(
                        RawClassificationInput(
                            explicitKind = explicitKind,
                            label = value,
                            sourceKey = sourceKey,
                            target = target,
                        ),
                    )
                }
            }
        }

        return ContentTaxonomyNormalizer.normalize(rawInputs)
    }

    fun extractFromJson(
        entry: JSONObject,
        itemFields: Map<String, Any?>,
    ): List<ContentClassification> {
        if (itemFields.isEmpty()) return emptyList()
        val rawInputs = ArrayList<RawClassificationInput>()

        for ((fieldKey, rawDef) in itemFields) {
            @Suppress("UNCHECKED_CAST")
            val def = rawDef as? Map<String, Any?> ?: continue
            val explicitKind = explicitKindForField(fieldKey, def) ?: continue
            val path = (def["path"] as? String)?.trim().orEmpty()
            if (path.isEmpty()) continue

            val rawVal = resolveJsonPath(entry, path) ?: continue
            val targetFilterKind = (def["targetFilterKind"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val labelPath = (def["labelPath"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val keyPath = (def["keyPath"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val regex = (def["regex"] as? String)?.takeIf { it.isNotEmpty() }

            when (rawVal) {
                is JSONArray -> {
                    for (i in 0 until rawVal.length()) {
                        val item = rawVal.opt(i) ?: continue
                        when (item) {
                            is JSONObject -> {
                                val label = (labelPath?.let { resolveJsonPath(item, it) } ?: item.opt("name"))
                                    ?.toString()
                                    ?: continue
                                val sourceKey = (keyPath?.let { resolveJsonPath(item, it) } ?: item.opt("id"))
                                    ?.toString()
                                    ?.takeIf(String::isNotBlank)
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
                                var label = item.toString()
                                if (regex != null) {
                                    label = applyRegex(label, regex) ?: continue
                                }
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
                    var label = rawVal.toString()
                    if (regex != null) {
                        label = applyRegex(label, regex) ?: continue
                    }
                    rawInputs.add(
                        RawClassificationInput(
                            explicitKind = explicitKind,
                            label = label,
                        ),
                    )
                }
            }
        }

        return ContentTaxonomyNormalizer.normalize(rawInputs)
    }

    /**
     * Extracts normalized classifications from a MangaDex-shaped REST detail
     * payload (`data.attributes.originalLanguage`, `data.attributes.tags`,
     * `data.relationships`). Never fabricates absent `category` or `language`.
     */
    fun extractFromRestDetail(
        root: JSONObject,
        groupToKind: Map<String, String> = mapOf(
            "genre" to "genre",
            "theme" to "tag",
            "format" to "tag",
            "content" to "tag",
        ),
        preferredLang: String = "en",
    ): List<ContentClassification> {
        val data = root.optJSONObject("data") ?: return emptyList()
        val attrs = data.optJSONObject("attributes") ?: JSONObject()
        val rawInputs = ArrayList<RawClassificationInput>()

        val origLang = attrs.optString("originalLanguage", "").trim()
        if (origLang.isNotEmpty()) {
            rawInputs.add(
                RawClassificationInput(
                    explicitKind = "language",
                    label = origLang,
                    sourceKey = origLang,
                    target = ClassificationTarget(filterKind = "language", value = origLang),
                ),
            )
        }

        val tags = attrs.optJSONArray("tags")
        if (tags != null) {
            for (i in 0 until tags.length()) {
                val tag = tags.optJSONObject(i) ?: continue
                val id = tag.optString("id", "").trim().takeIf { it.isNotEmpty() }
                val tagAttrs = tag.optJSONObject("attributes") ?: continue
                val group = tagAttrs.optString("group", "").trim().lowercase()
                val explicitKind = groupToKind[group] ?: "unclassified"
                val nameObj = tagAttrs.optJSONObject("name") ?: continue
                val label = nameObj.optString(preferredLang, "").takeIf { it.isNotBlank() }
                    ?: nameObj.keys().asSequence().firstOrNull()?.let { nameObj.optString(it, "") }
                    ?: continue
                val target = id?.let { ClassificationTarget(filterKind = explicitKind, value = it) }
                rawInputs.add(
                    RawClassificationInput(
                        explicitKind = explicitKind,
                        label = label,
                        sourceKey = id,
                        target = target,
                    ),
                )
            }
        }

        val rels = data.optJSONArray("relationships")
        if (rels != null) {
            for (i in 0 until rels.length()) {
                val rel = rels.optJSONObject(i) ?: continue
                val relType = rel.optString("type", "").trim()
                if (relType.isEmpty()) continue
                val relId = rel.optString("id", "").trim().takeIf { it.isNotEmpty() }
                val relName = rel.optJSONObject("attributes")?.optString("name", "")?.trim()
                if (relName.isNullOrEmpty()) continue
                val target = relId?.let { ClassificationTarget(filterKind = relType, value = it) }
                rawInputs.add(
                    RawClassificationInput(
                        explicitKind = relType,
                        label = relName,
                        sourceKey = relId,
                        target = target,
                    ),
                )
            }
        }

        return ContentTaxonomyNormalizer.normalize(rawInputs)
    }

    private fun applyRegex(input: String, pattern: String): String? {
        return try {
            val match = Regex(pattern).find(input) ?: return null
            if (match.groupValues.size > 1) match.groupValues[1] else match.value
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveJsonPath(root: Any?, dotPath: String): Any? {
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
}
