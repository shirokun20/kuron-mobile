package id.nhasix.kuron_native.kuron_native.sourceengine

/**
 * Canonical V1 classification kinds per `native-source-engine` design.
 * Kept separate from `contentType`; `category` and `language` are never fabricated.
 */
enum class ClassificationKind(val wireValue: String) {
    GENRE("genre"),
    CATEGORY("category"),
    TAG("tag"),
    LANGUAGE("language"),
    AUTHOR("author"),
    ARTIST("artist"),
    PUBLISHER("publisher"),
    GROUP("group"),
    CHARACTER("character"),
    PARODY("parody"),
    UNCLASSIFIED("unclassified");

    companion object {
        private val BY_WIRE = entries.associateBy { it.wireValue }

        fun fromExplicit(raw: String?): ClassificationKind {
            val key = raw?.trim()?.lowercase() ?: return UNCLASSIFIED
            return BY_WIRE[key] ?: UNCLASSIFIED
        }
    }
}

data class ClassificationTarget(
    val filterKind: String,
    val value: String,
) {
    fun toWireMap(): Map<String, Any?> = mapOf(
        "filterKind" to filterKind,
        "value" to value,
    )
}

data class ContentClassification(
    val kind: ClassificationKind,
    val label: String,
    val sourceKey: String? = null,
    val target: ClassificationTarget? = null,
) {
    fun toWireMap(): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>(4)
        map["kind"] = kind.wireValue
        map["label"] = label
        if (!sourceKey.isNullOrBlank()) {
            map["sourceKey"] = sourceKey
        }
        if (target != null) {
            map["target"] = target.toWireMap()
        }
        return map
    }
}

/**
 * Typed input produced by source-specific config/API mapping.
 * [explicitKind] must come from explicit source rules, never inferred from [label].
 */
data class RawClassificationInput(
    val explicitKind: String?,
    val label: String,
    val sourceKey: String? = null,
    val target: ClassificationTarget? = null,
)

/**
 * Isolated taxonomy normalizer shared across Home, Tag, Search, and Detail.
 *
 * Integration seam:
 * - Source extractors/mappers produce [RawClassificationInput] from explicit config/API fields.
 * - [ContentTaxonomyNormalizer.normalize] normalizes whitespace, preserves exact `sourceKey`,
 *   deduplicates within each [ClassificationKind] (by `sourceKey` when present, else normalized label),
 *   preserves cross-kind collisions and first-seen ordering, and serializes via [ContentClassification.toWireMap].
 */
object ContentTaxonomyNormalizer {

    private val WHITESPACE_REGEX = Regex("""\s+""")

    fun normalize(inputs: List<RawClassificationInput>): List<ContentClassification> {
        if (inputs.isEmpty()) return emptyList()

        val seenKeys = HashSet<String>(inputs.size)
        val result = ArrayList<ContentClassification>(inputs.size)

        for (raw in inputs) {
            val normalizedLabel = raw.label.trim().replace(WHITESPACE_REGEX, " ")
            if (normalizedLabel.isEmpty()) continue

            val kind = ClassificationKind.fromExplicit(raw.explicitKind)
            val exactSourceKey = raw.sourceKey?.takeIf { it.isNotBlank() }

            val dedupKey = if (exactSourceKey != null) {
                "${kind.wireValue}|k|$exactSourceKey"
            } else {
                "${kind.wireValue}|l|${normalizedLabel.lowercase()}"
            }

            if (!seenKeys.add(dedupKey)) continue

            val validTarget = raw.target?.takeIf {
                it.filterKind.isNotBlank() && it.value.isNotBlank()
            }

            result.add(
                ContentClassification(
                    kind = kind,
                    label = normalizedLabel,
                    sourceKey = exactSourceKey,
                    target = validTarget,
                ),
            )
        }

        return result
    }
}
