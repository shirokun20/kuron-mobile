package id.nhasix.kuron_native.kuron_native

import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

data class VideoSubtitleEntry(
    val url: String,
    val mimeType: String? = null,
    val language: String? = null,
    val label: String? = null,
    val headers: Map<String, String> = emptyMap(),
)

data class VideoStreamEntry(
    val id: String,
    val label: String,
    val url: String,
    val kind: String,
    val mimeType: String? = null,
    val serverId: String? = null,
    val serverLabel: String? = null,
    val qualityHeight: Int? = null,
    val referer: String? = null,
    val headers: Map<String, String> = emptyMap(),
    val subtitles: List<VideoSubtitleEntry> = emptyList(),
) {
    val isNativePlayable: Boolean
        get() = kind == "hls" || kind == "dash" || kind == "progressive"
}

data class VideoPlaylistSession(
    val sources: List<VideoStreamEntry>,
    val selectedSourceId: String?,
    val fallbackPageUrl: String?,
)

/**
 * Holds active video playlist payloads in memory keyed by an opaque token so
 * signed URLs, custom headers, and large server lists stay out of Android
 * Intent extras.
 */
object VideoPlaylistSessionStore {
    private val sessions = ConcurrentHashMap<String, VideoPlaylistSession>()

    fun put(session: VideoPlaylistSession): String {
        val token = UUID.randomUUID().toString()
        sessions[token] = session
        return token
    }

    fun get(token: String?): VideoPlaylistSession? {
        if (token.isNullOrBlank()) return null
        return sessions[token]
    }

    fun remove(token: String?) {
        if (token.isNullOrBlank()) return
        sessions.remove(token)
    }

    fun parseSources(rawList: List<Map<*, *>>?): List<VideoStreamEntry> {
        if (rawList.isNullOrEmpty()) return emptyList()
        val parsed = ArrayList<VideoStreamEntry>(rawList.size)
        for ((index, raw) in rawList.withIndex()) {
            val url = (raw["url"] as? String)?.trim().orEmpty()
            if (url.isEmpty()) continue
            val lower = url.lowercase()
            if (!lower.startsWith("http://") && !lower.startsWith("https://")) continue

            val id = (raw["id"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "src-$index"
            val label = (raw["label"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                ?: "Server ${index + 1}"
            val kind = (raw["kind"] as? String)?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
                ?: inferKind(url)
            val mimeType = (raw["mimeType"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val serverId = (raw["serverId"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val serverLabel = (raw["serverLabel"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val qualityHeight = (raw["qualityHeight"] as? Number)?.toInt()
            val referer = (raw["referer"] as? String)?.trim()?.takeIf { it.isNotEmpty() }

            val headersMap = mutableMapOf<String, String>()
            val rawHeaders = raw["headers"] as? Map<*, *>
            if (rawHeaders != null) {
                for ((k, v) in rawHeaders) {
                    val key = (k as? String)?.trim().orEmpty()
                    val valStr = (v as? String)?.trim().orEmpty()
                    if (key.isNotEmpty() && valStr.isNotEmpty()) {
                        headersMap[key] = valStr
                    }
                }
            }

            val subtitles = mutableListOf<VideoSubtitleEntry>()
            val rawSubs = raw["subtitles"] as? List<*>
            if (rawSubs != null) {
                for (subItem in rawSubs) {
                    val subMap = subItem as? Map<*, *> ?: continue
                    val subUrl = (subMap["url"] as? String)?.trim().orEmpty()
                    if (subUrl.isEmpty()) continue
                    val subHeaders = mutableMapOf<String, String>()
                    (subMap["headers"] as? Map<*, *>)?.forEach { (k, v) ->
                        val sk = (k as? String)?.trim().orEmpty()
                        val sv = (v as? String)?.trim().orEmpty()
                        if (sk.isNotEmpty() && sv.isNotEmpty()) subHeaders[sk] = sv
                    }
                    subtitles.add(
                        VideoSubtitleEntry(
                            url = subUrl,
                            mimeType = (subMap["mimeType"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
                            language = (subMap["language"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
                            label = (subMap["label"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
                            headers = subHeaders,
                        )
                    )
                }
            }

            parsed.add(
                VideoStreamEntry(
                    id = id,
                    label = label,
                    url = url,
                    kind = kind,
                    mimeType = mimeType,
                    serverId = serverId,
                    serverLabel = serverLabel,
                    qualityHeight = qualityHeight,
                    referer = referer,
                    headers = headersMap,
                    subtitles = subtitles,
                )
            )
        }
        return parsed
    }

    private fun inferKind(url: String): String {
        val path = url.substringBefore('?').substringBefore('#').trimEnd('/').lowercase()
        return when {
            path.endsWith(".m3u8") -> "hls"
            path.endsWith(".mpd") -> "dash"
            path.endsWith(".mp4") || path.endsWith(".webm") || path.endsWith(".mov") ||
                path.endsWith(".m4v") || path.endsWith(".mkv") -> "progressive"
            else -> "page"
        }
    }
}
