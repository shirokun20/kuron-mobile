package id.nhasix.kuron_native.kuron_native

import java.net.URI
import java.util.Locale

/**
 * Pure JVM anti-judol / anti-pre-roll filter, probe validator, and ranking
 * engine for Web Page stream handoff candidates. Zero Android framework
 * dependencies so every rule is fast and deterministic under JVM unit tests.
 */
internal object StreamCandidateScorer {
    const val MAX_EXCLUDE_PATTERNS = 32
    const val MAX_EXCLUDE_PATTERN_LENGTH = 120
    const val MIN_PROGRESSIVE_BYTES = 500_000L
    const val SMALL_PROGRESSIVE_BYTES = 2_000_000L
    const val MEDIUM_PROGRESSIVE_BYTES = 5_000_000L
    const val LARGE_PROGRESSIVE_BYTES = 20_000_000L
    const val MIN_HLS_VOD_DURATION_SEC = 25.0
    // Declared subtitle renditions kept per master playlist probe (mirrors
    // the shared sniff subtitle cap).
    const val MAX_SUBTITLE_RENDITIONS = 16

    // Core ad/judol substrings blocked on ALL requests regardless of allowedHosts.
    private val CORE_BLOCKED_AD_PATH_SUBSTRINGS = listOf(
        "/assets/kw-",
        "/kw-mid",
        "/kw-pr",
        "/vast",
        "vast.xml",
        "/vpaid",
        "/preroll",
        "/pre-roll",
        "/midroll",
        "/mid-roll",
        "/popunder",
    )

    // Media-only path substrings blocked on stream candidates and media-extension
    // requests regardless of allowedHosts (kept off unrelated HTML pages so
    // legitimate /promo/ or /banner/ navigation pages are not false-blocked).
    private val MEDIA_ONLY_BLOCKED_PATH_SUBSTRINGS = listOf(
        "/ad/",
        "/ad.",
        "/ads/",
        "/adserver/",
        "/promo/",
        "/banner/",
        "/sponsor/",
        "/tracking/",
        "/tracking.",
        "/analytics/",
        "/analytics.",
        "/beacon/",
        "/beacon.",
        "/pixel/",
        "/pixel.",
        "/probe/",
        "/probe.",
        "/ping/",
        "/ping.",
    )

    private val MEDIA_PATH_EXTENSIONS = listOf(".m3u8", ".mpd", ".mp4", ".webm")

    private fun isMediaLikePath(lowerPath: String): Boolean {
        var trimmed = lowerPath
        while (trimmed.length > 1 && trimmed.endsWith('/')) {
            trimmed = trimmed.dropLast(1)
        }
        return MEDIA_PATH_EXTENSIONS.any { trimmed.endsWith(it) }
    }

    private val HLS_DURATION_REGEX = Regex("""#EXTINF:\s*([0-9]+(?:\.[0-9]+)?)""")
    private val HLS_RESOLUTION_REGEX = Regex("""RESOLUTION=\s*\d+\s*x\s*(\d+)""", RegexOption.IGNORE_CASE)
    private val HLS_SUBTITLE_URI_REGEX = Regex("""URI="([^"]+)"""")
    private val CONTENT_RANGE_TOTAL_REGEX = Regex("""bytes\s+\d+-\d+/(\d+)""", RegexOption.IGNORE_CASE)

    data class HlsProbeInfo(
        val isMaster: Boolean,
        val totalDurationSec: Double,
        val maxHeight: Int?,
        val hasEndList: Boolean,
        val childPlaylistUrls: Set<String>,
        // Absolute subtitle rendition URIs declared by the master
        // (#EXT-X-MEDIA TYPE=SUBTITLES), resolved against the playlist
        // URL — the manifest-track provenance key for sidecar ownership.
        val subtitleRenditionUrls: Set<String> = emptySet(),
    )

    data class StreamCandidate(
        val url: String,
        val referer: String?,
        val kind: String,
        val capturedAtMs: Long,
        val userAgent: String? = null,
        val probed: Boolean = false,
        val rejectedReason: String? = null,
        val contentType: String? = null,
        val contentLengthBytes: Long? = null,
        val isHlsMaster: Boolean = false,
        val durationSec: Double? = null,
        val maxHeight: Int? = null,
        val childPlaylistUrls: Set<String> = emptySet(),
        val inAllowedHosts: Boolean = false,
        val sameOriginAsPage: Boolean = false,
        // Absolute HLS subtitle rendition URLs declared by this
        // candidate's master playlist (empty until an HLS master probe
        // fills it). Rendition playlists are Media3 text tracks, never
        // video candidates: ranking/admission exclude them.
        val subtitleRenditionUrls: Set<String> = emptySet(),
        // Segment URIs referenced by those rendition playlists (fetched
        // bounded at probe time): exact membership marks a sniffed .vtt
        // as a native-rendition fragment, never a standalone sidecar.
        val subtitleSegmentUrls: Set<String> = emptySet(),
        // True once rendition segment evidence was fetched COMPLETELY
        // for a declaring master: until then (and unless incomplete
        // below) the candidate is not eligible for ranking, so no tap
        // can attach a partial segment before membership is known.
        val renditionEvidenceResolved: Boolean = false,
        // True when evidence collection finished INCOMPLETE (budget,
        // deadline, failed or truncated fetches): the candidate stays
        // playable (native renditions still work via Media3) but all
        // external sidecars are omitted at tap time, since unseen
        // fragments could otherwise become standalone default tracks.
        val renditionEvidenceIncomplete: Boolean = false,
        // Dialogue subtitle URLs sniffed alongside this candidate in the
        // same Web Page session (snapshot at capture; playNativeHandoff
        // merges in the live collector snapshot at tap time). Owned by
        // the bounded HandoffSubtitleCollector admission rules.
        val subtitles: List<String> = emptyList(),
    )

    fun sanitizeExcludePatterns(raw: Collection<String>?): List<String> {
        if (raw.isNullOrEmpty()) return emptyList()
        val out = ArrayList<String>(minOf(raw.size, MAX_EXCLUDE_PATTERNS))
        for (entry in raw) {
            if (out.size >= MAX_EXCLUDE_PATTERNS) break
            val normalized = entry.trim().lowercase(Locale.ROOT)
            if (normalized.isEmpty() || normalized.length > MAX_EXCLUDE_PATTERN_LENGTH) continue
            if (normalized !in out) out.add(normalized)
        }
        return out
    }

    /**
     * Checks an already-extracted URL path against core ad/judol patterns
     * on all requests, plus media-only patterns when the path looks like a
     * media file or [includeMediaOnlyPatterns] is true.
     */
    fun isBlockedPath(
        rawPath: String?,
        excludeMediaPatterns: Collection<String> = emptyList(),
        includeMediaOnlyPatterns: Boolean = false,
    ): Boolean {
        val path = rawPath?.lowercase(Locale.ROOT)?.takeIf { it.isNotEmpty() } ?: return false
        if (path == "ads.js" || path.endsWith("/ads.js") ||
            path == "pop.js" || path.endsWith("/pop.js")
        ) {
            return true
        }
        if (CORE_BLOCKED_AD_PATH_SUBSTRINGS.any { path.contains(it) }) {
            return true
        }
        val checkMediaPatterns = includeMediaOnlyPatterns || isMediaLikePath(path)
        if (checkMediaPatterns && MEDIA_ONLY_BLOCKED_PATH_SUBSTRINGS.any { path.contains(it) }) {
            return true
        }
        if (checkMediaPatterns && excludeMediaPatterns.isNotEmpty()) {
            val patterns = sanitizeExcludePatterns(excludeMediaPatterns)
            return patterns.any { path.contains(it) }
        }
        return false
    }

    /**
     * Checks a full URL string against built-in anti-judol path patterns
     * and optional sanitized [excludeMediaPatterns], regardless of host.
     */
    fun isBlockedMediaPath(
        url: String?,
        excludeMediaPatterns: Collection<String> = emptyList(),
    ): Boolean {
        if (url.isNullOrBlank()) return false
        val trimmed = url.trim()
        val path = runCatching { URI(trimmed).path }.getOrNull()
            ?: run {
                val schemeEnd = trimmed.indexOf("://")
                val pathStart = if (schemeEnd >= 0) trimmed.indexOf('/', schemeEnd + 3) else -1
                if (pathStart < 0) return false
                trimmed.substring(pathStart).substringBefore('?').substringBefore('#')
            }
        return isBlockedPath(path, excludeMediaPatterns, includeMediaOnlyPatterns = true)
    }

    /**
     * Parses `Content-Length` or `Content-Range` total byte length from
     * probe response headers. Returns null when unknown or invalid.
     */
    fun parseTotalContentLength(
        contentLengthHeader: String?,
        contentRangeHeader: String?,
    ): Long? {
        contentRangeHeader?.trim()?.let { header ->
            CONTENT_RANGE_TOTAL_REGEX.find(header)?.groupValues?.getOrNull(1)?.toLongOrNull()
                ?.takeIf { it >= 0L }
                ?.let { return it }
        }
        return contentLengthHeader?.trim()?.toLongOrNull()?.takeIf { it >= 0L }
    }

    /**
     * Parses up to 64 KB of an HLS playlist response. Returns null when
     * the payload does not start with `#EXTM3U` (e.g. HTML error page).
     */
    fun parseHlsProbe(baseUrl: String, body: String): HlsProbeInfo? {
        val trimmedStart = body.trimStart('\uFEFF', ' ', '\t', '\r', '\n')
        if (!trimmedStart.startsWith("#EXTM3U")) return null

        val lines = trimmedStart.lineSequence().map { it.trim() }.toList()
        val isMaster = lines.any { it.startsWith("#EXT-X-STREAM-INF") }
        val hasEndList = lines.any { it.startsWith("#EXT-X-ENDLIST") }
        var maxHeight: Int? = null
        var totalDuration = 0.0
        val children = LinkedHashSet<String>()
        val baseUri = runCatching { URI(baseUrl.trim()) }.getOrNull()

        var expectingChildUri = false
        val subtitleRenditions = LinkedHashSet<String>()
        for (line in lines) {
            if (line.isEmpty()) continue
            if (line.startsWith("#EXT-X-MEDIA") &&
                line.contains("TYPE=SUBTITLES") &&
                subtitleRenditions.size < MAX_SUBTITLE_RENDITIONS
            ) {
                // Attribute order varies; the URI attribute is authoritative.
                HLS_SUBTITLE_URI_REGEX.find(line)?.groupValues?.getOrNull(1)
                    ?.let { resolveUrl(baseUri, it) }
                    ?.let { subtitleRenditions.add(it) }
                continue
            }
            if (line.startsWith("#EXT-X-STREAM-INF")) {
                HLS_RESOLUTION_REGEX.find(line)?.groupValues?.getOrNull(1)?.toIntOrNull()?.let { h ->
                    if (h > 0 && (maxHeight == null || h > maxHeight!!)) {
                        maxHeight = h
                    }
                }
                expectingChildUri = true
                continue
            }
            if (line.startsWith("#EXTINF")) {
                HLS_DURATION_REGEX.find(line)?.groupValues?.getOrNull(1)?.toDoubleOrNull()?.let { d ->
                    if (d > 0.0) totalDuration += d
                }
                continue
            }
            if (expectingChildUri && !line.startsWith("#")) {
                expectingChildUri = false
                val resolved = resolveUrl(baseUri, line)
                if (resolved != null) children.add(resolved)
            }
        }

        return HlsProbeInfo(
            isMaster = isMaster,
            totalDurationSec = totalDuration,
            maxHeight = maxHeight,
            hasEndList = hasEndList,
            childPlaylistUrls = children,
            subtitleRenditionUrls = subtitleRenditions,
        )
    }

    /**
     * Completeness gate for rendition evidence: returns the referenced
     * segment set only when [bytes] is a COMPLETE playlist body — the
     * caller reads one byte beyond its cap as a truncation sentinel, so
     * oversize, missing, or non-playlist bodies (truncated or HTML
     * error pages) yield null (incomplete), never a partial segment set
     * counted as complete. Pure — unit-testable.
     */
    fun parseCompleteRenditionSegments(
        baseUrl: String,
        bytes: ByteArray?,
        capBytes: Long,
    ): Set<String>? {
        if (bytes == null || bytes.size.toLong() > capBytes) return null
        val text = bytes.toString(Charsets.UTF_8)
        val trimmed = text.trimStart('\uFEFF', ' ', '\t', '\r', '\n')
        if (!trimmed.startsWith("#EXTM3U")) return null
        val lines = trimmed.lineSequence().map { it.trim() }.toList()
        // A master playlist is not a rendition (unsupported structure).
        // Coverage is complete ONLY with explicit immutable evidence:
        // PLAYLIST-TYPE:VOD (full list from segment 0), or an ENDED
        // PLAYLIST-TYPE:EVENT append-only playlist still starting at
        // MEDIA-SEQUENCE 0 (whole history retained). A live playlist
        // can slide first and gain ENDLIST on its final window, and an
        // absent PLAYLIST-TYPE defaults to live semantics — both leave
        // earlier sniffed segments outside this snapshot, so neither
        // counts as complete.
        if (lines.any { it.startsWith("#EXT-X-STREAM-INF") }) return null
        val playlistType = lines.firstOrNull {
            it.startsWith("#EXT-X-PLAYLIST-TYPE:")
        }?.substringAfter(':')?.trim()?.uppercase()
        val mediaSequence = lines.firstOrNull {
            it.startsWith("#EXT-X-MEDIA-SEQUENCE:")
        }?.substringAfter(':')?.trim()?.toLongOrNull() ?: 0L
        val hasEndList = lines.any { it == "#EXT-X-ENDLIST" }
        val coverageComplete = when (playlistType) {
            "VOD" -> mediaSequence == 0L
            "EVENT" -> mediaSequence == 0L && hasEndList
            else -> false
        }
        if (!coverageComplete) return null
        val baseUri = runCatching { URI(baseUrl.trim()) }.getOrNull()
        val segments = LinkedHashSet<String>()
        for (line in lines) {
            if (line.isEmpty() || line.startsWith("#")) continue
            // Any unresolved segment reference breaks completeness:
            // silently dropping it could mark unseen fragments safe.
            segments.add(resolveUrl(baseUri, line) ?: return null)
        }
        return segments
    }

    /**
     * Segment URIs referenced by one subtitle rendition playlist body,
     * resolved absolute against [baseUrl] (sibling files, subpaths and
     * cross-origin absolute references alike). Bounded by the caller's
     * body cap; tag/comment lines are not segments. This membership set
     * is the association evidence that a sniffed .vtt request is a
     * fragment of the native rendition rather than an independent
     * sidecar. Pure — unit-testable.
     */
    fun parseRenditionSegmentUrls(baseUrl: String, body: String): Set<String> {
        val trimmedStart = body.trimStart('\uFEFF', ' ', '\t', '\r', '\n')
        if (!trimmedStart.startsWith("#EXTM3U")) return emptySet()
        val baseUri = runCatching { URI(baseUrl.trim()) }.getOrNull()
        val segments = LinkedHashSet<String>()
        for (rawLine in trimmedStart.lineSequence()) {
            val line = rawLine.trim()
            if (line.isEmpty() || line.startsWith("#")) continue
            resolveUrl(baseUri, line)?.let { segments.add(it) }
        }
        return segments
    }

    private fun resolveUrl(baseUri: URI?, rawRef: String): String? {
        val ref = rawRef.trim()
        if (ref.isEmpty()) return null
        val parsed = runCatching {
            if (baseUri != null) baseUri.resolve(ref) else URI(ref)
        }.getOrNull() ?: return null
        val scheme = parsed.scheme?.lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") return null
        return parsed.toString()
    }

    /**
     * Checks the leading bytes of a progressive video response for a real
     * MP4/ISO-BMFF (`ftyp` box at offset 4) or WebM/EBML (`1A 45 DF A3`)
     * container signature. Rejects empty, truncated, HTML, JSON, or
     * arbitrary binary bodies disguised as video MIME types.
     */
    fun hasProgressiveVideoSignature(prefix: ByteArray?): Boolean {
        if (prefix == null || prefix.size < 4) return false
        // WebM / Matroska EBML header
        if (prefix[0] == 0x1A.toByte() &&
            prefix[1] == 0x45.toByte() &&
            prefix[2] == 0xDF.toByte() &&
            prefix[3] == 0xA3.toByte()
        ) {
            return true
        }
        // MP4 / ISO-BMFF ftyp box
        if (prefix.size >= 8 &&
            prefix[4] == 'f'.code.toByte() &&
            prefix[5] == 't'.code.toByte() &&
            prefix[6] == 'y'.code.toByte() &&
            prefix[7] == 'p'.code.toByte()
        ) {
            return true
        }
        return false
    }

    /**
     * Validates a probe response for a stream candidate. Returns null when
     * acceptable, or a short rejection reason token when disqualified.
     */
    fun probeRejectionReason(
        kind: String,
        contentType: String?,
        contentLengthBytes: Long?,
        bodySnippet: String?,
        hlsInfo: HlsProbeInfo?,
        progressivePrefixBytes: ByteArray? = null,
        requireProgressiveSignature: Boolean = false,
    ): String? {
        val mime = contentType?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT).orEmpty()
        val isHtmlOrJson = mime.startsWith("text/html") || mime.startsWith("application/json")
        if (isHtmlOrJson) return "non-media-mime"

        when (kind) {
            "hls" -> {
                if (bodySnippet == null) return "probe-read-failed"
                if (hlsInfo == null) return "invalid-hls-manifest"
                if (!hlsInfo.isMaster && hlsInfo.hasEndList &&
                    hlsInfo.totalDurationSec < MIN_HLS_VOD_DURATION_SEC
                ) {
                    return "short-hls-vod"
                }
            }

            "dash" -> {
                if (bodySnippet == null) return "probe-read-failed"
                val hasMpd = bodySnippet.contains("<mpd", ignoreCase = true)
                if (!hasMpd) return "invalid-dash-manifest"
            }

            "progressive" -> {
                if (mime.startsWith("text/") ||
                    mime.startsWith("image/") ||
                    mime.startsWith("application/xml") ||
                    mime.startsWith("application/xhtml")
                ) {
                    return "non-media-mime"
                }
                if (requireProgressiveSignature) {
                    if (progressivePrefixBytes == null) return "probe-read-failed"
                    if (!hasProgressiveVideoSignature(progressivePrefixBytes)) {
                        return "invalid-media-signature"
                    }
                }
                if (contentLengthBytes != null && contentLengthBytes < MIN_PROGRESSIVE_BYTES) {
                    return "tiny-media"
                }
            }
        }
        return null
    }

    /**
     * Computes ranking score for a surviving candidate. Higher is better;
     * tie-breaks by latest captured timestamp in [rankCandidates].
     */
    fun scoreCandidate(
        candidate: StreamCandidate,
        allChildUrls: Set<String> = emptySet(),
    ): Int {
        var score = when {
            candidate.kind == "hls" && candidate.isHlsMaster -> 100
            candidate.kind == "dash" -> 85
            candidate.kind == "hls" -> 70
            else -> 50
        }

        candidate.durationSec?.let { dur ->
            score += when {
                dur >= 300.0 -> 60
                dur >= 60.0 -> 40
                dur >= 20.0 -> -20
                else -> -60
            }
        }

        if (candidate.kind == "progressive") {
            candidate.contentLengthBytes?.let { bytes ->
                score += when {
                    bytes >= LARGE_PROGRESSIVE_BYTES -> 30
                    bytes >= MEDIUM_PROGRESSIVE_BYTES -> 15
                    bytes < SMALL_PROGRESSIVE_BYTES -> -50
                    else -> 0
                }
            }
        }

        candidate.maxHeight?.let { h ->
            score += when {
                h >= 1080 -> 25
                h >= 720 -> 20
                h >= 480 -> 10
                h >= 360 -> 5
                else -> 0
            }
        }

        if (candidate.inAllowedHosts) score += 25
        if (candidate.sameOriginAsPage) score += 10
        if (candidate.url in allChildUrls) score -= 30

        return score
    }

    /**
     * Returns verified/eligible candidates sorted best-first, dropping
     * rejected entries and deduplicating child playlists referenced by a
     * surviving HLS master playlist.
     */
    fun rankCandidates(candidates: Collection<StreamCandidate>): List<StreamCandidate> {
        val eligible = candidates.filter { it.rejectedReason == null }
        if (eligible.isEmpty()) return emptyList()

        val allChildUrls = HashSet<String>()
        for (c in eligible) {
            if (c.isHlsMaster) {
                allChildUrls.addAll(c.childPlaylistUrls)
            }
        }

        val deduped = if (allChildUrls.isNotEmpty()) {
            eligible.filterNot { !it.isHlsMaster && it.url in allChildUrls }
                .ifEmpty { eligible }
        } else {
            eligible
        }

        return deduped.sortedWith(
            compareByDescending<StreamCandidate> { scoreCandidate(it, allChildUrls) }
                .thenByDescending { it.capturedAtMs },
        )
    }

    /** Formats the floating pill label from the ranked candidate list. */
    fun formatPillLabel(ranked: List<StreamCandidate>): String {
        if (ranked.isEmpty()) return "Play Native"
        if (ranked.size > 1) return "Play Native (${ranked.size})"
        val height = ranked.first().maxHeight
        return if (height != null && height > 0) {
            "Play Native · ${height}p"
        } else {
            "Play Native"
        }
    }
}
