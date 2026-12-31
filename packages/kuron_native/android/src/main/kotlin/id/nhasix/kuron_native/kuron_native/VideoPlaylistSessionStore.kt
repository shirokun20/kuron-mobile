package id.nhasix.kuron_native.kuron_native

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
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
    /**
     * Item 120 — per-source Iwara multi-CDN fallback nodes
     * (`api.images.cdnFallbackHosts`). Empty means the transport default
     * (`mikoto`/`hime`) applies.
     */
    val cdnFallbackHosts: List<String> = emptyList(),
    /**
     * Locally-established transient handoff provenance. Set ONLY by the
     * in-process handoff construction in VideoPlayerActivity — never by
     * [VideoPlaylistSessionStore.parseSources], so a Dart-supplied entry
     * claiming the reserved handoff ID cannot claim the family-credential
     * allowance. Not serialized.
     */
    val isTransientHandoff: Boolean = false,
) {
    val isNativePlayable: Boolean
        get() = kind == "hls" || kind == "dash" || kind == "progressive"
}

data class VideoPlaylistSession(
    val sources: List<VideoStreamEntry>,
    val selectedSourceId: String?,
    val fallbackPageUrl: String?,
    val trackingSessionId: String? = null,
    val initialPositionMs: Long = 0L,
    /**
     * Item 120 — owning source ID (`iwara`/`iwaraai`) so the player can
     * scope the range transport to Iwara even for non-iwara-host URLs.
     */
    val sourceId: String? = null,
    /**
     * Chapter `Referer` for the Web Page fallback hop. Wins over a
     * per-stream referer when the user switches into Web Page mode.
     */
    val fallbackReferer: String? = null,
    /**
     * Item 328 RCA: recovery-only rescue page opened solely by the
     * native terminal-error branch. Never surfaced as a Web Page
     * entry and never overrides Copy Link / Open-in-Browser targets.
     */
    val rescueFallbackPageUrl: String? = null,
    /**
     * Preferred subtitle language tag for single-default selection
     * (normalized in the player). Null = unset (first track default).
     * Additive/optional: older payloads without the key stay valid.
     */
    val subtitlePreferredLanguage: String? = null,
)

data class VideoProgressSnapshot(
    val sessionId: String,
    val sequence: Long,
    val positionMs: Long,
    val durationMs: Long?,
    val completed: Boolean,
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "sessionId" to sessionId,
        "sequence" to sequence,
        "positionMs" to positionMs,
        "durationMs" to durationMs,
        "completed" to completed,
    )
}

object VideoProgressSanitizer {
    fun normalizeDuration(rawDurationMs: Long): Long? =
        if (rawDurationMs > 0L) rawDurationMs else null

    fun clampPosition(positionMs: Long, durationMs: Long?): Long {
        val nonNegative = positionMs.coerceAtLeast(0L)
        return if (durationMs != null && durationMs > 0L) {
            nonNegative.coerceAtMost(durationMs)
        } else {
            nonNegative
        }
    }

    fun resolveInitialSeekMs(
        requestedMs: Long,
        durationMs: Long?,
        isSeekable: Boolean,
        isLive: Boolean,
    ): Long? {
        if (requestedMs <= 0L || !isSeekable || isLive) return null
        return clampPosition(requestedMs, durationMs)
    }
}

object VideoProgressDispatcher {
    @Volatile
    private var eventSink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    fun setSink(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    fun emit(snapshot: VideoProgressSnapshot) {
        val sink = eventSink ?: return
        val payload = snapshot.toMap()
        if (Looper.myLooper() == Looper.getMainLooper()) {
            sink.success(payload)
        } else {
            mainHandler.post {
                eventSink?.success(payload)
            }
        }
    }
}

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
            if (!lower.startsWith("http://") &&
                !lower.startsWith("https://") &&
                !lower.startsWith("file://") &&
                !lower.startsWith("content://")
            ) continue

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

            val cdnFallbackHosts = ((raw["cdnFallbackHosts"] as? List<*>)?.mapNotNull {
                (it as? String)?.trim()?.lowercase()?.takeIf { s -> s.isNotEmpty() }
            }?.distinct().orEmpty())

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
                    cdnFallbackHosts = cdnFallbackHosts,
                )
            )
        }
        return parsed
    }

    private fun inferKind(url: String): String {
        val lower = url.lowercase()
        if (lower.startsWith("content://") || lower.startsWith("file://")) {
            val path = lower.substringBefore('?').substringBefore('#').trimEnd('/')
            return when {
                path.endsWith(".m3u8") -> "hls"
                path.endsWith(".mpd") -> "dash"
                else -> "progressive"
            }
        }
        val path = lower.substringBefore('?').substringBefore('#').trimEnd('/')
        return when {
            path.endsWith(".m3u8") -> "hls"
            path.endsWith(".mpd") -> "dash"
            path.endsWith(".mp4") || path.endsWith(".webm") || path.endsWith(".mov") ||
                path.endsWith(".m4v") || path.endsWith(".mkv") -> "progressive"
            else -> "page"
        }
    }
}
