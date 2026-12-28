package id.nhasix.kuron_native.kuron_native

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import java.net.URI
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

/**
 * Item #227 (Codex NEEDS FIX round) — strictly typed, secret-safe,
 * bounded diagnostics for the video Web Page mode.
 *
 * Payload contract: only allow-listed typed fields ever leave this
 * file — host-only strings parsed strictly from HTTP(S) URLs (no
 * path/query/fragment/userinfo, never URL-decoded into logs), enum
 * reason codes, scheme *labels*, integer codes/counts, booleans, and
 * header KEY names. Free text (titles, source labels, error
 * descriptions, raw HTML) is never emitted: it can carry credentials
 * or markup and has no place in the persisted ErrorLog.
 *
 * Delivery mirrors [VideoProgressDispatcher] (volatile sink, main
 * thread posting) hardened with:
 *  - a sink-generation guard: events queued for a replaced/cancelled
 *    EventChannel sink are dropped, never delivered stale;
 *  - an opt-in collection gate ([collectionEnabled], default off)
 *    checked *before* any payload is built by callers;
 *  - a per-session rate limiter (total cap + bounded dedupe set) so
 *    redirect loops / ad storms cannot flood the 200-entry FIFO.
 */
/** Fixed scheme allowlist — arbitrary scheme strings never reach logs. */
enum class DiagnosticScheme(val label: String) {
    HTTP("http"), HTTPS("https"), INTENT("intent"), JAVASCRIPT("javascript"),
    DATA("data"), BLOB("blob"), ABOUT("about"), FILE("file"), OTHER("other");

    companion object {
        fun fromScheme(raw: String?): DiagnosticScheme =
            when (raw?.trim()?.lowercase()) {
                "http" -> HTTP
                "https" -> HTTPS
                "intent" -> INTENT
                "javascript" -> JAVASCRIPT
                "data" -> DATA
                "blob" -> BLOB
                "about" -> ABOUT
                "file" -> FILE
                else -> OTHER
            }
    }
}

/** Fixed source-kind allowlist — raw playlist kind strings never reach logs. */
enum class DiagnosticKind(val label: String) {
    NATIVE("native"), WEB("web"), HLS("hls"), MP4("mp4"), OTHER("other");

    companion object {
        fun fromKind(raw: String?): DiagnosticKind =
            when (raw?.trim()?.lowercase()) {
                "native" -> NATIVE
                "web", "page" -> WEB
                "hls" -> HLS
                "mp4" -> MP4
                else -> OTHER
            }
    }
}

object VideoDiagnosticSanitizer {
    private val STRICT_HOST =
        Regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$")
    private val TOKEN = Regex("^[a-z0-9][a-z0-9_-]{0,63}$")

    private val SENSITIVE_HEADER_KEYS = setOf(
        "cookie", "set-cookie", "authorization", "proxy-authorization",
    )

    private fun hasControl(raw: String): Boolean =
        raw.any { it.code < 0x20 || it.code == 0x7F }

    /**
     * Strict HTTP(S) URL -> lowercase host only, or null. Rejects:
     * non-http(s) schemes, missing/unparseable hosts, encoded (%)
     * authorities (never decoded into logs), and control characters
     * anywhere in the input. Query data can never be recovered as a
     * host: a bare `?query` or `host?query` input is not a URL here
     * and yields null.
     */
    fun hostOf(raw: String?): String? {
        if (raw.isNullOrBlank() || hasControl(raw)) return null
        val uri = runCatching { URI(raw.trim()) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase().orEmpty()
        if (scheme != "http" && scheme != "https") return null
        // Encoded hosts reject; `%` in userinfo passwords is fine
        // (host is what matters, and it is never decoded into logs).
        val authority = uri.rawAuthority.orEmpty()
        val hostPort = authority.substringAfterLast('@', authority)
        if (hostPort.contains('%')) return null
        val host = uri.host?.lowercase().orEmpty()
        if (host.length > 253 || !STRICT_HOST.matches(host)) return null
        return host
    }

    // Known nhplayer endpoints whose basename may name the 403 in
    // diagnostics. Arbitrary segments can be path tokens on other
    // hosts, so emission is gated to this exact host+endpoint set
    // (mirrored in the Dart bridge sanitizer).
    private val NHPLAYER_HOSTS = setOf("nhplayer.com", "www.nhplayer.com")
    private val NHPLAYER_ENDPOINT_BASENAMES = setOf(
        "player.php", "player-core-v2.php", "track-play.php",
    )

    /**
     * Known nhplayer endpoint basename (`player.php` /
     * `player-core-v2.php` / `track-play.php`) from a strict
     * HTTP(S) URL, or null. Same strict parse as [hostOf], plus:
     * host must be exactly `nhplayer.com`/`www.nhplayer.com` and
     * the last raw-path segment (lowercased) must be a known
     * endpoint above. Query/fragment/userinfo are never inspected
     * beyond the parse, encoded segments are rejected by the
     * allowlist match (never decoded), and every other host/path
     * yields null — an arbitrary segment is never echoed, since
     * on other hosts it could be a secret-bearing path token.
     */
    fun nhPlayerEndpointBasenameOf(raw: String?): String? {
        if (raw.isNullOrBlank() || hasControl(raw)) return null
        val uri = runCatching { URI(raw.trim()) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase().orEmpty()
        if (scheme != "http" && scheme != "https") return null
        val authority = uri.rawAuthority.orEmpty()
        val hostPort = authority.substringAfterLast('@', authority)
        if (hostPort.contains('%')) return null
        val host = uri.host?.lowercase().orEmpty()
        if (host.length > 253 || !STRICT_HOST.matches(host)) return null
        if (host !in NHPLAYER_HOSTS) return null
        val segment = uri.rawPath.orEmpty().substringAfterLast('/')
            .lowercase()
        return if (segment in NHPLAYER_ENDPOINT_BASENAMES) segment else null
    }

    /**
     * Bare hostname config fields (`webBaseHost`, allow-list entries)
     * or an HTTP(S) URL (delegates to [hostOf]). Strict charset only:
     * any `%`, `?`, `#`, `/`, `@`, `:`, whitespace-after-trim or
     * control character rejects. Query-as-host probes (`a.com?x=1`,
     * `?token=…`) and encoded line breaks (`%0d`, `%0a`) never parse.
     */
    fun configHostOf(raw: String?): String? {
        if (raw.isNullOrBlank() || hasControl(raw)) return null
        val value = raw.trim()
        if (value.isEmpty() || value.length > 253) return null
        if (value.contains("://")) return hostOf(value)
        val lower = value.lowercase()
        if (!STRICT_HOST.matches(lower)) return null
        return lower
    }

    /** `scheme://host[:port]` for strict HTTP(S) inputs, null otherwise. */
    fun originOf(raw: String?): String? {
        if (raw.isNullOrBlank() || hasControl(raw)) return null
        val uri = runCatching { URI(raw.trim()) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase().orEmpty()
        if (scheme != "http" && scheme != "https") return null
        val authority = uri.rawAuthority.orEmpty()
        val hostPort = authority.substringAfterLast('@', authority)
        if (hostPort.contains('%')) return null
        val host = uri.host?.lowercase().orEmpty()
        if (host.length > 253 || !STRICT_HOST.matches(host)) return null
        val port = uri.port
        if (port != -1 && port !in 1..65535) return null
        return if (port == -1) "$scheme://$host" else "$scheme://$host:$port"
    }

    /**
     * Lowercase scheme *label* from the fixed allowlist enum only
     * (never a URL/payload); anything else maps to [DiagnosticScheme.OTHER].
     */
    fun schemeLabelOf(scheme: String?): String =
        DiagnosticScheme.fromScheme(scheme).label

    /** Allow-listed identifier token (`[a-z0-9][a-z0-9_-]{0,63}`), null otherwise. */
    fun tokenOf(raw: String?): String? {
        if (raw.isNullOrBlank() || hasControl(raw)) return null
        val value = raw.trim().lowercase()
        return if (TOKEN.matches(value)) value else null
    }

    /**
     * Header KEY names only. Sensitive keys (Cookie/Authorization/…)
     * are dropped entirely — never emitted in any form — and the key
     * shape is restricted to `[a-z0-9-]+`, max 12, sorted.
     */
    fun headerKeys(keys: Collection<String>): List<String> {
        val out = ArrayList<String>()
        for (raw in keys) {
            val key = raw.trim().lowercase()
            if (key.isEmpty() || key in SENSITIVE_HEADER_KEYS) continue
            if (!key.all { it.isLowerCase() || it.isDigit() || it == '-' }) continue
            out.add(key)
            if (out.size >= 12) break
        }
        out.sort()
        return out
    }

    /** Count of sensitive header keys present (values never inspected). */
    fun sensitiveHeaderKeyCount(keys: Collection<String>): Int =
        keys.count { it.trim().lowercase() in SENSITIVE_HEADER_KEYS }

    // Console classification (Item: Anihentai nhplayer diagnostics).
    // STRUCTURED-ONLY by design (Codex rounds 1-3): page JS text is
    // attacker-influenced and redaction-by-regex always leaves a
    // bypass shape (bare `Basic <b64>`, JSON dumps, ...), so NO
    // free text is ever persisted — only allow-listed classifier
    // tokens extracted from it: JS error class, Chromium net-error
    // code, and a 3-digit HTTP status. The raw message never leaves
    // the caller's gate-checked lambda.
    private val CONSOLE_ERROR_CLASS = Regex(
        "\\b(TypeError|ReferenceError|SyntaxError|RangeError|EvalError|URIError|AggregateError)\\b",
    )
    private val CONSOLE_NET_ERROR = Regex("\\b(ERR_[A-Z][A-Z0-9_]{2,40})\\b")
    private val CONSOLE_HTTP_STATUS = Regex("\\b([1-5][0-9]{2})\\b")

    // Fixed Chromium net-error allowlist (Codex round 4): a bare
    // ERR_ shape is caller-controlled (`ERR_<base64>` smuggles text),
    // so only these exact codes may persist. Mirrored in Dart.
    private val CONSOLE_NET_ERRORS = setOf(
        "ERR_ABORTED", "ERR_ACCESS_DENIED", "ERR_ADDRESS_UNREACHABLE",
        "ERR_BLOCKED_BY_CLIENT", "ERR_BLOCKED_BY_RESPONSE",
        "ERR_CACHE_MISS", "ERR_CERT_AUTHORITY_INVALID",
        "ERR_CERT_COMMON_NAME_INVALID", "ERR_CERT_DATE_INVALID",
        "ERR_CERT_REVOKED", "ERR_CONNECTION_CLOSED",
        "ERR_CONNECTION_REFUSED", "ERR_CONNECTION_RESET",
        "ERR_DISK_FULL", "ERR_EMPTY_RESPONSE", "ERR_FAILED",
        "ERR_FILE_NOT_FOUND", "ERR_HTTP2_PROTOCOL_ERROR",
        "ERR_INET_DISCONNECTED", "ERR_INSUFFICIENT_RESOURCES",
        "ERR_INTERNET_DISCONNECTED", "ERR_INVALID_RESPONSE",
        "ERR_NAME_NOT_RESOLVED", "ERR_NETWORK_CHANGED",
        "ERR_PROXY_CONNECTION_FAILED", "ERR_SSL_CLIENT_AUTH_CERT_NEEDED",
        "ERR_SSL_PROTOCOL_ERROR", "ERR_TIMED_OUT",
        "ERR_TOO_MANY_REDIRECTS", "ERR_TUNNEL_CONNECTION_FAILED",
        "ERR_UNEXPECTED_PROXY_AUTH",
    )

    /** Allow-listed console classifiers; empty = no signal matched. */
    data class ConsoleClassifiers(
        val errorClass: String?,
        val netError: String?,
        val httpStatus: Int,
    )

    fun consoleClassifiersOf(raw: String?): ConsoleClassifiers {
        if (raw.isNullOrBlank()) return ConsoleClassifiers(null, null, 0)
        val errorClass = CONSOLE_ERROR_CLASS.find(raw)
            ?.groupValues?.get(1)
            ?.let { tokenOf(it) }
        val netError = CONSOLE_NET_ERROR.find(raw)
            ?.groupValues?.get(1)
            ?.takeIf { it in CONSOLE_NET_ERRORS }
            ?.let { tokenOf(it) }
        val httpStatus = CONSOLE_HTTP_STATUS.find(raw)
            ?.groupValues?.get(1)
            ?.toIntOrNull()
            ?.takeIf { it in 100..599 }
            ?: 0
        return ConsoleClassifiers(errorClass, netError, httpStatus)
    }
}

/**
 * Engine-scoped sink identity (pure JVM, unit-testable without
 * Android). Each attach/detach bumps the generation; a delivery
 * captured under an older generation (queued on the main handler,
 * or racing a replacement EventChannel) is stale and must drop.
 */
class VideoDiagnosticSinkGuard<S> {
    private val sinkRef = AtomicReference<S?>(null)
    private val generation = AtomicLong(0L)

    fun attach(sink: S): Long {
        sinkRef.set(sink)
        return generation.incrementAndGet()
    }

    fun detach() {
        sinkRef.set(null)
        generation.incrementAndGet()
    }

    fun current(): Pair<S, Long>? {
        val sink = sinkRef.get() ?: return null
        return sink to generation.get()
    }

    fun isCurrent(sink: S, capturedGeneration: Long): Boolean =
        sinkRef.get() === sink && generation.get() == capturedGeneration

    fun generation(): Long = generation.get()
}

/** Thread-safe ad-block counter (incremented off-main from WebView callbacks). */
class AdBlockCounter {
    private val count = AtomicInteger(0)

    fun increment(): Int = count.incrementAndGet()

    /**
     * Counts a blocked ad only while collection is opted in; returns
     * the new count, or null (counter untouched) when opted out.
     */
    fun noteBlocked(collectionEnabled: Boolean): Int? =
        if (collectionEnabled) increment() else null

    fun reset() {
        count.set(0)
    }

    fun get(): Int = count.get()
}

/**
 * Owner-scoped native state (pure JVM, unit-testable): one engine
 * plugin instance owns the sink + opt-in flag. A replacement attach
 * wins (new engine), but a stale owner's detach/setEnabled is a
 * no-op — it can never clear the current owner's state.
 */
class OwnerScopedDiagnosticState<S> {
    private val ownerRef = AtomicReference<String?>(null)
    private val enabled = AtomicBoolean(false)
    private val sinkGuard = VideoDiagnosticSinkGuard<S>()

    fun attach(owner: String, sink: S): Long {
        // Fail closed on owner handoff: a replacement engine starts
        // opted OUT until it explicitly opts in, never inheriting the
        // previous owner's opt-in.
        val previous = ownerRef.get()
        if (previous != owner) {
            enabled.set(false)
        }
        ownerRef.set(owner)
        return sinkGuard.attach(sink)
    }

    /** Clears sink + owner + opt-in only when [owner] is current. */
    fun detachIfOwner(owner: String): Boolean {
        if (ownerRef.get() != owner) return false
        ownerRef.set(null)
        sinkGuard.detach()
        enabled.set(false)
        return true
    }

    /**
     * Applies the opt-in flag only for the current owner. With no
     * owner yet (opt-in toggled before any listen) the caller claims
     * ownership so its later detach can clear the flag.
     */
    fun setEnabled(owner: String, value: Boolean): Boolean {
        // Strictly owner-scoped: only the current owner (or a first
        // claimant when no owner exists) may change opt-in. A stale
        // engine can neither disable nor enable the active owner;
        // the round-4 repro (B opt-out before B attach) still works
        // because attach() itself fails closed on handoff, and a
        // released predecessor leaves ownerRef == null for B to claim.
        var current = ownerRef.get()
        if (current == null) {
            if (ownerRef.compareAndSet(null, owner)) {
                enabled.set(value)
                return true
            }
            current = ownerRef.get()
        }
        if (current != owner) return false
        enabled.set(value)
        return true
    }

    fun isEnabled(): Boolean = enabled.get()

    fun isOwner(owner: String?): Boolean = owner != null && ownerRef.get() == owner

    /**
     * True only when [owner] is the active sink owner AND opted in.
     * Missing/unknown owner fails closed (false).
     */
    fun isEnabledForOwner(owner: String?): Boolean =
        owner != null && ownerRef.get() == owner && enabled.get()

    fun current(): Pair<S, Long>? = sinkGuard.current()

    fun isCurrent(sink: S, generation: Long): Boolean =
        sinkGuard.isCurrent(sink, generation)
}

/**
 * Bounded per-session admission control. Total admissions are capped
 * ([MAX_EVENTS_PER_SESSION]); exact repeats are de-duplicated within a
 * bounded key set (cleared when full — the total cap still applies).
 * Ad-block events are summarized by the caller via [AdBlockCounter]
 * thresholds instead of logging every blocked request.
 */
class VideoDiagnosticRateLimiter(
    private val maxEventsPerSession: Int = MAX_EVENTS_PER_SESSION,
    private val maxDedupeKeys: Int = MAX_DEDUPE_KEYS,
) {
    private val seen = HashSet<String>()
    private var admittedCount = 0

    @Synchronized
    fun admit(event: String, key: String): Boolean {
        if (admittedCount >= maxEventsPerSession) return false
        val dedupeKey = "$event|$key"
        if (dedupeKey in seen) return false
        if (seen.size >= maxDedupeKeys) seen.clear()
        seen.add(dedupeKey)
        admittedCount++
        return true
    }

    @Synchronized
    fun reset() {
        seen.clear()
        admittedCount = 0
    }

    @Synchronized
    fun admitted(): Int = admittedCount

    companion object {
        const val MAX_EVENTS_PER_SESSION = 48
        const val MAX_DEDUPE_KEYS = 64

        /** Emit an ad-block summary every this many blocked requests. */
        const val AD_BLOCK_SUMMARY_INTERVAL = 25
    }
}

/**
 * Activity-session gate (pure JVM): generation bump + limiter reset
 * happen atomically under one lock, and admission (token check +
 * limiter admit) runs under the same lock — an old-session admission
 * can never race a new-session reset and slip into the new budget.
 */
class DiagnosticSessionGate(
    private val limiterFactory: () -> VideoDiagnosticRateLimiter =
        { VideoDiagnosticRateLimiter() },
) {
    private val lock = Any()
    private var generationCounter = 0L

    /** Token + budget stored together per launching engine owner. */
    private class SessionEntry(
        val token: Long,
        val limiter: VideoDiagnosticRateLimiter,
        val nativeBudget: NativeDiagnosticBudget = NativeDiagnosticBudget(),
    )

    private val sessionByOwner = HashMap<String, SessionEntry>()

    /**
     * Begins (or rotates) the session for [ownerId] atomically with a
     * FRESH per-owner budget, returning its token. Other owners'
     * tokens and budgets stay untouched — beginSession(B) never
     * resets/refills A's exhausted budget, and a disabled engine
     * launching a player cannot invalidate the active player's
     * session. Null owner = unbound session that can never admit
     * (fail closed) and creates no entry.
     */
    fun beginSession(ownerId: String?): Long = synchronized(lock) {
        generationCounter++
        if (ownerId != null) {
            sessionByOwner[ownerId] =
                SessionEntry(generationCounter, limiterFactory())
        }
        generationCounter
    }

    fun currentGeneration(): Long = synchronized(lock) { generationCounter }

    /**
     * Admission: token must be the live session for [expectedOwnerId]
     * and that owner's budget admits. Missing/unknown owner fails
     * closed.
     */
    fun admit(
        expectedSession: Long?,
        expectedOwnerId: String?,
        event: String,
        key: String,
    ): Boolean =
        synchronized(lock) {
            val entry = expectedOwnerId?.let { sessionByOwner[it] }
            if (entry == null) {
                false
            } else if (expectedSession != null && entry.token != expectedSession) {
                false
            } else {
                entry.limiter.admit(event, key)
            }
        }

    /** Delivery re-check: token still names [ownerId]'s live session. */
    fun isCurrent(token: Long, ownerId: String?): Boolean =
        synchronized(lock) {
            ownerId != null && sessionByOwner[ownerId]?.token == token
        }

    /**
     * Item 237 — native playback admission under the same session
     * gate, with its own per-group budget (info/load/decision), so
     * repeated load errors cannot consume decision slots and legacy
     * Web events cannot reset the native budget.
     */
    fun admitNative(
        expectedSession: Long?,
        expectedOwnerId: String?,
        group: NativeDiagnosticBudget.Group,
        event: String,
        key: String,
    ): Boolean =
        synchronized(lock) {
            val entry = expectedOwnerId?.let { sessionByOwner[it] }
            if (entry == null) {
                false
            } else if (expectedSession != null && entry.token != expectedSession) {
                false
            } else {
                entry.nativeBudget.admit(group, event, key)
            }
        }

    /**
     * Item 237 — token-matching session end (Activity teardown):
     * removes [ownerId]'s entry only when [token] is still its live
     * token, so a superseded Activity can never retire its
     * successor's session. Queued deliveries then fail the
     * [isCurrent] delivery re-check.
     */
    fun endSession(ownerId: String?, token: Long) {
        synchronized(lock) {
            if (ownerId != null && sessionByOwner[ownerId]?.token == token) {
                sessionByOwner.remove(ownerId)
            }
        }
    }

    /**
     * Retires [ownerId]'s session entry (engine detach). Sink
     * cancellation alone (listener onCancel) must NOT call this —
     * the entry survives opt-out -> re-enable within the engine.
     */
    fun retireOwner(ownerId: String) {
        synchronized(lock) {
            sessionByOwner.remove(ownerId)
        }
    }
}

object VideoDiagnosticDispatcher {
    /** Owner-scoped sink + opt-in (one engine plugin instance owns both). */
    private val scopedState = OwnerScopedDiagnosticState<EventChannel.EventSink>()
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Atomic session generation + budget (see [DiagnosticSessionGate]). */
    val sessionGate = DiagnosticSessionGate()

    /** Retires [ownerId]'s session entry (actual engine detach only). */
    fun retireOwner(ownerId: String) {
        releaseOwner(ownerId)
        sessionGate.retireOwner(ownerId)
    }

    fun setCollectionEnabled(owner: String, enabled: Boolean): Boolean =
        scopedState.setEnabled(owner, enabled)

    fun isCollectionEnabled(): Boolean = scopedState.isEnabled()

    /**
     * True only when [ownerId] is the active opted-in sink owner.
     * Missing/unknown owner fails closed (false).
     */
    fun isEnabledForOwner(ownerId: String?): Boolean =
        scopedState.isEnabledForOwner(ownerId)

    /**
     * Pre-collection predicate for player callbacks: owner is the
     * active opted-in sink owner AND [token] is that owner's live
     * session. A superseded player of the same owner fails here
     * immediately — before any payload building or ad counting.
     */
    fun isCollectionActiveFor(ownerId: String?, token: Long): Boolean =
        scopedState.isEnabledForOwner(ownerId) && sessionGate.isCurrent(token, ownerId)

    fun sessionGeneration(): Long = sessionGate.currentGeneration()

    /**
     * Begins a new activity session for the launching engine owner
     * atomically; returns its token. Null/unknown owner sessions can
     * never admit (fail closed at admission and delivery).
     */
    fun beginSession(ownerId: String?): Long = sessionGate.beginSession(ownerId)

    fun setSink(owner: String, sink: EventChannel.EventSink?) {
        if (sink == null) {
            releaseOwner(owner)
        } else {
            scopedState.attach(owner, sink)
        }
    }

    /**
     * Engine teardown for [owner]: invalidates ONLY the sink (and
     * opt-in) when that owner is still current — a stale plugin
     * detaching after a replacement engine attached is a no-op.
     * Deliberately does NOT bump the player session generation or
     * reset the budget: sink cancellation is separate from player-
     * session invalidation, otherwise an active player would be
     * permanently stale after an opt-out -> re-enable cycle.
     * Sessions advance only via [beginSession] (new Activity).
     */
    fun releaseOwner(owner: String) {
        scopedState.detachIfOwner(owner)
    }

    fun resetSession(ownerId: String? = null) {
        sessionGate.beginSession(ownerId)
    }

    /** Item 237 — token-matching session end at Activity teardown. */
    fun endSession(ownerId: String?, token: Long) {
        sessionGate.endSession(ownerId, token)
    }

    /**
     * Item 237 — native playback emission under the separate
     * per-group native budget (see [NativeDiagnosticBudget]). Same
     * owner/session/sink delivery re-checks as [emit].
     */
    fun emitNative(
        event: String,
        fields: Map<String, Any?>,
        dedupeKey: String,
        group: NativeDiagnosticBudget.Group,
        expectedSession: Long? = null,
        expectedOwnerId: String? = null,
    ) {
        if (!scopedState.isEnabledForOwner(expectedOwnerId)) return
        val (sink, generation) = scopedState.current() ?: return
        val session = expectedSession ?: return
        if (!sessionGate.admitNative(expectedSession, expectedOwnerId, group, event, dedupeKey)) {
            return
        }
        deliverPayload(event, fields, sink, generation, session, expectedOwnerId)
    }

    private fun deliverPayload(
        event: String,
        fields: Map<String, Any?>,
        sink: EventChannel.EventSink,
        generation: Long,
        session: Long,
        expectedOwnerId: String?,
    ) {
        val payload = LinkedHashMap<String, Any?>(fields.size + 1)
        payload["event"] = event
        payload.putAll(fields)
        fun deliver() {
            if (!scopedState.isEnabledForOwner(expectedOwnerId)) return
            if (!sessionGate.isCurrent(session, expectedOwnerId)) return
            if (scopedState.isCurrent(sink, generation)) {
                sink.success(payload)
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            deliver()
        } else {
            mainHandler.post { deliver() }
        }
    }

    /**
     * Emits [fields] tagged with [event] when collection is enabled, a
     * Dart listener is attached, and the session limiter admits.
     * Queued deliveries re-validate sink identity + generation, so a
     * cancel/detach/replacement between queue and delivery drops the
     * event silently. No queue beyond the main handler post, no
     * timers, no leak.
     */
    fun emit(
        event: String,
        fields: Map<String, Any?>,
        dedupeKey: String? = null,
        expectedSession: Long? = null,
        expectedOwnerId: String? = null,
    ) {
        // Owner-bound admission (fail closed): token's owner must be
        // the currently active opted-in sink owner. Missing/unknown
        // owner, foreign owner, or opted-out owner never admits —
        // and callers gate lazy payload building/ad counting on the
        // same isEnabledForOwner predicate before reaching here.
        if (!scopedState.isEnabledForOwner(expectedOwnerId)) return
        val (sink, generation) = scopedState.current() ?: return
        // Atomic admission: per-activity token checked against its
        // owner's live session and budget admitted under the gate
        // lock, so this can never race a concurrent session reset.
        val session = expectedSession ?: return
        val key = dedupeKey
            ?: (fields["host"] as? String)
            ?: event
        if (!sessionGate.admit(expectedSession, expectedOwnerId, event, key)) {
            return
        }
        deliverPayload(event, fields, sink, generation, session, expectedOwnerId)
    }
}
