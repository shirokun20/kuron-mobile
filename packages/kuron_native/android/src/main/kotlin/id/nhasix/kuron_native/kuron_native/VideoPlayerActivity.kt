package id.nhasix.kuron_native.kuron_native

import android.annotation.SuppressLint
import android.app.Dialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.text.SpannableString
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.view.ContextThemeWrapper
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PorterDuff
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.View
import android.view.View.MeasureSpec
import android.view.ViewGroup
import android.view.ViewPropertyAnimator
import android.view.Window
import android.view.animation.PathInterpolator
import android.view.WindowManager
import android.net.http.SslError
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.content.res.ColorStateList
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.annotation.OptIn
import androidx.appcompat.app.AppCompatActivity
import androidx.appcompat.widget.Toolbar
import org.json.JSONArray
import androidx.browser.customtabs.CustomTabsIntent
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.exoplayer.source.LoadEventInfo
import androidx.media3.exoplayer.source.MediaLoadData
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.MediaSourceEventListener
import java.io.IOException
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.DefaultTimeBar
import androidx.media3.ui.PlayerView
import id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource
import id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSourceFactory
import id.nhasix.kuron_native.kuron_native.download.VideoCache
import id.nhasix.kuron_native.kuron_native.download.VideoHttpClient
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

/**
 * Plays a chapter's video streams natively via Media3 [ExoPlayer] (with
 * in-player source/quality switching) or falls back to an isolated [WebView]
 * when a source requires full web-page playback.
 */
@OptIn(UnstableApi::class)
class VideoPlayerActivity : AppCompatActivity() {

    companion object {
        /** Dedicated diagnostic-lane caps (see counter fields). */
        const val MAX_CONSOLE_DIAGNOSTICS = 12
        const val MAX_SUBFRAME_DIAGNOSTICS = 12

        const val EXTRA_URL = "extra_url"
        const val EXTRA_REFERER = "extra_referer"
        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_OPEN_IN_BROWSER_LABEL = "extra_open_in_browser_label"
        const val EXTRA_COPY_LINK_LABEL = "extra_copy_link_label"
        const val EXTRA_SUBTITLES = "extra_subtitles"
        const val EXTRA_PLAYLIST_SESSION_TOKEN = "extra_playlist_session_token"
        const val EXTRA_SOURCE_ID = "extra_source_id"
        const val EXTRA_SOURCES_LABEL = "extra_sources_label"
        const val EXTRA_WEB_SOURCE_STRIP_SELECTOR = "extra_web_source_strip_selector"
        const val EXTRA_WEB_SOURCE_HOST_KEYWORDS = "extra_web_source_host_keywords"
        const val EXTRA_EXTRA_AD_HOSTS = "extra_extra_ad_hosts"
        const val EXTRA_EXCLUDE_MEDIA_PATTERNS = "extra_exclude_media_patterns"
        const val EXTRA_WEB_ALLOWED_HOSTS = "extra_web_allowed_hosts"
        const val EXTRA_WEB_HEADERS = "extra_web_headers"
        const val EXTRA_WEB_BASE_HOST = "extra_web_base_host"

        /**
         * Item #242 Fix A — true for `requiresBypass` sources: the Web Page
         * WebView must use [EXTRA_WEB_BYPASS_USER_AGENT] (or the stock
         * WebView UA when absent) and never a config/per-entry desktop UA.
         */
        const val EXTRA_WEB_REQUIRES_BYPASS = "extra_web_requires_bypass"

        /** Stored bypass-session UA winning over config UA (Fix A). */
        const val EXTRA_WEB_BYPASS_USER_AGENT = "extra_web_bypass_user_agent"

        /**
         * Configured source base origin (`scheme://host[:port]`). Scheme
         * and effective port for header forwarding are compared against
         * THIS origin — never against a chapter referer.
         */
        const val EXTRA_WEB_BASE_ORIGIN = "extra_web_base_origin"

        /**
         * Web-only chapter `Referer` for fallback hops. Always distinct
         * from [EXTRA_REFERER], which is the native stream's own referer.
         */
        const val EXTRA_FALLBACK_REFERER = "extra_fallback_referer"
        const val EXTRA_ORIENTATION_MODE = "extra_orientation_mode"

        /**
         * Item #227 round 6 — launching engine's diagnostic owner id
         * (immutable value stamped by KuronNativePlugin; never a
         * reference). Missing/unknown = diagnostics fail closed.
         */
        const val EXTRA_DIAGNOSTIC_OWNER_ID = "extra_diagnostic_owner_id"

        /**
         * Item 237 — fixed handoff type stamped by KuronNativePlugin
         * (`single` / `playlist` / `tracked`). Closed enum label only;
         * missing/unknown maps to `other` in diagnostics.
         */
        const val EXTRA_HANDOFF_TYPE = "extra_handoff_type"

        // Item 208 — active Dart theme colors (opaque ARGB ints), written by
        // KuronNativePlugin.applyThemeExtras. Absent = dark-warm defaults.
        const val EXTRA_THEME_PRIMARY = "extra_theme_primary"
        const val EXTRA_THEME_ON_PRIMARY = "extra_theme_onPrimary"
        const val EXTRA_THEME_SURFACE = "extra_theme_surface"
        const val EXTRA_THEME_ON_SURFACE = "extra_theme_onSurface"
        const val EXTRA_THEME_ON_SURFACE_VARIANT = "extra_theme_onSurfaceVariant"
        const val EXTRA_THEME_PRIMARY_CONTAINER = "extra_theme_primaryContainer"
        const val EXTRA_THEME_SURFACE_CONTAINER_HIGHEST = "extra_theme_surfaceContainerHighest"
        const val EXTRA_THEME_OUTLINE = "extra_theme_outline"
        const val EXTRA_THEME_SCRIM = "extra_theme_scrim"
        const val EXTRA_THEME_INVERSE_SURFACE = "extra_theme_inverseSurface"
        const val EXTRA_THEME_ON_INVERSE_SURFACE = "extra_theme_onInverseSurface"

        /** Follow system auto-rotate. Never uses the raw sensor. */
        const val ORIENTATION_MODE_AUTO = "auto"
        const val ORIENTATION_MODE_PORTRAIT = "portrait"
        const val ORIENTATION_MODE_LANDSCAPE = "landscape"

        const val RESULT_SESSION_ID = "result_session_id"
        const val RESULT_SEQUENCE = "result_sequence"
        const val RESULT_POSITION_MS = "result_position_ms"
        const val RESULT_DURATION_MS = "result_duration_ms"
        const val RESULT_COMPLETED = "result_completed"

        private const val STATE_SESSION_ID = "state_tracking_session_id"
        private const val STATE_INITIAL_SEEK_MS = "state_initial_seek_ms"
        private const val STATE_INITIAL_SEEK_APPLIED = "state_initial_seek_applied"
        private const val STATE_HAS_STARTED = "state_has_started"
        private const val STATE_LAST_POS_MS = "state_last_pos_ms"
        private const val STATE_LAST_DUR_MS = "state_last_dur_ms"
        private const val STATE_LAST_COMPLETED = "state_last_completed"
        private const val STATE_NEXT_SEQ = "state_next_seq"
        private const val STATE_STALL_EXCLUDED = "state_stall_excluded"
        private const val STATE_FALLBACK_REFERER = "state_fallback_referer"
        private const val STATE_ORIENTATION_LOCKED = "state_orientation_locked"
        private const val STATE_ORIENTATION_MODE_OVERRIDE = "state_orientation_mode_override"
        private const val PROGRESS_INTERVAL_MS = 15_000L

        const val MENU_SOURCES = 1
        const val MENU_QUALITY = 4
        const val MENU_OPEN_IN_BROWSER = 2
        const val MENU_COPY_LINK = 3
        const val MENU_ORIENTATION = 5

        internal const val WEB_TOOLBAR_AUTO_HIDE_MS = 3_500L

        /**
         * Header show/hide duration, matching Media3 1.5.1
         * `PlayerControlViewLayoutManager` (`DURATION_FOR_SHOWING_ANIMATION_MS`
         * / `DURATION_FOR_HIDING_ANIMATION_MS` = 250 ms alpha + translationY
         * AnimatorSets for the bottom bar) so one tap moves the top header
         * and the player controls on the same clock.
         */
        internal const val TOOLBAR_ANIMATION_MS = 250L
        internal const val DEFAULT_WEB_SOURCE_STRIP_SELECTOR = "#kp-bar, ul.muvipro-player-tabs"

        private val DEFAULT_WEB_SOURCE_HOST_TOKENS = listOf(
            "VIKINGFILE",
            "STREAMTAPE",
            "HYDRAX",
            "GDPLAYER",
            "KOTAKAJAIB",
            "DOOD",
            "MP4UPLOAD",
            "MIXDROP",
            "FILELIONS",
            "ABYSS",
            "VOE",
            "SERVER\\s*\\d+",
        )

        /**
         * Origin (`scheme://authority`) for [url], or null when it is not an
         * http(s) URL. Feeds the `Origin` request header derived from the
         * entry referer when the extractor did not set one explicitly.
         */
        internal fun deriveOrigin(url: String): String? = runCatching {
            val parsed = Uri.parse(url.trim())
            val scheme = parsed.scheme?.lowercase()
            if ((scheme == "http" || scheme == "https") &&
                !parsed.authority.isNullOrBlank()
            ) {
                "$scheme://${parsed.authority}"
            } else {
                null
            }
        }.getOrNull()

        /**
         * True when synthesizing an `Origin` header from [referer] for
         * [streamUrl] is appropriate: both are valid http(s) URLs without
         * userinfo and differ in scheme, host (case-insensitive), or effective
         * port (`80` for http, `443` for https). Browsers omit `Origin` on
         * same-origin `<video>` GETs, and some origins reject it with HTTP 502.
         */
        internal fun shouldSynthesizeOriginHeader(
            streamUrl: String?,
            referer: String?,
        ): Boolean {
            val streamUri = streamUrl?.trim()?.takeIf { isHttpUrl(it) }
                ?.let { runCatching { java.net.URI(it) }.getOrNull() }
                ?.takeIf { it.port == -1 || it.port in 1..65535 }
                ?: return false
            val refUri = referer?.trim()?.takeIf { isHttpUrl(it) }
                ?.let { runCatching { java.net.URI(it) }.getOrNull() }
                ?.takeIf { it.port == -1 || it.port in 1..65535 }
                ?: return false
            return streamUri.scheme?.lowercase() != refUri.scheme?.lowercase() ||
                streamUri.host?.lowercase() != refUri.host?.lowercase() ||
                effectivePort(streamUri) != effectivePort(refUri)
        }

        /**
         * Build a JS `RegExp` source matching built-in host keywords plus any
         * config-provided [extraKeywords], escaping literals safely.
         */
        internal fun buildWebSourceHostRegexPattern(extraKeywords: List<String>): String {
            val escapedExtras = extraKeywords
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .distinctBy { it.uppercase() }
                .map { Regex.escape(it) }
            val allTokens = DEFAULT_WEB_SOURCE_HOST_TOKENS + escapedExtras
            return "\\b(${allTokens.joinToString("|")})\\b"
        }

        /**
         * Issue #89 — the WebView fallback has no Media3 controller to fade the
         * chrome out, so its toolbar must hide itself while a page plays. Never
         * auto-hide a fullscreen video or the Media3-native player: those already
         * own their own visibility lifecycle.
         */
        internal fun shouldAutoHideWebToolbar(
            webPageActive: Boolean,
            customViewActive: Boolean,
            nativeFullscreen: Boolean,
        ): Boolean = webPageActive && !customViewActive && !nativeFullscreen

        /**
         * Item #243 Part 2 — Web Page mode only: the WebView document must
         * start below the status bar + toolbar, never under either. The
         * inset is the toolbar's full height (status-bar top padding +
         * content row + bottom fade room) and stays applied while the
         * toolbar auto-hides, so showing/hiding chrome never re-layouts
         * the page (no thrash, no header link ever lands behind the
         * status bar). Native playback never takes this inset: the video
         * surface stays full-bleed. Pure so it is unit-testable.
         */
        internal fun webPageTopInsetPx(
            toolbarTopPaddingPx: Int,
            toolbarContentHeightPx: Int,
            toolbarBottomPaddingPx: Int,
        ): Int =
            maxOf(0, toolbarTopPaddingPx) + maxOf(0, toolbarContentHeightPx) +
                maxOf(0, toolbarBottomPaddingPx)

        /**
         * Item #243 Part 2 — the WebView top inset applies only while a web
         * page is active and no custom-view fullscreen owns the window.
         * Pure so it is unit-testable.
         */
        internal fun shouldApplyWebPageTopInset(
            webPageActive: Boolean,
            customViewActive: Boolean,
        ): Boolean = webPageActive && !customViewActive

        /**
         * Item 107 — orientation lock policy, extended by Item 149 with a
         * 3-way mode. A user-held lock wins over everything
         * ([ActivityInfo.SCREEN_ORIENTATION_LOCKED] freezes the current
         * rotation, so lying down with a tilted phone cannot auto-rotate);
         * otherwise `portrait` pins portrait, `landscape` pins
         * sensor-landscape, and `auto` strictly follows the system
         * auto-rotate setting ([ActivityInfo.SCREEN_ORIENTATION_USER] —
         * never the raw sensor, fullscreen or not). Pure function so it is
         * unit-testable.
         */
        internal fun resolveRequestedOrientation(
            orientationLocked: Boolean,
            fullscreenVideoActive: Boolean,
            orientationMode: String = ORIENTATION_MODE_AUTO,
        ): Int = when {
            orientationLocked -> ActivityInfo.SCREEN_ORIENTATION_LOCKED
            orientationMode == ORIENTATION_MODE_PORTRAIT ->
                ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            orientationMode == ORIENTATION_MODE_LANDSCAPE ->
                ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            // `auto` strictly follows the system auto-rotate setting
            // (SCREEN_ORIENTATION_USER): unlike SENSOR it never rotates when
            // the user disabled auto-rotate, fullscreen or not.
            else -> ActivityInfo.SCREEN_ORIENTATION_USER
        }

        /**
         * Normalizes a raw orientation mode extra to one of
         * `auto`/`portrait`/`landscape`. Missing, blank, or unknown values
         * fall back to `auto` (follow system auto-rotate).
         */
        internal fun normalizeOrientationMode(raw: String?): String = when (
            raw?.trim()?.lowercase()
        ) {
            ORIENTATION_MODE_PORTRAIT -> ORIENTATION_MODE_PORTRAIT
            ORIENTATION_MODE_LANDSCAPE -> ORIENTATION_MODE_LANDSCAPE
            else -> ORIENTATION_MODE_AUTO
        }

        /**
         * Item 151 — restore the in-player orientation pick across activity
         * recreation (a mode switch itself recreates the activity). Null or
         * blank stays null (fall back to the launch intent); anything else
         * goes through [normalizeOrientationMode] so invalid strings land
         * safely on `auto`. Pure so it is unit-testable.
         */
        internal fun restoreOrientationModeOverride(saved: String?): String? =
            saved?.takeIf { it.isNotBlank() }?.let { normalizeOrientationMode(it) }

        /**
         * Item 151 — display name + overflow label for the 3-way in-player
         * orientation picker. Pure so it is unit-testable.
         */
        internal fun orientationDisplayName(mode: String): String =
            when (normalizeOrientationMode(mode)) {
                ORIENTATION_MODE_PORTRAIT -> "Portrait"
                ORIENTATION_MODE_LANDSCAPE -> "Landscape"
                else -> "Auto"
            }

        internal fun orientationMenuLabel(mode: String): String =
            "Orientation: ${orientationDisplayName(mode)}"

        /**
         * Item 151 — single Sources control rule. The toolbar [MENU_SOURCES]
         * owns Sources whenever it is visible; the floating chip only
         * surfaces when the toolbar is GONE and there is a choice to offer.
         * Item 154 — in native mode a hidden Media3 controller means one tap
         * restores that header (and its Sources button), so the chip must stay
         * hidden too. WebView mode passes the default [controllerVisible] = true
         * and keeps its original tap-toggle + auto-hide lifecycle untouched.
         * Pure so it is unit-testable.
         */
        internal fun shouldShowSourcesChip(
            toolbarVisible: Boolean,
            hasSelectable: Boolean,
            controllerVisible: Boolean = true,
        ): Boolean = !toolbarVisible && hasSelectable && controllerVisible

        /**
         * Item 208 (Option A) — spinner tint over the always-black video
         * canvas. A near-black primary (the `note` theme uses `#000000`)
         * would vanish against [android.graphics.Color.BLACK], so fall back
         * to white; any chromatic/light primary keeps its brand color.
         */
        internal fun spinnerTintOverBlack(primary: Int): Int {
            // Bit extraction (not Color.red/green/blue) keeps this pure for
            // JVM unit tests, where android.graphics.Color is stubbed.
            val brightest = maxOf(
                (primary shr 16) and 0xFF,
                (primary shr 8) and 0xFF,
                primary and 0xFF,
            )
            return if (brightest < 48) android.graphics.Color.WHITE else primary
        }

        /**
         * Item 208 (Option A) — header-over-video colors are the theme
         * surface/onSurface pair in EVERY theme (no inverse flip). Pure so
         * light/note/dark decisions are unit-testable.
         */
        internal fun headerColors(surface: Int, onSurface: Int): Pair<Int, Int> =
            surface to onSurface

        /**
         * Item 208 (Codex fix) — system-bar icon appearance decision.
         * Status icons are dark only when chrome is visible over a light
         * surface. Navigation icons must match the actual background behind
         * the nav bar: in this activity that is always the black root
         * (the player surface is padded above the bottom inset), so
         * [navBarBackgroundLight] is false at the call site and nav icons
         * stay light-on-dark. Pure for unit tests.
         */
        internal fun systemBarIconAppearance(
            chromeVisible: Boolean,
            surfaceLight: Boolean,
            navBarBackgroundLight: Boolean,
        ): Pair<Boolean, Boolean> =
            (chromeVisible && surfaceLight) to navBarBackgroundLight

        /** WCAG relative luminance of an opaque ARGB color (pure). */
        internal fun relativeLuminance(color: Int): Double {
            fun linear(channel: Int): Double {
                val c = channel / 255.0
                return if (c <= 0.03928) c / 12.92 else Math.pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear((color shr 16) and 0xFF) +
                0.7152 * linear((color shr 8) and 0xFF) +
                0.0722 * linear(color and 0xFF)
        }

        /** WCAG contrast ratio (1.0..21.0) between two opaque colors. */
        internal fun contrastRatio(a: Int, b: Int): Double {
            val la = relativeLuminance(a)
            val lb = relativeLuminance(b)
            val lighter = maxOf(la, lb)
            val darker = minOf(la, lb)
            return (lighter + 0.05) / (darker + 0.05)
        }

        /** [color] at [alpha] composited over pure black (scrim bottom). */
        internal fun blendOverBlack(color: Int, alpha: Int): Int {
            val a = alpha.coerceIn(0, 255)
            fun channel(shift: Int): Int = (((color shr shift) and 0xFF) * a) / 255
            return (0xFF shl 24) or (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
        }

        /**
         * Alpha of the TOP stop of the light bottom scrim — the stop that
         * sits behind `exo_progress` (the seekbar lives at the top of the
         * bottom bar, not at its opaque bottom). Contrast for the seekbar
         * must be sampled here, worst-case against black video behind it.
         */
        internal const val SEEKER_SCRIM_ALPHA = 215

        /**
         * Item 208 (Codex fix) — seekbar played/scrubber color. Dark themes
         * keep [primary] untouched over Media3's own dim. On the light
         * theme scrim, keep [primary] only when its contrast against the
         * surface blended at [SEEKER_SCRIM_ALPHA] over black is reliable
         * (>= 3.0, non-text indicator); otherwise fall back to [onSurface],
         * then black/white by scrim lightness. Pure for unit tests.
         */
        internal fun seekbarPlayedColor(
            primary: Int,
            surface: Int,
            onSurface: Int,
            lightScrim: Boolean,
        ): Int {
            if (!lightScrim) return primary
            val scrimBottom = blendOverBlack(surface, SEEKER_SCRIM_ALPHA)
            if (contrastRatio(primary, scrimBottom) >= 3.0) return primary
            if (contrastRatio(onSurface, scrimBottom) >= 3.0) return onSurface
            return if (relativeLuminance(scrimBottom) > 0.35) {
                android.graphics.Color.BLACK
            } else {
                android.graphics.Color.WHITE
            }
        }

        /**
         * Native Media3 chrome is driven by the PlayerView controller so one
         * tap toggles the app header and the player controls together in
         * portrait, landscape and fullscreen. WebView mode (including its
         * custom-view fullscreen) keeps its own tap-to-toggle + 3.5s auto-hide
         * lifecycle and must be left untouched by controller callbacks.
         */
        internal fun shouldMirrorControllerToToolbar(
            webViewMode: Boolean,
            customViewActive: Boolean,
        ): Boolean = !webViewMode && !customViewActive

        /**
         * True for retryable transport failures: connection loss/timeout.
         * Decode, DRM, and 4xx-style errors are not retried in place — they
         * fall through to the next source or the web fallback.
         */
        internal fun isTransientNetworkError(error: PlaybackException): Boolean =
            error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED ||
                error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT ||
                error.errorCode == PlaybackException.ERROR_CODE_IO_UNSPECIFIED ||
                error.errorCode == PlaybackException.ERROR_CODE_TIMEOUT

        /**
         * True when [host] equals [allowed] or is a subdomain of it
         * (`edge1.x.owphbf24.com` under `owphbf24.com`). Case-insensitive;
         * null/blank hosts never match. Used for the main-frame allow-lists
         * so CDN subdomains are not mistaken for popunder bounces.
         */
        internal fun isHostAllowed(host: String?, allowedHosts: Set<String>): Boolean {
            val h = host?.trim()?.lowercase().orEmpty()
            if (h.isEmpty()) return false
            return allowedHosts.any { raw ->
                val allowed = raw.trim().lowercase().trim('.')
                allowed.isNotEmpty() && (h == allowed || h.endsWith(".$allowed"))
            }
        }

        // Single transient handoff source id (Item #246 review): at most
        // one such entry may exist in `sources` at any time.
        internal const val HANDOFF_SOURCE_ID_PREFIX = "native-handoff"
        internal const val HANDOFF_PILL_FLASH_MS = 5000L
        private const val HANDOFF_PROBE_MAX_BYTES = 65_536L

        /**
         * Item #246 / #283 — native kind for a handoff candidate URL
         * (`hls` for `.m3u8`, `dash` for `.mpd`, `progressive` for
         * `.mp4`/`.webm`, optional trailing `/` before the query), or
         * null for anything else (segments `.ts`/`.m4s`, thumbnails,
         * HTML pages). Pure — unit-testable.
         */
        internal fun nativeHandoffStreamKind(url: String?): String? {
            if (url.isNullOrBlank() || url.length > 8192) return null
            val path = runCatching { java.net.URI(url.trim()) }.getOrNull()
                ?.path?.lowercase() ?: return null
            var trimmed = path
            while (trimmed.length > 1 && trimmed.endsWith('/')) {
                trimmed = trimmed.dropLast(1)
            }
            return when {
                trimmed.endsWith(".m3u8") -> "hls"
                trimmed.endsWith(".mpd") -> "dash"
                trimmed.endsWith(".mp4") || trimmed.endsWith(".webm") -> "progressive"
                else -> null
            }
        }

        /**
         * Item #246 / #283 — gate for a Web Page stream URL to enter
         * native handoff evaluation: http(s) only, no userinfo, valid
         * stream extension (`.m3u8`/`.mpd`/`.mp4`/`.webm`), NOT an ad
         * host per [AdBlocker.isStreamAd] (extra ad hosts win), and NOT
         * a blocked judol/pre-roll/tracking path (checked REGARDLESS of
         * [allowedHosts]). When [requireAllowedHost] is true (default),
         * host must match [allowedHosts] (empty allow-list fails closed);
         * runtime universal capture passes false and requires async probe
         * verification before showing unknown CDN hosts.
         */
        internal fun isNativeHandoffCandidate(
            url: String?,
            allowedHosts: Set<String>,
            extraAdHosts: Set<String> = emptySet(),
            excludeMediaPatterns: Collection<String> = emptyList(),
            requireAllowedHost: Boolean = true,
        ): Boolean {
            if (url.isNullOrBlank() || url.length > 8192) return false
            if (nativeHandoffStreamKind(url) == null) return false
            val uri = runCatching { java.net.URI(url.trim()) }.getOrNull()
                ?: return false
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") return false
            if (uri.userInfo != null || uri.rawAuthority?.contains('@') == true) return false
            if (StreamCandidateScorer.isBlockedMediaPath(url, excludeMediaPatterns)) return false
            if (AdBlocker.isStreamAd(url, allowedHosts, extraAdHosts, excludeMediaPatterns)) {
                return false
            }
            if (requireAllowedHost && !isHostAllowed(uri.host, allowedHosts)) return false
            return true
        }

        /**
         * Builds request headers for native handoff playback or probe:
         * forwards the WebView's actual [userAgent] (never dropping to a
         * stale hardcoded string), sets [referer], and skips synthetic
         * `Origin` on same-origin requests via [shouldSynthesizeOriginHeader].
         * Pure — unit-testable.
         */
        internal fun buildHandoffHeaders(
            streamUrl: String,
            referer: String?,
            userAgent: String?,
            cookie: String? = null,
        ): Map<String, String> = buildMap {
            val cleanRef = referer?.trim()?.takeIf { it.isNotEmpty() }
            if (cleanRef != null) {
                put("Referer", cleanRef)
                if (shouldSynthesizeOriginHeader(streamUrl, cleanRef)) {
                    deriveOrigin(cleanRef)?.let { put("Origin", it) }
                }
            }
            userAgent?.trim()?.takeIf { it.isNotEmpty() && !it.contains('\r') && !it.contains('\n') }
                ?.let { put("User-Agent", it) }
            cookie?.trim()?.takeIf { it.isNotEmpty() }?.let { put("Cookie", it) }
        }

        /**
         * True when two HTTP(S) URLs share the same scheme, host, and
         * effective port. Pure — unit-testable.
         */
        internal fun isSameOrigin(urlA: String?, urlB: String?): Boolean {
            if (urlA.isNullOrBlank() || urlB.isNullOrBlank()) return false
            return !shouldSynthesizeOriginHeader(urlA, urlB) &&
                isHttpUrl(urlA.trim()) && isHttpUrl(urlB.trim())
        }

        /**
         * Item #246 round 2 — publish decision for a sniffed candidate:
         * the callback's captured scope must STILL be the active scope
         * AND its generation must not have been bumped by a navigation
         * since capture. Evaluated under `handoffLock` by the caller so
         * the check and the store add are atomic vs scope transitions.
         * Pure — unit-testable (interleaving: capture gen, bump, publish
         * must be false; capture, replace active, publish must be false).
         */
        internal fun shouldPublishHandoff(
            activeScope: NativeHandoffScope?,
            callbackScope: NativeHandoffScope,
            capturedGeneration: Long,
        ): Boolean =
            activeScope === callbackScope &&
                callbackScope.generation() == capturedGeneration

        /**
         * Item #246 — credential scope check for transient handoff
         * streams: cookie/credential default headers on OkHttpDataSource
         * may only ride requests matching [entryUrl]'s origin policy
         * (same origin or allowed family). Pure — unit-testable.
         */
        internal fun shouldKeepHandoffCredential(
            entryUrl: String,
            requestUrl: String,
        ): Boolean {
            val entryOrigin = RangeChunkedDataSource.originOf(entryUrl) ?: return false
            val requestOrigin = RangeChunkedDataSource.originOf(requestUrl) ?: return false
            return RangeChunkedDataSource.originsAllowCredentials(entryOrigin, requestOrigin)
        }

        /**
         * Iwara-family credential allowance gate: only transient handoff
         * entries constructed with NO subtitle configurations may keep
         * family credentials on the shared transport. Subtitle-bearing
         * entries never qualify — track identity cannot reach the HTTP
         * layer in Media3 1.5.1, so credentials stay same-origin only.
         * Pure — unit-testable.
         */
        internal fun subtitleAllowFamilyCredentials(
            entry: VideoStreamEntry,
        ): Boolean =
            entry.id == HANDOFF_SOURCE_ID_PREFIX &&
                entry.isTransientHandoff && entry.subtitles.isEmpty()

        /**
         * Production per-hop policy client shared by BOTH factories:
         * wraps [baseClient] with the [SubtitleHeaderPolicy] network
         * interceptor bound to this entry (empty headers = base client,
         * nothing to enforce). Derived clients share the pool/timeouts
         * of [baseClient], so per-entry derivation leaks nothing.
         */
        internal fun policyClientFor(
            entry: VideoStreamEntry,
            headers: Map<String, String>,
            baseClient: okhttp3.OkHttpClient,
        ): okhttp3.OkHttpClient =
            if (headers.isEmpty()) {
                baseClient
            } else {
                baseClient.newBuilder()
                    .addNetworkInterceptor(
                        SubtitleHeaderPolicy.interceptor(
                            streamOrigin = entry.url,
                            entryHeaders = headers,
                            allowFamilyCredentials = subtitleAllowFamilyCredentials(entry),
                        ),
                    )
                    .build()
            }

        /**
         * ISO 639-2/T and full-word -> 639-1 synonym table for subtitle
         * language matching. Word forms (`english`, `indonesian`, ...) are
         * included because URLs and embed payloads spell them out; the
         * canonical code set below is exactly these values, so inference
         * never invents a language outside this table.
         */
        private val SUBTITLE_LANGUAGE_SYNONYMS = mapOf(
            "eng" to "en", "english" to "en",
            "ind" to "id", "indonesian" to "id",
            "chi" to "zh", "zho" to "zh", "chinese" to "zh",
            "jpn" to "ja", "japanese" to "ja",
            "kor" to "ko", "korean" to "ko",
            "spa" to "es", "spanish" to "es",
            "fra" to "fr", "fre" to "fr", "french" to "fr",
            "deu" to "de", "ger" to "de", "german" to "de",
            "por" to "pt", "portuguese" to "pt",
            "rus" to "ru", "russian" to "ru",
            "ara" to "ar", "arabic" to "ar",
            "tha" to "th", "thai" to "th",
            "vie" to "vi", "vietnamese" to "vi",
        )

        private val SUBTITLE_LANGUAGE_CODES: Set<String> =
            SUBTITLE_LANGUAGE_SYNONYMS.values.toSet()

        /**
         * Normalized primary language subtag: lowercase, split on `-`/`_`,
         * synonyms mapped to 639-1. The same normalization is applied to
         * track languages and the preferred language so both compare
         * equal (`eng` track matches `en` preference). Pure.
         */
        internal fun normalizeSubtitleLanguageTag(tag: String?): String {
            val primary = tag?.trim()?.lowercase()
                ?.split('-', '_')?.firstOrNull()?.trim().orEmpty()
            if (primary.isEmpty()) return ""
            return SUBTITLE_LANGUAGE_SYNONYMS[primary] ?: primary
        }

        /** Canonical 639-1 code for an exact token, or null when unknown. */
        private fun canonicalSubtitleLanguage(token: String): String? {
            val lowered = token.trim().lowercase()
            if (lowered.isEmpty()) return null
            SUBTITLE_LANGUAGE_SYNONYMS[lowered]?.let { return it }
            return lowered.takeIf { it in SUBTITLE_LANGUAGE_CODES }
        }

        /**
         * Bounded percent-decoding: valid `%XX` runs are decoded as UTF-8;
         * malformed escapes pass through literally instead of throwing.
         * Linear scan, no regex. Pure — unit-testable.
         */
        private fun percentDecodeSubtitleToken(value: String): String {
            if ('%' !in value) return value
            val bytes = java.io.ByteArrayOutputStream(value.length)
            // Literal runs are encoded as one chunk so supplementary
            // characters (surrogate pairs) are never split per-char.
            var literalStart = 0
            var i = 0
            fun flushLiteral(end: Int) {
                if (end > literalStart) {
                    bytes.write(
                        value.substring(literalStart, end)
                            .toByteArray(Charsets.UTF_8),
                    )
                }
            }
            while (i < value.length) {
                val hi = if (value[i] == '%' && i + 2 < value.length) {
                    Character.digit(value[i + 1], 16)
                } else {
                    -1
                }
                val lo = if (hi >= 0) Character.digit(value[i + 2], 16) else -1
                if (hi >= 0 && lo >= 0) {
                    flushLiteral(i)
                    bytes.write(hi * 16 + lo)
                    i += 3
                    literalStart = i
                } else {
                    i++
                }
            }
            flushLiteral(value.length)
            return runCatching {
                String(bytes.toByteArray(), Charsets.UTF_8)
            }.getOrDefault(value)
        }

        /**
         * Path segments of [url] with scheme/authority, query and fragment
         * stripped and each segment percent-decoded. Manual slicing (never
         * throws on malformed URLs, never scans the host). Pure.
         */
        private fun subtitlePathSegments(url: String): List<String> {
            val path = subtitleUrlPath(url) ?: return emptyList()
            return path.split('/').filter { it.isNotEmpty() }
                .map { percentDecodeSubtitleToken(it) }
        }

        /**
         * Structural path of [url], or null when the URL shape is not
         * trustworthy for inference at all. A scheme is present when ':'
         * precedes any '/'; hierarchical schemes must carry a non-empty
         * authority (`scheme://host/path`), protocol-relative `//host/`
         * likewise. Opaque/malformed forms (`https:/host/path`,
         * `https:///path`, `mailto:x`, `https:track.vtt`) yield null so
         * neither the apparent host nor explicit query keys are trusted.
         * Relative paths are accepted as-is. Pure.
         */
        private fun subtitleUrlPath(url: String): String? {
            val noFragment = url.trim().substringBefore('#')
            val pathPart = noFragment.substringBefore('?')
            val colon = pathPart.indexOf(':')
            val slash = pathPart.indexOf('/')
            val hasScheme = colon > 0 && (slash < 0 || colon < slash)
            fun afterAuthority(afterSlashes: String): String? {
                val firstSlash = afterSlashes.indexOf('/')
                val authority = if (firstSlash >= 0) {
                    afterSlashes.substring(0, firstSlash)
                } else {
                    afterSlashes
                }
                if (authority.isEmpty()) return null
                return if (firstSlash >= 0) {
                    afterSlashes.substring(firstSlash)
                } else {
                    ""
                }
            }
            return when {
                hasScheme -> {
                    val afterScheme = pathPart.substring(colon + 1)
                    if (afterScheme.startsWith("//")) {
                        afterAuthority(afterScheme.substring(2))
                    } else {
                        null
                    }
                }
                pathPart.startsWith("//") -> afterAuthority(pathPart.substring(2))
                else -> pathPart
            }
        }

        private fun subtitleStemTokens(filename: String): List<String> {
            val dot = filename.lastIndexOf('.')
            val stem = if (dot > 0) filename.substring(0, dot) else filename
            return stem.split('-', '_', '.', ' ')
                .map { it.trim().lowercase() }
                .filter { it.isNotEmpty() }
        }

        /**
         * Every distinct language declared via explicit `lang`/`language`/
         * `srclang` query keys. Other query text (signed tokens included)
         * is never scanned. Conflicting keys stay in the set, so merging
         * with path evidence keeps the ambiguity (never first-wins). Pure.
         */
        private fun subtitleQueryLanguages(url: String): Set<String> {
            val query = url.substringBefore('#').substringAfter('?', "")
            if (query.isEmpty()) return emptySet()
            val hits = mutableSetOf<String>()
            for (pair in query.split('&')) {
                val key = percentDecodeSubtitleToken(pair.substringBefore('='))
                    .trim().lowercase()
                if (key != "lang" && key != "language" && key != "srclang") {
                    continue
                }
                val value = percentDecodeSubtitleToken(
                    pair.substringAfter('=', ""),
                )
                val normalized = normalizeSubtitleLanguageTag(value)
                if (normalized in SUBTITLE_LANGUAGE_CODES) hits += normalized
            }
            return hits
        }

        /**
         * Item #366 — infer a subtitle language from URL tokens when the
         * sniff/handoff lane carried only a bare URL. Exact-token equality
         * only (never substring, so `open`/`scene`/`video`/`index` cannot
         * match `en`): bare 2-letter codes count only in the filename stem
         * or as a whole path segment (`/en/track.vtt`), synonym/word forms
         * (`eng`, `english`, `indonesian`) count in any path token, and
         * explicit query keys count anywhere. Returns the language only
         * when exactly ONE distinct hit exists; ambiguous (`en`+`id`) or
         * absent clues yield null rather than a guess. Linear scans, no
         * regex. Pure — unit-testable.
         */
        internal fun inferSubtitleLanguageFromUrl(url: String?): String? {
            if (url.isNullOrBlank()) return null
            // Untrusted URL shape: neither path tokens nor query keys count.
            if (subtitleUrlPath(url) == null) return null
            val hits = mutableSetOf<String>()
            hits += subtitleQueryLanguages(url)
            val segments = subtitlePathSegments(url)
            if (segments.isNotEmpty()) {
                subtitleStemTokens(segments.last()).forEach { token ->
                    canonicalSubtitleLanguage(token)?.let { hits += it }
                }
                for (segment in segments.dropLast(1)) {
                    canonicalSubtitleLanguage(segment)?.let { hits += it }
                    segment.split('-', '_', '.', ' ')
                        .map { it.trim().lowercase() }
                        .filter { it.isNotEmpty() }
                        .forEach { token ->
                            SUBTITLE_LANGUAGE_SYNONYMS[token]?.let { hits += it }
                        }
                }
            }
            return hits.singleOrNull()
        }

        /**
         * Item #366 — URL-only tracks get the inferred language; tracks
         * carrying real metadata keep it verbatim (normalization happens
         * at the single consumer, not here). Pure — unit-testable.
         */
        internal fun withInferredSubtitleLanguage(
            sub: VideoSubtitleEntry,
        ): VideoSubtitleEntry {
            if (normalizeSubtitleLanguageTag(sub.language).isNotEmpty()) return sub
            // An explicit label-only track keeps its popup title: Media3
            // prefers a set language over the label, so inferring one
            // here could rename "English CC" to the guessed language.
            if (!sub.label.isNullOrBlank()) return sub
            val inferred = inferSubtitleLanguageFromUrl(sub.url) ?: return sub
            return sub.copy(language = inferred)
        }

        /** True for tokens that look like ids/hashes rather than words. */
        private fun isTokenLikeSubtitleStemToken(token: String): Boolean {
            if (token.length < 2) return true
            var hasLetter = false
            var hasDigit = false
            var allHex = true
            for (ch in token) {
                when {
                    ch in 'a'..'z' -> hasLetter = true
                    ch in '0'..'9' -> hasDigit = true
                    else -> hasLetter = true
                }
                if (ch !in '0'..'9' && ch !in 'a'..'f') allHex = false
            }
            if (!hasLetter) return true
            if (hasDigit && allHex && token.length >= 4) return true
            // Standalone all-letter hex hashes (deadbeefcafe) read as
            // ids; short hex words (cafe, face) stay readable. Whole
            // UUID stems are rejected by shape before token filtering.
            if (allHex && token.length >= 6) return true
            if (hasDigit && token.length >= 20) return true
            return false
        }

        /** True when [stem] is exactly a canonical 8-4-4-4-12 UUID. */
        private fun isWholeUuidStem(stem: String): Boolean {
            val parts = stem.split('-')
            if (parts.map { it.length } != listOf(8, 4, 4, 4, 12)) return false
            return parts.all { part ->
                part.all { ch ->
                    ch in '0'..'9' || ch in 'a'..'f' || ch in 'A'..'F'
                }
            }
        }

        /**
         * Item #366 — readable label from the filename stem (`my-movie.en`
         * -> `my movie`), or null when the stem is empty or made only of
         * hash/UUID/signed-token pieces. Pure — unit-testable.
         */
        internal fun readableSubtitleStemLabel(url: String?): String? {
            if (url.isNullOrBlank()) return null
            val segments = subtitlePathSegments(url)
            if (segments.isEmpty()) return null
            val stem = segments.last().let { filename ->
                val dot = filename.lastIndexOf('.')
                val rawStem = if (dot > 0) filename.substring(0, dot) else filename
                // Decoded control characters never reach the popup title.
                rawStem.filter { !it.isISOControl() }
            }
            if (isWholeUuidStem(stem)) return null
            val kept = stem.split('-', '_', '.', ' ')
                .map { it.trim() }
                .filter { it.isNotEmpty() && !isTokenLikeSubtitleStemToken(it.lowercase()) }
            if (kept.isEmpty()) return null
            val joined = kept.joinToString(" ")
            // Cap on a code-point boundary: never split a surrogate pair.
            val capped = if (joined.length <= 48) {
                joined
            } else if (joined[47].isHighSurrogate()) {
                joined.substring(0, 47)
            } else {
                joined.substring(0, 48)
            }
            return capped.trim().takeIf { it.isNotEmpty() }
        }

        /**
         * Item #366 — label for the Media3 popup: an explicit label always
         * wins; a known (normalized) language needs no label because
         * DefaultTrackNameProvider renders the language display name;
         * otherwise the readable stem, finally `Subtitle <n>` — so the
         * provider's "Unknown" fallback is unreachable. Pure.
         */
        internal fun resolveSubtitleLabel(
            normalizedLanguage: String,
            label: String?,
            url: String,
            index: Int,
        ): String? {
            val explicit = label?.trim()?.takeIf { it.isNotEmpty() }
            if (explicit != null) return explicit
            if (subtitleLanguageHasDisplayName(normalizedLanguage)) return null
            return readableSubtitleStemLabel(url) ?: "Subtitle ${index + 1}"
        }

        /**
         * True when Media3 can render a display name for [normalized]:
         * non-empty, not `und` (which Media3 treats as empty), and the
         * platform locale resolves it to a real name rather than echoing
         * the code (`xx`). Pure — unit-testable.
         */
        internal fun subtitleLanguageHasDisplayName(normalized: String): Boolean {
            if (normalized.isEmpty() || normalized == "und") return false
            val display = java.util.Locale.forLanguageTag(normalized)
                .getDisplayLanguage(java.util.Locale.ENGLISH)
            return display.isNotEmpty() &&
                !display.equals(normalized, ignoreCase = true)
        }

        /**
         * Index of the single default subtitle track: the first track whose
         * normalized language matches [preferredLanguage]; no match or an
         * unset preference falls back to the first track; empty -> -1.
         * Pure — unit-testable.
         */
        internal fun selectDefaultSubtitleIndex(
            tracks: List<VideoSubtitleEntry>,
            preferredLanguage: String?,
        ): Int {
            if (tracks.isEmpty()) return -1
            val preferred = normalizeSubtitleLanguageTag(preferredLanguage)
            if (preferred.isEmpty()) return 0
            val index = tracks.indexOfFirst {
                normalizeSubtitleLanguageTag(it.language) == preferred
            }
            return if (index >= 0) index else 0
        }

        /**
         * Merge capture-time and tap-time handoff subtitle snapshots:
         * capture order first, duplicates dropped, bounded by the shared
         * sniff cap. Pure — unit-testable.
         */
        internal fun mergeHandoffSubtitles(
            candidateSubtitles: List<String>,
            liveSubtitles: List<String>,
        ): List<String> =
            (candidateSubtitles + liveSubtitles).distinct()
                .take(ProxyWebViewHandler.MAX_COLLECTED_SUBTITLES)

        /**
         * Tap-time sidecar assembly for the CHOSEN candidate: merge
         * capture snapshot + live collector + retained fence evidence,
         * then key strictly to this candidate — its own manifest
         * declarations when it has any, otherwise exclude sidecars
         * declared by other candidates (a no-declaration stream must
         * not inherit another master's subs). Declared HLS rendition
         * playlist URLs are always excluded from external
         * configurations: Media3 loads those natively as embedded text
         * tracks, and externalizing them mislabels playlists as VTT.
         * Pure — unit-testable.
         */
        internal fun assembleHandoffSubtitles(
            candidateSubtitles: List<String>,
            liveSubtitles: List<String>,
            fenceEvidenceSubtitles: List<String>,
            chosenDeclaredUrls: Set<String>,
            otherDeclaredUrls: Set<String>,
            allDeclaredRenditionUrls: Set<String>,
            routeSwitched: Boolean,
            chosenEvidenceIncomplete: Boolean = false,
        ): List<String> {
            // Incomplete rendition evidence: segment membership is
            // unknown, so ANY external sidecar could be a native
            // fragment — omit all of them (embedded renditions still
            // play natively via the master stream itself).
            if (chosenEvidenceIncomplete) return emptyList()
            // Evidence sidecars are ambiguous by definition (quarantined
            // during a switch window): after a switch they associate to
            // the chosen candidate only via positive per-sidecar evidence
            // — declared by ITS manifest. Arrival timing (before/after a
            // probe settled) is never ownership: unowned evidence is
            // omitted. Without a switch there is no quarantine in practice
            // and the plain union is preserved. Collector/capture
            // sidecars were admitted under the fence routing rule (only
            // declared ones after a switch) and keep flowing, minus
            // other candidates declarations.
            val evidenceAdmitted = when {
                !routeSwitched -> fenceEvidenceSubtitles
                chosenDeclaredUrls.isNotEmpty() ->
                    fenceEvidenceSubtitles.filter { it in chosenDeclaredUrls }
                else -> emptyList()
            }
            val merged = mergeHandoffSubtitles(
                mergeHandoffSubtitles(candidateSubtitles, liveSubtitles),
                evidenceAdmitted,
            )
            val provenanced = if (routeSwitched && otherDeclaredUrls.isNotEmpty()) {
                merged.filter { it !in otherDeclaredUrls }
            } else {
                merged
            }
            // allDeclaredRenditionUrls carries BOTH rendition playlist
            // URLs and their referenced segment URIs (membership evidence
            // from the fetched rendition contents): neither externalizes.
            // Independent sidecars — even in the same directory — retain.
            return provenanced.filter { it !in allDeclaredRenditionUrls }
        }

        /**
         * True when [params] encode an explicit user "text off": Media3's
         * own track-selection "None" action clears text overrides and the
         * preferred text language and sets the DEFAULT/AUTOSELECT bits in
         * `ignoredTextSelectionFlags` (it passes -3, i.e. both bits), and
         * a disabled text track type has the same effect. Shared by the
         * auto-select planner and [applySubtitleTextPreference] so neither
         * can resurrect captions the user turned off. Pure — unit-testable.
         */
        internal fun isUserTextOff(params: TrackSelectionParameters): Boolean {
            if (params.disabledTrackTypes.contains(C.TRACK_TYPE_TEXT)) return true
            val userIgnoredFlags = C.SELECTION_FLAG_DEFAULT or C.SELECTION_FLAG_AUTOSELECT
            return (params.ignoredTextSelectionFlags and userIgnoredFlags) != 0
        }

        /**
         * One-shot embedded-text auto-select plan for `onTracksChanged`:
         * the override to install so a text track starts selected when the
         * stream itself declares one but Media3 selected none (no
         * DEFAULT flag / preferred-language match in the manifest), or
         * null to leave selection untouched. Never fires when a text
         * track is already selected, when the user explicitly turned
         * text off (Media3 "None" sets `ignoredTextSelectionFlags` bits
         * for DEFAULT/AUTOSELECT and clears overrides/preferred
         * language; a disabled text type is honored the same way), when
         * a text override already exists (an explicit user pick), or when
         * the one-shot already fired for this source. Priority:
         * DEFAULT-flagged track, then preferred-language match, then the
         * first supported text track. Pure — unit-testable.
         */
        internal fun planAutoSelectTextTrack(
            tracks: Tracks,
            params: TrackSelectionParameters,
            preferredLanguage: String?,
            alreadyFired: Boolean,
        ): TrackSelectionOverride? {
            if (alreadyFired) return null
            if (isUserTextOff(params)) return null
            // An explicit user pick installs a text override for a group in
            // the CURRENT tracks; a stale override naming a group this
            // source no longer contains is inert (the selector ignores it)
            // and must not block auto-select for the surviving groups.
            val liveTextGroups = tracks.groups
                .filter { it.type == C.TRACK_TYPE_TEXT }
                .map { it.mediaTrackGroup }
                .toSet()
            if (params.overrides.values.any {
                    it.type == C.TRACK_TYPE_TEXT && it.mediaTrackGroup in liveTextGroups
                }
            ) {
                return null
            }
            val preferred = normalizeSubtitleLanguageTag(preferredLanguage)
            var defaultPick: TrackSelectionOverride? = null
            var preferredPick: TrackSelectionOverride? = null
            var firstPick: TrackSelectionOverride? = null
            for (group in tracks.groups) {
                if (group.type != C.TRACK_TYPE_TEXT) continue
                for (index in 0 until group.length) {
                    if (group.isTrackSelected(index)) return null
                    if (!group.isTrackSupported(index)) continue
                    val format = group.getTrackFormat(index)
                    val pick = TrackSelectionOverride(group.mediaTrackGroup, index)
                    if (firstPick == null) {
                        firstPick = pick
                    }
                    if (defaultPick == null &&
                        (format.selectionFlags and C.SELECTION_FLAG_DEFAULT) != 0
                    ) {
                        defaultPick = pick
                    }
                    if (preferredPick == null && preferred.isNotEmpty() &&
                        normalizeSubtitleLanguageTag(format.language) == preferred
                    ) {
                        preferredPick = pick
                    }
                }
            }
            return defaultPick ?: preferredPick ?: firstPick
        }

        /**
         * Item #246 / #283 — the "Play Native" pill shows only with a
         * live candidate while a web page (not native, not fullscreen
         * custom view) is active and either its toolbar chrome is up or
         * a brief newly-verified flash window is active. Pure.
         */
        internal fun shouldShowNativeHandoffPill(
            hasCandidate: Boolean,
            webPageActive: Boolean,
            customViewActive: Boolean,
            toolbarVisible: Boolean,
            flashVisible: Boolean = false,
        ): Boolean =
            hasCandidate && webPageActive && !customViewActive && (toolbarVisible || flashVisible)

        /**
         * True when [url] must stream through the bounded parallel range
         * transport instead of plain OkHttp streaming. STRICTLY Iwara-only:
         * `*.iwara.tv/view` URLs, relayed URLs wrapping an Iwara view
         * target, or an `iwara`/`iwaraai` source ID. Every other progressive
         * MP4 (fast generic CDNs) plays via standard streaming
         * `OkHttpDataSource` with no 1 MiB synchronous chunk-0 blocking in
         * `open()`, so non-Iwara sources start immediately. Pure —
         * unit-testable.
         */
        internal fun shouldUseRangeChunkedDataSource(
            url: String,
            sourceId: String?,
        ): Boolean {
            when (sourceId?.trim()?.lowercase()) {
                "iwara", "iwaraai" -> return true
            }
            if (RangeChunkedDataSource.relayDirectUrl(url) != null) return true
            val host = RangeChunkedDataSource.hostOf(url) ?: return false
            return RangeChunkedDataSource.isIwaraHost(host)
        }

        /**
         * True for `abyssplayer` embed pages (`player.abyssplayer.com` /
         * `*.abyssplayer.com`), which bust out of their frame via a
         * `top.location == self.location` guard (a top-level load redirects
         * to `https://abyss.to/`). Wrapping the embed in a same-origin parent
         * page keeps `top !== self`, so the guard never fires.
         *
         * Also true for AniHentai's `nhplayer.com` embeds: live embedding
         * wraps `https://nhplayer.com/v/<id>/` in a sandboxed, no-referrer
         * iframe (Item 319), so top-level loading diverges from the real
         * context. [buildEmbedIframeShell] mirrors that iframe for this
         * host only; abyssplayer keeps its existing shell untouched.
         *
         * Every other embed (`morencius.com`, `vibuxer.com`, …) loads
         * normally with its chapter Referer — wrapping those in
         * `loadDataWithBaseURL` would drop the Referer hotlink-protected
         * hosts validate against. Pure string logic — unit-testable.
         */
        internal fun shouldWrapEmbedInIframe(url: String): Boolean {
            // Nhplayer first: its matcher trims, so a space-padded valid
            // target wraps (and runs bridge-free) instead of falling
            // through to a header-bearing direct load. The legacy abyss
            // host parse below stays exactly as before.
            if (isNhPlayerEmbedUrl(url)) return true
            // java.net.URI (not android.net.Uri): pure JVM, so unit tests
            // exercise the real parsing instead of Robolectric-less stubs.
            val host = runCatching {
                java.net.URI(url).host?.lowercase().orEmpty()
            }.getOrDefault("").trim()
            if (host.isEmpty()) return false
            return host == "player.abyssplayer.com" ||
                host.endsWith(".abyssplayer.com")
        }

        /**
         * True only for parsed `https://nhplayer.com/v/<id>` embed URLs
         * (apex or `www` host exactly — no substring/suffix matching, so
         * `evil-nhplayer.com`, `nhplayer.com.evil.com`, plain `http`, and
         * userinfo-spoofed authorities all fail). Pure.
         */
        internal fun isNhPlayerEmbedUrl(url: String): Boolean {
            val uri = runCatching { java.net.URI(url.trim()) }.getOrNull() ?: return false
            if (uri.scheme?.lowercase() != "https") return false
            if (uri.userInfo != null) return false
            if (uri.port != -1 && uri.port != 443) return false
            val host = uri.host?.lowercase().orEmpty()
            if (host != "nhplayer.com" && host != "www.nhplayer.com") return false
            // Exactly `/v/<id>` with one optional trailing slash: reject
            // empty/extra segments, dot segments, and encoded ambiguity
            // (`%`, `\`, controls) Chromium would normalize differently.
            val path = uri.rawPath.orEmpty()
            if (!path.startsWith("/v/")) return false
            var id = path.substring(3)
            if (id.endsWith("/")) id = id.dropLast(1)
            if (id.isEmpty() || id == "." || id == "..") return false
            if (id.any { it == '/' || it == '\\' || it == '%' || it.code < 0x20 || it.code == 0x7F }) {
                return false
            }
            return true
        }

        /** Origin (`scheme://host[:port]`) used as the wrapper shell base URL. */
        internal fun originOf(url: String): String {
            val uri = runCatching { java.net.URI(url) }.getOrNull()
                ?: return ""
            val scheme = uri.scheme?.lowercase().orEmpty()
            val host = uri.host.orEmpty()
            if ((scheme != "http" && scheme != "https") || host.isEmpty()) return ""
            val port = if (uri.port != -1) ":${uri.port}" else ""
            return "$scheme://$host$port"
        }

        internal const val YOUTUBE_EMBED_REFERER = "https://id.nhasix.app/"

        /**
         * Prepared load target for a YouTube embed shown in the visible WebView.
         * [referer] is a clean HTTPS app-identity origin to prevent YouTube
         * error 153 when the caller passed a missing or mismatched Referer.
         */
        internal data class WebLoadTarget(val url: String, val referer: String)

        /**
         * Recognizes YouTube embed, `youtu.be`, and `watch?v=` URLs, normalizing
         * short/watch links to `https://www.youtube.com/embed/{id}` while
         * preserving `list`, `start`, and `t` query parameters. Returns null
         * for non-YouTube URLs so their loading path stays untouched.
         */
        internal fun resolveYouTubeEmbedLoad(url: String): WebLoadTarget? {
            val trimmed = url.trim()
            val uri = runCatching { java.net.URI(trimmed) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase().orEmpty()
            if (scheme != "http" && scheme != "https") return null
            val host = uri.host?.lowercase().orEmpty().removePrefix("www.")
            val segments = uri.rawPath.orEmpty().split('/').filter { it.isNotEmpty() }

            val normalized = when {
                (host == "youtube.com" || host == "m.youtube.com" || host == "youtube-nocookie.com") &&
                    segments.size >= 2 && segments[0] == "embed" && segments[1].isNotBlank() ->
                    trimmed

                host == "youtu.be" && segments.isNotEmpty() && segments[0].isNotBlank() ->
                    buildYouTubeEmbedUrl(segments[0], uri.rawQuery)

                (host == "youtube.com" || host == "m.youtube.com") &&
                    segments.size == 1 && segments[0] == "watch" -> {
                    val videoId = parseRawQueryParam(uri.rawQuery, "v") ?: return null
                    buildYouTubeEmbedUrl(videoId, uri.rawQuery)
                }

                else -> return null
            }
            return WebLoadTarget(url = normalized, referer = YOUTUBE_EMBED_REFERER)
        }

        private fun parseRawQueryParam(rawQuery: String?, key: String): String? {
            if (rawQuery.isNullOrBlank()) return null
            for (pair in rawQuery.split('&')) {
                if (pair.substringBefore('=') == key) {
                    return pair.substringAfter('=', "").takeIf { it.isNotBlank() }
                }
            }
            return null
        }

        private fun buildYouTubeEmbedUrl(videoId: String, rawQuery: String?): String {
            val preserved = rawQuery
                ?.split('&')
                ?.filter { pair ->
                    val k = pair.substringBefore('=')
                    k == "list" || k == "start" || k == "t"
                }
                ?.filter { it.substringAfter('=', "").isNotBlank() }
                .orEmpty()
            val query = if (preserved.isEmpty()) "" else "?${preserved.joinToString("&")}"
            return "https://www.youtube.com/embed/$videoId$query"
        }

        /** Minimal `&`/`<>`/`"`/`'` escaping for an attribute-quoted URL. */
        internal fun escapeHtmlAttribute(raw: String): String {
            val out = StringBuilder(raw.length + 16)
            for (c in raw) {
                when (c) {
                    '&' -> out.append("&amp;")
                    '<' -> out.append("&lt;")
                    '>' -> out.append("&gt;")
                    '"' -> out.append("&quot;")
                    '\'' -> out.append("&#39;")
                    else -> out.append(c)
                }
            }
            return out.toString()
        }

        /**
         * Full-viewport wrapper shell for a frame-busting embed. The legacy
         * (abyssplayer) iframe carries no `sandbox` attribute on purpose:
         * sandboxed frames without `allow-same-origin` opaque their origin
         * and break players that need storage/cookies, while
         * `allow-scripts allow-same-origin` would re-enable `top.location`
         * writes — defeating the wrap. The `nhplayer.com/v/...` branch
         * instead mirrors AniHentai's live sandboxed, no-referrer iframe.
         */
        internal fun buildEmbedIframeShell(embedUrl: String): String {
            val src = escapeHtmlAttribute(embedUrl)
            if (isNhPlayerEmbedUrl(embedUrl)) {
                val nhSrc = escapeHtmlAttribute(embedUrl.trim())
                // Mirror of AniHentai's live nhplayer iframe (Item 319):
                // sandboxed, picture-in-picture/autoplay allowed, and
                // `no-referrer` on both the shell meta policy and the
                // iframe itself, so the wrapped load sends no Referer at
                // all (the chapter origin must not ride cross-origin).
                return "<!DOCTYPE html><html><head>" +
                    "<link rel=\"icon\" href=\"data:,\">" +
                    "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">" +
                    "<meta name=\"referrer\" content=\"no-referrer\">" +
                    "<style>html,body{margin:0;padding:0;height:100%;background:#000;overflow:hidden}" +
                    "iframe{position:fixed;inset:0;width:100vw;height:100vh;border:0}</style>" +
                    "</head><body>" +
                    "<iframe referrerpolicy=\"no-referrer\" " +
                    "sandbox=\"allow-scripts allow-same-origin allow-presentation\" " +
                    "allow=\"fullscreen; picture-in-picture; autoplay\" allowfullscreen " +
                    "src=\"$nhSrc\" frameborder=\"0\">" +
                    "</iframe></body></html>"
            }
            return "<!DOCTYPE html><html><head>" +
                "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">" +
                "<meta name=\"referrer\" content=\"origin\">" +
                "<style>html,body{margin:0;padding:0;height:100%;background:#000;overflow:hidden}" +
                "iframe{position:fixed;inset:0;width:100vw;height:100vh;border:0}</style>" +
                "</head><body>" +
                "<iframe src=\"$src\" allowfullscreen " +
                "allow=\"autoplay; fullscreen; encrypted-media\" frameborder=\"0\">" +
                "</iframe></body></html>"
        }

        /** True only for parseable absolute `http`/`https` URLs with a host. */
        internal fun isHttpUrl(url: String?): Boolean {
            val trimmed = url?.trim().orEmpty()
            if (trimmed.isEmpty()) return false
            val uri = runCatching { java.net.URI(trimmed) }.getOrNull() ?: return false
            val scheme = uri.scheme?.lowercase().orEmpty()
            if (scheme != "http" && scheme != "https") return false
            if (uri.userInfo != null) return false
            return !uri.host.isNullOrBlank()
        }

        /**
         * Item 328 RCA — web rescue target for the native terminal
         * branch. Prefers an explicit fallback page; otherwise the
         * failed source's own Referer when it identifies a real page
         * (episode page or embed-wrapper URL with a query), so a
         * single-source 404/2004 no longer dead-ends. Bare-origin
         * referers and the source URL itself never qualify.
         */
        internal fun terminalWebFallbackTarget(
            fallbackPageUrl: String?,
            rescueFallbackPageUrl: String?,
            sourceReferer: String?,
            sourceUrl: String?,
        ): String? {
            if (isHttpUrl(fallbackPageUrl)) return fallbackPageUrl!!.trim()
            if (isHttpUrl(rescueFallbackPageUrl)) {
                return rescueFallbackPageUrl!!.trim()
            }
            val referer = sourceReferer?.trim().orEmpty()
            if (!isHttpUrl(referer)) return null
            // Canonical self-comparison: host casing, default ports and
            // fragments must not let the failed media URL back in as
            // its own rescue page.
            if (isHttpUrl(sourceUrl)) {
                val refererUri = runCatching { java.net.URI(referer) }.getOrNull()
                val sourceUri = runCatching { java.net.URI(sourceUrl!!.trim()) }.getOrNull()
                if (refererUri != null && sourceUri != null &&
                    canonicalUrlKey(refererUri) == canonicalUrlKey(sourceUri)
                ) {
                    return null
                }
            }
            val uri = runCatching { java.net.URI(referer) }.getOrNull() ?: return null
            val path = uri.rawPath.orEmpty()
            if ((path.isEmpty() || path == "/") && uri.rawQuery.isNullOrBlank()) {
                return null
            }
            return referer
        }

        /**
         * Canonical self-comparison key: lowercase scheme/host, default
         * ports (`:80` http / `:443` https) dropped, trailing slashes on
         * the path ignored. Two URLs that canonicalize alike are the
         * same page for self-referer purposes.
         */
        private fun canonicalUrlKey(uri: java.net.URI): String {
            val scheme = uri.scheme?.lowercase().orEmpty()
            val host = uri.host?.lowercase().orEmpty()
            val port = uri.port
            val isDefaultPort = (scheme == "http" && port == 80) ||
                (scheme == "https" && port == 443)
            val portPart = if (port == -1 || isDefaultPort) "" else ":$port"
            val path = uri.rawPath.orEmpty().trimEnd('/')
            val query = uri.rawQuery?.let { "?$it" }.orEmpty()
            return "$scheme://$host$portPart$path$query"
        }

        /**
         * A usable Web Page `Referer`: valid http(s) URL that is not a
         * canonical self-referer of the target. A chapter referer on the
         * same host but a different page stays valid.
         */
        internal fun isValidWebReferer(referer: String?, url: String): Boolean {
            val ref = referer?.trim().orEmpty()
            if (!isHttpUrl(ref)) return false
            val refUri = runCatching { java.net.URI(ref) }.getOrNull() ?: return false
            val urlUri = runCatching { java.net.URI(url.trim()) }.getOrNull() ?: return false
            if (!urlUri.host.isNullOrBlank() &&
                canonicalUrlKey(refUri) == canonicalUrlKey(urlUri)
            ) {
                return false
            }
            return true
        }

        /**
         * Chapter `Referer` wins on every Web Page hop when valid;
         * otherwise the caller's explicit referer is the legacy fallback,
         * again only when valid and non-self. Hotlink-protected embeds
         * validate the framing chapter page, while a native stream's own
         * referer (or the page URL used as its own referer) bounces to a
         * landing page. Pure — unit-testable.
         */
        internal fun resolveWebFallbackReferer(
            chapterReferer: String?,
            explicitReferer: String?,
            url: String,
        ): String? {
            if (isValidWebReferer(chapterReferer, url)) return chapterReferer?.trim()
            if (isValidWebReferer(explicitReferer, url)) return explicitReferer?.trim()
            return null
        }

        /** True for dotted-quad IPv4 or any IPv6 literal (contains `:`). */
        private fun isIpHost(host: String): Boolean {
            if (host.contains(':')) return true
            return Regex("^\\d{1,3}(\\.\\d{1,3}){3}$").matches(host)
        }

        /**
         * Strict source-host binding: exact lowercase match, or a proper
         * subdomain of the source host (`cdn.example.com` under
         * `example.com`). IP literals match exactly only — never by
         * suffix. Sibling subdomains and shared multi-part TLDs
         * (`a.co.uk` vs `b.co.uk`) are NOT the same source host. Blank
         * input fails closed. Pure.
         */
        internal fun isSameSourceHost(targetHost: String?, sourceHost: String?): Boolean {
            val target = targetHost?.trim()?.lowercase()?.trim('.').orEmpty()
            val source = sourceHost?.trim()?.lowercase()?.trim('.').orEmpty()
            if (target.isEmpty() || source.isEmpty()) return false
            if (target == source) return true
            if (isIpHost(target) || isIpHost(source)) return false
            return target.endsWith(".$source")
        }

        /**
         * Cookie pairs allowed for [targetHost]: the validated configured
         * `Cookie` pairs, but only when the target strictly matches the
         * source `baseUrl` host ([webBaseHost]). There is deliberately no
         * referer-based fallback authority — a null/empty base host
         * suppresses cookies entirely. Pure.
         */
        internal fun acceptedCookiePairs(
            webHeaders: Map<String, String>,
            entryHeaders: Map<String, String>,
            targetHost: String?,
            webBaseHost: String?,
        ): List<String> {
            if (!isSameSourceHost(targetHost, webBaseHost)) return emptyList()
            return parseCookiePairs(webCookieHeader(webHeaders, entryHeaders))
        }

        /** Effective port of a parsed http(s) URI (explicit, else 80/443). */
        private fun effectivePort(uri: java.net.URI): Int {
            if (uri.port != -1) return uri.port
            return if (uri.scheme?.lowercase() == "https") 443 else 80
        }

        /**
         * Headers for a Web Page load: only on the source's own ORIGIN —
         * strict host policy ([isSameSourceHost] vs `webBaseHost`) AND the
         * configured source base origin's scheme/port (`baseOrigin`,
         * from the configured `baseUrl`): scheme must match exactly
         * (no downgrade, no cross-scheme) and the effective port must
         * match (80/443 defaults, explicit otherwise). A chapter
         * referer is never the authority here.
         * Everything else — third-party origins, downgrades, port
         * mismatches — receives ONLY the resolved `Referer`; arbitrary
         * source-wide custom headers never cross. Pure.
         */
        internal fun webFallbackHeadersForTarget(
            webHeaders: Map<String, String>,
            entryHeaders: Map<String, String>,
            referer: String?,
            targetUrl: String?,
            webBaseHost: String?,
            baseOrigin: String?,
        ): Map<String, String> {
            val targetUri = targetUrl?.trim()?.takeIf { isHttpUrl(it) }
                ?.let { runCatching { java.net.URI(it) }.getOrNull() }
            val baseUri = baseOrigin?.trim()?.takeIf { isHttpUrl(it) }
                ?.let { runCatching { java.net.URI(it) }.getOrNull() }
            val sameOrigin = targetUri != null && baseUri != null &&
                isSameSourceHost(targetUri.host, webBaseHost) &&
                targetUri.scheme?.lowercase() == baseUri.scheme?.lowercase() &&
                effectivePort(targetUri) == effectivePort(baseUri)
            if (sameOrigin) {
                return buildWebFallbackHeaders(webHeaders, entryHeaders, referer)
            }
            val ref = referer?.trim().orEmpty()
            if (ref.isEmpty() || ref.any { it == '\r' || it == '\n' }) return emptyMap()
            return mapOf("Referer" to ref)
        }

        /**
         * Splits a raw `Cookie` header into validated `name=value` pairs.
         * Pairs without `=`, with blank/control-char names, or with
         * control-char values are dropped — the result is safe to hand to
         * `CookieManager.setCookie` one pair at a time. Pure.
         */
        internal fun parseCookiePairs(header: String?): List<String> {
            val raw = header?.trim().orEmpty()
            if (raw.isEmpty()) return emptyList()
            val nameToken = Regex("^[!#\$%&'*+\\-.^_`|~0-9A-Za-z]+$")
            return raw.split(';').mapNotNull { part ->
                val pair = part.trim()
                val eq = pair.indexOf('=')
                if (eq <= 0) return@mapNotNull null
                val name = pair.substring(0, eq).trim()
                val value = pair.substring(eq + 1).trim()
                if (!nameToken.matches(name)) return@mapNotNull null
                if (value.any { it.code < 0x20 || it.code == 0x7F }) return@mapNotNull null
                "$name=$value"
            }
        }

        /**
         * Dedicated shell base for the nhplayer wrapper. Guaranteed
         * distinct from the nhplayer child origin, so the sandboxed
         * script-enabled iframe never shares an origin with the shell
         * (same-origin access would defeat the sandbox). Pure.
         */
        internal const val NHPLAYER_WRAPPER_BASE_URL = "https://id.nhasix.app/"

        /**
         * Base URL for the iframe wrapper shell: the valid chapter
         * referer's origin when present (so the iframe's document
         * Referer, via the shell's `referrer=origin` policy, is the
         * chapter origin hotlink hosts validate), else the embed's own
         * origin. The nhplayer branch never uses the child origin (see
         * [NHPLAYER_WRAPPER_BASE_URL]). Pure.
         */
        internal fun wrapperBaseUrl(url: String, referer: String?): String {
            val refOrigin = referer?.takeIf { isHttpUrl(it) }?.let { originOf(it) }.orEmpty()
            if (isNhPlayerEmbedUrl(url)) {
                val refHost = referer?.let {
                    runCatching { java.net.URI(it.trim()).host?.lowercase() }.getOrNull()
                }.orEmpty()
                return if (
                    refOrigin.isNotEmpty() &&
                    refHost != "nhplayer.com" &&
                    refHost != "www.nhplayer.com"
                ) {
                    refOrigin
                } else {
                    NHPLAYER_WRAPPER_BASE_URL
                }
            }
            return refOrigin.ifEmpty { originOf(url) }
        }

        /**
         * True only for parsed `https://anihentai.com/episodes/<id>`
         * page URLs (apex or `www` host exactly — no substring/suffix
         * matching, so `evil-anihentai.com`, `anihentai.com.evil.com`,
         * plain `http`, and userinfo-spoofed authorities all fail). The
         * path is exactly one non-empty segment after `/episodes/`
         * (the source's own `/episodes/{id}/` chapter pattern) with one
         * optional trailing slash; dot segments and encoded
         * ambiguity (`\`, controls, encoded separators/dots after one
         * strict percent-decode) are rejected, mirroring
         * [isNhPlayerEmbedUrl] hygiene. Pure.
         *
         * Item 327 Part 2: `mode="page"` opens this real episode page,
         * which plays natively in a plain browser — so it must load like
         * one: no KuronWebBridge and no Kuron DOM injection (popunder
         * shim / sources scanner). Native stream sniffing in
         * `shouldInterceptRequest` is interface-independent and keeps
         * working; nothing here forges fingerprints or bypasses the
         * site's own protections.
         */
        internal fun isAniHentaiEpisodePageUrl(url: String): Boolean {
            val uri = runCatching { java.net.URI(url.trim()) }.getOrNull() ?: return false
            if (uri.scheme?.lowercase() != "https") return false
            if (uri.userInfo != null) return false
            if (uri.port != -1 && uri.port != 443) return false
            val host = uri.host?.lowercase().orEmpty()
            if (host != "anihentai.com" && host != "www.anihentai.com") return false
            val path = uri.rawPath.orEmpty()
            // Round-2 review: Chromium normalizes dot segments before
            // loading, so a dispatch URL like /episodes/./<id>/ would
            // commit as an episode page while the raw classifier said
            // bridged. Classify the SAME normalized segment list
            // Chromium loads ("." dropped, ".." pops, one trailing
            // slash ignored; empty segments preserved so "//" still
            // rejects exactly like the nhplayer matcher).
            val segments = normalizedPathSegments(path) ?: return false
            if (segments.size != 2 || segments[0] != "episodes") return false
            val id = segments[1]
            if (id.isEmpty()) return false
            // Chromium serializes callback URLs percent-encoded (a
            // non-ASCII slug arrives as UTF-8 %XX), so the raw segment
            // is validated AFTER one strict percent-decode: encoded
            // separators/dots ("%2f", "%2e%2e") and double-encoding
            // ("%252f" decodes to a literal %) still reject, while a
            // legitimate encoded slug matches at dispatch AND callback.
            val decoded = decodeUriPathSegmentOnce(id) ?: return false
            if (decoded.isEmpty() || decoded == "." || decoded == "..") return false
            if (decoded.any { it == '/' || it == '\\' || it == '%' || it.code < 0x20 || it.code == 0x7F }) {
                return false
            }
            return true
        }

        /**
         * One strict percent-decode pass over a raw URI path segment:
         * malformed `%` escapes and non-UTF-8 byte sequences return
         * null instead of a lossy replacement. `+` stays literal (path
         * semantics, not form encoding). Pure.
         */
        internal fun decodeUriPathSegmentOnce(segment: String): String? {
            val bytes = java.io.ByteArrayOutputStream(segment.length)
            var i = 0
            while (i < segment.length) {
                val c = segment[i]
                if (c == '%') {
                    if (i + 2 >= segment.length) return null
                    val hi = Character.digit(segment[i + 1], 16)
                    val lo = Character.digit(segment[i + 2], 16)
                    if (hi < 0 || lo < 0) return null
                    bytes.write((hi shl 4) or lo)
                    i += 3
                } else {
                    // Raw char (ASCII from a parsed URI; any non-ASCII
                    // rides as its UTF-8 bytes so the strict decode
                    // below round-trips it unchanged).
                    val encoded = c.toString()
                        .toByteArray(java.nio.charset.StandardCharsets.UTF_8)
                    bytes.write(encoded, 0, encoded.size)
                    i++
                }
            }
            return runCatching {
                java.nio.charset.StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                    .decode(java.nio.ByteBuffer.wrap(bytes.toByteArray()))
                    .toString()
            }.getOrNull()
        }

        /**
         * Bridge-free loads: nhplayer wrapper embeds and anihentai.com
         * episode pages (Part 2). Every other load — abyssplayer embeds
         * included — keeps the legacy bridged behavior untouched. Pure.
         */
        internal fun isBridgeFreePageUrl(url: String): Boolean =
            isNhPlayerEmbedUrl(url) || isAniHentaiEpisodePageUrl(url)

        /**
         * Whether Kuron DOM shims (popunder neutralize + sources
         * scanner) may be injected into the page at [url]: never into
         * an anihentai.com episode page, which must stay clean like a
         * plain browser load. Null (unknown page) keeps the legacy
         * injection. Pure.
         */
        internal fun shouldInjectDomShims(url: String?): Boolean =
            url == null || !isAniHentaiEpisodePageUrl(url)

        /**
         * Normalized path segments for [path]: split on `/`, drop
         * `.`, pop on `..` (above-root pops are dropped, as Chromium
         * does), ignore exactly one trailing slash, and preserve
         * empty segments (so `//` stays distinguishable). Null when
         * [path] is not absolute. Pure.
         */
        internal fun normalizedPathSegments(path: String): List<String>? {
            if (!path.startsWith("/")) return null
            val parts = path.split('/').toMutableList()
            // parts[0] is "" before the leading slash; a single
            // trailing "" is the one ignored trailing slash.
            if (parts.size > 1 && parts.last().isEmpty()) parts.removeAt(parts.lastIndex)
            val stack = mutableListOf<String>()
            for (i in 1 until parts.size) {
                // Round-3 review: Chromium also treats percent-encoded
                // forms as dot segments ("%2e", ".%2e", "%2e.", "%2e%2e",
                // any case), so normalization must recognize them too.
                when {
                    isSingleDotSegment(parts[i]) -> Unit
                    isDoubleDotSegment(parts[i]) ->
                        if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex)
                    else -> stack.add(parts[i])
                }
            }
            return stack
        }

        /** `.` or its percent-encoded form `%2e` (any case). */
        private fun isSingleDotSegment(segment: String): Boolean =
            segment == "." || segment.equals("%2e", ignoreCase = true)

        /** `..` or any percent-encoded form of it (any case). */
        private fun isDoubleDotSegment(segment: String): Boolean =
            segment == ".." ||
                segment.equals("%2e%2e", ignoreCase = true) ||
                segment.equals(".%2e", ignoreCase = true) ||
                segment.equals("%2e.", ignoreCase = true)

        /**
         * Injection gate for `onPageFinished`: BOTH the finished URL
         * and the currently active page must be injectable. The
         * active-document check fences the race where a finish
         * callback for the previous page lands after an in-page
         * navigation already committed an episode document into the
         * same WebView. Pure.
         */
        internal fun shouldInjectDomShimsFor(pageUrl: String?, activeUrl: String?): Boolean =
            shouldInjectDomShims(pageUrl) && shouldInjectDomShims(activeUrl)

        /**
         * Bridge-policy boundary for in-page/main-frame navigation
         * (round-1 review): the bridge is attached/removed only at
         * dispatch, so a cross-policy navigation (redirect, link
         * click, Back commit) inside the same WebView session would
         * inherit the wrong policy. Such transitions are BLOCKED in
         * `shouldOverrideUrlLoading` — same-policy navigations
         * (episode -> episode, bridged -> bridged) pass; nhplayer
         * iframe navigations are subframes and never reach the
         * main-frame gate, and the wrapper shell itself is exempt via
         * [inWrapperSession]. Pure.
         */
        internal fun shouldBlockCrossPolicyNavigation(
            currentBridgeFree: Boolean,
            inWrapperSession: Boolean,
            targetUrl: String,
        ): Boolean {
            if (inWrapperSession) return false
            return isBridgeFreePageUrl(targetUrl) != currentBridgeFree
        }

        /**
         * Round-4 review: main-frame POST navigations are refused at
         * the initial request. A same-policy POST followed by a
         * method-preserving 307/308 crosses the bridge boundary
         * inside the redirect chain — Android intercepts only the
         * first chain URL and never calls shouldOverrideUrlLoading
         * for POST — so the class is closed before its first
         * request. This player WebView has no supported main-frame
         * form-POST flow (embeds navigate by GET links/redirects);
         * subresource POSTs (XHR/fetch/beacon) are untouched. Pure.
         */
        internal fun shouldBlockMainFrameNonGetNavigation(
            isForMainFrame: Boolean,
            method: String?,
        ): Boolean =
            isForMainFrame && method != null &&
                !method.equals("GET", ignoreCase = true) &&
                !method.equals("HEAD", ignoreCase = true)

        /**
         * Whether the KuronWebBridge JavascriptInterface may stay exposed
         * for a load: never for bridge-free loads ([isBridgeFreePageUrl])
         * — the nhplayer wrapper, whose script-enabled sandboxed
         * document (and descendants) must not reach the native source
         * scanner, and the anihentai.com episode page, which must not
         * receive Kuron JS at all. Pure.
         */
        internal fun shouldExposeWebSourcesBridge(url: String): Boolean =
            !isBridgeFreePageUrl(url)

        /**
         * Reported main-frame URL to keep as the active page after
         * `onPageStarted`. For a wrapper load Chromium reports the shell
         * base URL, which must not replace the logical embed target
         * ([wrapperBaseUrl] doubles as the synthetic-start marker);
         * blank/non-HTTP reports keep the current URL. Pure.
         */
        internal fun wrapperAwarePageStartUrl(
            reportedUrl: String?,
            currentUrl: String?,
            wrapperBaseUrl: String?,
        ): String? {
            if (reportedUrl.isNullOrBlank() || !isHttpUrl(reportedUrl)) return currentUrl
            if (wrapperBaseUrl != null && isSameCanonicalRoot(reportedUrl, wrapperBaseUrl)) {
                return currentUrl
            }
            return reportedUrl
        }

        /**
         * True when both URLs denote the same canonical origin root:
         * Chromium reports a `loadDataWithBaseURL` base in canonical GURL
         * form (trailing slash added, host lowercased, default port
         * elided), so raw string equality against the dispatched base is
         * not enough. Pure.
         */
        internal fun isSameCanonicalRoot(urlA: String, urlB: String): Boolean {
            // Explicit Locale.ROOT lowercasing (own key builder rather
            // than the legacy `canonicalUrlKey`) so the comparison never
            // depends on the default locale's casing rules.
            fun rootKey(uri: java.net.URI): String? {
                val scheme = uri.scheme?.lowercase(java.util.Locale.ROOT)
                if (scheme != "http" && scheme != "https") return null
                if (uri.userInfo != null) return null
                val host = uri.host?.lowercase(java.util.Locale.ROOT)?.takeIf { it.isNotEmpty() }
                    ?: return null
                // Exactly the origin root: empty path or a single `/`
                // (`//` is a distinct Chromium path, not the root).
                val path = uri.rawPath.orEmpty()
                if (path.isNotEmpty() && path != "/") return null
                val port = uri.port
                val isDefaultPort = (scheme == "http" && port == 80) ||
                    (scheme == "https" && port == 443)
                val portPart = if (port == -1 || isDefaultPort) "" else ":$port"
                val query = uri.rawQuery?.let { "?$it" }.orEmpty()
                return "$scheme://$host$portPart$query"
            }
            val uriA = runCatching { java.net.URI(urlA.trim()) }.getOrNull() ?: return false
            val uriB = runCatching { java.net.URI(urlB.trim()) }.getOrNull() ?: return false
            val keyA = rootKey(uriA) ?: return false
            val keyB = rootKey(uriB) ?: return false
            return keyA == keyB
        }

        /**
         * True when the reused WebView must be recreated before this
         * load: every nhplayer wrapper dispatch (fresh history per
         * embed, so Back can never restore a different embed under
         * stale URL/referer metadata), every bridge-free dispatch
         * (anihentai.com episode page, Part 2), and every exit from a
         * wrapper/bridge-free session to a bridged load (so Back can
         * never restore the bridge-free document). `clearHistory()`
         * alone is not enough — Chromium retains the last committed
         * entry. Normal to normal loads keep instance and history.
         * Pure.
         */
        internal fun shouldRecreateWebViewForLoad(
            previousWrapperBaseUrl: String?,
            targetUrl: String,
            previousBridgeFree: Boolean = false,
        ): Boolean =
            previousWrapperBaseUrl != null || previousBridgeFree ||
                !shouldExposeWebSourcesBridge(targetUrl)

        /**
         * Fence for queued scanner work: a result captured under an older
         * load generation, or from a bridge instance since replaced by
         * WebView recreation, must never publish into the current page's
         * Sources UI. Pure.
         */
        internal fun isCurrentScanCallback(
            capturedGeneration: Int,
            currentGeneration: Int,
            isCurrentBridge: Boolean,
        ): Boolean = isCurrentBridge && capturedGeneration == currentGeneration

        /**
         * Referer for a native handoff probe/playback of a sniffed
         * candidate: the observed request Referer when present. When
         * [preserveMissingReferer] is set (nhplayer wrapper — its page
         * loads no-referrer), a missing observed Referer stays missing
         * instead of synthesizing one from page/fallback URLs; otherwise
         * the legacy page-then-fallback synthesis applies. Pure.
         */
        internal fun resolveHandoffReferer(
            candidateReferer: String?,
            pageUrl: String?,
            fallbackReferer: String?,
            preserveMissingReferer: Boolean,
        ): String? {
            candidateReferer?.takeIf { it.isNotBlank() }?.let { return it }
            if (preserveMissingReferer) return null
            return pageUrl?.takeIf { it.isNotBlank() }
                ?: fallbackReferer?.takeIf { it.isNotBlank() }
        }

        /** One sanitized header entry, or null when blank/injection-shaped. */
        private fun sanitizeWebHeader(key: String, value: String): Pair<String, String>? {
            val k = key.trim()
            val v = value.trim()
            if (k.isEmpty() || v.isEmpty()) return null
            if (k.any { it == '\r' || it == '\n' || it == ':' || it.code < 0x20 || it.code == 0x7F }) return null
            if (v.any { it == '\r' || it == '\n' || it.code < 0x20 || it.code == 0x7F }) return null
            return k to v
        }

        /**
         * Headers for the WebView fallback initial load: configured
         * `network.headers` first, per-entry headers overlay, resolved
         * `Referer` last. `User-Agent` is applied via settings (not a load
         * header), `Cookie` via `CookieManager` (domain-scoped), and
         * `Authorization`/`Host` are never forwarded — the WebView must not
         * leak credentials or forge hosts on navigations. Pure.
         */
        internal fun buildWebFallbackHeaders(
            webHeaders: Map<String, String>,
            entryHeaders: Map<String, String>,
            referer: String?,
        ): Map<String, String> {
            val out = LinkedHashMap<String, String>()
            fun applyAll(source: Map<String, String>) {
                for ((key, value) in source) {
                    val (k, v) = sanitizeWebHeader(key, value) ?: continue
                    when {
                        k.equals("User-Agent", ignoreCase = true) -> Unit
                        k.equals("Referer", ignoreCase = true) -> Unit
                        k.equals("Referrer", ignoreCase = true) -> Unit
                        k.equals("Cookie", ignoreCase = true) -> Unit
                        k.equals("Authorization", ignoreCase = true) -> Unit
                        k.equals("Proxy-Authorization", ignoreCase = true) -> Unit
                        k.equals("Host", ignoreCase = true) -> Unit
                        k.equals("Content-Length", ignoreCase = true) -> Unit
                        k.equals("Connection", ignoreCase = true) -> Unit
                        else -> {
                            // Case-insensitive overlay: an entry header
                            // replaces any configured header with the same
                            // name regardless of casing (no duplicates).
                            out.keys.filter { it.equals(k, ignoreCase = true) }
                                .toList().forEach { out.remove(it) }
                            out[k] = v
                        }
                    }
                }
            }
            applyAll(webHeaders)
            applyAll(entryHeaders)
            val ref = referer?.trim().orEmpty()
            if (ref.isNotEmpty() && ref.none { it == '\r' || it == '\n' }) {
                out["Referer"] = ref
            }
            return out
        }

        /** Custom `User-Agent` (entry headers win over configured ones). */
        internal fun webUserAgent(
            webHeaders: Map<String, String>,
            entryHeaders: Map<String, String>,
        ): String? {
            fun find(source: Map<String, String>): String? =
                source.entries.firstOrNull { it.key.trim().equals("User-Agent", ignoreCase = true) }
                    ?.let { sanitizeWebHeader(it.key, it.value)?.second }
            return find(entryHeaders) ?: find(webHeaders)
        }

        /**
         * Item #242 Fix A precedence:
         * - Non-bypass: identical to [webUserAgent] (config/entry UA).
         * - Bypass + stored bypass UA: the bypass UA wins over both the
         *   configured and per-entry desktop UAs.
         * - Bypass + no stored bypass UA: null — caller restores the
         *   stock WebView UA; config/entry UAs are never forced.
         * Pure.
         */
        internal fun resolveWebUserAgent(
            webHeaders: Map<String, String>,
            entryHeaders: Map<String, String>,
            requiresBypass: Boolean,
            bypassUserAgent: String?,
            // Item #242 review hardening: the bypass UA is bound to the
            // clearance it minted, so it may only be presented to the
            // source's own host (same-host policy vs `webBaseHost`).
            // Cross-origin embed hops keep the stock WebView UA instead
            // of leaking a source-bound UA WebView-wide.
            bypassUaScopedToSource: Boolean = true,
        ): String? {
            if (!requiresBypass) return webUserAgent(webHeaders, entryHeaders)
            if (!bypassUaScopedToSource) return null
            val bypass = bypassUserAgent?.trim().orEmpty()
            if (bypass.isEmpty()) return null
            return sanitizeWebHeader("User-Agent", bypass)?.second
        }

        /** `Cookie` header value (entry headers win), for `CookieManager`. */
        internal fun webCookieHeader(
            webHeaders: Map<String, String>,
            entryHeaders: Map<String, String>,
        ): String? {
            fun find(source: Map<String, String>): String? =
                source.entries.firstOrNull { it.key.trim().equals("Cookie", ignoreCase = true) }
                    ?.let { sanitizeWebHeader(it.key, it.value)?.second }
            return find(entryHeaders) ?: find(webHeaders)
        }

        /** Rebuilds the header map from flattened key,value pairs. */
        internal fun parseWebHeaders(flat: List<String>?): Map<String, String> {
            if (flat.isNullOrEmpty()) return emptyMap()
            val out = LinkedHashMap<String, String>()
            var i = 0
            while (i + 1 < flat.size) {
                sanitizeWebHeader(flat[i], flat[i + 1])?.let { (k, v) -> out[k] = v }
                i += 2
            }
            return out
        }

        /**
         * Throttle for the "blocked navigation" toast in
         * `shouldOverrideUrlLoading`: ad storms can bounce the main frame
         * several times a second, and an unthrottled toast would queue for
         * the whole playback. Pure — unit-testable.
         */
        internal fun shouldShowBlockedToast(
            nowMs: Long,
            lastMs: Long,
            windowMs: Long = 3_000L,
        ): Boolean = lastMs <= 0L || nowMs - lastMs >= windowMs

        internal data class WebSourceOption(
            val index: Int,
            val label: String,
            val selected: Boolean,
        )

        internal fun parseWebSourceOptions(rawJson: String?): List<WebSourceOption> {
            val trimmed = rawJson?.trim().orEmpty()
            if (trimmed.isEmpty()) return emptyList()
            return runCatching {
                val array = JSONArray(trimmed)
                buildList {
                    for (i in 0 until array.length()) {
                        val obj = array.optJSONObject(i) ?: continue
                        val label = obj.optString("label").trim()
                        if (label.isEmpty()) continue
                        add(
                            WebSourceOption(
                                index = obj.optInt("index", i),
                                label = label,
                                selected = obj.optBoolean("selected", false),
                            ),
                        )
                    }
                }
            }.getOrDefault(emptyList())
        }
    }

    /**
     * Item #246 — identity+generation scope binding ONE Web Page client
     * session. The WebViewClient created per `openWebFallback` captures
     * its scope; a background intercept can publish only while that exact
     * scope is still the active one and its generation has not been
     * bumped by a main-frame navigation/teardown (both synchronized on
     * the scope, so check-and-add is atomic against invalidation). An
     * in-flight callback from a superseded client therefore can never
     * publish into the new page, even if it is scheduled late. Pure JVM.
     */
    internal class NativeHandoffScope(
        private val maxActiveProbes: Int = 16,
        private val sharedActiveProbes: java.util.concurrent.atomic.AtomicInteger =
            java.util.concurrent.atomic.AtomicInteger(0),
    ) {
        private var generationValue = 0L
        private var scheduledUiGeneration = -1L
        private var detached = false
        private val activeProbes = mutableMapOf<okhttp3.Call, Long>()

        @Synchronized
        fun generation(): Long = generationValue

        /** Invalidate every candidate captured at the current generation. */
        @Synchronized
        fun bump() {
            generationValue++
        }

        @Synchronized
        fun detach() {
            detached = true
            generationValue++
        }

        /**
         * Atomically registers [call] under [expectedGeneration] only if
         * this scope is not detached, still matches [expectedGeneration],
         * and total active/completing probes across [sharedActiveProbes]
         * stay under [maxActiveProbes].
         */
        @Synchronized
        fun tryRegisterProbeCall(expectedGeneration: Long, call: okhttp3.Call): Boolean {
            if (detached || generationValue != expectedGeneration) return false
            while (true) {
                val current = sharedActiveProbes.get()
                if (current >= maxActiveProbes) return false
                if (sharedActiveProbes.compareAndSet(current, current + 1)) {
                    activeProbes[call] = expectedGeneration
                    return true
                }
            }
        }

        @Synchronized
        fun unregisterProbeCall(call: okhttp3.Call) {
            if (activeProbes.remove(call) != null) {
                sharedActiveProbes.decrementAndGet()
            }
        }

        @Synchronized
        fun activeProbeCount(): Int = activeProbes.size

        /**
         * Cancels calls captured at generations strictly before
         * [beforeGeneration] while retaining their reservations until
         * their callbacks invoke [unregisterProbeCall].
         */
        fun snapshotCallsBefore(beforeGeneration: Long): List<okhttp3.Call> =
            synchronized(this) {
                activeProbes.entries
                    .filter { it.value < beforeGeneration }
                    .map { it.key }
            }

        fun snapshotAllCalls(): List<okhttp3.Call> =
            synchronized(this) { activeProbes.keys.toList() }

        fun cancelCalls(calls: List<okhttp3.Call>) {
            for (call in calls) {
                runCatching { call.cancel() }
            }
        }

        fun cancelAllProbes() {
            cancelCalls(snapshotAllCalls())
        }

        /**
         * Coalesce UI posts per (scope, generation) so a superseded
         * scope or pre-navigation generation cannot suppress a new one.
         */
        @Synchronized
        fun tryScheduleUiPost(generation: Long): Boolean {
            if (detached || scheduledUiGeneration == generation) return false
            scheduledUiGeneration = generation
            return true
        }

        @Synchronized
        fun clearUiPost(generation: Long) {
            if (scheduledUiGeneration == generation) {
                scheduledUiGeneration = -1L
            }
        }
    }

    /**
     * Item #246 / #283 — bounded, thread-safe store for Web Page stream
     * candidates offered as "Play Native". Insertion-ordered and deduped,
     * capped at [capacity] (max 16) with eldest eviction; [clear] runs on
     * every main-frame navigation/teardown. Ranks eligible candidates via
     * [StreamCandidateScorer.rankCandidates].
     */
    internal class NativeHandoffCandidates(
        private val capacity: Int = 16,
    ) {
        private val cap = capacity.coerceIn(1, 16)
        private val entries = LinkedHashMap<String, StreamCandidateScorer.StreamCandidate>()
        private var seqCounter = 0L

        @Synchronized
        fun add(url: String, referer: String?): Boolean {
            val candidate = StreamCandidateScorer.StreamCandidate(
                url = url,
                referer = referer,
                kind = nativeHandoffStreamKind(url) ?: "progressive",
                capturedAtMs = 0L,
                probed = true,
            )
            addCandidate(candidate)
            return true
        }

        /**
         * Inserts [candidate] with a monotonically increasing capture sequence
         * stored in [StreamCandidateScorer.StreamCandidate.capturedAtMs] and
         * returns the stored snapshot (so async probe completions can match
         * capture identity and never clobber a re-added URL).
         */
        @Synchronized
        fun addCandidate(
            candidate: StreamCandidateScorer.StreamCandidate,
        ): StreamCandidateScorer.StreamCandidate {
            entries.remove(candidate.url)
            val stored = candidate.copy(capturedAtMs = ++seqCounter)
            entries[candidate.url] = stored
            while (entries.size > cap) {
                entries.remove(entries.keys.first())
            }
            return stored
        }

        @Synchronized
        fun contains(url: String): Boolean = entries.containsKey(url)

        @Synchronized
        fun updateProbe(
            url: String,
            expectedSeq: Long,
            updater: (StreamCandidateScorer.StreamCandidate) -> StreamCandidateScorer.StreamCandidate,
        ): Boolean {
            val existing = entries[url] ?: return false
            if (existing.capturedAtMs != expectedSeq) return false
            entries[url] = updater(existing)
            return true
        }

        @Synchronized
        fun removeIfSequenceMatches(url: String, expectedSeq: Long): Boolean {
            val existing = entries[url] ?: return false
            if (existing.capturedAtMs != expectedSeq) return false
            entries.remove(url)
            return true
        }

        /**
         * Eligible candidates ready to offer to the user: non-rejected
         * entries that have completed probe verification. Sorted best-first.
         */
        @Synchronized
        fun ranked(): List<StreamCandidateScorer.StreamCandidate> {
            val declaredRenditions = entries.values
                .flatMap { it.subtitleRenditionUrls }
                .toSet()
            // Children of a still-pending declaring master are suppressed
            // too: surfacing a variant would bypass its parent's
            // unresolved rendition evidence.
            val pendingChildren = entries.values
                .filter {
                    it.subtitleRenditionUrls.isNotEmpty() &&
                        !it.renditionEvidenceResolved &&
                        !it.renditionEvidenceIncomplete
                }
                .flatMap { it.childPlaylistUrls }
                .toSet()
            val displayable = entries.values.filter {
                it.rejectedReason == null && it.probed &&
                    it.url !in declaredRenditions &&
                    it.url !in pendingChildren &&
                    // Declaring masters stay ineligible until their
                    // rendition evidence resolves or settles incomplete
                    // (incomplete stays playable; tap assembly omits
                    // ambiguous external sidecars for it).
                    (it.subtitleRenditionUrls.isEmpty() ||
                        it.renditionEvidenceResolved ||
                        it.renditionEvidenceIncomplete)
            }
            return StreamCandidateScorer.rankCandidates(displayable)
        }

        /** Top-ranked eligible candidate, or null when empty. */
        @Synchronized
        fun top(): StreamCandidateScorer.StreamCandidate? = ranked().firstOrNull()

        /** Top-ranked candidate as (url, referer), or null when empty. */
        @Synchronized
        fun latest(): Pair<String, String?>? =
            top()?.let { it.url to it.referer }

        @Synchronized
        fun clear() {
            entries.clear()
        }

        /** URLs currently stored (transition-fence snapshot source). */
        @Synchronized
        fun urlsSnapshot(): List<String> = entries.keys.toList()

        /** All stored candidates (rollback restore source). */
        @Synchronized
        fun snapshotAll(): List<StreamCandidateScorer.StreamCandidate> =
            entries.values.toList()

        @Synchronized
        fun size(): Int = entries.size

        /** True when [url] is a subtitle rendition declared by a stored master. */
        @Synchronized
        fun isDeclaredSubtitleRendition(url: String): Boolean =
            entries.values.any { url in it.subtitleRenditionUrls }
    }

    /**
     * Bounded, thread-safe store for dialogue subtitle URLs sniffed from
     * the active Web Page session (binder thread) for forwarding into the
     * native handoff entry. Admission delegates to
     * [ProxyWebViewHandler.tryAdmitSubtitle] so the cap
     * ([ProxyWebViewHandler.MAX_COLLECTED_SUBTITLES]) and duplicate rules
     * match the Dart sniff path exactly; candidate filtering (extension
     * rules + sprite rejection) is the caller's
     * [ProxyWebViewHandler.isSubtitleCandidate] check. Cleared under
     * `handoffLock` on every scope replace/invalidate/detach, alongside
     * [NativeHandoffCandidates.clear]. Lock order (documented on
     * `handoffLock`): handoffLock -> this monitor, never reversed; this
     * monitor is a leaf (no outbound calls while held).
     */
    internal class HandoffSubtitleCollector {
        private val urls = LinkedHashSet<String>()

        /** Caller holds no lock; admission is atomic under this monitor. */
        @Synchronized
        fun admit(url: String): Boolean =
            ProxyWebViewHandler.tryAdmitSubtitle(urls, url)

        @Synchronized
        fun snapshot(): List<String> = urls.toList()

        @Synchronized
        fun clear() {
            urls.clear()
        }

        @Synchronized
        fun size(): Int = urls.size
    }

    /**
     * In-page source-switch transition fence. Installed atomically with
     * the store-clearing boundary (one `handoffLock` section) before the
     * click dispatch, so requests entering during the switch cannot slip
     * between snapshot, bump and clear. While pending:
     * - media admission denies the prior source's candidate URLs
     *   outright (late old-stream manifests never re-enter);
     * - subtitle admission is quarantined, not admitted: a sidecar
     *   requested once by the new source before its master validates is
     *   held instead of lost, and a late old-source sidecar is held too.
     * Ownership confirms only when a post-boundary candidate passes its
     * probe ([confirmOwnership]): quarantined subtitles declared by the
     * confirming manifest are then admitted, undeclared ones dropped;
     * with a declaring master the fence stays keyed to that set until
     * reset. A failed/superseded click rolls back via
     * [rollbackQuarantine] (quarantined subs return to the collector,
     * which was restored by the caller). Cleared on every scope
     * replace/invalidate/detach. Guarded by `handoffLock` at call sites
     * and by its own monitor (leaf; lock order handoffLock -> fence).
     * Bounded by the prior stores' caps.
     */
    internal class HandoffTransitionFence {
        private var pending = false
        // True once a switch boundary ran in this scope (independent of
        // pending/confirmed state): tap-time assembly keys stricter.
        private var switchOccurred = false
        // Per-candidate declared rendition sets keyed by confirming
        // candidate URL: ownership is associated per chosen candidate,
        // never page-global — one master's declarations cannot impose
        // its set on a different eventual stream, and the entry builder
        // filters to the chosen candidate's own declarations.
        private var confirmedByCandidate: Map<String, Set<String>> = emptyMap()
        private var deniedMediaUrls: Set<String> = emptySet()
        private val quarantineSubtitles = LinkedHashSet<String>()

        @Synchronized
        fun installPending(deniedMediaUrls: Collection<String>) {
            this.deniedMediaUrls = deniedMediaUrls.toSet()
            confirmedByCandidate = emptyMap()
            quarantineSubtitles.clear()
            pending = true
            switchOccurred = true
        }

        /** Routing verdict for one post-boundary subtitle request. */
        enum class Route { QUARANTINE, ADMIT, DROP }

        /**
         * The single admission rule (intercept and rollback share it):
         * before any switch, admit; after a switch with no confirming
         * master's declarations yet, quarantine as evidence; after a
         * confirming master, admit only declared renditions and drop
         * the rest. A later master with no declarations changes
         * nothing — unassociated requests never reach the collector
         * by timing alone.
         */
        @Synchronized
        fun routeSubtitle(url: String): Route = when {
            !switchOccurred -> Route.ADMIT
            confirmedByCandidate.isEmpty() -> Route.QUARANTINE
            isDeclaredSubtitle(url) -> Route.ADMIT
            else -> Route.DROP
        }

        @Synchronized
        fun isPending(): Boolean = pending

        // Known prior-source media stays denied until reset (next switch
        // install or scope transition) — ownership confirmation does not
        // resurrect old playlists on the same page.
        @Synchronized
        fun isDeniedMedia(url: String): Boolean = url in deniedMediaUrls

        /** Hold [url] as evidence (caller routed QUARANTINE); capped. */
        @Synchronized
        fun quarantineSubtitle(url: String) {
            if (quarantineSubtitles.size < ProxyWebViewHandler.MAX_COLLECTED_SUBTITLES) {
                quarantineSubtitles.add(url)
            }
        }

        /** Post-ownership restriction active for any confirmed candidate. */
        @Synchronized
        fun isConfirmed(): Boolean = confirmedByCandidate.isNotEmpty()

        @Synchronized
        fun isDeclaredSubtitle(url: String): Boolean =
            confirmedByCandidate.values.any { url in it }

        /** Committed fence snapshot for atomic switch rollback. */
        data class State(
            val pending: Boolean,
            val switchOccurred: Boolean,
            val confirmedByCandidate: Map<String, Set<String>>,
            val deniedMediaUrls: Set<String>,
            val quarantineSubtitles: List<String>,
        )

        @Synchronized
        fun captureState(): State = State(
            pending = pending,
            switchOccurred = switchOccurred,
            confirmedByCandidate = confirmedByCandidate,
            deniedMediaUrls = deniedMediaUrls,
            quarantineSubtitles = quarantineSubtitles.toList(),
        )

        @Synchronized
        fun restoreState(state: State) {
            pending = state.pending
            switchOccurred = state.switchOccurred
            confirmedByCandidate = state.confirmedByCandidate
            deniedMediaUrls = state.deniedMediaUrls
            quarantineSubtitles.clear()
            quarantineSubtitles.addAll(state.quarantineSubtitles)
        }

        /**
         * Ownership confirmed by a probe-valid post-boundary candidate.
         * Sidecar association keys to the confirming manifest's declared
         * subtitle renditions ([declaredSubtitleUrls], already resolved
         * absolute by the HLS probe): quarantined sidecars the new
         * source's own manifest references admit — including a shared
         * sidecar the prior source also collected and a legitimate
         * sidecar on a separate captions CDN — while undeclared
         * sidecars (late old-stream tracks on any origin) drop.
         * When the confirming probe parsed a master with declared
         * renditions ([restrictToDeclared]), the fence stays in
         * confirmed mode keyed to that set until reset, so later
         * old-source requests cannot re-enter either; otherwise
         * ambiguous switch-time sidecars are simply omitted and
         * admission returns to normal.
         */
        @Synchronized
        fun confirmOwnership(
            candidateUrl: String,
            declaredSubtitleUrls: Set<String>,
            restrictToDeclared: Boolean,
        ): List<String> {
            // Admitted entries leave quarantine; the rest stay as bounded
            // evidence until their candidate is resolved at tap time or
            // the fence resets — a later master can still claim its own
            // declared subset, and a first master with no declarations
            // consumes nothing.
            val admitted = quarantineSubtitles.filter { it in declaredSubtitleUrls }
            quarantineSubtitles.removeAll(admitted.toSet())
            pending = false
            if (restrictToDeclared) {
                confirmedByCandidate =
                    confirmedByCandidate + (candidateUrl to declaredSubtitleUrls)
            }
            return admitted
        }

        /**
         * Explicit settle for non-master routes (progressive/DASH/variant
         * probe-valid): quarantine-all ends, undeclared sidecars are
         * omitted from the collector, but retained evidence stays
         * available for tap-time per-candidate assembly. A later master
         * confirmation can still claim its declared subset.
         */
        @Synchronized
        fun settleWithoutOwnership() {
            pending = false
        }

        /** Failed/superseded click: returns quarantined subtitles for restore. */
        @Synchronized
        fun rollbackQuarantine(): List<String> {
            val quarantined = quarantineSubtitles.toList()
            resetLocked()
            return quarantined
        }

        @Synchronized
        fun reset() {
            resetLocked()
        }

        private fun resetLocked() {
            pending = false
            switchOccurred = false
            confirmedByCandidate = emptyMap()
            deniedMediaUrls = emptySet()
            quarantineSubtitles.clear()
        }

        @Synchronized
        fun quarantineSnapshot(): List<String> = quarantineSubtitles.toList()
    }

    /**
     * P0b one-shot state machine: whether the embedded-text auto-select
     * override was already installed for the current source load. Fired
     * only on actual installation (a tracks update with no text group yet
     * retries on the next one); reset by `playNativeSource` when the
     * source entry changes — same-entry rebuilds (stall refresh) keep it
     * so an existing pick/override survives. Instance-owned, never
     * static. Pure JVM — unit-testable.
     */
    internal class TextAutoSelectGate {
        private var fired = false

        @Synchronized
        fun isFired(): Boolean = fired

        @Synchronized
        fun markFired() {
            fired = true
        }

        @Synchronized
        fun reset() {
            fired = false
        }
    }

    private lateinit var root: FrameLayout
    private lateinit var toolbar: Toolbar
    private var playerView: PlayerView? = null
    private var bufferingSpinner: android.widget.ProgressBar? = null
    private var playbackListener: Player.Listener? = null
    private var sourcesChip: android.widget.TextView? = null
    private var exoPlayer: ExoPlayer? = null
    private var webView: WebView? = null
    // Item 320 — the sources-scanner bridge object, retained so wrapper
    // loads can remove it (nhplayer must never reach it) and later loads
    // on the reused WebView can re-add it. Null until first WebView creation.
    private var webSourcesBridge: Any? = null
    // Item 320 — scanner generation, bumped at every web load dispatch so
    // queued results/scans from a previous load (or a destroyed WebView)
    // are fenced out by isCurrentScanCallback.
    @Volatile
    private var webScanGeneration = 0
    // Item 320 — shell base URL of the active nhplayer wrapper load, or
    // null for any other load. Doubles as the preserve-missing-Referer
    // signal for handoff of candidates sniffed from that wrapper.
    private var activeNhPlayerWrapperBaseUrl: String? = null
    // Item 327 Part 2 — last dispatched bridge-free load (nhplayer
    // wrapper or anihentai.com episode page), or null for any bridged
    // load. Feeds the exit boundary in shouldRecreateWebViewForLoad so
    // leaving a bridge-free page for a bridged one also recreates.
    private var activeBridgeFreePageUrl: String? = null
    private var webProgressBar: android.widget.ProgressBar? = null
    private var lastBlockedNavToastMs: Long = 0L
    private var customView: View? = null
    private var customViewCallback: WebChromeClient.CustomViewCallback? = null
    private var isNativeFullscreen = false
    // Item 154 — last native Media3 controller state, mirrored into the Sources
    // chip rule so a hidden header never leaves a sticky floating pill behind.
    private var nativeControllerVisible = true

    // Item #246 — Web Page "Play in Native" handoff: bounded candidate
    // store (cleared on main-frame navigation/teardown) + lazily created
    // pill view. Both die with this Activity instance — no static refs.
    private val nativeHandoffCandidates = NativeHandoffCandidates()
    // Dialogue subtitles sniffed in the active Web Page session, forwarded
    // into the native handoff entry by playNativeHandoff. Cleared with the
    // candidate store on every scope transition under handoffLock.
    private val handoffSubtitles = HandoffSubtitleCollector()
    // Pre-transition source URLs fenced out of admission after an
    // in-page source switch boundary (see HandoffTransitionFence).
    private val handoffTransitionFence = HandoffTransitionFence()
    // Monotonic in-page switch attempt id + serialization flag (under
    // handoffLock): at most one switch attempt is in flight; a new row
    // tap while one is pending is ignored until that attempt settles
    // (success, rollback, or bail-out). Every terminal callback path
    // settles, and scope transitions clear the flag.
    private var handoffSwitchAttempt = 0L
    private var handoffSwitchInFlight = false
    private val activeHandoffProbeCount = java.util.concurrent.atomic.AtomicInteger(0)
    private var nativeHandoffPill: TextView? = null
    private var handoffPickerDialog: android.app.AlertDialog? = null
    private var pendingHandoffUiRunnable: Runnable? = null
    private var handoffReturnWebUrl: String? = null
    private var handoffReturnReferer: String? = null
    private var handoffReturnWebHeaders: Map<String, String> = emptyMap()
    private var activeWebPageReferer: String? = null
    private var activeWebPageHeaders: Map<String, String> = emptyMap()
    @Volatile
    private var activeWebUserAgent: String? = null
    private var handoffPillFlashVisible = false
    private var handoffPillFlashedForScope: NativeHandoffScope? = null
    private val handoffProbeClientDelegate = lazy {
        VideoHttpClient.clientForUrl(
            url = "https://probe.invalid",
            connectTimeoutSeconds = 4,
            readTimeoutSeconds = 4,
        ).newBuilder()
            .callTimeout(4, java.util.concurrent.TimeUnit.SECONDS)
            .followRedirects(false)
            .dispatcher(
                okhttp3.Dispatcher().apply {
                    maxRequests = 2
                    maxRequestsPerHost = 2
                },
            )
            .build()
    }
    private val handoffProbeClient: okhttp3.OkHttpClient by handoffProbeClientDelegate

    // Item #246 — scope of the currently installed Web Page client
    // (null outside Web Page mode). Volatile: written on the UI thread,
    // read on the intercept binder thread; identity compared under the
    // scope lock in noteNativeHandoffCandidate.
    @Volatile
    private var activeHandoffScope: NativeHandoffScope? = null

    // Item #246 round 2 — ONE lock making every scope transition
    // (replace/invalidate/detach: bump + store clear + active swap) and
    // every publish (identity+generation recheck + store add) atomic
    // against each other. Without it, an old client's callback could
    // slip between a bare clear and the scope replacement and leave a
    // stale candidate in the NEW page's store. Lock order: handoffLock
    // -> scope/store monitors, never reversed.
    private val handoffLock = Any()

    private val barPadding = intArrayOf(0, 0, 0, 0)

    // Item 208 — decoded theme colors (defaults merged in decodeThemeColors).
    private var playerTheme: Map<String, Int> = emptyMap()

    // Extra fade room below the toolbar title row (gradient breathing room).
    private var toolbarBottomPaddingPx = 0

    private fun tc(key: String): Int = playerTheme.getValue(key)

    private fun withAlpha(color: Int, alpha: Int): Int =
        Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color))

    private fun isLightColor(color: Int): Boolean {
        val luminance = 0.2126 * Color.red(color) +
            0.7152 * Color.green(color) +
            0.0722 * Color.blue(color)
        return luminance > 128
    }

    // Item 208 (Option A — True Light Chrome): header uses the active theme
    // surface/onSurface directly in every theme. Light themes render a true
    // light scrim with dark text; dark themes stay dark unchanged. The video
    // canvas/letterbox stays Color.BLACK regardless.
    private fun headerBaseColor(): Int = headerColors(tc("surface"), tc("onSurface")).first

    private fun headerTextColor(): Int = headerColors(tc("surface"), tc("onSurface")).second

    /** True when the active theme surface is light (light chrome variant). */
    private fun isLightSurfaceTheme(): Boolean = isLightColor(tc("surface"))

    /**
     * System-bar icon appearance follows the chrome: dark icons on a light
     * surface while the header is visible; light icons (false) over the
     * black video canvas when the chrome is hidden/fullscreen.
     */
    private fun updateSystemBarAppearance(chromeVisible: Boolean) {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        // Status: dark icons only over the visible light header. Navigation:
        // the nav bar sits over the pure-black root (the inset listener pads
        // the player surface ABOVE the bottom inset; the light bottom scrim
        // never fills the nav-bar inset), so nav icons stay light-on-dark
        // (false) in every theme and chrome state.
        val (statusLight, navLight) = systemBarIconAppearance(
            chromeVisible = chromeVisible,
            surfaceLight = isLightSurfaceTheme(),
            navBarBackgroundLight = false,
        )
        controller.isAppearanceLightStatusBars = statusLight
        controller.isAppearanceLightNavigationBars = navLight
    }

    /** Spinner tint legible over the black canvas (see companion). */
    private fun spinnerTint(): Int = spinnerTintOverBlack(tc("primary"))

    /**
     * Item #243 Part 2 — apply the persistent Web Page top inset to the
     * WebView (toolbar top padding + content row + bottom fade room) as
     * layout margins, not padding: margins shrink the WebView's own
     * bounds, so the Chromium document and its touch targets start below
     * the toolbar regardless of how WebView draws inside its padding.
     * The status component is the toolbar's actual current top padding
     * (set by the insets listener), never the cached bar inset — after
     * custom-view fullscreen the cache holds fullscreen values while the
     * toolbar still carries pre-fullscreen padding, and mixing the two
     * would mis-size the inset until the next insets dispatch.
     * Called from the single root insets listener, on WebView
     * creation/reuse, and on custom-view exit — never registered as a new
     * listener, so repeated insets dispatches cannot stack callbacks.
     * Idempotent: margins are written only when they actually change.
     * Native mode and custom-view fullscreen are left untouched.
     */
    private fun applyWebPageTopInset() {
        val wv = webView ?: return
        if (!::toolbar.isInitialized) return
        if (!shouldApplyWebPageTopInset(
                webPageActive = activeWebPageUrl != null,
                customViewActive = customView != null,
            )
        ) {
            return
        }
        val lp = wv.layoutParams as? FrameLayout.LayoutParams ?: return
        val top = webPageTopInsetPx(
            toolbarTopPaddingPx = toolbar.paddingTop,
            toolbarContentHeightPx = toolbarContentHeightPx(),
            toolbarBottomPaddingPx = toolbarBottomPaddingPx,
        )
        val bottom = barPadding[3]
        if (wv.paddingLeft != 0 || wv.paddingTop != 0 ||
            wv.paddingRight != 0 || wv.paddingBottom != 0
        ) {
            wv.setPadding(0, 0, 0, 0)
        }
        if (lp.topMargin != top || lp.bottomMargin != bottom) {
            lp.topMargin = top
            lp.bottomMargin = bottom
            wv.layoutParams = lp
        }
    }

    /**
     * Toolbar content-row height excluding its current top/bottom padding
     * (the insets listener owns the top padding, [toolbarBottomPaddingPx]
     * the bottom). Measured fresh on every call so a just-applied inset
     * change and a GONE toolbar (cold-start landscape) both resolve —
     * a laid-out height would be stale the moment padding changes.
     */
    private fun toolbarContentHeightPx(): Int {
        val tb = toolbar
        val widthPx = root.width.takeIf { it > 0 }
            ?: resources.displayMetrics.widthPixels
        tb.measure(
            MeasureSpec.makeMeasureSpec(widthPx, MeasureSpec.AT_MOST),
            MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
        )
        return (tb.measuredHeight - tb.paddingTop - tb.paddingBottom)
            .coerceAtLeast(0)
    }

    /** Merge launch-intent theme extras over the current dark-warm defaults. */
    private fun decodeThemeColors() {
        val defaults = mapOf(
            "primary" to Color.parseColor("#F1958E"),
            "onPrimary" to Color.WHITE,
            "surface" to Color.parseColor("#221E1C"),
            "onSurface" to Color.parseColor("#D4CCC4"),
            "onSurfaceVariant" to Color.parseColor("#9E948C"),
            "primaryContainer" to Color.parseColor("#4A2A28"),
            "surfaceContainerHighest" to Color.parseColor("#2A2522"),
            "outline" to Color.parseColor("#4A3D36"),
            "scrim" to Color.BLACK,
            "inverseSurface" to Color.parseColor("#EFE6DC"),
            "onInverseSurface" to Color.parseColor("#1A1A1F"),
        )
        val extras = mapOf(
            "primary" to EXTRA_THEME_PRIMARY,
            "onPrimary" to EXTRA_THEME_ON_PRIMARY,
            "surface" to EXTRA_THEME_SURFACE,
            "onSurface" to EXTRA_THEME_ON_SURFACE,
            "onSurfaceVariant" to EXTRA_THEME_ON_SURFACE_VARIANT,
            "primaryContainer" to EXTRA_THEME_PRIMARY_CONTAINER,
            "surfaceContainerHighest" to EXTRA_THEME_SURFACE_CONTAINER_HIGHEST,
            "outline" to EXTRA_THEME_OUTLINE,
            "scrim" to EXTRA_THEME_SCRIM,
            "inverseSurface" to EXTRA_THEME_INVERSE_SURFACE,
            "onInverseSurface" to EXTRA_THEME_ON_INVERSE_SURFACE,
        )
        playerTheme = defaults + extras.mapNotNull { (key, extra) ->
            if (intent.hasExtra(extra)) {
                // Force opaque: gradient alphas are derived natively.
                key to ((intent.getIntExtra(extra, 0) and 0x00FFFFFF) or 0xFF000000.toInt())
            } else {
                null
            }
        }
        toolbarBottomPaddingPx = (20 * resources.displayMetrics.density).toInt()
    }

    private val toolbarHandler = Handler(Looper.getMainLooper())
    // Header fade/slide animator (native controller path only). Held so a
    // new transition or teardown can cancel it instead of letting a stale
    // end-action hide a re-shown header (anti-leak / anti-stale-write).
    private var toolbarAnimator: ViewPropertyAnimator? = null
    private var toolbarAnimationGeneration = 0
    private val hideWebToolbarRunnable = Runnable {
        if (shouldAutoHideWebToolbar(
                webPageActive = activeWebPageUrl != null,
                customViewActive = customView != null,
                nativeFullscreen = isNativeFullscreen,
            )
        ) {
            setToolbarVisible(visible = false, animate = false)
            sourcesChip?.visibility = View.GONE
            updateNativeHandoffPillVisibility()
        }
    }

    private fun cancelWebToolbarAutoHide() {
        toolbarHandler.removeCallbacks(hideWebToolbarRunnable)
    }

    private val hideHandoffPillFlashRunnable = Runnable {
        handoffPillFlashVisible = false
        updateNativeHandoffPillVisibility()
    }

    private fun cancelHandoffPillFlash() {
        toolbarHandler.removeCallbacks(hideHandoffPillFlashRunnable)
        handoffPillFlashVisible = false
    }

    private fun flashNativeHandoffPillBriefly() {
        if (!::toolbar.isInitialized || toolbar.visibility == View.VISIBLE) return
        val scope = synchronized(handoffLock) { activeHandoffScope } ?: return
        if (handoffPillFlashedForScope === scope) return
        handoffPillFlashedForScope = scope
        handoffPillFlashVisible = true
        toolbarHandler.removeCallbacks(hideHandoffPillFlashRunnable)
        toolbarHandler.postDelayed(hideHandoffPillFlashRunnable, HANDOFF_PILL_FLASH_MS)
        updateNativeHandoffPillVisibility()
    }

    // Delayed WebView source-scanner passes (P2 #11): posted per page, so
    // they must be tracked to be cancellable — an anonymous Runnable could
    // outlive the page, the custom-view exit, or the activity and inject
    // into a dead WebView.
    private val pendingSourceScans = mutableSetOf<Runnable>()

    private fun postSourceScan(delayMs: Long, sourceView: WebView?) {
        val scanGeneration = webScanGeneration
        lateinit var task: Runnable
        task = Runnable {
            pendingSourceScans.remove(task)
            if (activeWebPageUrl == null) return@Runnable
            if (!isCurrentScanCallback(scanGeneration, webScanGeneration, webView === sourceView)) {
                return@Runnable
            }
            // Item 327 Part 2 — a delayed pass must not inject into an
            // anihentai.com episode page either (checked against the
            // page current at fire time, not the dispatch URL).
            if (!shouldInjectDomShims(activeWebPageUrl)) return@Runnable
            injectWebSourcesScanner(sourceView)
        }
        pendingSourceScans.add(task)
        toolbarHandler.postDelayed(task, delayMs)
    }

    private fun cancelPendingSourceScans() {
        for (task in pendingSourceScans.toList()) {
            toolbarHandler.removeCallbacks(task)
        }
        pendingSourceScans.clear()
    }

    // Open Sources/Quality picker (P2 #11): held so teardown can dismiss it
    // — a Dialog outliving its activity leaks the window token.
    private var pickerDialog: Dialog? = null

    private fun dismissPicker() {
        try {
            pickerDialog?.dismiss()
        } catch (_: Exception) {
        }
        pickerDialog = null
    }

    private fun ensureSourcesChip(): TextView {
        sourcesChip?.let { return it }
        val chip = TextView(this).apply {
            text = intent.getStringExtra(EXTRA_SOURCES_LABEL) ?: "Sources"
            visibility = View.GONE
            setTextColor(tc("onSurface"))
            background = GradientDrawable().apply {
                setColor(withAlpha(tc("surface"), 195))
                cornerRadius = 20f * resources.displayMetrics.density
                setStroke(
                    (1 * resources.displayMetrics.density).toInt(),
                    withAlpha(tc("onSurface"), 90),
                )
            }
            val hPad = (14 * resources.displayMetrics.density).toInt()
            val vPad = (7 * resources.displayMetrics.density).toInt()
            setPadding(hPad, vPad, hPad, vPad)
            textSize = 13f
            setOnClickListener { showSourcesDialog() }
        }
        val lp = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.END,
        ).apply {
            topMargin = (72 * resources.displayMetrics.density).toInt() + barPadding[1]
            marginEnd = (14 * resources.displayMetrics.density).toInt()
        }
        root.addView(chip, lp)
        sourcesChip = chip
        return chip
    }

    private fun hasSelectableSources(): Boolean =
        sources.size > 1 || webSources.isNotEmpty() || !fallbackPageUrl.isNullOrBlank()

    /**
     * Item #246 — create the "Play in Native" pill on first candidate.
     * Warm theme surface + onSurface text/stroke (contrast-safe in light
     * and dark themes), solid fill (no BackdropFilter/blur), minHeight
     * 48dp so the touch target meets the >=48dp rule. Lives in [root]
     * above the bottom system-bar inset; visibility is governed solely
     * by [updateNativeHandoffPillVisibility].
     */
    private fun ensureNativeHandoffPill(): TextView {
        nativeHandoffPill?.let { return it }
        val density = resources.displayMetrics.density
        val pill = TextView(this).apply {
            text = "Play Native"
            visibility = View.GONE
            minimumHeight = (48 * density).toInt()
            gravity = Gravity.CENTER
            setTextColor(tc("onSurface"))
            textSize = 14f
            setPadding(
                (18 * density).toInt(), 0,
                (18 * density).toInt(), 0,
            )
            background = GradientDrawable().apply {
                setColor(tc("surface"))
                cornerRadius = 24f * density
                setStroke(
                    (1 * density).toInt(),
                    withAlpha(tc("onSurface"), 120),
                )
            }
            isClickable = true
            isFocusable = true
            setOnClickListener { onNativeHandoffPillClicked() }
        }
        val lp = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL,
        ).apply {
            bottomMargin = barPadding[3] + (64 * density).toInt()
        }
        root.addView(pill, lp)
        nativeHandoffPill = pill
        return pill
    }

    /** Item #246 / #283 — single writer for the pill's label/visibility/margin. */
    private fun updateNativeHandoffPillVisibility() {
        val pill = nativeHandoffPill ?: return
        if (!::toolbar.isInitialized) return
        val ranked = nativeHandoffCandidates.ranked()
        val show = shouldShowNativeHandoffPill(
            hasCandidate = ranked.isNotEmpty(),
            webPageActive = activeWebPageUrl != null,
            customViewActive = customView != null,
            toolbarVisible = toolbar.visibility == View.VISIBLE,
            flashVisible = handoffPillFlashVisible,
        )
        if (!show) {
            pill.visibility = View.GONE
            return
        }
        pill.text = StreamCandidateScorer.formatPillLabel(ranked)
        (pill.layoutParams as? FrameLayout.LayoutParams)?.let { lp ->
            val margin = barPadding[3] +
                (64 * resources.displayMetrics.density).toInt()
            if (lp.bottomMargin != margin) {
                lp.bottomMargin = margin
                pill.layoutParams = lp
            }
        }
        pill.visibility = View.VISIBLE
        pill.bringToFront()
    }

    private fun dismissHandoffPicker() {
        handoffPickerDialog?.let { dialog ->
            handoffPickerDialog = null
            runCatching { dialog.dismiss() }
        }
    }

    private fun onNativeHandoffPillClicked() {
        val ranked = nativeHandoffCandidates.ranked()
        if (ranked.isEmpty()) return
        if (ranked.size == 1) {
            playNativeHandoff(ranked.first())
            return
        }
        dismissHandoffPicker()
        val scopeSnapshot = synchronized(handoffLock) { activeHandoffScope } ?: return
        val genSnapshot = scopeSnapshot.generation()
        val labels = ranked.map { candidate ->
            val formatLabel = when {
                candidate.kind == "hls" -> "HLS"
                candidate.kind == "dash" -> "DASH"
                candidate.url.substringBefore('?').lowercase().endsWith(".webm") -> "WebM"
                else -> "MP4"
            }
            val heightLabel = candidate.maxHeight?.takeIf { it > 0 }?.let { "${it}p" }
            val sizeOrDur = candidate.durationSec?.let { dur ->
                val secs = dur.toInt()
                if (secs >= 60) "${secs / 60}m" else "${secs}s"
            } ?: candidate.contentLengthBytes?.takeIf { it > 0L }?.let { bytes ->
                "${bytes / (1024L * 1024L)} MB"
            }
            val host = runCatching { java.net.URI(candidate.url).host }.getOrNull()
            listOfNotNull(formatLabel, heightLabel, sizeOrDur, host).joinToString(" · ")
        }.toTypedArray()
        val dialog = android.app.AlertDialog.Builder(this)
            .setTitle("Play Native")
            .setItems(labels) { _, which ->
                val stillValid = synchronized(handoffLock) {
                    shouldPublishHandoff(activeHandoffScope, scopeSnapshot, genSnapshot)
                }
                if (!stillValid) return@setItems
                val chosen = ranked.getOrNull(which) ?: return@setItems
                val liveMatch = nativeHandoffCandidates.ranked().firstOrNull { it.url == chosen.url }
                    ?: return@setItems
                playNativeHandoff(liveMatch)
            }
            .setOnDismissListener { handoffPickerDialog = null }
            .create()
        handoffPickerDialog = dialog
        dialog.show()
    }

    /**
     * Note a sniffed Web Page dialogue subtitle URL for the next native
     * handoff. Runs on WebView's binder thread; mirrors
     * [noteNativeHandoffCandidate]'s identity+generation publish fence
     * so a stale client's late intercept can never land in a superseding
     * page's session. Candidate filtering already happened in
     * `shouldInterceptRequest` via
     * [ProxyWebViewHandler.isSubtitleCandidate]; admission (cap/dedup)
     * is [HandoffSubtitleCollector]'s.
     */
    private fun noteHandoffSubtitleCandidate(
        scope: NativeHandoffScope,
        url: String,
        method: String?,
        isForMainFrame: Boolean,
        capturedGeneration: Long,
    ) {
        // [capturedGeneration] was sampled at actual intercept entry
        // (top of shouldInterceptRequest, before ad/navigation filters):
        // a callback that entered before a navigation can never adopt
        // the post-navigation generation by filtering slowly — the
        // publish recheck below fences it. -1 marks "scope not active
        // at entry" and never matches a live generation.
        // Subresource GETs only: main-frame documents, non-GET requests,
        // and non-HTTP(S) loads are never dialogue sidecars.
        if (isForMainFrame || !method.equals("GET", ignoreCase = true)) return
        if (!isHttpUrl(url)) return
        if (!ProxyWebViewHandler.isSubtitleCandidate(url)) return
        synchronized(handoffLock) {
            if (!shouldPublishHandoff(activeHandoffScope, scope, capturedGeneration)) return
            // One routing rule for every post-boundary sidecar: quarantine
            // as evidence until a master declares it, admit only declared
            // renditions after confirmation, drop the rest. Arrival
            // timing after a probe settles is never attribution.
            // Segments referenced by a declared native rendition are
            // fragments of the embedded Media3 track, never standalone
            // sidecars: drop at admission by exact membership (assembly
            // filters again as backstop for segments sniffed before the
            // rendition contents were fetched).
            val declaredSegments = nativeHandoffCandidates.snapshotAll()
                .flatMap { it.subtitleSegmentUrls }
                .toSet()
            if (url in declaredSegments) return
            when (handoffTransitionFence.routeSubtitle(url)) {
                HandoffTransitionFence.Route.QUARANTINE ->
                    handoffTransitionFence.quarantineSubtitle(url)
                HandoffTransitionFence.Route.DROP -> Unit
                HandoffTransitionFence.Route.ADMIT ->
                    handoffSubtitles.admit(url)
            }
        }
    }

    /**
     * Item #246 / #283 — note a sniffed Web Page stream candidate.
     * Runs on WebView's binder thread: hard blocks (AdBlocker + path
     * patterns) execute before storing, and an async bounded probe
     * validates non-HTML media type, size/duration, and HLS master info.
     */
    private fun noteNativeHandoffCandidate(
        scope: NativeHandoffScope,
        url: String,
        referer: String?,
        userAgent: String?,
        allowedHosts: Set<String>,
        capturedGeneration: Long,
    ) {
        // Generation sampled at intercept entry by the caller (see
        // noteHandoffSubtitleCandidate); -1 = scope inactive at entry.
        val generation = capturedGeneration
        if (generation < 0) return
        if (!isNativeHandoffCandidate(
                url = url,
                allowedHosts = allowedHosts,
                extraAdHosts = extraAdHosts,
                excludeMediaPatterns = excludeMediaPatterns,
                requireAllowedHost = false,
            )
        ) {
            return
        }
        val kind = nativeHandoffStreamKind(url) ?: return
        val host = runCatching { java.net.URI(url.trim()).host }.getOrNull()
        val inAllowed = isHostAllowed(host, allowedHosts)
        val pageUrl = activeWebPageUrl
        val candidate = StreamCandidateScorer.StreamCandidate(
            url = url,
            referer = referer,
            kind = kind,
            capturedAtMs = 0L,
            userAgent = userAgent?.takeIf { it.isNotBlank() } ?: activeWebUserAgent,
            probed = false,
            inAllowedHosts = inAllowed,
            sameOriginAsPage = isSameOrigin(url, pageUrl),
            subtitles = synchronized(handoffLock) { handoffSubtitles.snapshot() },
        )
        val storedCandidate = synchronized(handoffLock) {
            if (!shouldPublishHandoff(activeHandoffScope, scope, generation)) return
            if (handoffTransitionFence.isDeniedMedia(url)) return@synchronized null
            // Subtitle rendition playlists are Media3 text tracks, never
            // video candidates — a declared rendition must not surface
            // as a playable stream or confirm ownership itself.
            if (nativeHandoffCandidates.isDeclaredSubtitleRendition(url)) {
                return@synchronized null
            }
            nativeHandoffCandidates.addCandidate(candidate)
        }
        if (inAllowed) {
            scheduleHandoffPillRefresh(scope, generation)
        }
        if (storedCandidate != null) {
            probeNativeHandoffCandidate(scope, generation, storedCandidate)
        }
    }

    /**
     * Fetch each declared subtitle rendition playlist (bounded body,
     * synchronous on the probe callback thread) and persist its
     * referenced segment URIs on the candidate: exact membership is the
     * evidence separating native-rendition fragments from independent
     * sidecars. Failures leave the candidate untouched (assembly keeps
     * the playlist-URL exclusion as backstop).
     */
    private fun fetchAndPersistRenditionSegments(
        scope: NativeHandoffScope,
        generation: Long,
        candidate: StreamCandidateScorer.StreamCandidate,
        renditionUrls: Set<String>,
        masterFinalUrl: String,
    ) {
        val segments = LinkedHashSet<String>()
        // Overall budget across ALL rendition work: at most 8 fetches,
        // 512 segments (enforced as entries are added), and a shared
        // 8-second deadline checked before every fetch/hop. Anything
        // short of complete coverage settles as INCOMPLETE evidence:
        // the candidate stays playable, but tap assembly omits every
        // external sidecar for it (unseen fragments stay native).
        val deadlineNanos = System.nanoTime() + 8_000_000_000L
        var complete = renditionUrls.size <= 8
        for (renditionUrl in renditionUrls.take(8)) {
            if (segments.size >= 512) {
                complete = false
                break
            }
            if (System.nanoTime() > deadlineNanos) {
                complete = false
                break
            }
            val stillCurrent = synchronized(handoffLock) {
                shouldPublishHandoff(activeHandoffScope, scope, generation)
            }
            if (!stillCurrent) return
            val fetched = fetchRenditionSegmentUrls(
                scope = scope,
                generation = generation,
                candidate = candidate,
                initialUrl = renditionUrl,
                masterFinalUrl = masterFinalUrl,
                deadlineNanos = deadlineNanos,
            )
            if (fetched == null) {
                complete = false
                continue
            }
            val room = 512 - segments.size
            if (fetched.size > room) complete = false
            segments.addAll(fetched.take(room))
        }
        synchronized(handoffLock) {
            if (!shouldPublishHandoff(activeHandoffScope, scope, generation)) return
            nativeHandoffCandidates.updateProbe(candidate.url, candidate.capturedAtMs) {
                it.copy(
                    subtitleSegmentUrls = it.subtitleSegmentUrls + segments,
                    renditionEvidenceResolved = complete,
                    renditionEvidenceIncomplete = !complete,
                )
            }
        }
    }

    /**
     * One rendition playlist fetch with the same transport policy as
     * the master probe: per-hop gates (HTTP, ad-block, blocked media
     * path), headers scoped to the destination (Cookie only when the
     * existing credential policy allows this origin vs the master),
     * bounded manual redirects re-validated per hop, and the call
     * registered with the scope so invalidation cancels it.
     */
    private fun fetchRenditionSegmentUrls(
        scope: NativeHandoffScope,
        generation: Long,
        candidate: StreamCandidateScorer.StreamCandidate,
        initialUrl: String,
        masterFinalUrl: String,
        deadlineNanos: Long,
    ): Set<String>? {
        var currentUrl = initialUrl
        var referer = masterFinalUrl
        var redirectsRemaining = 3
        while (true) {
            if (System.nanoTime() > deadlineNanos) return null
            if (!isHttpUrl(currentUrl)) return null
            if (AdBlocker.isStreamAd(
                    currentUrl,
                    webAllowedHosts,
                    extraAdHosts,
                    excludeMediaPatterns,
                ) ||
                StreamCandidateScorer.isBlockedMediaPath(
                    currentUrl,
                    excludeMediaPatterns,
                )
            ) {
                return null
            }
            val cookie = if (shouldKeepHandoffCredential(masterFinalUrl, currentUrl)) {
                runCatching {
                    android.webkit.CookieManager.getInstance().getCookie(currentUrl)
                }.getOrNull()
            } else {
                null
            }
            // Referer hygiene: full URL only same-origin; cross-origin
            // redacts to origin (signed query tokens stay home), and an
            // https->http downgrade strips it entirely.
            val schemeOf = { u: String ->
                runCatching { java.net.URI(u).scheme?.lowercase() }.getOrNull()
            }
            val hopReferer = when {
                schemeOf(referer) == "https" && schemeOf(currentUrl) == "http" -> null
                isSameOrigin(referer, currentUrl) -> referer
                else -> deriveOrigin(referer)
            }
            val hopHeaders = buildHandoffHeaders(
                streamUrl = currentUrl,
                referer = hopReferer,
                userAgent = candidate.userAgent?.takeIf { it.isNotBlank() }
                    ?: activeWebUserAgent,
                cookie = cookie,
            )
            val request = okhttp3.Request.Builder().url(currentUrl).apply {
                hopHeaders.forEach { (key, value) -> header(key, value) }
            }.build()
            val call = handoffProbeClient.newCall(request)
            val registered = synchronized(handoffLock) {
                shouldPublishHandoff(activeHandoffScope, scope, generation) &&
                    scope.tryRegisterProbeCall(generation, call)
            }
            if (!registered) return null
            // Shared deadline applies to THIS call too, not just loop
            // entry: remaining budget becomes the call timeout, and the
            // result is re-verified against the deadline before being
            // accepted as complete evidence.
            val remainingNanos = deadlineNanos - System.nanoTime()
            if (remainingNanos <= 0) {
                scope.unregisterProbeCall(call)
                return null
            }
            call.timeout().timeout(remainingNanos, java.util.concurrent.TimeUnit.NANOSECONDS)
            try {
                call.execute().use { res ->
                    if (res.code in 300..399 && redirectsRemaining > 0) {
                        val location = res.header("Location")?.trim()
                        val resolved = location?.let {
                            runCatching {
                                java.net.URI(currentUrl).resolve(it).toString()
                            }.getOrNull()
                        }
                        if (resolved == null || !isHttpUrl(resolved)) return null
                        referer = currentUrl
                        currentUrl = resolved
                        redirectsRemaining--
                        return@use null
                    }
                    // Partial (206) or error responses are never complete
                    // evidence; neither is a body cut at the read cap
                    // (sentinel byte) or a non-playlist payload.
                    if (!res.isSuccessful || res.code == 206) return null
                    if (System.nanoTime() > deadlineNanos) return null
                    val bytes = readBoundedBytes(
                        res.body,
                        HANDOFF_PROBE_MAX_BYTES + 1,
                    )
                    if (System.nanoTime() > deadlineNanos) return null
                    return StreamCandidateScorer.parseCompleteRenditionSegments(
                        baseUrl = currentUrl,
                        bytes = bytes,
                        capBytes = HANDOFF_PROBE_MAX_BYTES,
                    )
                }
            } catch (e: Exception) {
                return null
            } finally {
                scope.unregisterProbeCall(call)
            }
        }
    }

    private fun probeNativeHandoffCandidate(
        scope: NativeHandoffScope,
        generation: Long,
        candidate: StreamCandidateScorer.StreamCandidate,
        requestUrl: String = candidate.url,
        redirectsRemaining: Int = 3,
    ) {
        val effectiveRef = resolveHandoffReferer(
            candidateReferer = candidate.referer,
            pageUrl = activeWebPageUrl,
            fallbackReferer = fallbackReferer,
            preserveMissingReferer = activeNhPlayerWrapperBaseUrl != null,
        )
        val allowCookie = redirectsRemaining == 3 ||
            shouldKeepHandoffCredential(candidate.url, requestUrl)
        val cookie = if (allowCookie) {
            runCatching { CookieManager.getInstance().getCookie(requestUrl) }.getOrNull()
        } else {
            null
        }
        val headers = buildHandoffHeaders(
            streamUrl = requestUrl,
            referer = effectiveRef,
            userAgent = candidate.userAgent ?: activeWebUserAgent,
            cookie = cookie,
        )
        val requestBuilder = okhttp3.Request.Builder().url(requestUrl)
        for ((k, v) in headers) {
            requestBuilder.header(k, v)
        }
        if (candidate.kind == "progressive") {
            requestBuilder.header("Range", "bytes=0-${HANDOFF_PROBE_MAX_BYTES - 1}")
        }
        val call = handoffProbeClient.newCall(requestBuilder.build())
        val registered = synchronized(handoffLock) {
            shouldPublishHandoff(activeHandoffScope, scope, generation) &&
                scope.tryRegisterProbeCall(generation, call)
        }
        if (!registered) {
            // If saturation blocked admission on a still-valid scope, drop
            // the unprobed entry so a subsequent request can retry it.
            synchronized(handoffLock) {
                if (shouldPublishHandoff(activeHandoffScope, scope, generation)) {
                    nativeHandoffCandidates.removeIfSequenceMatches(
                        candidate.url,
                        candidate.capturedAtMs,
                    )
                }
            }
            return
        }
        call.enqueue(object : okhttp3.Callback {
            override fun onFailure(call: okhttp3.Call, e: IOException) {
                try {
                    if (call.isCanceled()) return
                    synchronized(handoffLock) {
                        if (!shouldPublishHandoff(activeHandoffScope, scope, generation)) return
                        nativeHandoffCandidates.updateProbe(
                            candidate.url,
                            candidate.capturedAtMs,
                        ) {
                            it.copy(probed = true, rejectedReason = "probe-failed")
                        }
                    }
                } finally {
                    scope.unregisterProbeCall(call)
                }
            }

            override fun onResponse(call: okhttp3.Call, response: okhttp3.Response) {
                var nextHopUrl: String? = null
                try {
                    response.use { res ->
                        if (res.code in 300..399) {
                            val location = res.header("Location")?.trim()
                            val resolved = if (redirectsRemaining > 0 && !location.isNullOrEmpty()) {
                                runCatching { java.net.URI(requestUrl).resolve(location).toString() }
                                    .getOrNull()
                                    ?.takeIf {
                                        isHttpUrl(it) &&
                                            !AdBlocker.isStreamAd(
                                                it,
                                                webAllowedHosts,
                                                extraAdHosts,
                                                excludeMediaPatterns,
                                            ) &&
                                            !StreamCandidateScorer.isBlockedMediaPath(
                                                it,
                                                excludeMediaPatterns,
                                            )
                                    }
                            } else {
                                null
                            }
                            if (resolved != null) {
                                nextHopUrl = resolved
                                return@use
                            }
                            synchronized(handoffLock) {
                                if (!shouldPublishHandoff(activeHandoffScope, scope, generation)) return
                                nativeHandoffCandidates.updateProbe(
                                    candidate.url,
                                    candidate.capturedAtMs,
                                ) {
                                    it.copy(probed = true, rejectedReason = "probe-redirect")
                                }
                            }
                            scheduleHandoffPillRefresh(scope, generation)
                            return
                        }
                        if (!res.isSuccessful && res.code != 206) {
                            synchronized(handoffLock) {
                                if (!shouldPublishHandoff(activeHandoffScope, scope, generation)) return
                                nativeHandoffCandidates.updateProbe(
                                    candidate.url,
                                    candidate.capturedAtMs,
                                ) {
                                    it.copy(probed = true, rejectedReason = "http-${res.code}")
                                }
                            }
                            scheduleHandoffPillRefresh(scope, generation)
                            return
                        }
                        val contentType = res.header("Content-Type")
                        val totalBytes = StreamCandidateScorer.parseTotalContentLength(
                            contentLengthHeader = res.header("Content-Length"),
                            contentRangeHeader = res.header("Content-Range"),
                        )
                        val rawBytes = if (candidate.kind == "hls" || candidate.kind == "dash") {
                            readBoundedBytes(res.body, HANDOFF_PROBE_MAX_BYTES)
                        } else {
                            readBoundedBytes(res.body, 512L)
                        }
                        val bodySnippet = if (candidate.kind == "hls" || candidate.kind == "dash") {
                            rawBytes?.toString(Charsets.UTF_8)
                        } else {
                            null
                        }
                        val hlsInfo = if (candidate.kind == "hls" && bodySnippet != null) {
                            // Resolve relative child playlists against the final URL after redirects.
                            StreamCandidateScorer.parseHlsProbe(requestUrl, bodySnippet)
                        } else {
                            null
                        }
                        val rejectReason = StreamCandidateScorer.probeRejectionReason(
                            kind = candidate.kind,
                            contentType = contentType,
                            contentLengthBytes = totalBytes,
                            bodySnippet = bodySnippet,
                            hlsInfo = hlsInfo,
                            progressivePrefixBytes = if (candidate.kind == "progressive") rawBytes else null,
                            requireProgressiveSignature = candidate.kind == "progressive",
                        )
                        // Probe commit, generation validation and ownership
                        // sidecar publication commit atomically under ONE
                        // handoffLock acquisition: a prior-generation probe
                        // can neither release a newer fence nor refill a
                        // cleared store, and ownership confirms only when
                        // this update actually applied to a probe-valid
                        // candidate.
                        var probeApplied = false
                        synchronized(handoffLock) {
                            if (!shouldPublishHandoff(activeHandoffScope, scope, generation)) return
                            probeApplied = nativeHandoffCandidates.updateProbe(
                                candidate.url,
                                candidate.capturedAtMs,
                            ) {
                                it.copy(
                                    probed = true,
                                    rejectedReason = rejectReason,
                                    contentType = contentType,
                                    contentLengthBytes = totalBytes ?: it.contentLengthBytes,
                                    isHlsMaster = hlsInfo?.isMaster ?: false,
                                    durationSec = hlsInfo?.totalDurationSec?.takeIf { d -> d > 0.0 }
                                        ?: it.durationSec,
                                    maxHeight = hlsInfo?.maxHeight ?: it.maxHeight,
                                    childPlaylistUrls = hlsInfo?.childPlaylistUrls ?: emptySet(),
                                    subtitleRenditionUrls =
                                        hlsInfo?.subtitleRenditionUrls
                                            ?: it.subtitleRenditionUrls,
                                )
                            }
                            // Transition confirmation is gated on an actual
                            // switch: ordinary no-switch probes never
                            // populate the fence (rendition exclusions come
                            // from probed candidates independently), so a
                            // legitimate late external VTT is not rejected
                            // by a confirmed-mode filter. Only a MASTER
                            // probe confirms ownership; non-master
                            // probe-valid routes settle explicitly with
                            // themselves as owner.
                            if (probeApplied && rejectReason == null) {
                                val fenceState = handoffTransitionFence.captureState()
                                if (fenceState.switchOccurred) {
                                    if (hlsInfo?.isMaster == true) {
                                        val declared = hlsInfo.subtitleRenditionUrls
                                        handoffTransitionFence.confirmOwnership(
                                            candidateUrl = candidate.url,
                                            declaredSubtitleUrls = declared,
                                            restrictToDeclared = declared.isNotEmpty(),
                                        ).forEach { handoffSubtitles.admit(it) }
                                    } else if (fenceState.pending) {
                                        handoffTransitionFence.settleWithoutOwnership()
                                    }
                                }
                            }
                        }
                        // Fetch declared rendition contents (outside the
                        // lock) so segment membership evidence is stored
                        // before the pill can offer this candidate.
                        if (probeApplied && rejectReason == null &&
                            hlsInfo?.isMaster == true &&
                            hlsInfo.subtitleRenditionUrls.isNotEmpty()
                        ) {
                            fetchAndPersistRenditionSegments(
                                scope = scope,
                                generation = generation,
                                candidate = candidate,
                                renditionUrls = hlsInfo.subtitleRenditionUrls,
                                masterFinalUrl = requestUrl,
                            )
                        }
                        scheduleHandoffPillRefresh(scope, generation)
                    }
                } finally {
                    scope.unregisterProbeCall(call)
                }
                val hop = nextHopUrl
                if (hop != null && synchronized(handoffLock) {
                        shouldPublishHandoff(activeHandoffScope, scope, generation)
                    }
                ) {
                    probeNativeHandoffCandidate(
                        scope = scope,
                        generation = generation,
                        candidate = candidate,
                        requestUrl = hop,
                        redirectsRemaining = redirectsRemaining - 1,
                    )
                }
            }
        })
    }

    private fun readBoundedBytes(body: okhttp3.ResponseBody?, maxBytes: Long): ByteArray? {
        if (body == null) return null
        return runCatching {
            val source = body.source()
            source.request(maxBytes)
            val buffer = source.buffer
            val toRead = minOf(buffer.size, maxBytes)
            buffer.readByteArray(toRead)
        }.getOrNull()
    }

    private fun scheduleHandoffPillRefresh(scope: NativeHandoffScope, generation: Long) {
        val runnable = Runnable {
            synchronized(handoffLock) {
                pendingHandoffUiRunnable = null
            }
            scope.clearUiPost(generation)
            if (!synchronized(handoffLock) {
                    shouldPublishHandoff(activeHandoffScope, scope, generation)
                } ||
                activeWebPageUrl == null ||
                isFinishing ||
                isDestroyed
            ) {
                return@Runnable
            }
            ensureNativeHandoffPill()
            val hasVerified = nativeHandoffCandidates.ranked().isNotEmpty()
            updateNativeHandoffPillVisibility()
            if (hasVerified) {
                flashNativeHandoffPillBriefly()
            }
        }
        val posted = synchronized(handoffLock) {
            if (!shouldPublishHandoff(activeHandoffScope, scope, generation)) {
                false
            } else if (!scope.tryScheduleUiPost(generation)) {
                false
            } else {
                pendingHandoffUiRunnable?.let { toolbarHandler.removeCallbacks(it) }
                pendingHandoffUiRunnable = runnable
                toolbarHandler.post(runnable)
                true
            }
        }
        if (!posted) {
            scope.clearUiPost(generation)
        }
    }

    /**
     * Item #246 round 2 — atomic scope transitions. Each runs bump/detach +
     * store clear + active swap inside ONE `handoffLock` section, the
     * same lock as the publish recheck in [noteNativeHandoffCandidate],
     * so no in-flight callback can interleave between invalidation and
     * replacement/detach. Main-thread callers only (pill hide/dismiss).
     */
    /** Install [newScope] as active, fencing the previous scope. */
    private fun replaceHandoffScope(newScope: NativeHandoffScope) {
        val oldCalls = synchronized(handoffLock) {
            val prev = activeHandoffScope
            val calls = prev?.snapshotAllCalls().orEmpty()
            prev?.detach()
            activeHandoffScope = newScope
            nativeHandoffCandidates.clear()
            handoffSubtitles.clear()
            handoffTransitionFence.reset()
            handoffSwitchInFlight = false
            cancelPendingHandoffUiRefreshLocked()
            calls
        }
        if (oldCalls.isNotEmpty()) {
            oldCalls.forEach { runCatching { it.cancel() } }
        }
        cancelHandoffPillFlash()
        dismissHandoffPicker()
        handoffPillFlashedForScope = null
        nativeHandoffPill?.visibility = View.GONE
    }

    /** Invalidate ONLY [scope]'s own generation (its client's nav). */
    private fun invalidateHandoffScope(scope: NativeHandoffScope) {
        val callsToCancel = synchronized(handoffLock) {
            if (activeHandoffScope !== scope) return@synchronized null
            scope.bump()
            val newGen = scope.generation()
            nativeHandoffCandidates.clear()
            handoffSubtitles.clear()
            handoffTransitionFence.reset()
            handoffSwitchInFlight = false
            cancelPendingHandoffUiRefreshLocked()
            scope.snapshotCallsBefore(newGen)
        } ?: return
        scope.cancelCalls(callsToCancel)
        cancelHandoffPillFlash()
        dismissHandoffPicker()
        handoffPillFlashedForScope = null
        nativeHandoffPill?.visibility = View.GONE
    }

    /** Detach whatever scope is active (teardown/destroy/tap-consume). */
    private fun detachHandoffScope() {
        val oldCalls = synchronized(handoffLock) {
            val prev = activeHandoffScope
            val calls = prev?.snapshotAllCalls().orEmpty()
            prev?.detach()
            activeHandoffScope = null
            nativeHandoffCandidates.clear()
            handoffSubtitles.clear()
            handoffTransitionFence.reset()
            handoffSwitchInFlight = false
            cancelPendingHandoffUiRefreshLocked()
            calls
        }
        if (oldCalls.isNotEmpty()) {
            oldCalls.forEach { runCatching { it.cancel() } }
        }
        cancelHandoffPillFlash()
        dismissHandoffPicker()
        handoffPillFlashedForScope = null
        nativeHandoffPill?.visibility = View.GONE
    }

    /** Settle the in-flight switch attempt (no-op if superseded/settled). */
    private fun settleHandoffSwitchAttempt(attempt: Long) {
        synchronized(handoffLock) {
            if (handoffSwitchAttempt == attempt) {
                handoffSwitchInFlight = false
            }
        }
    }

    /**
     * Undo a failed in-page switch attempt (target vanished between the
     * preflight check and the click) as ONE committed snapshot restore
     * under a single handoffLock acquisition: tentative post-boundary
     * candidates are fenced by the store clear (their probe completions
     * then fail the sequence check), prior candidates/subtitles and the
     * prior fence state return, and sidecars quarantined during the
     * attempt re-admit — the stream that never switched away is still
     * live. Unprobed restored candidates re-probe afterwards under the
     * current generation (the probe path re-fences itself).
     */
    private fun rollbackHandoffSwitchAttempt(
        priorCandidates: List<StreamCandidateScorer.StreamCandidate>,
        priorSubs: List<String>,
        priorFenceState: HandoffTransitionFence.State,
        attempt: Long,
    ) {
        val scope = synchronized(handoffLock) { activeHandoffScope } ?: return
        var restored: List<StreamCandidateScorer.StreamCandidate> = emptyList()
        synchronized(handoffLock) {
            if (handoffSwitchAttempt != attempt) return
            val attemptQuarantined = handoffTransitionFence.quarantineSnapshot()
            // Bump + cancel tentative work FIRST: intercepts/probes that
            // entered under the tentative generation can no longer publish
            // into the restored stores (generation check), and in-flight
            // tentative probe calls are cancelled by the invalidation.
            invalidateHandoffScope(scope)
            handoffTransitionFence.restoreState(priorFenceState)
            restored = priorCandidates.map { nativeHandoffCandidates.addCandidate(it) }
            priorSubs.forEach { handoffSubtitles.admit(it) }
            // Tentative sidecars reclassify through the RESTORED fence's
            // single routing rule — the same rule the intercept path
            // applies — never merge directly into the collector.
            attemptQuarantined.forEach { sub ->
                when (handoffTransitionFence.routeSubtitle(sub)) {
                    HandoffTransitionFence.Route.QUARANTINE ->
                        handoffTransitionFence.quarantineSubtitle(sub)
                    HandoffTransitionFence.Route.DROP -> Unit
                    HandoffTransitionFence.Route.ADMIT ->
                        handoffSubtitles.admit(sub)
                }
            }
            handoffSwitchInFlight = false
        }
        val generation = scope.generation()
        restored.filter { !it.probed }.forEach { stored ->
            probeNativeHandoffCandidate(scope, generation, stored)
        }
        scheduleHandoffPillRefresh(scope, generation)
    }

    private fun cancelPendingHandoffUiRefreshLocked() {
        pendingHandoffUiRunnable?.let {
            toolbarHandler.removeCallbacks(it)
            pendingHandoffUiRunnable = null
        }
    }

    /**
     * Item #246 round 2 — retire the transient handoff source fully:
     * remove it from [sources] (single-entry bound), drop it as the
     * rollback target so error handling can never reload its expired
     * URL, and clear its retry strikes so the NEXT handoff (same fixed
     * id) starts with a fresh error budget.
     */
    private fun retireTransientHandoff() {
        sources = sources.filterNot { it.id == HANDOFF_SOURCE_ID_PREFIX }
        if (confirmedSource?.id == HANDOFF_SOURCE_ID_PREFIX) {
            confirmedSource = null
            pendingRollback = false
        }
        nativeErrorStrikes.remove(HANDOFF_SOURCE_ID_PREFIX)
    }

    /**
     * Item #246 / #283 — hand a ranked candidate to the existing native
     * pipeline, forwarding the WebView's real User-Agent and Referer
     * while preserving exact embed rollback if ExoPlayer fails.
     */
    private fun playNativeHandoff(chosen: StreamCandidateScorer.StreamCandidate? = null) {
        if (synchronized(handoffLock) { activeHandoffScope } == null) return
        val candidate = chosen ?: nativeHandoffCandidates.top() ?: return
        val kind = nativeHandoffStreamKind(candidate.url) ?: return
        val returnUrl = activeWebPageUrl
        val returnRef = activeWebPageReferer ?: fallbackReferer
        val returnHeaders = activeWebPageHeaders
        val resolvedRef = resolveHandoffReferer(
            candidateReferer = candidate.referer,
            pageUrl = returnUrl,
            fallbackReferer = returnRef,
            preserveMissingReferer = activeNhPlayerWrapperBaseUrl != null,
        )
        val headers = buildHandoffHeaders(
            streamUrl = candidate.url,
            referer = resolvedRef,
            userAgent = candidate.userAgent ?: activeWebUserAgent,
        )
        // Snapshot BEFORE detachHandoffScope() below clears the collector:
        // subtitles sniffed after this candidate was captured (the player
        // often requests its .vtt after the .m3u8) must still ride along.
        val liveSubtitles = synchronized(handoffLock) { handoffSubtitles.snapshot() }
        // Per-chosen-candidate assembly (see assembleHandoffSubtitles):
        // retained fence evidence joins only through this candidate's
        // provenance, and declared rendition playlists never externalize.
        val fenceState = synchronized(handoffLock) {
            handoffTransitionFence.captureState()
        }
        val otherDeclared = fenceState.confirmedByCandidate.entries
            .filter { it.key != candidate.url }
            .flatMap { it.value }
            .toSet()
        val storedDeclaredRenditions = synchronized(handoffLock) {
            nativeHandoffCandidates.snapshotAll().flatMapTo(mutableSetOf()) {
                it.subtitleRenditionUrls + it.subtitleSegmentUrls
            }
        }
        val allDeclaredRenditions = fenceState.confirmedByCandidate.values
            .flatMap { it }
            .toSet() + candidate.subtitleRenditionUrls +
            candidate.subtitleSegmentUrls + storedDeclaredRenditions
        val entrySubtitles = assembleHandoffSubtitles(
            candidateSubtitles = candidate.subtitles,
            liveSubtitles = liveSubtitles,
            fenceEvidenceSubtitles = fenceState.quarantineSubtitles,
            chosenDeclaredUrls = candidate.subtitleRenditionUrls,
            otherDeclaredUrls = otherDeclared,
            allDeclaredRenditionUrls = allDeclaredRenditions,
            routeSwitched = fenceState.switchOccurred,
            chosenEvidenceIncomplete = candidate.renditionEvidenceIncomplete,
        )
        val entry = VideoStreamEntry(
            id = HANDOFF_SOURCE_ID_PREFIX,
            label = "Play Native",
            url = candidate.url,
            kind = kind,
            referer = resolvedRef,
            headers = headers,
            subtitles = entrySubtitles.map { VideoSubtitleEntry(url = it) },
            isTransientHandoff = true,
        )
        retireTransientHandoff()
        handoffReturnWebUrl = returnUrl
        handoffReturnReferer = returnRef
        handoffReturnWebHeaders = returnHeaders
        sources = sources + entry
        detachHandoffScope()
        switchToSource(entry)
        exoPlayer?.play()
    }

    /** Enforce the single-Sources-control rule on the floating chip. */
    private fun updateSourcesChipVisibility() {
        val chip = sourcesChip ?: return
        // WebView mode has no Media3 controller and keeps its own lifecycle;
        // native mode must not show the chip while the controller/header is
        // hidden (one tap brings back the toolbar Sources button instead).
        val controllerVisible = activeWebPageUrl != null || nativeControllerVisible
        chip.visibility =
            if (
                shouldShowSourcesChip(
                    toolbarVisible = toolbar.visibility == View.VISIBLE,
                    hasSelectable = hasSelectableSources(),
                    controllerVisible = controllerVisible,
                )
            ) {
                View.VISIBLE
            } else {
                View.GONE
            }
        if (chip.visibility == View.VISIBLE) chip.bringToFront()
    }

    /** Create the chip if Sources are on offer, then enforce the single-control rule. */
    private fun syncSourcesChip() {
        if (hasSelectableSources()) {
            ensureSourcesChip()
            updateSourcesChipVisibility()
        } else {
            sourcesChip?.visibility = View.GONE
        }
    }

    /** Centered indeterminate spinner shown while ExoPlayer is BUFFERING. */
    private fun ensureBufferingSpinner(): android.widget.ProgressBar {
        bufferingSpinner?.let { return it }
        val size = (64 * resources.displayMetrics.density).toInt()
        val spinner = android.widget.ProgressBar(this).apply {
            layoutParams = FrameLayout.LayoutParams(size, size, Gravity.CENTER)
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(spinnerTint())
            visibility = View.GONE
        }
        root.addView(spinner)
        bufferingSpinner = spinner
        return spinner
    }

    private fun setBufferingVisible(visible: Boolean) {
        val spinner = if (visible) ensureBufferingSpinner() else bufferingSpinner ?: return
        spinner.visibility = if (visible) View.VISIBLE else View.GONE
        // Spinner sits above the video but never above the toolbar.
        if (visible) toolbar.bringToFront()
    }

    /** Reveal the toolbar (which carries [MENU_SOURCES]) and re-arm auto-hide in WebView mode. */
    private fun revealWebToolbar() {
        if (!shouldAutoHideWebToolbar(
                webPageActive = activeWebPageUrl != null,
                customViewActive = customView != null,
                nativeFullscreen = isNativeFullscreen,
            )
        ) {
            return
        }
        setToolbarVisible(visible = true, animate = false)
        toolbar.bringToFront()
        sourcesChip?.visibility = View.GONE
        updateNativeHandoffPillVisibility()
        cancelWebToolbarAutoHide()
        toolbarHandler.postDelayed(hideWebToolbarRunnable, WEB_TOOLBAR_AUTO_HIDE_MS)
    }

    private val sessionToken: String? by lazy {
        intent.getStringExtra(EXTRA_PLAYLIST_SESSION_TOKEN)
    }
    private val legacyUrl: String by lazy { intent.getStringExtra(EXTRA_URL).orEmpty() }
    private val legacyReferer: String? by lazy { intent.getStringExtra(EXTRA_REFERER) }
    private val legacySubtitles: List<String> by lazy {
        intent.getStringArrayListExtra(EXTRA_SUBTITLES)?.filter { it.isNotBlank() }.orEmpty()
    }
    private val webSourceStripSelector: String? by lazy {
        intent.getStringExtra(EXTRA_WEB_SOURCE_STRIP_SELECTOR)?.trim()?.takeIf { it.isNotEmpty() }
    }
    private val webSourceHostKeywords: List<String> by lazy {
        intent.getStringArrayListExtra(EXTRA_WEB_SOURCE_HOST_KEYWORDS)
            ?.map { it.trim() }
            ?.filter { it.isNotEmpty() }
            .orEmpty()
    }
    private val extraAdHosts: Set<String> by lazy {
        intent.getStringArrayListExtra(EXTRA_EXTRA_AD_HOSTS)
            ?.map { it.trim().lowercase() }
            ?.filter { it.isNotEmpty() }
            ?.toSet()
            .orEmpty()
    }
    private val excludeMediaPatterns: List<String> by lazy {
        StreamCandidateScorer.sanitizeExcludePatterns(
            intent.getStringArrayListExtra(EXTRA_EXCLUDE_MEDIA_PATTERNS),
        )
    }

    /**
     * Item 112 — hosts from `reader.video.allowedHosts` (LK21: `abyss.to`,
     * `iamcdn.net`, `acek-cdn.com`, `retirementpension.cfd`, `tiktokcdn.com`,
     * …). Merged into the WebView fallback allow-list so server pages that
     * bounce across these CDNs are not ad-blocked mid-playback.
     */
    private val webAllowedHosts: Set<String> by lazy {
        intent.getStringArrayListExtra(EXTRA_WEB_ALLOWED_HOSTS)
            ?.map { it.trim().lowercase() }
            ?.filter { it.isNotEmpty() }
            ?.toSet()
            .orEmpty()
    }

    /** Sanitized `network.headers` for the Web Page fallback initial load. */
    private val webHeaders: Map<String, String> by lazy {
        parseWebHeaders(intent.getStringArrayListExtra(EXTRA_WEB_HEADERS))
    }

    /** Item #242 Fix A — bypass-source UA precedence for the Web Page hop. */
    private val webRequiresBypass: Boolean by lazy {
        intent.getBooleanExtra(EXTRA_WEB_REQUIRES_BYPASS, false)
    }
    private val webBypassUserAgent: String? by lazy {
        intent.getStringExtra(EXTRA_WEB_BYPASS_USER_AGENT)?.trim()
            ?.takeIf { it.isNotEmpty() }
    }

    /** Chapter `Referer` for Web Page hops (session value, else legacy). */
    private var fallbackReferer: String? = null

    /** Item #227 — blocked ad requests this session (summary-only logging). */
    private val adBlockCounter = AdBlockCounter()

    /**
     * Item #227 — stable per-Activity-instance diagnostic session
     * token, captured once in [onCreate] via beginSession(). Every
     * emit from this instance passes THIS token; sampling the global
     * generation at callback time would let an old player borrow a
     * new player's session.
     */
    private var diagnosticSessionToken: Long = -1L

    /**
     * Dedicated per-Activity caps for the high-volume diagnostic
     * lanes (console text, subframe/subresource errors) so a storm
     * on those lanes cannot exhaust the shared 48-event session
     * budget ahead of launch/navigation/main-frame errors. Counters
     * live on the instance (= one diagnostic session) and only
     * advance while collection is active for this session.
     */
    private val consoleDiagnosticCount =
        java.util.concurrent.atomic.AtomicInteger(0)
    private val subframeDiagnosticCount =
        java.util.concurrent.atomic.AtomicInteger(0)
    private val consoleSeenKeys = mutableSetOf<String>()
    private val subframeSeenKeys = mutableSetOf<String>()

    /**
     * Counted admission for the high-volume diagnostic lanes: the
     * opt-in gate and local dedupe run BEFORE the cap counter
     * advances, so disabled collection and repeat storms never
     * consume cap slots (Codex round 2). The seen-set is only a
     * dedupe optimization — the counter is the hard bound; clearing
     * it at capacity cannot emit more than [cap] events.
     */
    private fun tryAdmitCountedDiagnostic(
        seen: MutableSet<String>,
        counter: java.util.concurrent.atomic.AtomicInteger,
        cap: Int,
        key: String,
    ): Boolean {
        if (!VideoDiagnosticDispatcher.isCollectionActiveFor(
                diagnosticOwnerId, diagnosticSessionToken,
            )
        ) {
            return false
        }
        synchronized(seen) {
            if (key in seen) return false
            if (seen.size >= 64) seen.clear()
            seen.add(key)
        }
        return counter.incrementAndGet() <= cap
    }

    /**
     * Launching engine owner id from the intent (value only), or null
     * when missing/unknown — null fails closed everywhere (collection,
     * ad counting, and delivery all reject).
     */
    private val diagnosticOwnerId: String? by lazy {
        VideoDiagnosticSanitizer.tokenOf(intent.getStringExtra(EXTRA_DIAGNOSTIC_OWNER_ID))
    }

    /**
     * Item 237 — per-Activity native playback diagnostics state.
     * Created in [onCreate] after the session token is captured; the
     * reference is generated lazily only when collection admits work.
     */
    private var nativeDiagnostics: NativePlaybackDiagnostics? = null

    /** Exactly-installed media source + its load listener (detach on swap). */
    private var activeMediaSource: MediaSource? = null
    private var activeMediaSourceListener: MediaSourceEventListener? = null
    private val mediaSourceHandler = Handler(Looper.getMainLooper())

    /**
     * Strictly sanitized source `baseUrl` host from the launch intent.
     * A configured `Cookie` is only ever applied when the Web Page target
     * host matches this host (exact/subdomain/registrable domain).
     */
    private val webBaseHost: String? by lazy {
        intent.getStringExtra(EXTRA_WEB_BASE_HOST)?.trim()?.lowercase()
            ?.takeIf { it.isNotEmpty() }
    }

    /** Configured source base origin; sole scheme/port authority. */
    private val webBaseOrigin: String? by lazy {
        intent.getStringExtra(EXTRA_WEB_BASE_ORIGIN)?.trim()?.takeIf { it.isNotEmpty() }
    }

    /** Stock WebView UA captured at creation; restored when a hop has none. */
    private var defaultUserAgent: String? = null

    private var sources: List<VideoStreamEntry> = emptyList()
    private var webSources: List<WebSourceOption> = emptyList()
    private var fallbackPageUrl: String? = null
    private var rescueFallbackPageUrl: String? = null
    private var playlistSourceId: String? = null
    private var currentSource: VideoStreamEntry? = null
    private var confirmedSource: VideoStreamEntry? = null
    private var confirmedPositionMs: Long = 0L
    private var switchGeneration: Int = 0
    private var pendingRollback: Boolean = false
    private var activeWebPageUrl: String? = null
    private var qualityLevels: List<VideoQualityLevel> = emptyList()
    private var selectedQualityHeight: Int? = null
    // P0b one-shot gate: embedded-text auto-select already installed for
    // the current source load. Reset in playNativeSource only when the
    // source entry changes; user Off/pick states live in
    // TrackSelectionParameters and are honored by
    // planAutoSelectTextTrack regardless of this gate.
    private val textAutoSelectGate = TextAutoSelectGate()
    private var nativeErrorStrikes = mutableMapOf<String, Int>()
    private var stallWatchdog = StalledPlaybackWatchdog()
    private var stallRecoveryInFlight = false
    private var pendingQualityRestoreHeight: Int? = null
    /**
     * Lane B — mirrors the watchdog already attributed a stall to, carried
     * across in-session recovery reloads and seeks. In-memory only, never
     * persisted; reset on every genuinely new video/session (fresh activity
     * fields, rotation restores them from the instance bundle).
     */
    private val stallExcludedHosts = LinkedHashSet<String>()
    private val stallTickerHandler = Handler(Looper.getMainLooper())
    private val stallTickerRunnable = Runnable { pollStallWatchdog() }

    private var orientationLocked: Boolean = false

    /**
     * Item 149 — 3-way video orientation selector. Read once from the launch
     * intent (the intent survives rotation, so no bundle save is needed) and
     * consulted by [applyOrientationPreference] on every writer path
     * (onCreate, Media3 fullscreen toggle, WebView custom-view show/hide,
     * per-session lock toggle).
     *
     * Item 151 — the in-player Orientation picker overrides this for the
     * current session only ([orientationModeOverride]); the saved default
     * stays in Settings -> Video Relay, so no Flutter channel churn.
     */
    private var orientationModeOverride: String? = null

    private fun currentOrientationMode(): String =
        orientationModeOverride
            ?: normalizeOrientationMode(intent.getStringExtra(EXTRA_ORIENTATION_MODE))

    private var trackingSessionId: String? = null
    private var pendingInitialSeekMs: Long = 0L
    private var initialSeekApplied: Boolean = false
    private var hasStartedNativePlayback: Boolean = false
    private var lastValidPositionMs: Long = 0L
    private var lastValidDurationMs: Long? = null
    private var lastValidCompleted: Boolean = false
    private var nextSequence: Long = 1L
    private var terminalResultDelivered: Boolean = false

    private val progressHandler = Handler(Looper.getMainLooper())
    private val progressRunnable = object : Runnable {
        override fun run() {
            val player = exoPlayer
            if (player != null && player.isPlaying && !pendingRollback) {
                captureAndEmitProgress(completedOverride = null)
                progressHandler.postDelayed(this, PROGRESS_INTERVAL_MS)
            }
        }
    }

    // Per-URL client selection (Item 239): HTTP/2+1.1 generally, HTTP/1.1
    // pinned only for the ss.ixq.pp.ua relay. Derived clients share the
    // VideoHttpClient pool/timeouts, so per-entry selection leaks nothing.
    private fun okHttpClientFor(url: String): OkHttpClient =
        VideoHttpClient.clientForUrl(
            url,
            connectTimeoutSeconds = 15,
            readTimeoutSeconds = 25,
        )

    // Active bounded range transport for the current progressive source.
    // Force-closed on source switch and in onDestroy (anti-leak backup —
    // ExoPlayer already closes each source after use).
    private var chunkedFactory: RangeChunkedDataSourceFactory? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Item #227 — fresh diagnostic budget per player session; the
        // returned token is this instance's immutable session identity.
        diagnosticSessionToken = VideoDiagnosticDispatcher.beginSession(diagnosticOwnerId)
        adBlockCounter.reset()
        // Item 237 — native diagnostics state bound to THIS instance's
        // owner+token; emissions re-check collection at delivery.
        nativeDiagnostics = NativePlaybackDiagnostics(
            emit = { event, fields, dedupeKey, group ->
                emitNativeDiagnostic(event, fields, dedupeKey, group)
            },
            isActive = {
                VideoDiagnosticDispatcher.isCollectionActiveFor(
                    diagnosticOwnerId, diagnosticSessionToken,
                )
            },
        )
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        decodeThemeColors()
        applyOrientationPreference()

        val session = VideoPlaylistSessionStore.get(sessionToken)
        if (session != null) {
            sources = session.sources
            fallbackPageUrl = session.fallbackPageUrl
            rescueFallbackPageUrl = session.rescueFallbackPageUrl
            fallbackReferer = session.fallbackReferer
                ?.trim()?.takeIf { it.isNotEmpty() }
            playlistSourceId = session.sourceId?.trim()?.takeIf { it.isNotEmpty() }
            currentSource = sources.firstOrNull { it.id == session.selectedSourceId }
                ?: sources.firstOrNull()
            trackingSessionId = session.trackingSessionId
            pendingInitialSeekMs = session.initialPositionMs.coerceAtLeast(0L)
        } else if (legacyUrl.isNotBlank()) {
            playlistSourceId = intent.getStringExtra(EXTRA_SOURCE_ID)
                ?.trim()?.takeIf { it.isNotEmpty() }
            val inferredKind = inferKind(legacyUrl)
            val entry = VideoStreamEntry(
                id = "legacy-0",
                label = "Server 1",
                url = legacyUrl,
                kind = inferredKind,
                referer = legacyReferer,
                subtitles = legacySubtitles.map { VideoSubtitleEntry(url = it) },
            )
            sources = listOf(entry)
            currentSource = entry
            // Web-only fallback referer stays distinct from the native
            // stream referer above (entry.referer / EXTRA_REFERER); the
            // legacy stream referer is only its last-resort fallback.
            fallbackReferer = intent.getStringExtra(EXTRA_FALLBACK_REFERER)
                ?.trim()?.takeIf { it.isNotEmpty() }
                ?: legacyReferer?.trim()?.takeIf { it.isNotEmpty() }
        }

        if (currentSource == null && fallbackPageUrl.isNullOrBlank()) {
            finish()
            return
        }

        root = FrameLayout(this).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or
                    WindowInsetsCompat.Type.displayCutout(),
            )
            barPadding[0] = bars.left
            barPadding[1] = bars.top
            barPadding[2] = bars.right
            barPadding[3] = bars.bottom
            // Item 208 — insets pad the toolbar (top) and the player surfaces
            // (bottom), never the root: the video stays full-bleed so toggling
            // controls cannot re-letterbox it. Skipped during WebView
            // custom-view fullscreen, which owns the whole window.
            if (customView == null) {
                if (::toolbar.isInitialized) {
                    toolbar.setPadding(
                        bars.left,
                        bars.top,
                        bars.right,
                        toolbarBottomPaddingPx,
                    )
                }
                playerView?.setPadding(0, 0, 0, bars.bottom)
                // Item #243 Part 2 — Web Page mode only: margin the WebView
                // top by the full toolbar height (status bar + title row +
                // fade room) so the document bounds never start under the
                // status bar / toolbar. Persistent across toolbar auto-hide
                // (no relayout thrash); native mode is untouched full-bleed.
                applyWebPageTopInset()
                updateNativeHandoffPillVisibility()
            }
            WindowInsetsCompat.CONSUMED
        }

        // Item 208 (Codex fix) — in Light theme, construct the Toolbar with
        // a light overlay context so AppCompat binds action-menu text
        // ("Sources"/"Quality") with the light appearance on first draw.
        // Runtime tinting alone raced that binding and left labels pale.
        val toolbarContext = if (isLightSurfaceTheme()) {
            ContextThemeWrapper(this, R.style.ThemeOverlay_KuronVideoPlayer_ToolbarLight)
        } else {
            this
        }
        toolbar = Toolbar(toolbarContext).apply {
            // Item 208 — multi-stop theme scrim: header base at full strength
            // up top, fading through the theme scrim into transparent. The
            // toolbar's bottom breathing padding (inset listener) gives the
            // fade room below the title row instead of a hard edge.
            val headerBase = headerBaseColor()
            background = GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(
                    withAlpha(headerBase, 235),
                    withAlpha(headerBase, 165),
                    withAlpha(headerBase, 80),
                    Color.TRANSPARENT,
                ),
            )
            popupTheme = if (isLightSurfaceTheme()) {
                R.style.Theme_KuronVideoPlayer_PopupLight
            } else {
                R.style.Theme_KuronVideoPlayer_Popup
            }
            setTitleTextColor(headerTextColor())
            setTitleTextAppearance(context, R.style.TextAppearance_KuronVideoPlayer_Title)
            title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        }
        root.addView(
            toolbar,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )
        setContentView(root)
        updateSystemBarAppearance(chromeVisible = true)
        setSupportActionBar(toolbar)
        supportActionBar?.setDisplayHomeAsUpEnabled(true)
        // Header icon tint so nav/overflow stay legible over the scrim.
        toolbar.navigationIcon?.setColorFilter(
            headerTextColor(),
            PorterDuff.Mode.SRC_IN,
        )
        toolbar.overflowIcon?.setColorFilter(
            headerTextColor(),
            PorterDuff.Mode.SRC_IN,
        )

        if (savedInstanceState != null) {
            savedInstanceState.getStringArrayList(STATE_STALL_EXCLUDED)?.let { saved ->
                stallExcludedHosts.clear()
                stallExcludedHosts.addAll(
                    saved.map { it.trim().lowercase() }
                        .filter { it.isNotEmpty() }
                        .take(RangeChunkedDataSource.MAX_EXCLUDED_HOSTS),
                )
            }
            orientationLocked = savedInstanceState.getBoolean(STATE_ORIENTATION_LOCKED, false)
            orientationModeOverride = restoreOrientationModeOverride(
                savedInstanceState.getString(STATE_ORIENTATION_MODE_OVERRIDE),
            )
            trackingSessionId = savedInstanceState.getString(STATE_SESSION_ID) ?: trackingSessionId
            pendingInitialSeekMs = savedInstanceState.getLong(STATE_INITIAL_SEEK_MS, pendingInitialSeekMs)
            initialSeekApplied = savedInstanceState.getBoolean(STATE_INITIAL_SEEK_APPLIED, false)
            hasStartedNativePlayback = savedInstanceState.getBoolean(STATE_HAS_STARTED, false)
            lastValidPositionMs = savedInstanceState.getLong(STATE_LAST_POS_MS, 0L)
            val savedDur = savedInstanceState.getLong(STATE_LAST_DUR_MS, -1L)
            lastValidDurationMs = if (savedDur > 0L) savedDur else null
            lastValidCompleted = savedInstanceState.getBoolean(STATE_LAST_COMPLETED, false)
            nextSequence = savedInstanceState.getLong(STATE_NEXT_SEQ, 1L)
            // Session values survive recreation via the store; the bundle
            // value is the belt-and-braces when the store entry is gone.
            if (fallbackReferer.isNullOrBlank()) {
                fallbackReferer = savedInstanceState.getString(STATE_FALLBACK_REFERER)
                    ?.trim()?.takeIf { it.isNotEmpty() }
            }
        }

        // Item 237 — first native event of the launch, even when the
        // valid handoff starts on the Web Page.
        nativeDiagnostics?.begin(intent.getStringExtra(EXTRA_HANDOFF_TYPE))

        val initial = currentSource
        if (initial != null && initial.isNativePlayable) {
            val resumeMs = if (hasStartedNativePlayback) lastValidPositionMs else 0L
            playNativeSource(initial, resumePositionMs = resumeMs, playWhenReady = true)
        } else {
            val targetUrl = initial?.url ?: fallbackPageUrl.orEmpty()
            openWebFallback(targetUrl, initial?.referer, initial?.headers ?: emptyMap())
        }

        // Item 107 cold-start landscape/tablet: onConfigurationChanged never
        // fires when the activity opens already in landscape, so apply the
        // same chrome-hide path now. WebView tap-to-toggle + 3.5s auto-hide
        // keep working: the touch listener is already wired and revealWebToolbar
        // re-arms the timer on the next tap.
        applyOrientationPreference()
        if (resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) {
            applyOrientationChrome(isLandscape = true)
        }
    }

    private fun ensureNativePlayer(): ExoPlayer {
        val existing = exoPlayer
        if (existing != null) return existing

        // Snappy startup for all streams (Item 120 scope fix): fast playback
        // start after 1.5 s buffered, 2.5 s after a rebuffer, within a
        // 25–50 s window. No higher Iwara-only buffering: the range
        // transport already keeps ~5 MiB of aligned chunks ahead.
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                25_000,
                50_000,
                1_500,
                2_500,
            )
            .build()

        val player = ExoPlayer.Builder(this)
            .setLoadControl(loadControl)
            .build()

        val listener = object : Player.Listener {
                override fun onTracksChanged(tracks: Tracks) {
                    maybeAutoSelectTextTrack(tracks)
                    refreshQualityMenu()
                }

                override fun onPlaybackStateChanged(playbackState: Int) {
                    val player = exoPlayer ?: return
                    // Loading indicator: BUFFERING shows the spinner (the
                    // player otherwise looks frozen while the stream loads);
                    // every settled state hides it again.
                    if (playbackState == Player.STATE_BUFFERING) {
                        setBufferingVisible(true)
                    } else {
                        setBufferingVisible(false)
                    }
                    if (playbackState == Player.STATE_READY) {
                        confirmedSource = currentSource
                        pendingRollback = false
                        currentSource?.id?.let { nativeErrorStrikes.remove(it) }
                        if (!initialSeekApplied && pendingInitialSeekMs > 0L) {
                            val dur = VideoProgressSanitizer.normalizeDuration(player.duration)
                            val seekMs = VideoProgressSanitizer.resolveInitialSeekMs(
                                requestedMs = pendingInitialSeekMs,
                                durationMs = dur,
                                isSeekable = player.isCurrentMediaItemSeekable,
                                isLive = player.isCurrentMediaItemLive,
                            )
                            if (seekMs != null) {
                                player.seekTo(seekMs)
                            }
                            initialSeekApplied = true
                        }
                            // Lane B — a stall refresh preserves the user's
                            // manual quality pick across the re-prepare: the
                            // override is re-applied once tracks exist.
                            // Cleared on consume so a later track change
                            // cannot resurrect a stale height.
                            pendingQualityRestoreHeight?.let { height ->
                                val live = VideoQualitySelector.collectLevels(player.currentTracks)
                                    .firstOrNull { it.height == height }
                                if (live != null) {
                                    player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                                        .setOverrideForType(live.override)
                                        .build()
                                }
                                pendingQualityRestoreHeight = null
                            }
                            if (player.isPlaying) {
                                hasStartedNativePlayback = true
                                captureAndEmitProgress(completedOverride = false)
                                startProgressTicker()
                            }
                    } else if (playbackState == Player.STATE_ENDED && !pendingRollback) {
                        stopProgressTicker()
                        hasStartedNativePlayback = true
                        captureAndEmitProgress(completedOverride = true)
                    }
                }

                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (isPlaying) {
                        if (!pendingRollback && exoPlayer?.playbackState == Player.STATE_READY) {
                            hasStartedNativePlayback = true
                            captureAndEmitProgress(completedOverride = false)
                        }
                        startProgressTicker()
                    } else {
                        stopProgressTicker()
                        val state = exoPlayer?.playbackState ?: Player.STATE_IDLE
                        if (hasStartedNativePlayback &&
                            !pendingRollback &&
                            state != Player.STATE_IDLE &&
                            state != Player.STATE_ENDED
                        ) {
                            captureAndEmitProgress(completedOverride = null)
                        }
                    }
                }

                override fun onPlayerError(error: PlaybackException) {
                    // The player surface is dead or leaving: never leave the
                    // spinner up. Recovery paths below re-arm loading through
                    // STATE_BUFFERING (or the Web fallback hides it too).
                    setBufferingVisible(false)
                    // Exact rollback for transient Web-Page handoff ALWAYS
                    // beats a stale confirmedSource from before the user
                    // switched into the Web Page embed.
                    val failedId = currentSource?.id
                    val handoffReturnUrl = handoffReturnWebUrl
                    if (failedId == HANDOFF_SOURCE_ID_PREFIX &&
                        !handoffReturnUrl.isNullOrBlank() &&
                        isHttpUrl(handoffReturnUrl)
                    ) {
                        val returnRef = handoffReturnReferer
                        val returnHeaders = handoffReturnWebHeaders
                        handoffReturnWebUrl = null
                        handoffReturnReferer = null
                        handoffReturnWebHeaders = emptyMap()
                        retireTransientHandoff()
                        nativeDiagnostics?.onPlayerDecision(
                            "web", error.errorCode, error,
                        )
                        Toast.makeText(
                            this@VideoPlayerActivity,
                            "Native playback unavailable — returning to web player",
                            Toast.LENGTH_SHORT,
                        ).show()
                        openWebFallback(handoffReturnUrl, returnRef, returnHeaders)
                        return
                    }
                    val rollback = confirmedSource
                    if (pendingRollback && rollback != null && rollback.id != currentSource?.id) {
                        pendingRollback = false
                        // Item 237 — one decision record at the executed branch.
                        nativeDiagnostics?.onPlayerDecision(
                            "rollback", error.errorCode, error,
                        )
                        Toast.makeText(
                            this@VideoPlayerActivity,
                            "Source failed, restoring ${rollback.label}",
                            Toast.LENGTH_SHORT,
                        ).show()
                        playNativeSource(rollback, confirmedPositionMs, playWhenReady = true)
                        return
                    }
                    // Behind-live-window: the live edge moved on — rejoin it
                    // in place instead of dropping to the web fallback.
                    // prepare() first: after an error the player sits in
                    // STATE_IDLE and seekToDefaultPosition() alone never
                    // leaves it.
                    if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) {
                        nativeDiagnostics?.onPlayerDecision(
                            "live_rejoin", error.errorCode, error,
                        )
                        exoPlayer?.seekToDefaultPosition()
                        exoPlayer?.prepare()
                        exoPlayer?.playWhenReady = true
                        return
                    }
                    // Transient network/timeout: retry in place up to twice
                    // per source before moving on. Bounded: strikes are keyed
                    // by source id and cleared on the next successful READY.
                    if (failedId != null && isTransientNetworkError(error)) {
                        val strikes = (nativeErrorStrikes[failedId] ?: 0) + 1
                        nativeErrorStrikes[failedId] = strikes
                        if (strikes <= 2) {
                            nativeDiagnostics?.onPlayerDecision(
                                "retry", error.errorCode, error,
                            )
                            exoPlayer?.let {
                                it.prepare()
                                it.playWhenReady = true
                            }
                            return
                        }
                    }
                    // Next native-playable entry in playlist order before the
                    // web fallback, so one dead CDN does not end playback.
                    val order = sources.indexOfFirst { it.id == failedId }.takeIf { it >= 0 } ?: -1
                    val nextNative = sources.drop(order + 1).firstOrNull { it.isNativePlayable }
                    if (nextNative != null) {
                        nativeDiagnostics?.onPlayerDecision(
                            "next_native", error.errorCode, error,
                            nextSourceIndex = sources.indexOf(nextNative).takeIf { it >= 0 },
                        )
                        Toast.makeText(
                            this@VideoPlayerActivity,
                            "Source failed, trying ${nextNative.label}",
                            Toast.LENGTH_SHORT,
                        ).show()
                        switchToSource(nextNative)
                        // Error-recovery hop, not a user pick: never roll
                        // back to the just-failed source, or two dead
                        // sources ping-pong forever.
                        pendingRollback = false
                        return
                    }
                    // Item 328 RCA: rescue via the explicit fallback page
                    // or, failing that, the failed source's Referer page
                    // (episode/embed wrapper) instead of a terminal toast.
                    val failedSource =
                        sources.firstOrNull { it.id == failedId } ?: currentSource
                    val rescueTarget = terminalWebFallbackTarget(
                        fallbackPageUrl,
                        rescueFallbackPageUrl,
                        failedSource?.referer,
                        failedSource?.url,
                    )
                    if (rescueTarget != null) {
                        nativeDiagnostics?.onPlayerDecision(
                            "web", error.errorCode, error,
                        )
                        Toast.makeText(
                            this@VideoPlayerActivity,
                            "Stream unavailable, opening web player",
                            Toast.LENGTH_SHORT,
                        ).show()
                        // Chapter Referer (resolved inside), never the
                        // page URL as its own referer.
                        openWebFallback(rescueTarget, null)
                    } else {
                        nativeDiagnostics?.onPlayerDecision(
                            "terminal", error.errorCode, error,
                        )
                        Toast.makeText(
                            this@VideoPlayerActivity,
                            error.message ?: "Playback error",
                            Toast.LENGTH_SHORT,
                        ).show()
                    }
                }
            }
        player.addListener(listener)
        playbackListener = listener

        val pv = PlayerView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
            this.player = player
            setShowSubtitleButton(true)
            setFullscreenButtonClickListener { enterFullscreen ->
                toggleNativeFullscreen(enterFullscreen)
            }
            setControllerVisibilityListener(
                PlayerView.ControllerVisibilityListener { visibility ->
                    // WebView owns its own chrome (tap toggle + 3.5s timer);
                    // only native Media3 mirrors the controller into the header.
                    if (shouldMirrorControllerToToolbar(
                            webViewMode = activeWebPageUrl != null,
                            customViewActive = customView != null,
                        )
                    ) {
                        applyNativeControllerChrome(controllerVisible = visibility == View.VISIBLE)
                    }
                }
            )
        }
        applyControllerTheme(pv)
        pv.setPadding(0, 0, 0, barPadding[3])
        // Keep PlayerView underneath toolbar.
        root.addView(pv, 0)
        ensureBufferingSpinner()
        toolbar.bringToFront()
        syncSourcesChip()
        playerView = pv
        exoPlayer = player
        return player
    }

    private fun playNativeSource(
        entry: VideoStreamEntry,
        resumePositionMs: Long,
        playWhenReady: Boolean,
        // True only for same-entry recovery rebuilds (refreshNativeSource):
        // subtitle gate/overrides survive exactly like the manual quality
        // pick, including for transient handoff entries.
        sameEntryRecovery: Boolean = false,
    ) {
        // Captured before currentSource is replaced below: distinguishes
        // a fresh source load from a same-entry rebuild (P0b reset rule).
        val previousSourceId = currentSource?.id
        teardownWebView()
        // Item 237 — detach the exact previous source listener before
        // replacing the installed source (no diagnostics player calls).
        detachNativeSourceListener()
        val player = ensureNativePlayer()
        playerView?.visibility = View.VISIBLE
        // No proactive show here: the spinner is strictly STATE_BUFFERING
        // driven (the callback fires on prepare()), so it can never stick
        // on an instant-READY source or a failed one.
        currentSource = entry
        activeWebPageUrl = null
        // Fresh load, fresh episode: any error-path or watchdog recovery
        // re-prepare lands here, so the next stall is judged from this
        // rebuffer — never from a pre-recovery episode.
        stallWatchdog.reset()
        startStallTicker()
        // Leaving the WebView: its toolbar auto-hide must not survive into
        // Media3, which owns its own controller visibility.
        cancelWebToolbarAutoHide()
        // Same chrome path as the controller listener: header, insets and the
        // Sources chip start consistent in portrait, landscape and fullscreen.
        applyNativeControllerChrome(controllerVisible = !isNativeFullscreen)
        // A new URL starts from Auto: drop any stale manual height override.
        selectedQualityHeight = null
        clearVideoOverride(player)
        // P0b: a DIFFERENT source entry re-arms the one-shot text
        // auto-select and drops stale text overrides naming the previous
        // source's TrackGroups. Same-entry rebuilds (stall refresh via
        // refreshNativeSource) keep both: an explicit user subtitle
        // choice whose group still exists previously survived the
        // re-prepare and must keep surviving. User Off state is encoded
        // in ignoredTextSelectionFlags/disabled types, which clearing
        // overrides never touches, so an explicit Off still wins.
        // Transient handoff entries all share HANDOFF_SOURCE_ID_PREFIX
        // across unrelated Web Page sessions, so a new handoff counts as
        // a fresh source even though the id matches the retired one —
        // unless this load is an explicit same-entry recovery.
        if (!sameEntryRecovery &&
            (previousSourceId != entry.id || entry.id == HANDOFF_SOURCE_ID_PREFIX)
        ) {
            textAutoSelectGate.reset()
            clearTextTrackOverrides(player)
        }

        // Sanitize once, before either factory installs defaults: a
        // malformed value must never reach OkHttp request building.
        val headers = SubtitleHeaderPolicy.sanitizeEntryHeaders(buildMap {
            putAll(entry.headers)
            if (!entry.referer.isNullOrBlank() && !containsKey("Referer")) {
                put("Referer", entry.referer)
            }
            // Hotlink-checked HLS/progress hosts (morencius, abyss): keep an
            // explicit Origin when the extractor set one, else derive it from
            // the referer only for cross-origin requests. Browsers omit Origin
            // on same-origin <video> GETs and some origins (e.g. nekopoirn
            // Teldrive) reject them with HTTP 502.
            if (keys.none { it.equals("Origin", ignoreCase = true) }) {
                entry.referer?.trim()?.takeIf { it.isNotEmpty() }?.let { ref ->
                    if (shouldSynthesizeOriginHeader(entry.url, ref)) {
                        deriveOrigin(ref)?.let { put("Origin", it) }
                    }
                }
            }
            if (!containsKey("User-Agent")) {
                put(
                    "User-Agent",
                    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36",
                )
            }
            if (!containsKey("Cookie")) {
                CookieManager.getInstance().getCookie(entry.url)
                    ?.takeIf { it.isNotBlank() }
                    ?.let { put("Cookie", it) }
            }
        })
        val lowerUrl = entry.url.lowercase()
        // Item 120 scope fix: the bounded parallel range transport (+ 100 MiB
        // LRU disk cache) is STRICTLY for Iwara streams — its synchronous
        // 1 MiB chunk-0 fetch in open() would add multi-second startup/seek
        // delay to every other fast progressive MP4. Non-Iwara progressive
        // HTTP(S) uses plain OkHttp streaming like HLS/DASH (playlists must
        // not be range-sliced); local files stay on DefaultDataSource.
        val isProgressiveHttp = entry.kind == "progressive" &&
            (lowerUrl.startsWith("http://") || lowerUrl.startsWith("https://"))
        val useChunked = isProgressiveHttp &&
            shouldUseRangeChunkedDataSource(entry.url, playlistSourceId)
        chunkedFactory?.closeAll()
        chunkedFactory = null
        val dataSourceFactory: DataSource.Factory =
            if (lowerUrl.startsWith("file://") || lowerUrl.startsWith("content://")) {
                DefaultDataSource.Factory(this)
            } else if (useChunked) {
                // Item 120 — resolution-scaled slow threshold + per-source
                // multi-CDN pre-race nodes ride the factory into the session.
                // Lane B — exclusions carried from the previous load ride
                // along, so a refreshed source never re-selects the mirror
                // the stall was just attributed to.
                val chunked = RangeChunkedDataSourceFactory(
                    policyClientFor(entry, headers, okHttpClientFor(entry.url)),
                    headers,
                    qualityHeight = entry.qualityHeight,
                    fallbackHosts = entry.cdnFallbackHosts,
                    excludedHosts = stallExcludedHosts.toSet(),
                )
                chunkedFactory = chunked
                CacheDataSource.Factory()
                    .setCache(VideoCache.get(this))
                    .setUpstreamDataSourceFactory(chunked)
                    .setFlags(
                        CacheDataSource.FLAG_BLOCK_ON_CACHE or
                            CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR,
                    )
            } else {
                // Per-hop origin policy on the shared transport: entry
                // headers (incl. any stream Cookie) ride same-origin
                // requests only on EVERY hop (initial + redirects, media
                // + subtitle loads alike). Track-specific headers are
                // never applied — Media3 1.5.1 has no per-subtitle header
                // surface, so VideoSubtitleEntry.headers stays storage-only.
                val client = policyClientFor(entry, headers, okHttpClientFor(entry.url))
                OkHttpDataSource.Factory(client).apply {
                    if (headers.isNotEmpty()) {
                        setDefaultRequestProperties(headers)
                    }
                }
            }

        val mediaItemBuilder = MediaItem.Builder()
            .setUri(entry.url)
            .apply {
                resolveMimeType(entry)?.let { setMimeType(it) }
                // Item 154 — defense-in-depth: cached/Dart-supplied sprite VTTs
                // must never reach Media3 either.
                // Item #366 — URL-only sniff/handoff tracks carry no
                // language; infer it once here (real metadata untouched)
                // so both single-default selection and the track popup
                // see a language instead of falling back to "Unknown".
                val dialogueSubtitles = entry.subtitles.filterNot { sub ->
                    SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl(sub.url)
                }.map { sub -> withInferredSubtitleLanguage(sub) }
                if (dialogueSubtitles.isNotEmpty()) {
                    // Single default: only the preferred-language track (else
                    // the first) carries SELECTION_FLAG_DEFAULT — marking
                    // every track default made Media3 pick arbitrarily.
                    val defaultIndex = selectDefaultSubtitleIndex(
                        dialogueSubtitles,
                        sessionSubtitlePreferredLanguage(),
                    )
                    setSubtitleConfigurations(
                        dialogueSubtitles.mapIndexed { index, sub ->
                            MediaItem.SubtitleConfiguration.Builder(Uri.parse(sub.url))
                                .setMimeType(sub.mimeType ?: inferSubtitleMime(sub.url))
                                .apply {
                                    // Normalized language representation:
                                    // Media3 scores an exact preferred-language
                                    // match above a prefix match, so handing it
                                    // the raw tag (`en-US`) could override the
                                    // matcher's single-default choice.
                                    val normalizedLanguage =
                                        normalizeSubtitleLanguageTag(sub.language)
                                    // `und`/unknown codes have no display
                                    // name: setting them would let Media3
                                    // shadow the label fallback below.
                                    if (subtitleLanguageHasDisplayName(normalizedLanguage)) {
                                        setLanguage(normalizedLanguage)
                                    } else if (normalizedLanguage.isEmpty()) {
                                        sub.language?.let { setLanguage(it) }
                                    }
                                    resolveSubtitleLabel(
                                        normalizedLanguage,
                                        sub.label,
                                        sub.url,
                                        index,
                                    )?.let { setLabel(it) }
                                }
                                .setSelectionFlags(
                                    if (index == defaultIndex) C.SELECTION_FLAG_DEFAULT else 0,
                                )
                                .build()
                        }
                    )
                }
            }

        val mediaSource = DefaultMediaSourceFactory(dataSourceFactory)
            .createMediaSource(mediaItemBuilder.build())
        // Item 237 — selection increments the attempt; the load
        // listener attaches to this exact source before prepare so
        // even an initial-manifest failure (no timeline yet) is
        // attributed source-locally. Observation only: no new
        // player/source calls beyond addEventListener.
        val diagAttempt = nativeDiagnostics?.onSourceSelected(
            sources.indexOfFirst { it.id == entry.id }.takeIf { it >= 0 },
            nativeSourceType(entry),
            NativePlaybackRoutes.sanitize(entry.url),
        ) ?: -1
        val loadListener = object : MediaSourceEventListener {
            override fun onLoadError(
                windowIndex: Int,
                mediaPeriodId: MediaSource.MediaPeriodId?,
                loadEventInfo: LoadEventInfo,
                mediaLoadData: MediaLoadData,
                error: IOException,
                wasCanceled: Boolean,
            ) {
                // Stale-attempt / closed data is ignored inside the
                // diagnostics state without touching recovery handling.
                nativeDiagnostics?.onLoadError(
                    diagAttempt,
                    error,
                    mediaLoadData.dataType,
                    mediaLoadData.trackType,
                    loadEventInfo.dataSpec,
                    loadEventInfo.loadDurationMs,
                    wasCanceled,
                )
            }

            override fun onLoadCanceled(
                windowIndex: Int,
                mediaPeriodId: MediaSource.MediaPeriodId?,
                loadEventInfo: LoadEventInfo,
                mediaLoadData: MediaLoadData,
            ) {
                // User cancellation emits nothing (item 237).
                nativeDiagnostics?.onLoadCanceled()
            }
        }
        activeMediaSource = mediaSource
        activeMediaSourceListener = loadListener
        mediaSource.addEventListener(mediaSourceHandler, loadListener)
        player.setMediaSource(mediaSource, resumePositionMs.coerceAtLeast(0L))
        player.playWhenReady = playWhenReady
        applySubtitleTextPreference(player)
        player.prepare()
        refreshQualityMenu()
    }

    /** Re-reads the video heights on offer and updates Quality visibility. */
    private fun updateQualityLevels() {
        val player = exoPlayer
        qualityLevels = if (player != null && activeWebPageUrl == null) {
            VideoQualitySelector.collectLevels(player.currentTracks)
        } else {
            emptyList()
        }
    }

    private fun refreshQualityMenu() {
        updateQualityLevels()
        invalidateOptionsMenu()
    }

    /** Preferred subtitle language carried by the playlist session (null until
     *  the persisted-preference producers land; selection falls back to first). */
    private fun sessionSubtitlePreferredLanguage(): String? =
        VideoPlaylistSessionStore.get(sessionToken)?.subtitlePreferredLanguage

    /**
     * Apply (or clear) the preferred text language in Media3 track
     * selection. Assignment is mandatory on every prepare: a set
     * preference installs the same normalized tag the matcher compares,
     * an unset one clears any stale value from a previous source.
     */
    private fun applySubtitleTextPreference(player: ExoPlayer) {
        val normalized = normalizeSubtitleLanguageTag(sessionSubtitlePreferredLanguage())
        // Never resurrect a language the user turned off: Media3 "None"
        // cleared the preferred language, and restoring it here would let
        // the default selector re-select a matching track on this very
        // prepare despite the ignored-selection-flags off state.
        val restoreLanguage = normalized.isNotEmpty() &&
            !isUserTextOff(player.trackSelectionParameters)
        player.trackSelectionParameters =
            player.trackSelectionParameters.buildUpon().apply {
                if (restoreLanguage) {
                    setPreferredTextLanguage(normalized)
                } else {
                    setPreferredTextLanguages()
                }
            }.build()
    }

    /**
     * P0b — install the one-shot auto-selected text track override, if
     * [planAutoSelectTextTrack] plans one for the current parameters.
     * Marks the shot fired only when an override was actually installed,
     * so a tracks update with no text group yet retries on the next one.
     * Runs on the player listener thread (main), same as every other
     * track-selection write in this Activity.
     */
    private fun maybeAutoSelectTextTrack(tracks: Tracks) {
        val player = exoPlayer ?: return
        val plan = planAutoSelectTextTrack(
            tracks = tracks,
            params = player.trackSelectionParameters,
            preferredLanguage = sessionSubtitlePreferredLanguage(),
            alreadyFired = textAutoSelectGate.isFired(),
        ) ?: return
        textAutoSelectGate.markFired()
        player.trackSelectionParameters =
            player.trackSelectionParameters.buildUpon()
                .setOverrideForType(plan)
                .build()
    }

    private fun clearTextTrackOverrides(player: ExoPlayer) {
        player.trackSelectionParameters =
            player.trackSelectionParameters.buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                .build()
    }

    private fun clearVideoOverride(player: ExoPlayer) {
        player.trackSelectionParameters =
            player.trackSelectionParameters.buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                .build()
    }

    // Item #227 — strictly typed Web Page diagnostics. The payload
    // builder runs ONLY when collection is opted in (lazy lambda), so
    // disabled logging costs one atomic read and builds nothing (no
    // getCookie, no string work). Fields are host-only/enum/int/bool;
    // diagnostics never alter navigation/playback behavior.
    // Item 237 — native diagnostic emission through the same
    // owner+token gate as the Web Page lane, with the separate
    // per-group native budget in the dispatcher.
    private fun emitNativeDiagnostic(
        event: String,
        fields: Map<String, Any?>,
        dedupeKey: String,
        group: NativeDiagnosticBudget.Group,
    ) {
        if (!VideoDiagnosticDispatcher.isCollectionActiveFor(
                diagnosticOwnerId, diagnosticSessionToken,
            )
        ) {
            return
        }
        VideoDiagnosticDispatcher.emitNative(
            event, fields, dedupeKey, group,
            diagnosticSessionToken, diagnosticOwnerId,
        )
    }

    /** Detach the exact installed source listener (swap/web/teardown). */
    private fun detachNativeSourceListener() {
        val source = activeMediaSource
        val listener = activeMediaSourceListener
        activeMediaSource = null
        activeMediaSourceListener = null
        if (source != null && listener != null) {
            runCatching { source.removeEventListener(listener) }
        }
    }

    /**
     * Effective Media3 source type for [entry]: same
     * `Util.inferContentTypeForUriAndMimeType` inputs as
     * `DefaultMediaSourceFactory`, with progressive kinds Media3
     * reports as OTHER resolved from the entry kind.
     */
    private fun nativeSourceType(entry: VideoStreamEntry): String {
        val uri = runCatching { Uri.parse(entry.url) }.getOrNull()
        val contentType = if (uri != null) {
            runCatching {
                Util.inferContentTypeForUriAndMimeType(uri, resolveMimeType(entry))
            }.getOrDefault(C.CONTENT_TYPE_OTHER)
        } else {
            C.CONTENT_TYPE_OTHER
        }
        return NativeLoadMapping.resolveSourceType(contentType, entry.kind)
    }

    private fun emitDiagnostic(
        event: String,
        dedupeKey: String? = null,
        build: () -> Map<String, Any?>,
    ) {
        // Owner+token gate BEFORE building anything: only the active
        // opted-in owner's CURRENT player collects diagnostics — a
        // superseded player of the same owner stops immediately.
        if (!VideoDiagnosticDispatcher.isCollectionActiveFor(
                diagnosticOwnerId, diagnosticSessionToken,
            )
        ) {
            return
        }
        // Pass this instance's stable token + launching owner (never
        // re-sampled): the dispatcher re-checks both at admission
        // and again at delivery.
        VideoDiagnosticDispatcher.emit(
            event, build(), dedupeKey, diagnosticSessionToken, diagnosticOwnerId,
        )
    }

    private fun noteAdBlocked() {
        // Opt-out gate first: no counting (and no summary) while
        // diagnostics are disabled.
        val count = adBlockCounter.noteBlocked(
            VideoDiagnosticDispatcher.isCollectionActiveFor(
                diagnosticOwnerId, diagnosticSessionToken,
            ),
        ) ?: return
        if (count % VideoDiagnosticRateLimiter.AD_BLOCK_SUMMARY_INTERVAL == 0) {
            emitDiagnostic("ad-block-summary", "ad-$count") {
                mapOf<String, Any?>(
                    "blockedCount" to count,
                    "sourceId" to (VideoDiagnosticSanitizer.tokenOf(playlistSourceId) ?: "video"),
                    "extraAdHostsCount" to extraAdHosts.size,
                    "webAllowedHostsCount" to webAllowedHosts.size,
                )
            }
        }
    }

    private fun switchToSource(target: VideoStreamEntry) {
        if (target.id == currentSource?.id && activeWebPageUrl == null) return
        emitDiagnostic("source-switch") {
            mapOf<String, Any?>(
                "sourceId" to (VideoDiagnosticSanitizer.tokenOf(playlistSourceId) ?: "video"),
                "sourceIndex" to sources.indexOf(target),
                "kind" to DiagnosticKind.fromKind(target.kind).label,
                "host" to VideoDiagnosticSanitizer.hostOf(target.url),
            )
        }
        if (hasStartedNativePlayback && !pendingRollback) {
            captureAndEmitProgress(completedOverride = null)
        }
        confirmedPositionMs = exoPlayer?.currentPosition?.coerceAtLeast(0L) ?: 0L
        val wasPlaying = exoPlayer?.playWhenReady ?: true
        switchGeneration++
        pendingRollback = confirmedSource != null && target.isNativePlayable
        pendingQualityRestoreHeight = null
        // A user-driven route change resets per-route stall accounting
        // (but keeps session totals and exclusions) for the new entry.
        stallWatchdog.onRouteChanged(target.id)

        if (target.id != HANDOFF_SOURCE_ID_PREFIX) {
            handoffReturnWebUrl = null
            handoffReturnReferer = null
            handoffReturnWebHeaders = emptyMap()
        }
        if (target.isNativePlayable) {
            playNativeSource(target, confirmedPositionMs, wasPlaying)
        } else {
            openWebFallback(target.url, target.referer, target.headers)
        }
    }

    @SuppressLint("SetJavaScriptEnabled", "ClickableViewAccessibility")
    private fun openWebFallback(
        url: String,
        ref: String?,
        headers: Map<String, String> = emptyMap(),
    ) {
        // Item #246 — a new Web Page hop starts with an empty candidate
        // set and a FRESH scope installed atomically at the top (before
        // any load): stale streams from the previous page/video never
        // carry over, and no in-flight callback from the old client can
        // publish between invalidation and replacement. The transient
        // handoff source from an earlier tap is retired too (sources,
        // rollback target, retry strikes), so expired stream URLs never
        // linger in the Sources menu.
        val handoffScope = NativeHandoffScope(
            sharedActiveProbes = activeHandoffProbeCount,
        )
        replaceHandoffScope(handoffScope)
        retireTransientHandoff()
        // Only http(s) pages may load in the WebView fallback — never
        // javascript:/file:/content: or other schemes from a source list.
        if (!isHttpUrl(url)) {
            Toast.makeText(this, "Unsupported URL", Toast.LENGTH_SHORT).show()
            return
        }
        // Item 237 — accepted Web Page: detach the native source
        // listener and record the web selection (same playback ref).
        detachNativeSourceListener()
        nativeDiagnostics?.onWebSelected(NativePlaybackRoutes.sanitize(url))
        // A stall HOP_FALLBACK (or any error/user hop to the WebView) must
        // not leave the blocked native chunk calls running: cancel them now
        // instead of dripping in the background while the WebView plays.
        // closeAll also bumps the factory generation, so stale prefetch and
        // read callbacks for the dead window fence out instead of
        // repopulating or re-pinning it. Position was already captured by
        // the caller / error path; exclusions carry in stallExcludedHosts.
        chunkedFactory?.closeAll()
        stopProgressTicker()
        stopStallTicker()
        // The WebView has its own loading UX: drop the native episode, keep
        // the session budget for a return to native playback.
        stallWatchdog.reset()
        if (hasStartedNativePlayback && !pendingRollback) {
            captureAndEmitProgress(completedOverride = null)
        }
        exoPlayer?.pause()
        exoPlayer?.let { clearVideoOverride(it) }
        selectedQualityHeight = null
        playerView?.visibility = View.GONE
        setBufferingVisible(false)
        sourcesChip?.visibility = View.GONE
        val ytLoad = resolveYouTubeEmbedLoad(url)
        val effectiveUrl = ytLoad?.url ?: url
        // Chapter Referer wins; a per-entry referer is used only when no
        // chapter referer was supplied. A self-referer is discarded.
        val resolvedRef = resolveWebFallbackReferer(fallbackReferer, ref, url)
        val effectiveRef = ytLoad?.referer ?: resolvedRef
        // Source-wide custom headers only ever ride on the source's own
        // host; third-party embed origins receive the Referer only.
        val effectiveTargetHost = runCatching { java.net.URI(effectiveUrl).host }
            .getOrNull()?.lowercase()
        val effectiveHeaders = webFallbackHeadersForTarget(
            webHeaders, headers, effectiveRef, effectiveUrl, webBaseHost,
            webBaseOrigin,
        )
        webSources = emptyList()
        activeWebPageUrl = effectiveUrl
        activeWebPageReferer = ref
        activeWebPageHeaders = headers
        refreshQualityMenu()

        // Item 320 — fence scanner work from any previous load, then
        // recreate the WebView at nhplayer policy boundaries (see
        // shouldRecreateWebViewForLoad) so no history entry ever
        // crosses between bridge-free wrapper sessions and bridged
        // pages, and Back within a wrapper can only reach that embed.
        webScanGeneration++
        if (shouldRecreateWebViewForLoad(
                activeNhPlayerWrapperBaseUrl,
                effectiveUrl,
                previousBridgeFree = activeBridgeFreePageUrl != null,
            )
        ) {
            webView?.let { old ->
                if (customView != null) {
                    old.webChromeClient?.onHideCustomView()
                }
                cancelPendingSourceScans()
                root.removeView(old)
                old.destroy()
            }
            webView = null
        }

        val wv = webView ?: WebView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
            CookieManager.getInstance().setAcceptCookie(true)
            CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
            val bridge = object {
                @JavascriptInterface
                fun onSourcesScanned(json: String?) {
                    val scanGeneration = webScanGeneration
                    val originBridge = this
                    val parsed = parseWebSourceOptions(json)
                    runOnUiThread {
                        if (activeWebPageUrl == null) return@runOnUiThread
                        if (!isCurrentScanCallback(
                                scanGeneration,
                                webScanGeneration,
                                webSourcesBridge === originBridge,
                            )
                        ) {
                            return@runOnUiThread
                        }
                        webSources = parsed
                        invalidateOptionsMenu()
                        syncSourcesChip()
                    }
                }
            }
            webSourcesBridge = bridge
            addJavascriptInterface(bridge, "KuronWebBridge")
            with(settings) {
                javaScriptEnabled = true
                domStorageEnabled = true
                // Item #242 Fix C parity: sniff (ProxyWebViewHandler),
                // WebViewActivity, and CaptchaWebViewActivity all enable
                // the WebSQL database; embeds expecting it must not see a
                // different storage surface here.
                databaseEnabled = true
                mediaPlaybackRequiresUserGesture = false
                setSupportMultipleWindows(true)
                javaScriptCanOpenWindowsAutomatically = false
                // Embeds commonly mix HTTPS pages with HTTP subresources;
                // COMPATIBILITY keeps blocking the active mixed content
                // HTTPS pages must block while letting passive subresources
                // load. Never ALWAYS_ALLOW.
                mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                userAgentString = userAgentString.replace("; wv", "")
                defaultUserAgent = userAgentString
            }
        }.also {
            root.addView(it, 0)
            webView = it
        }
        // Item #243 Part 2 — cover first creation and instance reuse alike:
        // re-apply the Web Page top inset against current bars/toolbar.
        applyWebPageTopInset()
        // Desktop UA from `network.headers` / the entry wins for
        // non-bypass sources; bypass sources use the bypass-session UA or
        // (when none is stored) the stock WebView UA — never the config
        // desktop UA (Item #242 Fix A, `resolveWebUserAgent`). Otherwise
        // the stock WebView UA captured at creation is restored so a previous
        // hop's custom UA never leaks into an unrelated page (including
        // WebView-to-WebView switches on the reused instance).
        // The stock UA is captured exactly once, at WebView creation
        // (before any custom UA can be applied) — it is never re-captured
        // here, so a stale custom UA can never become the "stock" value.
        val customUa = resolveWebUserAgent(
            webHeaders, headers, webRequiresBypass, webBypassUserAgent,
            bypassUaScopedToSource = isSameSourceHost(
                effectiveTargetHost, webBaseHost,
            ),
        )
        if (customUa != null) {
            wv.settings.userAgentString = customUa
        } else {
            defaultUserAgent?.let { wv.settings.userAgentString = it }
        }
        activeWebUserAgent = wv.settings.userAgentString
        // Cookie rides via the domain-scoped jar, never as a load header —
        // and only ever to the strict `baseUrl` host (`webBaseHost` is the
        // sole authority; null/empty suppresses cookies entirely). Each
        // validated pair is set individually; the raw `Cookie:` header is
        // never passed through.
        val secureSuffix = if (effectiveUrl.startsWith("https://", ignoreCase = true)) {
            "; Secure"
        } else {
            ""
        }
        val cookieManager = CookieManager.getInstance()
        val cookiePairs = acceptedCookiePairs(
            webHeaders, headers, effectiveTargetHost, webBaseHost,
        )
        for (pair in cookiePairs) {
            cookieManager.setCookie(effectiveUrl, pair + secureSuffix)
        }
        wv.visibility = View.VISIBLE
        // Tap the page to toggle the chrome, the way Media3's player surface
        // toggles its controller. Returning false keeps the page's own player
        // controls (play/pause, fullscreen) fully interactive.
        wv.setOnTouchListener { _, event ->
            if (event.actionMasked == MotionEvent.ACTION_UP &&
                shouldAutoHideWebToolbar(
                    webPageActive = activeWebPageUrl != null,
                    customViewActive = customView != null,
                    nativeFullscreen = isNativeFullscreen,
                )
            ) {
                if (toolbar.visibility == View.VISIBLE) {
                    cancelWebToolbarAutoHide()
                    setToolbarVisible(visible = false, animate = false)
                    sourcesChip?.visibility = View.GONE
                    updateNativeHandoffPillVisibility()
                } else {
                    revealWebToolbar()
                }
            }
            false
        }
        val spinner = webProgressBar ?: android.widget.ProgressBar(this).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(spinnerTint())
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                android.view.Gravity.CENTER,
            )
        }.also {
            root.addView(it)
            webProgressBar = it
        }
        spinner.visibility = View.VISIBLE
        // Media3's controller fades in native mode; the WebView page has no
        // controller, so arm the same auto-hide on our toolbar (Source + Quality).
        revealWebToolbar()
        spinner.bringToFront()

        val allowedHosts = buildSet {
            addAll(webAllowedHosts)
            Uri.parse(effectiveUrl).host?.lowercase()?.let { add(it) }
            effectiveRef?.let { Uri.parse(it).host?.lowercase()?.let { host -> add(host) } }
        }
        // Per-page guard: voe.sx-style embeds assign `window.location.href`
        // back to themselves with a token, without checking whether the token
        // is already present. Each WebView page gets a fresh guard.
        val redirectGuard = WebViewRedirectLoopGuard()
        // Item #246 — this client captures [handoffScope] (installed
        // atomically at the top of openWebFallback, before any load):
        // in-flight callbacks from a superseded client are rejected by
        // identity, not just by generation.
        wv.webViewClient = object : WebViewClient() {
            override fun onPageStarted(view: WebView?, pageUrl: String?, favicon: android.graphics.Bitmap?) {
                super.onPageStarted(view, pageUrl, favicon)
                // Item #246 — main-frame navigation invalidates every
                // previously sniffed candidate OF THIS CLIENT (onPageStarted
                // fires for the main frame only); a superseded client's
                // late onPageStarted must not clear the new scope's store.
                invalidateHandoffScope(handoffScope)
                var rejectMismatchedStart = false
                if (synchronized(handoffLock) { activeHandoffScope === handoffScope }) {
                    // Round-2 review defense in depth: POST, history
                    // (Back), and some JS navigations bypass
                    // shouldOverrideUrlLoading, so a cross-policy
                    // document can still COMMIT. Reject it at start —
                    // before onPageFinished would inject anything —
                    // by returning to the previous entry.
                    // Wrapper sessions are exempt (shell base URL).
                    if (pageUrl != null && isHttpUrl(pageUrl) &&
                        shouldBlockCrossPolicyNavigation(
                            currentBridgeFree = activeBridgeFreePageUrl != null,
                            inWrapperSession = activeNhPlayerWrapperBaseUrl != null,
                            targetUrl = pageUrl,
                        )
                    ) {
                        rejectMismatchedStart = true
                    }
                    wrapperAwarePageStartUrl(
                        reportedUrl = pageUrl,
                        currentUrl = activeWebPageUrl,
                        wrapperBaseUrl = activeNhPlayerWrapperBaseUrl,
                    )?.let { activeWebPageUrl = it }
                    // Round-1 review fencing: an in-page main-frame
                    // navigation (no new dispatch) must retire the
                    // previous page's DOM work — pending delayed scans
                    // and published web sources belong to the page that
                    // produced them, and the picker must never click
                    // stale [data-kuron-src] indexes into this page.
                    webScanGeneration++
                    cancelPendingSourceScans()
                    if (webSources.isNotEmpty()) {
                        webSources = emptyList()
                        invalidateOptionsMenu()
                        syncSourcesChip()
                    }
                }
                if (rejectMismatchedStart) {
                    emitDiagnostic("blocked-nav") {
                        mapOf<String, Any?>(
                            "host" to VideoDiagnosticSanitizer.hostOf(pageUrl),
                            "reason" to "bridge-policy-boundary-start",
                            "isRedirect" to false,
                            "isForMainFrame" to true,
                        )
                    }
                    view?.stopLoading()
                    webProgressBar?.visibility = View.GONE
                    // Walk back to the session-policy entry (history
                    // walks terminate at the oldest entry). No
                    // re-dispatch fallback: a dispatch URL whose
                    // classifier disagrees with Chromium's would loop
                    // through openWebFallback forever — stopping the
                    // load and nudging the user is the loop-free exit.
                    if (view?.canGoBack() == true) {
                        view.goBack()
                    } else {
                        showBlockedNavigationToast()
                    }
                    return
                }
                webProgressBar?.visibility = View.VISIBLE
                emitDiagnostic("page-started") {
                    mapOf("host" to VideoDiagnosticSanitizer.hostOf(pageUrl))
                }
            }

            override fun onPageFinished(view: WebView?, pageUrl: String?) {
                super.onPageFinished(view, pageUrl)
                webProgressBar?.visibility = View.GONE
                emitDiagnostic("page-finished") {
                    mapOf("host" to VideoDiagnosticSanitizer.hostOf(pageUrl))
                }
                if (view !== null && view === webView) {
                    // Item 327 Part 2 — anihentai.com episode pages stay
                    // clean like a plain browser load: no popunder shim,
                    // no sources scanner. Native handoff sniffing in
                    // shouldInterceptRequest does not depend on either.
                    if (shouldInjectDomShimsFor(pageUrl, activeWebPageUrl)) {
                        injectPopunderShim(view)
                        injectWebSourcesScanner(view)
                        postSourceScan(800L, view)
                        postSourceScan(2000L, view)
                    }
                }
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: android.webkit.WebResourceError?,
            ) {
                super.onReceivedError(view, request, error)
                if (request?.isForMainFrame == true) {
                    // Typed fields only: numeric errorCode + host. The
                    // free-text description is never logged (may carry
                    // URLs/credentials/markup).
                    emitDiagnostic("received-error") {
                        mapOf<String, Any?>(
                            "errorCode" to (error?.errorCode ?: 0),
                            "host" to VideoDiagnosticSanitizer.hostOf(request.url?.toString()),
                        )
                    }
                    webProgressBar?.visibility = View.GONE
                    Toast.makeText(
                        this@VideoPlayerActivity,
                        error?.description ?: "Failed to load web page",
                        Toast.LENGTH_SHORT,
                    ).show()
                } else {
                    // Subframe/subresource failure (e.g. the nhplayer
                    // iframe document under a wrapper shell): typed
                    // fields only, observation only — never toasts,
                    // never alters loading. Dedupe per host+code AND a
                    // dedicated cap so subresource storms cannot eat
                    // the shared 48-event session budget.
                    val host = VideoDiagnosticSanitizer.hostOf(request?.url?.toString())
                    val code = error?.errorCode ?: 0
                    if (!tryAdmitCountedDiagnostic(
                            subframeSeenKeys,
                            subframeDiagnosticCount,
                            MAX_SUBFRAME_DIAGNOSTICS,
                            "$code|$host",
                        )
                    ) {
                        return
                    }
                    emitDiagnostic("subframe-error", "$code|$host") {
                        mapOf<String, Any?>(
                            "errorCode" to code,
                            "host" to host,
                        )
                    }
                }
            }

            // Item #227 — main-frame HTTP errors only, so favicon/subresource
            // 404s cannot spam the bounded log. Observation only.
            // Subframe HTTP errors (the nhplayer iframe document itself)
            // get their own deduped event so a wrapper shell that
            // finished cleanly while its iframe 403'd is still visible.
            override fun onReceivedHttpError(
                view: WebView?,
                request: WebResourceRequest?,
                errorResponse: WebResourceResponse?,
            ) {
                super.onReceivedHttpError(view, request, errorResponse)
                val status = errorResponse?.statusCode ?: 0
                if (request?.isForMainFrame == true) {
                    emitDiagnostic("http-error") {
                        mapOf<String, Any?>(
                            "statusCode" to status,
                            "host" to VideoDiagnosticSanitizer.hostOf(request.url?.toString()),
                        )
                    }
                } else {
                    val host = VideoDiagnosticSanitizer.hostOf(request?.url?.toString())
                    // Basename only (no query/tokens): pins down which
                    // exact nhplayer endpoint 403'd (player.php vs
                    // player-core-v2.php vs track-play.php).
                    val pathBasename = VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                        request?.url?.toString(),
                    )
                    if (!tryAdmitCountedDiagnostic(
                            subframeSeenKeys,
                            subframeDiagnosticCount,
                            MAX_SUBFRAME_DIAGNOSTICS,
                            "$status|$host|$pathBasename",
                        )
                    ) {
                        return
                    }
                    emitDiagnostic("subframe-http-error", "$status|$host|$pathBasename") {
                        mapOf<String, Any?>(
                            "statusCode" to status,
                            "host" to host,
                            "pathBasename" to pathBasename,
                        )
                    }
                }
            }

            // Item #227 — NEVER bypass an SSL error: log the primary
            // error + sanitized host, then keep the platform default
            // (cancel the load). No proceed() path exists here.
            override fun onReceivedSslError(
                view: WebView?,
                handler: SslErrorHandler?,
                error: SslError?,
            ) {
                emitDiagnostic("ssl-error") {
                    mapOf<String, Any?>(
                        "primaryError" to (error?.primaryError ?: 0),
                        "host" to (VideoDiagnosticSanitizer.hostOf(error?.url)
                            ?: VideoDiagnosticSanitizer.configHostOf(view?.url)),
                    )
                }
                handler?.cancel()
            }

            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): WebResourceResponse? {
                // Sample this client's scope generation at ACTUAL entry,
                // before every filter below: both sniff publishes recheck
                // against it under handoffLock, so a callback that
                // entered before a navigation cannot publish into the
                // next document by adopting its generation.
                val handoffGenerationAtEntry = synchronized(handoffLock) {
                    if (activeHandoffScope === handoffScope) {
                        handoffScope.generation()
                    } else {
                        -1L
                    }
                }
                if (AdBlocker.isStreamAd(
                        request?.url?.toString(),
                        allowedHosts,
                        extraAdHosts,
                        excludeMediaPatterns,
                    )
                ) {
                    noteAdBlocked()
                    return AdBlocker.createEmptyResponse()
                }
                val candidateUrl = request?.url?.toString()
                // Round-4 review: refuse main-frame POST at the initial
                // request (see shouldBlockMainFrameNonGetNavigation) so a 307/308
                // method-preserving redirect cannot smuggle a
                // cross-policy document past both pre-commit gates.
                if (shouldBlockMainFrameNonGetNavigation(
                        request?.isForMainFrame == true,
                        request?.method,
                    )
                ) {
                    emitDiagnostic("blocked-nav") {
                        mapOf<String, Any?>(
                            "host" to VideoDiagnosticSanitizer.hostOf(candidateUrl),
                            "reason" to "main-frame-post",
                            "isRedirect" to (request?.isRedirect ?: false),
                            "isForMainFrame" to true,
                        )
                    }
                    return AdBlocker.createEmptyResponse()
                }
                // Round-3 review pre-commit gate: shouldInterceptRequest
                // runs BEFORE the main-frame document is served (and
                // also covers POST main-frame requests that bypass
                // shouldOverrideUrlLoading). A cross-policy main-frame
                // document is refused with an empty response here so
                // it never executes in this WebView; the
                // onPageStarted rejection remains as backstop. The
                // native handoff sniff below is unaffected for
                // same-policy requests.
                if (request?.isForMainFrame == true && candidateUrl != null &&
                    isHttpUrl(candidateUrl) &&
                    shouldBlockCrossPolicyNavigation(
                        currentBridgeFree = activeBridgeFreePageUrl != null,
                        inWrapperSession = activeNhPlayerWrapperBaseUrl != null,
                        targetUrl = candidateUrl,
                    )
                ) {
                    emitDiagnostic("blocked-nav") {
                        mapOf<String, Any?>(
                            "host" to VideoDiagnosticSanitizer.hostOf(candidateUrl),
                            "reason" to "bridge-policy-boundary-intercept",
                            "isRedirect" to request.isRedirect,
                            "isForMainFrame" to true,
                        )
                    }
                    return AdBlocker.createEmptyResponse()
                }
                // Item #246 / #283 — sniff a handoff candidate WITHOUT consuming
                // the request (super below lets the page keep playing).
                if (candidateUrl != null &&
                    nativeHandoffStreamKind(candidateUrl) != null
                ) {
                    val reqHeaders = request.requestHeaders
                    val referer = reqHeaders?.entries
                        ?.firstOrNull { it.key.equals("Referer", ignoreCase = true) }
                        ?.value
                    val ua = reqHeaders?.entries
                        ?.firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
                        ?.value
                    noteNativeHandoffCandidate(
                        scope = handoffScope,
                        url = candidateUrl,
                        referer = referer,
                        userAgent = ua,
                        allowedHosts = allowedHosts,
                        capturedGeneration = handoffGenerationAtEntry,
                    )
                }
                // Dialogue subtitle sniff for the same native handoff:
                // observe-only (super below lets the page keep playing),
                // same guards as the media sniff above (ad-blocked hosts
                // already returned empty). Uses the entry-captured
                // generation token; candidate rules are
                // ProxyWebViewHandler's — no duplicated regex/allowlist here.
                if (candidateUrl != null) {
                    noteHandoffSubtitleCandidate(
                        scope = handoffScope,
                        url = candidateUrl,
                        method = request?.method,
                        isForMainFrame = request?.isForMainFrame == true,
                        capturedGeneration = handoffGenerationAtEntry,
                    )
                }
                return super.shouldInterceptRequest(view, request)
            }

            override fun shouldOverrideUrlLoading(
                view: WebView?,
                request: WebResourceRequest?,
            ): Boolean {
                val target = request?.url ?: return true
                val scheme = target.scheme?.lowercase()
                if (scheme != "http" && scheme != "https") {
                    // Scheme label only — never the target payload.
                    emitDiagnostic("blocked-nav") {
                        mapOf<String, Any?>(
                            "host" to null,
                            "scheme" to VideoDiagnosticSanitizer.schemeLabelOf(scheme),
                            "reason" to "non-http-scheme",
                            "isRedirect" to request.isRedirect,
                            "isForMainFrame" to request.isForMainFrame,
                        )
                    }
                    return true
                }
                if (AdBlocker.isStreamAd(target.toString(), allowedHosts, extraAdHosts, excludeMediaPatterns)) {
                    noteAdBlocked()
                    return true
                }
                // Popunder/ad tabs must never hijack the main frame: only
                // allow-listed video hosts (or their subdomains) may drive
                // top-level navigation.
                if (request.isForMainFrame && allowedHosts.isNotEmpty() &&
                    !isHostAllowed(target.host, allowedHosts)
                ) {
                    emitDiagnostic("blocked-nav") {
                        mapOf<String, Any?>(
                            "host" to VideoDiagnosticSanitizer.hostOf(target.toString()),
                            "reason" to "outside-web-allowed-hosts",
                            "isRedirect" to request.isRedirect,
                            "isForMainFrame" to true,
                        )
                    }
                    // Blocked popunder/ad bounce: hide the spinner or it
                    // spins forever on a page that will never commit, and
                    // nudge once (throttled) instead of toasting per bounce.
                    webProgressBar?.visibility = View.GONE
                    showBlockedNavigationToast()
                    return true
                }
                // Round-1 review: bridge policy flips only at dispatch
                // (openWebFallback recreates the WebView). A same-session
                // main-frame transition across that boundary (redirect
                // chain, link click, Back commit) would inherit the
                // wrong policy — block it before commit. Same-policy
                // navigations and the nhplayer wrapper shell pass.
                if (request.isForMainFrame &&
                    shouldBlockCrossPolicyNavigation(
                        currentBridgeFree = activeBridgeFreePageUrl != null,
                        inWrapperSession = activeNhPlayerWrapperBaseUrl != null,
                        targetUrl = target.toString(),
                    )
                ) {
                    emitDiagnostic("blocked-nav") {
                        mapOf<String, Any?>(
                            "host" to VideoDiagnosticSanitizer.hostOf(target.toString()),
                            "reason" to "bridge-policy-boundary",
                            "isRedirect" to request.isRedirect,
                            "isForMainFrame" to true,
                        )
                    }
                    webProgressBar?.visibility = View.GONE
                    showBlockedNavigationToast()
                    return true
                }
                // Loop detection only sees main-frame navigations: subframes
                // and XHRs cycle legitimately and must not trip the guard.
                if (request.isForMainFrame && redirectGuard.shouldBreak(target.toString())) {
                    emitDiagnostic("blocked-nav") {
                        mapOf<String, Any?>(
                            "host" to VideoDiagnosticSanitizer.hostOf(target.toString()),
                            "reason" to "redirect-loop",
                            "isRedirect" to request.isRedirect,
                            "isForMainFrame" to true,
                        )
                    }
                    view?.stopLoading()
                    Toast.makeText(
                        this@VideoPlayerActivity,
                        "Redirect loop blocked — pick another source",
                        Toast.LENGTH_SHORT,
                    ).show()
                    if (!isFinishing && !isDestroyed) showSourcesDialog()
                    return true
                }
                // Allowed navigations: main-frame only (subresources never
                // reach here per-request, and onPageStarted covers commits);
                // the limiter de-duplicates repeats.
                if (request.isForMainFrame) {
                    emitDiagnostic("allowed-nav") {
                        mapOf<String, Any?>(
                            "host" to VideoDiagnosticSanitizer.hostOf(target.toString()),
                            "isRedirect" to request.isRedirect,
                            "isForMainFrame" to true,
                        )
                    }
                }
                return false
            }
        }
        wv.webChromeClient = object : WebChromeClient() {
            // Structured-only page-console diagnostics: ERROR/WARNING
            // only, gated BEFORE the message text is read, and the
            // payload never carries free text at all — only level,
            // strict source host, line, and allow-listed classifiers
            // (JS error class / net-error code / HTTP status) derived
            // from the text inside the gate-checked lambda. Returning
            // true also keeps Chromium's own logcat copy of the raw
            // message out of the device log. Observation only.
            override fun onConsoleMessage(
                consoleMessage: android.webkit.ConsoleMessage?,
            ): Boolean {
                val level = consoleMessage?.messageLevel()
                if (level != android.webkit.ConsoleMessage.MessageLevel.ERROR &&
                    level != android.webkit.ConsoleMessage.MessageLevel.WARNING
                ) {
                    return true
                }
                if (consoleMessage == null ||
                    !VideoDiagnosticDispatcher.isCollectionActiveFor(
                        diagnosticOwnerId, diagnosticSessionToken,
                    )
                ) {
                    return true
                }
                val classifiers = VideoDiagnosticSanitizer.consoleClassifiersOf(
                    consoleMessage.message(),
                )
                val levelLabel = if (
                    level == android.webkit.ConsoleMessage.MessageLevel.ERROR
                ) {
                    "error"
                } else {
                    "warning"
                }
                val sourceHost = VideoDiagnosticSanitizer.hostOf(
                    consoleMessage.sourceId(),
                )
                val line = consoleMessage.lineNumber().coerceAtLeast(0)
                // Dedicated cap, counted only after gate+dedupe:
                // console storms must not starve the shared session
                // budget (launch/nav/errors come first).
                val dedupeKey =
                    "$sourceHost|$levelLabel|${classifiers.errorClass}|" +
                        "${classifiers.netError}|${classifiers.httpStatus}"
                if (!tryAdmitCountedDiagnostic(
                        consoleSeenKeys,
                        consoleDiagnosticCount,
                        MAX_CONSOLE_DIAGNOSTICS,
                        dedupeKey,
                    )
                ) {
                    return true
                }
                emitDiagnostic("console-message", dedupeKey) {
                    mapOf<String, Any?>(
                        "level" to levelLabel,
                        "sourceHost" to sourceHost,
                        "line" to line,
                        "errorClass" to classifiers.errorClass,
                        "netError" to classifiers.netError,
                        "httpStatus" to classifiers.httpStatus,
                        "sourceId" to (VideoDiagnosticSanitizer.tokenOf(playlistSourceId) ?: "video"),
                    )
                }
                return true
            }

            // Popunders blocked: with no window to attach, `window.open`
            // returns null and its fallback `location.href` overwrite is
            // caught by the main-frame allow-list above.
            override fun onCreateWindow(
                view: WebView?,
                isDialog: Boolean,
                isUserGesture: Boolean,
                resultMsg: android.os.Message?,
            ): Boolean = false

            override fun onShowCustomView(view: View?, callback: CustomViewCallback?) {
                if (customView != null) {
                    callback?.onCustomViewHidden()
                    return
                }
                customView = view
                customViewCallback = callback
                wv.visibility = View.GONE
                setToolbarVisible(visible = false, animate = false)
                updateNativeHandoffPillVisibility()
                applyOrientationPreference()
                if (view != null) {
                    root.addView(
                        view,
                        FrameLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT,
                        ),
                    )
                    @Suppress("DEPRECATION")
                    view.systemUiVisibility = (
                        View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                            or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                            or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                            or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                            or View.SYSTEM_UI_FLAG_FULLSCREEN
                            or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                        )
                }
            }

            override fun onHideCustomView() {
                customViewCallback?.onCustomViewHidden()
                customViewCallback = null
                customView?.let { root.removeView(it) }
                customView = null
                // The fullscreen page is gone: drop toolbar auto-hide and
                // delayed scanner passes queued while it was up, then
                // restore the normal WebView chrome (which re-arms its own
                // auto-hide) so nothing fires into the restored view.
                cancelWebToolbarAutoHide()
                cancelPendingSourceScans()
                revealWebToolbar()
                wv.visibility = View.VISIBLE
                // Item #243 Part 2 — fullscreen consumed the insets path;
                // restore the Web Page top inset for the returned page.
                applyWebPageTopInset()
                updateNativeHandoffPillVisibility()
                applyOrientationPreference()
            }
        }

        // Item 320 — nhplayer wrapper loads run bridge-free (the sandboxed
        // script document must not reach KuronWebBridge) and remember
        // their shell base so the synthetic main-frame start preserves
        // the logical embed target; every other load restores both.
        val exposeBridge = shouldExposeWebSourcesBridge(effectiveUrl)
        activeNhPlayerWrapperBaseUrl = null
        activeBridgeFreePageUrl = effectiveUrl.takeIf { !exposeBridge }
        webSourcesBridge?.let { bridge ->
            if (exposeBridge) {
                wv.addJavascriptInterface(bridge, "KuronWebBridge")
            } else {
                wv.removeJavascriptInterface("KuronWebBridge")
            }
        }
        if (shouldWrapEmbedInIframe(effectiveUrl)) {
            // Frame-busting embed (LK21 `player.abyssplayer.com` redirects a
            // top-level load to `https://abyss.to/`): host it inside a
            // same-origin wrapper page so `top.location !== self.location`
            // and the guard never fires. `loadDataWithBaseURL` cannot send
            // arbitrary request headers (UA/cookies above are already
            // applied WebView-wide), so the shell's `<meta name="referrer"
            // content="origin">` lets the iframe present the wrapper base
            // origin (chapter referer origin when valid, else the embed's
            // own) as its Referer. Exception: `nhplayer.com/v/...` mirrors
            // AniHentai's live no-referrer iframe — its shell carries
            // `no-referrer` (meta + `referrerpolicy`) instead, so no
            // cross-origin Referer rides the wrapped load.
            val baseUrl = wrapperBaseUrl(effectiveUrl, effectiveRef).ifEmpty { null }
            if (isNhPlayerEmbedUrl(effectiveUrl)) {
                activeNhPlayerWrapperBaseUrl = baseUrl
            }
            wv.loadDataWithBaseURL(
                baseUrl,
                buildEmbedIframeShell(effectiveUrl),
                "text/html",
                "utf-8",
                null,
            )
        } else if (effectiveHeaders.isEmpty()) {
            wv.loadUrl(effectiveUrl)
        } else {
            wv.loadUrl(effectiveUrl, effectiveHeaders)
        }
        // Item #227 — launch/fallback-hop diagnostic. Lazy builder:
        // when collection is disabled, NOTHING here runs (no getCookie,
        // no payload construction). Typed fields only; cookie presence
        // is a boolean, never a value.
        emitDiagnostic("launch") {
            mapOf<String, Any?>(
                "sourceId" to (VideoDiagnosticSanitizer.tokenOf(playlistSourceId) ?: "video"),
                "host" to VideoDiagnosticSanitizer.hostOf(effectiveUrl),
                "webBaseHost" to VideoDiagnosticSanitizer.configHostOf(webBaseHost),
                "webBaseOrigin" to VideoDiagnosticSanitizer.originOf(webBaseOrigin),
                "webAllowedHosts" to allowedHosts.sorted().take(8)
                    .mapNotNull { VideoDiagnosticSanitizer.configHostOf(it) },
                "fallbackRefererHost" to VideoDiagnosticSanitizer.configHostOf(effectiveRef),
                "headerKeys" to VideoDiagnosticSanitizer.headerKeys(effectiveHeaders.keys),
                "sensitiveHeaderKeyCount" to VideoDiagnosticSanitizer.sensitiveHeaderKeyCount(
                    effectiveHeaders.keys,
                ),
                "hasCookies" to (cookiePairs.isNotEmpty() ||
                    cookieManager.getCookie(effectiveUrl) != null),
            )
        }
    }

    /** Throttled hint when a main-frame navigation is blocked. */
    private fun showBlockedNavigationToast() {
        val now = System.currentTimeMillis()
        if (!shouldShowBlockedToast(now, lastBlockedNavToastMs)) return
        lastBlockedNavToastMs = now
        Toast.makeText(
            this@VideoPlayerActivity,
            "Blocked navigation outside video hosts",
            Toast.LENGTH_SHORT,
        ).show()
    }

    private fun toggleNativeFullscreen(enter: Boolean) {
        isNativeFullscreen = enter
        // Item 154 — fullscreen hides the header/controller together; keep the
        // floating Sources pill hidden until a tap restores both.
        nativeControllerVisible = !enter
        if (enter) {
            setToolbarVisible(visible = false, animate = false)
            applyImmersiveChrome()
            applyOrientationPreference()
            updateSourcesChipVisibility()
        } else {
            setToolbarVisible(visible = true, animate = false)
            if (activeWebPageUrl != null) revealWebToolbar()
            applyVisibleChrome()
            applyOrientationPreference()
            updateSourcesChipVisibility()
        }
    }

    /** Single writer for `requestedOrientation` so the lock state is never bypassed. */
    private fun applyOrientationPreference() {
        requestedOrientation = resolveRequestedOrientation(
            orientationLocked = orientationLocked,
            fullscreenVideoActive = isNativeFullscreen || customView != null,
            orientationMode = currentOrientationMode(),
        )
    }

    /**
     * Tint Media3's default controller (Item 208): played/scrubber in the
     * theme primary; buttons/text in the header text color, legible over
     * Media3's dark bottom scrim in every theme.
     */
    private fun applyControllerTheme(pv: PlayerView) {
        // Item 208 (Codex fix) — only Light theme replaces Media3's own
        // backdrop: the full-screen exo_controls_background dim
        // (@color/exo_black_opacity_60) is cleared and exo_bottom_bar gets
        // the theme-surface gradient (strong at the bar, fading upward), so
        // dark onSurface icons/time labels sit over a bright scrim instead
        // of the black dim. Dark themes keep Media3 treatment untouched.
        val lightScrim = isLightSurfaceTheme()
        if (lightScrim) {
            val surface = tc("surface")
            pv.findViewById<View>(androidx.media3.ui.R.id.exo_controls_background)
                ?.background = null
            // Crisp 3-stop backdrop (250 -> 240 -> 215) behind the whole
            // bottom bar AND the progress area at its top: exo_progress
            // sits at the transparent end of a fading gradient, where a
            // dark seekbar could vanish on dark footage. Same gradient
            // instance shape per view (top stop = SEEKER_SCRIM_ALPHA).
            fun bottomScrim(): GradientDrawable = GradientDrawable(
                GradientDrawable.Orientation.BOTTOM_TOP,
                intArrayOf(
                    withAlpha(surface, 250),
                    withAlpha(surface, 240),
                    withAlpha(surface, SEEKER_SCRIM_ALPHA),
                ),
            )
            pv.findViewById<View>(androidx.media3.ui.R.id.exo_bottom_bar)?.background =
                bottomScrim()
            pv.findViewById<View>(androidx.media3.ui.R.id.exo_progress_placeholder)
                ?.background = bottomScrim()
            pv.findViewById<View>(androidx.media3.ui.R.id.exo_progress)?.background =
                bottomScrim()
            // Center transport glyphs float on raw video once the dim is
            // cleared: give each a circular surface pill (~225 alpha) so
            // dark onSurface glyphs stay legible on black AND white frames
            // without dimming the whole frame.
            val centerIds = intArrayOf(
                androidx.media3.ui.R.id.exo_prev,
                androidx.media3.ui.R.id.exo_rew_with_amount,
                androidx.media3.ui.R.id.exo_play_pause,
                androidx.media3.ui.R.id.exo_ffwd_with_amount,
                androidx.media3.ui.R.id.exo_next,
            )
            for (id in centerIds) {
                pv.findViewById<View>(id)?.background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(withAlpha(surface, 225))
                }
            }
            // Rew/ffwd are Buttons (amount text + glyph), not ImageViews:
            // tint text and compound glyph to match the other center icons.
            for (id in intArrayOf(
                androidx.media3.ui.R.id.exo_rew_with_amount,
                androidx.media3.ui.R.id.exo_ffwd_with_amount,
            )) {
                (pv.findViewById<View>(id) as? TextView)?.apply {
                    setTextColor(headerTextColor())
                    // Media3 1.5.1 draws rew/ffwd glyphs as android:foreground,
                    // NOT compound drawables: tint the foreground (and any
                    // compound glyph) so arrows match the amount text.
                    foreground?.mutate()?.setTint(headerTextColor())
                    for (drawable in compoundDrawables) {
                        drawable?.mutate()?.setTint(headerTextColor())
                    }
                }
            }
        }
        // Seekbar: dark themes keep primary over Media3 dim; light scrim
        // keeps primary only with reliable contrast (see companion).
        val playedColor = seekbarPlayedColor(
            primary = tc("primary"),
            surface = tc("surface"),
            onSurface = tc("onSurface"),
            lightScrim = lightScrim,
        )
        (pv.findViewById<View>(androidx.media3.ui.R.id.exo_progress) as? DefaultTimeBar)?.apply {
            setPlayedColor(playedColor)
            setScrubberColor(playedColor)
            setUnplayedColor(withAlpha(headerTextColor(), 70))
            setBufferedColor(withAlpha(headerTextColor(), 120))
        }
        val buttonIds = listOf(
            androidx.media3.ui.R.id.exo_play_pause,
            androidx.media3.ui.R.id.exo_prev,
            androidx.media3.ui.R.id.exo_next,
            androidx.media3.ui.R.id.exo_fullscreen,
            androidx.media3.ui.R.id.exo_settings,
            androidx.media3.ui.R.id.exo_subtitle,
        )
        for (id in buttonIds) {
            (pv.findViewById<View>(id) as? ImageView)?.setColorFilter(headerTextColor())
        }
        val textIds = listOf(
            androidx.media3.ui.R.id.exo_position,
            androidx.media3.ui.R.id.exo_duration,
        )
        for (id in textIds) {
            (pv.findViewById<View>(id) as? TextView)?.setTextColor(headerTextColor())
        }
    }

    /** Immersive chrome: no system bars, video content runs edge-to-edge. */
    private fun applyImmersiveChrome() {
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = (
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_FULLSCREEN
                or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
        )
        // Codex fix — appearance helper runs AFTER the legacy flag write:
        // systemUiVisibility assignment zeroes LIGHT_STATUS_BAR, and on
        // API < 30 WindowCompat toggles that same flag, so calling last
        // is what preserves it.
        updateSystemBarAppearance(chromeVisible = false)
    }

    /** Visible chrome: system bars are back; insets re-pad the toolbar. */
    private fun applyVisibleChrome() {
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_VISIBLE
        // Codex fix — helper AFTER the legacy write above (which zeroes
        // SYSTEM_UI_FLAG_LIGHT_STATUS_BAR). On API < 30 WindowCompat sets
        // that flag itself; ordering last keeps dark status icons intact
        // in Light Theme on both API paths.
        updateSystemBarAppearance(
            chromeVisible = ::toolbar.isInitialized && toolbar.visibility == View.VISIBLE,
        )
    }

    /** Cancel any in-flight header animation and restore resting alpha/translation. */
    private fun cancelToolbarAnimation() {
        // Bump first: cancel() can run the stale end-action synchronously,
        // and the generation guard inside it must already reject it.
        toolbarAnimationGeneration++
        toolbarAnimator?.cancel()
        toolbarAnimator = null
        if (::toolbar.isInitialized) {
            toolbar.alpha = 1f
            toolbar.translationY = 0f
        }
    }

    /** Slide distance for the header: its laid-out height, measured once if never laid out. */
    private fun toolbarSlideDistancePx(): Float {
        val laidOut = toolbar.height.takeIf { it > 0 } ?: toolbar.measuredHeight.takeIf { it > 0 }
        if (laidOut != null) return laidOut.toFloat()
        toolbar.measure(
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        return toolbar.measuredHeight.toFloat()
    }

    /**
     * Show/hide the header. Animated transitions mirror Media3's bottom bar:
     * 250 ms alpha + translationY (render-thread properties only, no
     * relayout per frame), `GONE` only when the hide ends, previous animator
     * cancelled first so rapid taps reverse from current alpha/offset
     * instead of jumping. Instant transitions (rotation, fullscreen,
     * WebView chrome) cancel any in-flight animation and reset props so a
     * faded-out header can never stick.
     */
    private fun setToolbarVisible(visible: Boolean, animate: Boolean) {
        if (!::toolbar.isInitialized) return
        // System-bar icons track chrome visibility even on the
        // duplicate-state early returns below (light theme only).
        updateSystemBarAppearance(chromeVisible = visible)
        if (!animate) {
            cancelToolbarAnimation()
            toolbar.visibility = if (visible) View.VISIBLE else View.GONE
            if (visible) toolbar.bringToFront()
            return
        }
        val wasVisible = toolbar.visibility == View.VISIBLE
        val inFlight = toolbarAnimator != null
        if (!visible && !wasVisible && !inFlight) {
            toolbar.alpha = 1f
            toolbar.translationY = 0f
            return
        }
        if (visible && wasVisible && !inFlight) {
            toolbar.alpha = 1f
            toolbar.translationY = 0f
            return
        }
        val slidePx = toolbarSlideDistancePx()
        val generation = ++toolbarAnimationGeneration
        toolbarAnimator?.cancel()
        toolbarAnimator = null
        if (visible) {
            toolbar.visibility = View.VISIBLE
            toolbar.bringToFront()
            if (!inFlight) {
                toolbar.alpha = 0f
                toolbar.translationY = -slidePx
            }
        }
        val animator = toolbar.animate()
            .alpha(if (visible) 1f else 0f)
            .translationY(if (visible) 0f else -slidePx)
            // Public platform equivalents of LinearOutSlowIn (show) and
            // FastOutSlowIn (hide) with identical cubic control points.
            // The androidx interpolator classes extend the package-private
            // LookupTableInterpolator; after D8/R8 processing this callsite
            // gained a direct access to it and crashed with
            // IllegalAccessError on controller visibility changes (item 236).
            .setInterpolator(
                if (visible) PathInterpolator(0f, 0f, 0.2f, 1f)
                else PathInterpolator(0.4f, 0f, 0.2f, 1f),
            )
            .setDuration(TOOLBAR_ANIMATION_MS)
            .withEndAction {
                if (generation == toolbarAnimationGeneration) {
                    toolbarAnimator = null
                    if (!visible) toolbar.visibility = View.GONE
                    toolbar.alpha = 1f
                    toolbar.translationY = 0f
                }
            }
        toolbarAnimator = animator
        animator.start()
    }

    /**
     * Native-only: Media3's controller is the single source of truth for the
     * app header. Showing the controller restores the header, the status bar
     * and the system-bar insets so nothing draws over it; hiding it re-applies
     * immersive chrome only where that is the steady state. Sources is always
     * derived from the resulting toolbar/controller visibility, never set on
     * its own — a hidden controller keeps the floating chip hidden too.
     */
    private fun applyNativeControllerChrome(controllerVisible: Boolean) {
        nativeControllerVisible = controllerVisible
        // Animated like Media3's bottom bar (250 ms alpha + slide); the
        // instant VISIBLE/GONE here was the pop out of sync with it.
        // Item 208 — overlay only: no root padding or system-bar change on
        // toggle, so the full-bleed surface never re-letterboxes. System
        // bars are owned by fullscreen/orientation transitions instead;
        // in landscape they stay hidden and the header overlays the video.
        setToolbarVisible(visible = controllerVisible, animate = true)
        if (controllerVisible) {
            toolbar.bringToFront()
        }
        updateSourcesChipVisibility()
    }

    /**
     * Item 107 — shared landscape/portrait chrome path. Rotation
     * ([onConfigurationChanged]) and cold-start landscape ([onCreate]) both
     * funnel here so the toolbar can never be stuck VISIBLE with no hide path.
     * A user orientation lock does not change chrome visibility: it only
     * freezes rotation via [applyOrientationPreference].
     */
    private fun applyOrientationChrome(isLandscape: Boolean) {
        if (isLandscape) {
            if (activeWebPageUrl == null) nativeControllerVisible = false
            setToolbarVisible(visible = false, animate = false)
            applyImmersiveChrome()
            updateSourcesChipVisibility()
            updateNativeHandoffPillVisibility()
        } else if (!isNativeFullscreen) {
            if (activeWebPageUrl == null) nativeControllerVisible = true
            setToolbarVisible(visible = true, animate = false)
            if (activeWebPageUrl != null) revealWebToolbar()
            applyVisibleChrome()
            updateSourcesChipVisibility()
            updateNativeHandoffPillVisibility()
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (customView != null) return
        applyOrientationChrome(
            isLandscape = newConfig.orientation == Configuration.ORIENTATION_LANDSCAPE,
        )
    }

    /**
     * Neutralizes `window.open` popunders on the fallback page: with no new
     * window, ad scripts cannot smuggle navigation into a background tab and
     * their `location.href` fallback on the main frame is caught by the
     * allow-list in `shouldOverrideUrlLoading`. Runs in the page context, so
     * late-loading scripts are covered by the delayed re-injections.
     */
    private fun injectPopunderShim(view: WebView?) {
        view?.evaluateJavascript(
            "(function(){try{if(window.__kuronNoPopunder)return;window.__kuronNoPopunder=true;window.open=function(){return null;};}catch(_){}})();",
            null,
        )
    }

    private fun injectWebSourcesScanner(view: WebView?) {
        val stripSelectorLiteral = org.json.JSONObject.quote(
            webSourceStripSelector ?: DEFAULT_WEB_SOURCE_STRIP_SELECTOR,
        )
        val hostPatternLiteral = org.json.JSONObject.quote(
            buildWebSourceHostRegexPattern(webSourceHostKeywords),
        )
        val js = """
            (function() {
              try {
                if (typeof KuronWebBridge === 'undefined') return;
                var hostRe = new RegExp($hostPatternLiteral, 'i');
                var resRe = /\b(2160p|1080p|720p|480p|360p)\b/i;
                var strip = null;
                try {
                  strip = document.querySelector($stripSelectorLiteral);
                } catch (_) {}
                if (strip && strip.getAttribute('data-kuron-scanned') === '1') strip = null;
                var candidates = strip ? [] : Array.from(document.querySelectorAll('div, ul, nav, footer, section'));
                for (var i = 0; i < candidates.length; i++) {
                  var el = candidates[i];
                  if (el.getAttribute('data-kuron-scanned') === '1') continue;
                  if (el.querySelector('video, iframe')) continue;
                  var txt = (el.innerText || '').trim();
                  if (!txt || txt.length > 500) continue;
                  var rect = el.getBoundingClientRect();
                  if (rect.height <= 0 || rect.height > 180) continue;
                  if ((hostRe.test(txt) && resRe.test(txt)) ||
                      ((txt.match(new RegExp(hostRe.source, 'gi')) || []).length >= 2) ||
                      ((txt.match(new RegExp(resRe.source, 'gi')) || []).length >= 2)) {
                    strip = el;
                    break;
                  }
                }
                if (!strip) return;
                var rawBtns = Array.from(strip.querySelectorAll('a, button, li, [role="button"], span, div')).filter(function(b) {
                  if (b.children.length > 2) return false;
                  if (b.querySelector('a, button, [role="button"]')) return false;
                  var t = (b.innerText || '').trim();
                  return t.length > 0 && t.length <= 28 && (hostRe.test(t) || resRe.test(t));
                });
                var btns = rawBtns.filter(function(b) {
                  return !rawBtns.some(function(other) { return other !== b && b.contains(other); });
                });
                if (!btns.length) return;
                var out = [];
                var currentHost = '';
                var hostUsed = false;
                var lastHostEl = null;
                function isSelected(node) {
                  var cls = (node.className || '') + ' ' + (node.getAttribute('aria-selected') || '');
                  var bg = window.getComputedStyle(node).backgroundColor || '';
                  return /active|selected|current|true/i.test(cls) || /255,\s*(87|99|112|67)/.test(bg);
                }
                for (var j = 0; j < btns.length; j++) {
                  var btn = btns[j];
                  var label = (btn.innerText || '').trim();
                  if (hostRe.test(label) && !resRe.test(label)) {
                    if (currentHost && !hostUsed && lastHostEl) {
                      lastHostEl.setAttribute('data-kuron-src', String(out.length));
                      out.push({ index: out.length, label: currentHost, selected: isSelected(lastHostEl) });
                    }
                    currentHost = label;
                    hostUsed = false;
                    lastHostEl = btn;
                    continue;
                  }
                  hostUsed = true;
                  var display = (currentHost && resRe.test(label)) ? (currentHost + ' • ' + label) : label;
                  btn.setAttribute('data-kuron-src', String(out.length));
                  out.push({ index: out.length, label: display, selected: isSelected(btn) });
                }
                if (currentHost && !hostUsed && lastHostEl) {
                  lastHostEl.setAttribute('data-kuron-src', String(out.length));
                  out.push({ index: out.length, label: currentHost, selected: isSelected(lastHostEl) });
                }
                if (out.length > 0) {
                  strip.setAttribute('data-kuron-scanned', '1');
                  strip.style.setProperty('display', 'none', 'important');
                  KuronWebBridge.onSourcesScanned(JSON.stringify(out));
                }
              } catch (_) {}
            })();
        """.trimIndent()
        view?.evaluateJavascript(js, null)
    }

    private fun showSourcesDialog() {
        val options = mutableListOf<Pair<String, () -> Unit>>()
        var checkedIndex = -1
        for (entry in sources) {
            val label = VideoQualitySelector.formatSourceLabel(entry.label, entry.qualityHeight)
            if (activeWebPageUrl == null && entry.id == currentSource?.id) {
                checkedIndex = options.size
            }
            options.add(label to { switchToSource(entry) })
        }
        // Round-1 review: capture the scan generation + page this
        // picker was built from; a navigation since then clears
        // webSources and bumps the generation, fencing stale clicks.
        val pickerScanGeneration = webScanGeneration
        val pickerPageUrl = activeWebPageUrl
        for (webOpt in webSources) {
            if (activeWebPageUrl != null && webOpt.selected && checkedIndex < 0) {
                checkedIndex = options.size
            }
            options.add(
                webOpt.label to {
                    if (webScanGeneration == pickerScanGeneration &&
                        activeWebPageUrl == pickerPageUrl &&
                        shouldInjectDomShims(activeWebPageUrl)
                    ) {
                        val idx = webOpt.index
                        if (!webOpt.selected) {
                            // Checked row: true no-op — no JS dispatched, so
                            // site handlers cannot reload the active stream
                            // and candidates/subtitles stay untouched.
                            //
                            // Other rows are serialized: at most one switch
                            // attempt in flight (a tap during one is ignored
                            // until it settles). Claim the attempt, confirm
                            // the target exists BEFORE any state transition
                            // (read-only JS), then run the boundary atomically
                            // under handoffLock (snapshot prior stores +
                            // fence state, invalidate = bump + clear + hide
                            // pill, install pending fence) BEFORE the click
                            // dispatch can make the new stream issue
                            // requests. The click callback settles the
                            // attempt on every path: confirmed click moves
                            // selection, a vanished target rolls the prior
                            // snapshot back atomically, stale guards settle
                            // without touching stores.
                            val attempt = synchronized(handoffLock) {
                                if (handoffSwitchInFlight) {
                                    -1L
                                } else {
                                    handoffSwitchInFlight = true
                                    ++handoffSwitchAttempt
                                }
                            }
                            if (attempt >= 0) {
                                val existsJs =
                                    "!!document.querySelector('[data-kuron-src=\"$idx\"]');"
                                webView?.evaluateJavascript(existsJs) { exists ->
                                    val guardsHold =
                                        webScanGeneration == pickerScanGeneration &&
                                            activeWebPageUrl == pickerPageUrl
                                    if (exists != "true" || !guardsHold) {
                                        settleHandoffSwitchAttempt(attempt)
                                        return@evaluateJavascript
                                    }
                                    var priorCandidates:
                                        List<StreamCandidateScorer.StreamCandidate> =
                                        emptyList()
                                    var priorSubs: List<String> = emptyList()
                                    var priorFenceState:
                                        HandoffTransitionFence.State? = null
                                    synchronized(handoffLock) {
                                        if (handoffSwitchAttempt == attempt) {
                                            priorCandidates =
                                                nativeHandoffCandidates.snapshotAll()
                                            priorSubs = handoffSubtitles.snapshot()
                                            priorFenceState =
                                                handoffTransitionFence.captureState()
                                            activeHandoffScope?.let {
                                                invalidateHandoffScope(it)
                                            }
                                            handoffTransitionFence.installPending(
                                                deniedMediaUrls =
                                                    priorCandidates.map { it.url },
                                            )
                                            // Invalidate cleared the flag as a
                                            // scope transition; this attempt
                                            // still owns the flight slot.
                                            handoffSwitchInFlight = true
                                        }
                                    }
                                    val fenceState = priorFenceState
                                    if (fenceState == null) {
                                        settleHandoffSwitchAttempt(attempt)
                                        return@evaluateJavascript
                                    }
                                    val clickJs =
                                        "(function(){var el=document.querySelector('[data-kuron-src=\"$idx\"]');" +
                                            "if(el){el.click();return true;}return false;})();"
                                    webView?.evaluateJavascript(clickJs) { clicked ->
                                        val clickGuardsHold =
                                            webScanGeneration == pickerScanGeneration &&
                                                activeWebPageUrl == pickerPageUrl
                                        val attemptCurrent = synchronized(handoffLock) {
                                            handoffSwitchAttempt == attempt
                                        }
                                        if (clicked == "true" && clickGuardsHold &&
                                            attemptCurrent
                                        ) {
                                            // Selection writes only for the
                                            // validated latest attempt.
                                            webSources = webSources.map {
                                                it.copy(selected = it.index == idx)
                                            }
                                            settleHandoffSwitchAttempt(attempt)
                                        } else if (clickGuardsHold && attemptCurrent) {
                                            // Explicit recovery for every
                                            // non-confirmed result ("false"
                                            // or undefined/non-Boolean): the
                                            // boundary already ran, so the
                                            // prior snapshot must return.
                                            rollbackHandoffSwitchAttempt(
                                                priorCandidates = priorCandidates,
                                                priorSubs = priorSubs,
                                                priorFenceState = fenceState,
                                                attempt = attempt,
                                            )
                                        } else {
                                            settleHandoffSwitchAttempt(attempt)
                                        }
                                    }
                                }
                            }
                        }
                    }
                },
            )
        }
        val fb = fallbackPageUrl
        if (!fb.isNullOrBlank() &&
            webSources.isEmpty() &&
            sources.none { it.kind == "page" && it.url == fb }
        ) {
            if (activeWebPageUrl != null && activeWebPageUrl == fb) {
                checkedIndex = options.size
            }
            // Chapter Referer wins over the current native stream's
            // referer and over any self-referer: hotlink-protected embeds
            // validate the framing chapter page, and the fallback page is
            // the embed. The stream referer below is only a legacy fallback.
            // Valid chapter referer wins; the current stream's referer is
            // only the legacy fallback when the chapter one is absent or
            // invalid/self.
            val fbRef = resolveWebFallbackReferer(fallbackReferer, null, fb)
                ?: resolveWebFallbackReferer(currentSource?.referer, null, fb)
            options.add("Web Page" to { openWebFallback(fb, fbRef) })
        }
        if (options.isEmpty()) return

        showDarkPickerSheet(
            title = intent.getStringExtra(EXTRA_SOURCES_LABEL) ?: "Sources",
            options = options,
            checkedIndex = checkedIndex.coerceAtLeast(0),
        )
    }

    /**
     * Progressive multi-resolution entries for the Quality menu when the
     * Media3 tracks offer no choice (single progressive MP4 per source, as
     * with Iwara `540p`/`360p`/`Source`). Empty unless at least two
     * distinct resolutions are on offer.
     */
    private fun progressiveQualityOptions(): List<VideoStreamEntry> =
        if (activeWebPageUrl == null) {
            VideoQualitySelector.collectProgressiveQualityOptions(sources)
        } else {
            emptyList()
        }

    private fun showQualityDialog() {
        val player = exoPlayer ?: return
        // Snapshot for labels; the tracks are re-read on submit so a stale
        // dialog cannot apply an override that no longer exists.
        val levels = VideoQualitySelector.collectLevels(player.currentTracks)
        if (VideoQualitySelector.hasMultipleHeights(levels)) {
            showTrackQualityDialog(player, levels)
            return
        }
        showProgressiveQualityDialog()
    }

    /** Quality via Media3 track overrides (adaptive/HLS sources). */
    private fun showTrackQualityDialog(player: ExoPlayer, levels: List<VideoQualityLevel>) {
        val options = ArrayList<Pair<String, () -> Unit>>(levels.size + 1)
        options.add(
            getString(R.string.video_quality_auto) to {
                player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                    .build()
                selectedQualityHeight = null
                invalidateOptionsMenu()
            },
        )
        for (level in levels) {
            val label = getString(R.string.video_quality_height_format, level.height)
            options.add(
                label to {
                    val live = VideoQualitySelector.collectLevels(player.currentTracks)
                        .firstOrNull { it.height == level.height }
                    if (live != null) {
                        // Video-only override: audio/subtitle selection is untouched,
                        // and no MediaItem change or seek happens here.
                        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                            .setOverrideForType(live.override)
                            .build()
                        selectedQualityHeight = level.height
                        invalidateOptionsMenu()
                    }
                },
            )
        }
        val manualHeight = selectedQualityHeight
        val checkedIndex = if (manualHeight != null) {
            levels.indexOfFirst { it.height == manualHeight }.takeIf { it >= 0 }?.plus(1) ?: 0
        } else {
            0
        }

        showDarkPickerSheet(
            title = getString(R.string.video_quality),
            options = options,
            checkedIndex = checkedIndex,
        )
    }

    /**
     * Quality via direct source switching when every entry is a single
     * progressive file: picking `540p`/`360p`/`Source (Original)` swaps the
     * entry, preserving the current position like a manual source switch.
     */
    private fun showProgressiveQualityDialog() {
        val options = progressiveQualityOptions()
        if (options.isEmpty()) return
        val checkedIndex = options.indexOfFirst { it.id == currentSource?.id }
        showDarkPickerSheet(
            title = getString(R.string.video_quality),
            options = options.map { entry ->
                VideoQualitySelector.formatSourceLabel(entry.label, entry.qualityHeight) to
                    { switchToSource(entry) }
            },
            checkedIndex = checkedIndex.coerceAtLeast(0),
        )
    }

    /**
     * Item 151 — in-player Auto / Portrait / Landscape picker. The pick
     * applies to this session immediately (clearing any conflicting
     * per-session lock); the saved default stays in Settings -> Video Relay.
     */
    private fun showOrientationPickerSheet() {
        val modes = listOf(ORIENTATION_MODE_AUTO, ORIENTATION_MODE_PORTRAIT, ORIENTATION_MODE_LANDSCAPE)
        showDarkPickerSheet(
            title = "Orientation",
            options = modes.map { mode ->
                orientationDisplayName(mode) to {
                    orientationLocked = false
                    orientationModeOverride = mode
                    applyOrientationPreference()
                    invalidateOptionsMenu()
                }
            },
            checkedIndex = modes.indexOf(currentOrientationMode()).coerceAtLeast(0),
        )
    }

    private fun showDarkPickerSheet(
        title: String,
        options: List<Pair<String, () -> Unit>>,
        checkedIndex: Int,
    ) {
        val d = resources.displayMetrics.density
        val dialog = Dialog(this).apply {
            requestWindowFeature(Window.FEATURE_NO_TITLE)
        }

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val padH = (16 * d).toInt()
            val padTop = (14 * d).toInt()
            val padBot = (18 * d).toInt()
            setPadding(padH, padTop, padH, padBot)
            background = GradientDrawable().apply {
                setColor(tc("surface"))
                val r = 20f * d
                cornerRadii = floatArrayOf(r, r, r, r, 0f, 0f, 0f, 0f)
            }
        }

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding((4 * d).toInt(), 0, 0, (12 * d).toInt())
        }
        val titleView = TextView(this).apply {
            text = title
            setTextColor(tc("onSurface"))
            textSize = 16f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val closeBtn = TextView(this).apply {
            text = "✕"
            setTextColor(tc("onSurfaceVariant"))
            textSize = 16f
            setPadding((10 * d).toInt(), (4 * d).toInt(), (6 * d).toInt(), (4 * d).toInt())
            setOnClickListener { dialog.dismiss() }
        }
        header.addView(titleView)
        header.addView(closeBtn)
        container.addView(header)

        val listLayout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        options.forEachIndexed { index, (label, action) ->
            val selected = index == checkedIndex
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                val hPad = (14 * d).toInt()
                val vPad = (12 * d).toInt()
                setPadding(hPad, vPad, hPad, vPad)
                layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                ).apply {
                    bottomMargin = (8 * d).toInt()
                }
                background = GradientDrawable().apply {
                    setColor(
                        if (selected) tc("surfaceContainerHighest")
                        else tc("surface"),
                    )
                    cornerRadius = 12f * d
                    if (selected) {
                        setStroke((1.5f * d).toInt(), tc("primary"))
                    } else {
                        setStroke((1 * d).toInt(), tc("outline"))
                    }
                }
                setOnClickListener {
                    dialog.dismiss()
                    action.invoke()
                }
            }
            val labelView = TextView(this).apply {
                text = label
                setTextColor(if (selected) tc("primary") else tc("onSurface"))
                textSize = 14f
                layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            }
            row.addView(labelView)
            if (selected) {
                val check = TextView(this).apply {
                    text = "✓"
                    setTextColor(tc("primary"))
                    textSize = 15f
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                }
                row.addView(check)
            }
            listLayout.addView(row)
        }

        val scroll = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(listLayout)
        }
        container.addView(
            scroll,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                val maxH = (resources.displayMetrics.heightPixels * 0.55f).toInt()
                height = if (options.size > 6) maxH else ViewGroup.LayoutParams.WRAP_CONTENT
            },
        )

        val maxWidth = (520 * d).toInt().coerceAtMost(resources.displayMetrics.widthPixels)
        dialog.setContentView(container)
        dialog.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            setLayout(maxWidth, ViewGroup.LayoutParams.WRAP_CONTENT)
            setGravity(Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL)
        }
        dismissPicker()
        pickerDialog = dialog
        dialog.setOnDismissListener { if (pickerDialog === dialog) pickerDialog = null }
        dialog.show()
    }

    private fun resolveMimeType(entry: VideoStreamEntry): String? {
        if (!entry.mimeType.isNullOrBlank()) {
            return when (entry.mimeType.lowercase()) {
                "application/x-mpegurl", "application/vnd.apple.mpegurl" -> MimeTypes.APPLICATION_M3U8
                "application/dash+xml" -> MimeTypes.APPLICATION_MPD
                else -> entry.mimeType
            }
        }
        return when (entry.kind) {
            "hls" -> MimeTypes.APPLICATION_M3U8
            "dash" -> MimeTypes.APPLICATION_MPD
            else -> null
        }
    }

    private fun inferSubtitleMime(url: String): String {
        val path = url.substringBefore('?').lowercase()
        return when {
            path.endsWith(".srt") -> MimeTypes.APPLICATION_SUBRIP
            path.endsWith(".ass") || path.endsWith(".ssa") -> MimeTypes.TEXT_SSA
            else -> MimeTypes.TEXT_VTT
        }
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

    private fun teardownWebView() {
        // Item #246 — leaving the WebView surface: no candidate (or pill)
        // may outlive it into native playback or the next hop, and the
        // client scope is detached (atomically) so its callbacks can
        // never publish.
        detachHandoffScope()
        cancelPendingSourceScans()
        webProgressBar?.let {
            root.removeView(it)
            webProgressBar = null
        }
        val wv = webView ?: return
        // Never leak a hop's custom UA into a later WebView lifecycle.
        defaultUserAgent?.let { wv.settings.userAgentString = it }
        wv.stopLoading()
        root.removeView(wv)
        wv.destroy()
        webView = null
    }

    override fun onCreateOptionsMenu(menu: Menu): Boolean {
        if (hasSelectableSources()) {
            val label = intent.getStringExtra(EXTRA_SOURCES_LABEL) ?: "Sources"
            menu.add(0, MENU_SOURCES, 0, label)
                .setShowAsAction(MenuItem.SHOW_AS_ACTION_IF_ROOM)
        }
        // Always created; visibility follows the tracks on offer.
        menu.add(0, MENU_QUALITY, 1, getString(R.string.video_quality))
            .setShowAsAction(MenuItem.SHOW_AS_ACTION_IF_ROOM)
        intent.getStringExtra(EXTRA_OPEN_IN_BROWSER_LABEL)?.let {
            menu.add(0, MENU_OPEN_IN_BROWSER, 2, it)
        }
        intent.getStringExtra(EXTRA_COPY_LINK_LABEL)?.let {
            menu.add(0, MENU_COPY_LINK, 3, it)
        }
        menu.add(
            0,
            MENU_ORIENTATION,
            4,
            orientationMenuLabel(currentOrientationMode()),
        ).setShowAsAction(MenuItem.SHOW_AS_ACTION_NEVER)
        return true
    }

    /**
     * Recolor toolbar action-button text ("Sources"/"Quality") with the
     * header text color. The XML action-menu appearance is hardcoded
     * warm-dark; runtime tint keeps it legible on a light scrim. Bounded
     * to the toolbar subtree, runs on the UI thread before menu show.
     */
    private fun tintActionMenuText(view: View) {
        if (view is android.widget.TextView) {
            view.setTextColor(headerTextColor())
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                tintActionMenuText(view.getChildAt(i))
            }
        }
    }

    override fun onPrepareOptionsMenu(menu: Menu): Boolean {
        // Codex fix — tint AFTER AppCompat binds action items (post to the
        // next frame), and color the item titles via spans so the color
        // survives menu recreation/invalidation. First draw is already
        // correct via the light Toolbar overlay context in Light theme.
        if (::toolbar.isInitialized) {
            toolbar.post { tintActionMenuText(toolbar) }
        }
        val accent = headerTextColor()
        for (itemId in intArrayOf(MENU_SOURCES, MENU_QUALITY)) {
            val item = menu.findItem(itemId) ?: continue
            val raw = item.title?.toString().orEmpty()
            if (raw.isEmpty()) continue
            item.title = SpannableString(raw).apply {
                setSpan(
                    ForegroundColorSpan(accent),
                    0,
                    raw.length,
                    Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
                )
            }
        }
        updateQualityLevels()
        menu.findItem(MENU_QUALITY)?.isVisible =
            VideoQualitySelector.hasMultipleHeights(qualityLevels) ||
                progressiveQualityOptions().isNotEmpty()
        menu.findItem(MENU_ORIENTATION)?.title =
            orientationMenuLabel(currentOrientationMode())
        return super.onPrepareOptionsMenu(menu)
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        return when (item.itemId) {
            android.R.id.home -> {
                finish()
                true
            }
            MENU_SOURCES -> {
                showSourcesDialog()
                true
            }
            MENU_QUALITY -> {
                showQualityDialog()
                true
            }
            MENU_ORIENTATION -> {
                showOrientationPickerSheet()
                true
            }
            MENU_COPY_LINK -> {
                val target = fallbackPageUrl ?: activeWebPageUrl ?: currentSource?.url ?: legacyUrl
                val clip = ClipData.newPlainText("link", target)
                (getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                    .setPrimaryClip(clip)
                true
            }
            MENU_OPEN_IN_BROWSER -> {
                val target = fallbackPageUrl ?: activeWebPageUrl ?: currentSource?.url ?: legacyUrl
                try {
                    val customTabs = CustomTabsIntent.Builder().build()
                    customTabs.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    customTabs.launchUrl(this, Uri.parse(target))
                } catch (_: Exception) {
                }
                true
            }
            else -> super.onOptionsItemSelected(item)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (isNativeFullscreen) {
            toggleNativeFullscreen(false)
            return
        }
        if (customView != null) {
            webView?.webChromeClient?.onHideCustomView()
            return
        }
        if (webView?.canGoBack() == true) {
            // Round-2 review: peek the Back target before committing
            // it — history navigations bypass
            // shouldOverrideUrlLoading. A cross-policy target never
            // commits; fall through to exit instead. Unknown target
            // (history unavailable) keeps the legacy goBack, and the
            // onPageStarted defense remains as the backstop.
            val backTargetUrl = runCatching {
                val history = webView!!.copyBackForwardList()
                history.getItemAtIndex(history.currentIndex - 1)?.url
            }.getOrNull()
            if (backTargetUrl == null ||
                !shouldBlockCrossPolicyNavigation(
                    currentBridgeFree = activeBridgeFreePageUrl != null,
                    inWrapperSession = activeNhPlayerWrapperBaseUrl != null,
                    targetUrl = backTargetUrl,
                )
            ) {
                webView?.goBack()
                return
            }
        }
        @Suppress("DEPRECATION")
        super.onBackPressed()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_ORIENTATION_LOCKED, orientationLocked)
        orientationModeOverride?.let { outState.putString(STATE_ORIENTATION_MODE_OVERRIDE, it) }
        outState.putString(STATE_SESSION_ID, trackingSessionId)
        outState.putLong(STATE_INITIAL_SEEK_MS, pendingInitialSeekMs)
        outState.putBoolean(STATE_INITIAL_SEEK_APPLIED, initialSeekApplied)
        outState.putBoolean(STATE_HAS_STARTED, hasStartedNativePlayback)
        outState.putLong(STATE_LAST_POS_MS, lastValidPositionMs)
        outState.putLong(STATE_LAST_DUR_MS, lastValidDurationMs ?: -1L)
        outState.putBoolean(STATE_LAST_COMPLETED, lastValidCompleted)
        outState.putLong(STATE_NEXT_SEQ, nextSequence)
        outState.putStringArrayList(STATE_STALL_EXCLUDED, ArrayList(stallExcludedHosts))
        outState.putString(STATE_FALLBACK_REFERER, fallbackReferer)
    }

    override fun onPause() {
        super.onPause()
        stopProgressTicker()
        // Background: no polling, no recovery. The episode drops; the
        // exclusion record survives so a foreground return never retries a
        // mirror the stall was already attributed to.
        stopStallTicker()
        stallWatchdog.reset()
        if (!isChangingConfigurations && hasStartedNativePlayback && !pendingRollback) {
            captureAndEmitProgress(completedOverride = null)
        }
        exoPlayer?.pause()
    }

    override fun finish() {
        stopProgressTicker()
        deliverTerminalResultIfNeeded()
        super.finish()
    }

    override fun onResume() {
        super.onResume()
        // Foreground again with the native surface alive: re-arm polling.
        // A paused player reports not-intended, so the ticker self-gates.
        if (exoPlayer != null && activeWebPageUrl == null &&
            !isFinishing && !isDestroyed
        ) {
            startStallTicker()
        }
    }

    override fun onDestroy() {
        // Item 237 — detach before player release; end only THIS
        // instance's session (token-matching) so queued deliveries
        // die and a successor session is never retired.
        detachNativeSourceListener()
        nativeDiagnostics?.close()
        nativeDiagnostics = null
        VideoDiagnosticDispatcher.endSession(
            diagnosticOwnerId, diagnosticSessionToken,
        )
        cancelToolbarAnimation()
        stopProgressTicker()
        stopStallTicker()
        stallWatchdog.release()
        dismissPicker()
        if (customView != null) {
            // Hiding the custom view restores the normal WebView chrome via
            // revealWebToolbar(), which re-arms toolbar auto-hide — so the
            // toolbar/scanner cancellation must run AFTER this, or the
            // re-armed work outlives teardown.
            webView?.webChromeClient?.onHideCustomView()
        }
        cancelWebToolbarAutoHide()
        cancelHandoffPillFlash()
        cancelPendingSourceScans()
        detachHandoffScope()
        handoffReturnWebUrl = null
        handoffReturnReferer = null
        handoffReturnWebHeaders = emptyMap()
        activeWebPageReferer = null
        activeWebPageHeaders = emptyMap()
        if (handoffProbeClientDelegate.isInitialized()) {
            handoffProbeClientDelegate.value.dispatcher.cancelAll()
            handoffProbeClientDelegate.value.dispatcher.executorService.shutdownNow()
        }
        nativeHandoffPill?.let {
            it.setOnClickListener(null)
            root.removeView(it)
        }
        nativeHandoffPill = null
        teardownWebView()
        // Detach the listener before release so a released player can never
        // call back into a dead activity (anti-leak); the spinner dies with
        // the player and the view releases its surface reference.
        playbackListener?.let { exoPlayer?.removeListener(it) }
        playbackListener = null
        setBufferingVisible(false)
        playerView?.setControllerVisibilityListener(
            null as PlayerView.ControllerVisibilityListener?,
        )
        playerView?.player = null
        exoPlayer?.release()
        exoPlayer = null
        chunkedFactory?.closeAll()
        chunkedFactory = null
        if (!isChangingConfigurations) {
            VideoPlaylistSessionStore.remove(sessionToken)
        }
        super.onDestroy()
    }

    private fun startProgressTicker() {
        progressHandler.removeCallbacks(progressRunnable)
        if (trackingSessionId != null) {
            progressHandler.postDelayed(progressRunnable, PROGRESS_INTERVAL_MS)
        }
    }

    private fun stopProgressTicker() {
        progressHandler.removeCallbacks(progressRunnable)
    }

    /**
     * Lane B — stall poll. One cheap main-thread tick every
     * [StalledPlaybackWatchdog.POLL_INTERVAL_MS] (three player getters, no
     * allocation, no I/O): no new UI-thread bottleneck. Self-gates on
     * pause, background, WebView, teardown, and live streams; only
     * reschedules while the native surface is alive.
     */
    private fun startStallTicker() {
        stallTickerHandler.removeCallbacks(stallTickerRunnable)
        stallTickerHandler.postDelayed(
            stallTickerRunnable,
            StalledPlaybackWatchdog.POLL_INTERVAL_MS,
        )
    }

    private fun stopStallTicker() {
        stallTickerHandler.removeCallbacks(stallTickerRunnable)
    }

    private fun pollStallWatchdog() {
        stallTickerHandler.removeCallbacks(stallTickerRunnable)
        val player = exoPlayer
        if (player == null || activeWebPageUrl != null ||
            isFinishing || isDestroyed
        ) {
            return
        }
        if (player.playbackState == Player.STATE_IDLE ||
            player.playbackState == Player.STATE_ENDED
        ) {
            return
        }
        if (stallWatchdog.update(
                buffering = player.playbackState == Player.STATE_BUFFERING,
                intended = player.playWhenReady,
                positionMs = player.currentPosition,
                bufferedMs = player.bufferedPosition,
                isLive = player.isCurrentMediaItemLive,
                armed = !stallRecoveryInFlight && !pendingRollback,
            )
        ) {
            recoverFromStall()
        }
        stallTickerHandler.postDelayed(
            stallTickerRunnable,
            StalledPlaybackWatchdog.POLL_INTERVAL_MS,
        )
    }

    /**
     * Lane B — immediate failover for a confirmed meaningful-progress
     * stall. Anchors resume at the pre-failover position (captured
     * synchronously here — seeks run on the same thread, so the anchor is
     * either pre- or post-seek, never torn), cancels the blocked load
     * without waiting for the old chunk, and reuses the existing recovery
     * order: refresh the same entry once (with its slow mirror excluded),
     * then hop to the next native source, then the web fallback, then
     * manual retry. No byte-range splicing across resources: every action
     * swaps the whole media source at the anchored position.
     */
    private fun recoverFromStall() {
        val player = exoPlayer
        val entry = currentSource
        if (player == null || entry == null) {
            stallWatchdog.cancelPending()
            return
        }
        if (stallWatchdog.isExhausted) {
            stallWatchdog.cancelPending()
            nativeDiagnostics?.onRecovery("manual")
            manualStallFallback()
            return
        }
        // Anchor first: everything below is async, and a later seek must
        // restart the episode rather than move this resume point.
        val positionMs = player.currentPosition.coerceAtLeast(0L)
        val wasPlaying = player.playWhenReady
        val order = sources.indexOfFirst { it.id == entry.id }.takeIf { it >= 0 } ?: -1
        val nextNative = sources.drop(order + 1).firstOrNull { it.isNativePlayable }
        val fallback = fallbackPageUrl
        when (
            StalledPlaybackWatchdog.resolveStallAction(
                routeRecoveries = stallWatchdog.recoveriesForRoute(entry.id),
                hasNextNative = nextNative != null,
                hasWebFallback = !fallback.isNullOrBlank(),
            )
        ) {
            StalledPlaybackWatchdog.StallAction.REFRESH -> {
                nativeDiagnostics?.onRecovery("stall_refresh")
                stallRecoveryInFlight = true
                try {
                    Toast.makeText(
                        this,
                        getString(R.string.video_stall_reconnecting),
                        Toast.LENGTH_SHORT,
                    ).show()
                    // Unpin + record the attributable slow mirror first, so
                    // the re-open below (and any stale in-flight failure)
                    // cannot re-select it; the blocked request is cancelled
                    // by the source replace, without waiting out the drip.
                    chunkedFactory?.excludeSlowRoute()?.let { slowHost ->
                        stallExcludedHosts.add(slowHost)
                        while (stallExcludedHosts.size >
                            RangeChunkedDataSource.MAX_EXCLUDED_HOSTS
                        ) {
                            val oldest = stallExcludedHosts.iterator()
                            if (!oldest.hasNext()) break
                            oldest.next()
                            oldest.remove()
                        }
                    }
                    refreshNativeSource(entry, positionMs, wasPlaying)
                    stallWatchdog.onRecoveryIssued(entry.id)
                } finally {
                    stallRecoveryInFlight = false
                }
            }
            StalledPlaybackWatchdog.StallAction.HOP_NEXT -> {
                nativeDiagnostics?.onRecovery(
                    "next_native",
                    nextSourceIndex = sources.indexOf(nextNative!!).takeIf { it >= 0 },
                )
                stallRecoveryInFlight = true
                try {
                    Toast.makeText(
                        this,
                        getString(R.string.video_stall_reconnecting),
                        Toast.LENGTH_SHORT,
                    ).show()
                    // Error-recovery hop, not a user pick: never roll back
                    // to the just-failed source.
                    pendingRollback = false
                    switchToSource(nextNative!!)
                    stallWatchdog.onRecoveryIssued(nextNative.id)
                } finally {
                    stallRecoveryInFlight = false
                }
            }
            StalledPlaybackWatchdog.StallAction.HOP_FALLBACK -> {
                nativeDiagnostics?.onRecovery(
                    if (isHttpUrl(fallback!!)) "web" else "manual",
                )
                pendingRollback = false
                Toast.makeText(
                    this,
                    getString(R.string.video_stall_reconnecting),
                    Toast.LENGTH_SHORT,
                ).show()
                // Chapter Referer (resolved inside), never the
                // page URL as its own referer.
                openWebFallback(fallback!!, null)
                stallWatchdog.onRecoveryIssued(null)
            }
            StalledPlaybackWatchdog.StallAction.MANUAL -> {
                stallWatchdog.cancelPending()
                nativeDiagnostics?.onRecovery("manual")
                manualStallFallback()
            }
        }
    }

    /**
     * Same-entry refresh at the anchored position: the load is cancelled
     * and rebuilt (slow mirror excluded), while the user's intent
     * (play/pause) and manual quality pick survive the re-prepare.
     */
    private fun refreshNativeSource(
        entry: VideoStreamEntry,
        positionMs: Long,
        playWhenReady: Boolean,
    ) {
        pendingQualityRestoreHeight = selectedQualityHeight
        switchGeneration++
        playNativeSource(
            entry,
            positionMs,
            playWhenReady,
            sameEntryRecovery = true,
        )
        selectedQualityRestoreGuard()
    }

    /**
     * Restores the Sources/Quality menu state cleared by the re-prepare;
     * the track override itself is re-applied on the next READY.
     */
    private fun selectedQualityRestoreGuard() {
        selectedQualityHeight = pendingQualityRestoreHeight
    }

    /** Session budget spent with no eligible route left: manual retry. */
    private fun manualStallFallback() {
        if (isFinishing || isDestroyed) return
        Toast.makeText(
            this,
            getString(R.string.video_stall_manual_retry),
            Toast.LENGTH_LONG,
        ).show()
        if (hasSelectableSources()) showSourcesDialog()
    }

    private fun captureAndEmitProgress(completedOverride: Boolean?): VideoProgressSnapshot? {
        val sessionId = trackingSessionId ?: return null
        if (!hasStartedNativePlayback) return null

        val player = exoPlayer
        if (player != null && !pendingRollback && activeWebPageUrl == null) {
            val dur = VideoProgressSanitizer.normalizeDuration(player.duration)
            if (dur != null) {
                lastValidDurationMs = dur
            }
            val rawPos = if (completedOverride == true && lastValidDurationMs != null) {
                lastValidDurationMs!!
            } else {
                player.currentPosition
            }
            lastValidPositionMs = VideoProgressSanitizer.clampPosition(rawPos, lastValidDurationMs)
        }
        if (completedOverride != null) {
            lastValidCompleted = completedOverride
        }

        val snapshot = VideoProgressSnapshot(
            sessionId = sessionId,
            sequence = nextSequence++,
            positionMs = lastValidPositionMs,
            durationMs = lastValidDurationMs,
            completed = lastValidCompleted,
        )
        VideoProgressDispatcher.emit(snapshot)
        return snapshot
    }

    private fun deliverTerminalResultIfNeeded() {
        if (terminalResultDelivered) return
        terminalResultDelivered = true
        val sessionId = trackingSessionId ?: return
        if (!hasStartedNativePlayback) {
            setResult(RESULT_CANCELED)
            return
        }
        val snapshot = captureAndEmitProgress(completedOverride = null) ?: VideoProgressSnapshot(
            sessionId = sessionId,
            sequence = nextSequence++,
            positionMs = lastValidPositionMs,
            durationMs = lastValidDurationMs,
            completed = lastValidCompleted,
        )
        val data = Intent().apply {
            putExtra(RESULT_SESSION_ID, snapshot.sessionId)
            putExtra(RESULT_SEQUENCE, snapshot.sequence)
            putExtra(RESULT_POSITION_MS, snapshot.positionMs)
            snapshot.durationMs?.let { putExtra(RESULT_DURATION_MS, it) }
            putExtra(RESULT_COMPLETED, snapshot.completed)
        }
        setResult(RESULT_OK, data)
    }
}

/**
 * Detects a WebView page that keeps navigating back to itself. Scripts such as
 * voe.sx's `window.location.href = …?token=…` assign the same URL repeatedly
 * without checking whether the token is already present, which spins the
 * player forever. The fingerprint ignores query *values* (only the parameter
 * names matter), so a rotating token still counts as the same navigation.
 * Pure JVM logic — no Android framework calls — so it is unit-testable.
 */
internal class WebViewRedirectLoopGuard(
    private val windowMs: Long = 2_000L,
    private val maxConsecutive: Int = 3,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private data class Visit(val fingerprint: String, val atMs: Long)
    private val visits = ArrayDeque<Visit>()

    /**
     * Returns true when this navigation closes a redirect loop: [maxConsecutive]
     * hits of the same fingerprint inside [windowMs], consecutively
     * (`A → A → A`) or alternating (`A → B → A → B → A`).
     */
    fun shouldBreak(url: String?): Boolean {
        val fingerprint = fingerprint(url) ?: return false
        val now = clockMs()
        while (visits.isNotEmpty() && now - visits.first().atMs > windowMs) {
            visits.removeFirst()
        }
        visits.addLast(Visit(fingerprint, now))

        var count = 0
        for (i in visits.indices.reversed()) {
            if (visits[i].fingerprint == fingerprint) count++
        }
        if (count >= maxConsecutive) {
            visits.clear()
            return true
        }
        while (visits.size > 24) visits.removeFirst()
        return false
    }

    fun reset() {
        visits.clear()
    }

    companion object {
        /** `scheme://host/path?<sorted query keys>`; null for non-http URLs. */
        internal fun fingerprint(url: String?): String? {
            if (url.isNullOrBlank()) return null
            return try {
                val uri = java.net.URI(url.trim())
                val scheme = uri.scheme?.lowercase() ?: return null
                if (scheme != "http" && scheme != "https") return null
                val host = uri.host?.lowercase() ?: return null
                val keys = uri.query
                    ?.split('&')
                    ?.map { it.substringBefore('=') }
                    ?.filter { it.isNotEmpty() }
                    ?.sorted()
                    ?.joinToString("&")
                    .orEmpty()
                "$scheme://$host${uri.path.orEmpty()}?$keys"
            } catch (_: Exception) {
                null
            }
        }
    }
}
