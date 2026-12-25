package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import id.nhasix.kuron_native.kuron_native.download.TypedHttpStatusCause
import java.lang.ref.WeakReference
import java.util.UUID

/**
 * Item 237 — opt-in native playback diagnostics (sanitized).
 *
 * One ephemeral playback reference (generated in memory only when
 * collection first admits work) correlates one Activity's handoff,
 * source selections, load errors, player decisions and stall
 * recoveries. Only closed-enum labels, bounded integers, the
 * reference and exact-allowlisted public hosts ever leave this file:
 * no paths, query, fragment, userinfo, ports, headers, exception
 * text, titles, content/progress identifiers or media bytes. Nothing
 * here drives playback behavior, restore, or storage keys.
 */
object NativePlaybackRoutes {
    /** Exact-match public host allowlist — no wildcards, no subdomains. */
    val APPROVED_HOSTS: Set<String> = setOf(
        "iwara.tv",
        "api.iwara.tv",
        "mikoto.iwara.tv",
        "hime.iwara.tv",
    )

    /** Sanitized route: closed scheme label + allowlisted host or null. */
    data class SanitizedRoute(val scheme: String, val host: String?)

    fun sanitize(rawUrl: String?): SanitizedRoute =
        SanitizedRoute(schemeOf(rawUrl), approvedHostOf(rawUrl))

    fun sanitizeUri(uri: Uri?): SanitizedRoute =
        sanitize(uri?.toString())

    /** Fixed scheme enum only; anything else is `other`. */
    fun schemeOf(rawUrl: String?): String =
        when (parseScheme(rawUrl)) {
            "http" -> "http"
            "https" -> "https"
            "file" -> "file"
            "content" -> "content"
            else -> "other"
        }

    /** Allowlisted public host only; every other host is suppressed. */
    fun approvedHostOf(rawUrl: String?): String? {
        val host = VideoDiagnosticSanitizer.hostOf(rawUrl) ?: return null
        return host.takeIf { it in APPROVED_HOSTS }
    }

    private fun parseScheme(rawUrl: String?): String? {
        if (rawUrl.isNullOrBlank() || rawUrl.any { it.code < 0x20 || it.code == 0x7F }) {
            return null
        }
        val scheme = runCatching { java.net.URI(rawUrl.trim()).scheme }
            .getOrNull()?.lowercase()
        // Android content/file URIs parse fine via java.net.URI too.
        return scheme
    }
}

/** Closed native diagnostic vocabularies — raw strings never emitted. */
object NativeDiagnosticLabels {
    val HANDOFFS = setOf("single", "playlist", "tracked", "other")
    val SOURCE_TYPES = setOf("hls", "dash", "progressive", "web", "other")
    val STAGES = setOf("playlist", "init", "segment", "other")
    val LOAD_DECISIONS = setOf("load_only")
    val PLAYER_DECISIONS = setOf(
        "rollback", "live_rejoin", "retry", "next_native", "web", "terminal",
    )
    val RECOVERIES = setOf("stall_refresh", "next_native", "web", "manual")

    fun handoffOf(raw: String?): String =
        raw?.trim()?.lowercase()?.takeIf { it in HANDOFFS } ?: "other"
}

object NativeLoadMapping {
    /**
     * Per-load stage from typed Media3 evidence only — URI text,
     * suffixes, ranges and exception messages are never inspected.
     * An HLS media failure is `segment` only when the typed HTTP
     * exception's DataSpec is the *same object* as the load's: HLS
     * 1.5.1 performs private init DataSpecs inside media chunks and
     * replaces DataSpecs on resumed reads, so a distinct object can
     * never establish the stage (ambiguous cases stay `other`).
     */
    fun stageFor(
        dataType: Int,
        trackType: Int,
        sourceType: String,
        isHttpError: Boolean,
        sameDataSpec: Boolean,
    ): String {
        if (trackType == C.TRACK_TYPE_TEXT) return "other"
        return when (dataType) {
            C.DATA_TYPE_MANIFEST ->
                if (sourceType == "hls" || sourceType == "dash") "playlist" else "other"
            C.DATA_TYPE_MEDIA_INITIALIZATION -> "init"
            C.DATA_TYPE_MEDIA -> when (sourceType) {
                "dash" -> "segment"
                "hls" -> if (isHttpError && sameDataSpec) "segment" else "other"
                else -> "other"
            }
            else -> "other"
        }
    }

    /** Four-value duration bucket; null when negative/unknown. */
    fun loadTimeBucket(loadDurationMs: Long): String? = when {
        loadDurationMs < 0L -> null
        loadDurationMs < 1_000L -> "lt1s"
        loadDurationMs < 5_000L -> "1to5s"
        loadDurationMs < 15_000L -> "5to15s"
        else -> "gte15s"
    }

    /**
     * Resolved source type label. [contentType] is Media3's
     * `Util.inferContentTypeForUriAndMimeType` result (the same inputs
     * `DefaultMediaSourceFactory` uses); [kind] is only a fallback for
     * kinds Media3 reports as OTHER (plain progressive files).
     */
    fun resolveSourceType(contentType: Int, kind: String?): String =
        when (contentType) {
            C.CONTENT_TYPE_HLS -> "hls"
            C.CONTENT_TYPE_DASH -> "dash"
            else -> when (kind?.trim()?.lowercase()) {
                "hls" -> "hls"
                "dash" -> "dash"
                "progressive", "mp4" -> "progressive"
                else -> "other"
            }
        }

    /**
     * Walks at most four cause links for a typed HTTP status:
     * [HttpDataSource.InvalidResponseCodeException.responseCode] or
     * the range transport's typed status. Missing stays absent —
     * a Media3 code is never substituted for a real status.
     */
    fun httpStatusOf(error: Throwable?): Int? {
        var current: Throwable? = error
        repeat(4) {
            val cur = current ?: return null
            when (cur) {
                is HttpDataSource.InvalidResponseCodeException ->
                    return cur.responseCode.takeIf { it in 100..599 }
                is TypedHttpStatusCause ->
                    cur.httpStatusCode?.takeIf { it in 100..599 }?.let { return it }
            }
            current = cur.cause
        }
        return null
    }

    /** Bounded `DataSourceException.reason` code when supplied. */
    fun httpReasonOf(error: Throwable?): Int? {
        var current: Throwable? = error
        repeat(4) {
            val cur = current ?: return null
            if (cur is HttpDataSource.HttpDataSourceException) return cur.reason
            current = cur.cause
        }
        return null
    }

    /** The failed request's DataSpec from the typed HTTP exception. */
    fun failedDataSpecOf(error: Throwable?): DataSpec? {
        var current: Throwable? = error
        repeat(4) {
            val cur = current ?: return null
            if (cur is HttpDataSource.HttpDataSourceException) return cur.dataSpec
            current = cur.cause
        }
        return null
    }
}

/**
 * Bounded per-playback native admission: separate caps for info (8),
 * load errors (8) and player decisions (8), with a bounded dedupe
 * set. Load-error exhaustion can never consume decision slots, and
 * the legacy Web limiter budget is entirely separate.
 */
class NativeDiagnosticBudget(
    private val maxPerGroup: Int = MAX_PER_GROUP,
    private val maxDedupeKeys: Int = MAX_DEDUPE_KEYS,
) {
    enum class Group { INFO, LOAD, DECISION }

    private val admitted = IntArray(Group.entries.size)
    private val seen = HashSet<String>()

    @Synchronized
    fun admit(group: Group, event: String, key: String): Boolean {
        if (admitted[group.ordinal] >= maxPerGroup) return false
        val dedupeKey = "${group.name}/$event|$key"
        if (dedupeKey in seen) return false
        if (seen.size >= maxDedupeKeys) seen.clear()
        seen.add(dedupeKey)
        admitted[group.ordinal]++
        return true
    }

    @Synchronized
    fun admittedCount(group: Group): Int = admitted[group.ordinal]

    @Synchronized
    fun reset() {
        admitted.fill(0)
        seen.clear()
    }

    companion object {
        const val MAX_PER_GROUP = 8
        const val MAX_DEDUPE_KEYS = 64
    }
}

/** Sanitized snapshot of the most recent load error for one attempt. */
internal data class LastLoadSnapshot(
    val stage: String,
    val attempt: Int,
)

/**
 * Per-Activity native diagnostic state. Pure JVM apart from the
 * injected emit/isActive lambdas (the Activity binds them to the
 * owner-scoped dispatcher). The ephemeral reference is generated
 * lazily on the first admitted event and never persisted.
 */
class NativePlaybackDiagnostics(
    private val emit: (
        event: String,
        fields: Map<String, Any?>,
        dedupeKey: String,
        group: NativeDiagnosticBudget.Group,
    ) -> Unit,
    private val isActive: () -> Boolean,
) {
    var playbackRef: String? = null
        private set

    var handoffLabel: String = "other"
        private set

    /** Ordinal of the currently installed native source (-1 before any). */
    var currentAttempt: Int = -1
        private set

    var currentSourceIndex: Int? = null
        private set

    var currentSourceType: String = "other"
        private set

    private var currentRoute: NativePlaybackRoutes.SanitizedRoute =
        NativePlaybackRoutes.SanitizedRoute("other", null)

    private var lastLoadRef: WeakReference<Throwable>? = null
    private var lastLoad: LastLoadSnapshot? = null

    var closed: Boolean = false
        private set

    private fun ensureRef(): String? {
        if (closed || !isActive()) return null
        playbackRef?.let { return it }
        val ref = UUID.randomUUID().toString()
        playbackRef = ref
        return ref
    }

    private fun baseFields(
        ref: String,
        route: NativePlaybackRoutes.SanitizedRoute = currentRoute,
    ): MutableMap<String, Any?> {
        val fields = LinkedHashMap<String, Any?>()
        fields["playback"] = ref
        fields["handoff"] = handoffLabel
        if (currentAttempt >= 0) fields["attempt"] = currentAttempt
        currentSourceIndex?.let { fields["sourceIndex"] = it }
        fields["sourceType"] = currentSourceType
        fields["scheme"] = route.scheme
        route.host?.let { fields["host"] = it }
        return fields
    }

    private fun fire(
        event: String,
        fields: Map<String, Any?>,
        dedupeKey: String,
        group: NativeDiagnosticBudget.Group,
    ) {
        if (closed || playbackRef == null) return
        emit(event, fields, dedupeKey, group)
    }

    /** First event of a launch (even when it starts on the Web Page). */
    fun begin(handoff: String?): String? {
        handoffLabel = NativeDiagnosticLabels.handoffOf(handoff)
        val ref = ensureRef() ?: return null
        fire(
            "native-handoff",
            baseFields(ref),
            "handoff",
            NativeDiagnosticBudget.Group.INFO,
        )
        return ref
    }

    /**
     * A native source installation increments the attempt ordinal.
     * In-place prepare() calls keep the ordinal (same installed
     * source). Returns the new attempt (or -1 when closed).
     */
    fun onSourceSelected(
        index: Int?,
        type: String,
        route: NativePlaybackRoutes.SanitizedRoute,
    ): Int {
        if (closed) return -1
        currentAttempt += 1
        currentSourceIndex = index
        currentSourceType = type.takeIf { it in NativeDiagnosticLabels.SOURCE_TYPES } ?: "other"
        currentRoute = route
        lastLoadRef = null
        lastLoad = null
        val ref = ensureRef() ?: return currentAttempt
        val fields = baseFields(ref)
        fire(
            "native-selected",
            fields,
            "selected/${currentAttempt}",
            NativeDiagnosticBudget.Group.INFO,
        )
        return currentAttempt
    }

    /** Accepted Web Page selection (no native source index). */
    fun onWebSelected(route: NativePlaybackRoutes.SanitizedRoute) {
        if (closed) return
        currentSourceType = "web"
        currentRoute = route
        lastLoadRef = null
        lastLoad = null
        val ref = ensureRef() ?: return
        val fields = baseFields(ref)
        fields.remove("sourceIndex")
        fire(
            "native-selected",
            fields,
            "selected/web/${currentAttempt}",
            NativeDiagnosticBudget.Group.INFO,
        )
    }

    /**
     * Source-local load failure. [capturedAttempt] is the attempt the
     * listener was installed for; stale callbacks from a replaced
     * source are ignored without touching recovery handling.
     */
    fun onLoadError(
        capturedAttempt: Int,
        error: Throwable,
        dataType: Int,
        trackType: Int,
        loadDataSpec: DataSpec?,
        loadDurationMs: Long,
        wasCanceled: Boolean,
    ): Boolean {
        if (closed || capturedAttempt != currentAttempt) return false
        val status = NativeLoadMapping.httpStatusOf(error)
        val failedSpec = NativeLoadMapping.failedDataSpecOf(error)
        val sameSpec = failedSpec != null && loadDataSpec != null && failedSpec === loadDataSpec
        val stage = NativeLoadMapping.stageFor(
            dataType = dataType,
            trackType = trackType,
            sourceType = currentSourceType,
            isHttpError = status != null || failedSpec != null,
            sameDataSpec = sameSpec,
        )
        lastLoadRef = WeakReference(error)
        lastLoad = LastLoadSnapshot(stage, currentAttempt)

        val ref = ensureRef() ?: return false
        // Requested route: the failed HTTP DataSpec wins, then the
        // load's DataSpec, then the already-sanitized selected route.
        // Redirects/internal range routing may differ from the
        // selected URL — these are requested-route labels.
        val requestedUri = failedSpec?.uri ?: loadDataSpec?.uri
        val route = if (requestedUri != null) {
            NativePlaybackRoutes.sanitizeUri(requestedUri)
        } else {
            currentRoute
        }
        val fields = baseFields(ref, route)
        fields["stage"] = stage
        status?.let { fields["statusCode"] = it }
        NativeLoadMapping.httpReasonOf(error)?.let { fields["reason"] = it }
        NativeLoadMapping.loadTimeBucket(loadDurationMs)?.let { fields["loadTime"] = it }
        fields["wasCanceled"] = wasCanceled
        fields["decision"] = "load_only"
        val key = "load/${currentAttempt}/$stage/${status ?: -1}/$wasCanceled"
        fire("native-load-error", fields, key, NativeDiagnosticBudget.Group.LOAD)
        return true
    }

    /** User cancellation of a load emits nothing. */
    fun onLoadCanceled() {
        // Deliberately silent: cancellation is not a failure signal.
    }

    /**
     * Stage for a player decision: copied only from the most recent
     * matching load observation for the exact same exception object
     * (bounded cause walk, one weak reference). Otherwise `other`.
     */
    fun stageForPlayerError(error: Throwable?): String {
        val snapshot = lastLoad ?: return "other"
        val target = lastLoadRef?.get() ?: return "other"
        if (snapshot.attempt != currentAttempt) return "other"
        var current: Throwable? = error
        repeat(4) {
            val cur = current ?: return "other"
            if (cur === target) return snapshot.stage
            current = cur.cause
        }
        return "other"
    }

    /** One record at the executed `onPlayerError` branch. */
    fun onPlayerDecision(
        decision: String,
        errorCode: Int?,
        error: Throwable?,
        nextSourceIndex: Int? = null,
    ) {
        if (closed) return
        val ref = ensureRef() ?: return
        val fields = baseFields(ref)
        fields["stage"] = stageForPlayerError(error)
        errorCode?.let { fields["errorCode"] = it }
        fields["decision"] = decision
        nextSourceIndex?.let { fields["nextSourceIndex"] = it }
        val key = "player/${currentAttempt}/$decision/${nextSourceIndex ?: -1}/${errorCode ?: 0}"
        fire("native-player-error", fields, key, NativeDiagnosticBudget.Group.DECISION)
    }

    /** Stall-watchdog recovery choice (info; carries the failing attempt). */
    fun onRecovery(recovery: String, nextSourceIndex: Int? = null) {
        if (closed) return
        val ref = ensureRef() ?: return
        val fields = baseFields(ref)
        fields["recovery"] = recovery
        nextSourceIndex?.let { fields["nextSourceIndex"] = it }
        val key = "recovery/${currentAttempt}/$recovery/${nextSourceIndex ?: -1}"
        fire("native-recovery", fields, key, NativeDiagnosticBudget.Group.INFO)
    }

    /** Teardown: discard the snapshot; nothing may emit afterwards. */
    fun close() {
        closed = true
        lastLoadRef = null
        lastLoad = null
    }
}
