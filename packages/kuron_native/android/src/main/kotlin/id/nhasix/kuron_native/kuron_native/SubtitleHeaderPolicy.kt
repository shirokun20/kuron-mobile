package id.nhasix.kuron_native.kuron_native

import id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource
import okhttp3.Interceptor
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * Per-hop origin header policy shared by both player factories (plain
 * OkHttp streaming and the bounded range transport). Media3 1.5.1 has no
 * per-subtitle header surface and no cue-offset API, so subtitle safety
 * is enforced here instead: entry headers ride only same-origin requests
 * (scheme + host + effective port), evaluated at EVERY hop by a network
 * interceptor — OkHttp executes redirects below the Transports'
 * initial-request header application, so a hop-scoped check is the only
 * place a cross-origin redirect cannot leak `X-*`/credentials.
 *
 * Rules ([headersForRequest]):
 * - Allowlist (`User-Agent`, `Accept`, `Accept-Language`) always survives.
 * - `Referer` is sent as-is same-origin and degraded to origin-only
 *   cross-origin (no path/query tokens cross origins).
 * - Every other entry header (incl. `Origin`, `X-*`, credentials) is
 *   same-origin only; userinfo-bearing or malformed request URLs fail
 *   closed beyond the allowlist + origin-only Referer.
 * - [allowFamilyCredentials] (handoff entries with no subtitles only)
 *   additionally keeps credential headers inside the same-scheme Iwara
 *   CDN family, per the legacy [RangeChunkedDataSource] rule.
 * - CR/LF-bearing names/values are dropped; `Range` never appears in the
 *   output and the interceptor never touches a request `Range` header
 *   (Media3/transport-owned), so ranged requests pass through untouched.
 *
 * `VideoSubtitleEntry.headers` (track-specific credentials) are applied
 * nowhere: no purpose identity reaches the HTTP layer in Media3 1.5.1,
 * so the field stays parse/storage only. A same-origin media request
 * colliding with a track URL therefore retains normal same-origin entry
 * headers — only credentials-to-other-origins are denied.
 */
internal object SubtitleHeaderPolicy {

    private val ALLOWLIST = setOf("user-agent", "accept", "accept-language")

    /** RFC 7230 token characters — anything else in a header name is invalid. */
    private val TOKEN = Regex("^[!#\$%&'*+\\-.^_`|~0-9A-Za-z]+$")

    /**
     * One entry header is installable as an OkHttp default property only
     * when its name is a valid token, its value is non-blank and free of
     * controls (tab allowed), and it is not `Range` (transport-owned).
     * Sanitizing once before either factory installs defaults keeps a
     * malformed value from failing request building before any
     * interceptor can run.
     */
    fun sanitizeEntryHeaders(
        headers: Map<String, String>,
    ): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for ((rawName, rawValue) in headers) {
            val name = rawName.trim()
            if (!isInstallable(name, rawValue)) continue
            out[name] = rawValue
        }
        return out
    }

    internal fun isInstallable(name: String, value: String): Boolean {
        if (name.isEmpty() || !TOKEN.matches(name)) return false
        if (name.equals("Range", ignoreCase = true)) return false
        if (value.isBlank()) return false
        // OkHttp's headersCheckValue accepts only HTAB / printable ASCII
        // (0x20-0x7E); anything else (controls, DEL, non-ASCII) throws at
        // Request.Builder.header() time, before any interceptor runs.
        for (ch in value) {
            if (ch != '\t' && (ch < ' ' || ch > '~')) return false
        }
        return true
    }

    fun headersForRequest(
        streamOrigin: String,
        entryHeaders: Map<String, String>,
        requestUrl: String,
        allowFamilyCredentials: Boolean,
    ): Map<String, String> {
        val stream = RangeChunkedDataSource.originOf(streamOrigin)
        val streamHttp = streamOrigin.toHttpUrlOrNull()
        val streamHasUserInfo = streamHttp != null &&
            (streamHttp.username.isNotEmpty() || streamHttp.password.isNotEmpty())
        val requestHttp = requestUrl.toHttpUrlOrNull()
        val request = RangeChunkedDataSource.originOf(requestUrl)
        val hasUserInfo = streamHasUserInfo || (requestHttp != null &&
            (requestHttp.username.isNotEmpty() || requestHttp.password.isNotEmpty()))
        val sameOrigin = !hasUserInfo && stream != null && stream == request
        val familyCredentials = allowFamilyCredentials && !hasUserInfo &&
            stream != null && request != null &&
            RangeChunkedDataSource.originsAllowCredentials(stream, request)

        val out = LinkedHashMap<String, String>()
        for ((rawName, rawValue) in entryHeaders) {
            val name = rawName.trim()
            if (!isInstallable(name, rawValue)) continue
            val lower = name.lowercase()
            when {
                lower in ALLOWLIST -> out[name] = rawValue
                lower == "referer" -> {
                    if (sameOrigin) {
                        out[name] = rawValue
                    } else {
                        originOnly(rawValue)?.let { out[name] = it }
                    }
                }
                familyCredentials &&
                    RangeChunkedDataSource.isCredentialHeader(name) -> out[name] = rawValue
                sameOrigin -> out[name] = rawValue
            }
        }
        return out
    }

    /**
     * Network interceptor enforcing [headersForRequest] on the initial
     * request AND every redirect hop. Only headers named by the entry are
     * touched (never `Range`, never transport-added headers); allowed
     * values are re-applied, everything else is removed.
     */
    fun interceptor(
        streamOrigin: String,
        entryHeaders: Map<String, String>,
        allowFamilyCredentials: Boolean,
    ): Interceptor = Interceptor { chain ->
        val request = chain.request()
        val allowed = headersForRequest(
            streamOrigin = streamOrigin,
            entryHeaders = entryHeaders,
            requestUrl = request.url.toString(),
            allowFamilyCredentials = allowFamilyCredentials,
        )
        val builder = request.newBuilder()
        var changed = false
        for (rawName in entryHeaders.keys) {
            val name = rawName.trim()
            if (name.isEmpty() || name.equals("Range", ignoreCase = true)) continue
            if (request.headers.values(name).isNotEmpty()) {
                builder.removeHeader(name)
                changed = true
            }
        }
        for ((name, value) in allowed) {
            builder.header(name, value)
            changed = true
        }
        chain.proceed(if (changed) builder.build() else request)
    }

    private fun originOnly(url: String): String? {
        val origin = RangeChunkedDataSource.originOf(url) ?: return null
        val defaultPort = if (origin.scheme == "https") 443 else 80
        val host = if (origin.host.contains(':')) "[${origin.host}]" else origin.host
        return buildString {
            append(origin.scheme)
            append("://")
            append(host)
            if (origin.port != defaultPort) append(':').append(origin.port)
        }
    }
}
