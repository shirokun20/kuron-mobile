package id.nhasix.kuron_native.kuron_native

import android.app.Activity
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.webkit.WebResourceResponse
import android.os.Bundle
import android.view.MenuItem
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.net.http.SslError
import android.webkit.SslErrorHandler
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import java.io.ByteArrayInputStream
import org.json.JSONArray
import org.json.JSONObject

class WebViewActivity : AppCompatActivity() {

    companion object {
        const val EXTRA_URL = "extra_url"
        const val EXTRA_USER_AGENT = "extra_user_agent"
        const val EXTRA_SUCCESS_FILTERS = "extra_success_filters"
        const val EXTRA_INITIAL_COOKIE = "extra_initial_cookie"
        const val EXTRA_AUTO_CLOSE_ON_COOKIE = "extra_auto_close_on_cookie"
        const val EXTRA_SSO_REDIRECT_URL = "extra_sso_redirect_url"
        const val EXTRA_ENABLE_AD_BLOCK = "extra_enable_ad_block"
        const val EXTRA_CLEAR_COOKIES = "extra_clear_cookies"
        const val EXTRA_DOM_IMAGE_SELECTORS = "extra_dom_image_selectors"
        const val EXTRA_DOM_IMAGE_ATTRIBUTES = "extra_dom_image_attributes"
        const val EXTRA_DOM_LINK_SELECTORS = "extra_dom_link_selectors"
        const val EXTRA_CAPTURE_REQUEST_PATTERNS = "extra_capture_request_patterns"
        const val EXTRA_ALLOW_REQUEST_PATTERNS = "extra_allow_request_patterns"
        const val EXTRA_PAGE_FINISHED_SCRIPT = "extra_page_finished_script"
        const val EXTRA_BLOCK_NETWORK_IMAGES = "extra_block_network_images"
        const val EXTRA_BACKGROUND_COLOR = "extra_background_color"
        const val EXTRA_TEXT_COLOR = "extra_text_color"
        const val EXTRA_READER_SESSION = "extra_reader_session"
        const val EXTRA_CONTENT_HIDE_SELECTORS = "extra_content_hide_selectors"

        // Bounds for declarative ad-slot hiding (visible route only):
        // small fixed caps keep IPC, script size and per-page work tiny.
        const val MAX_HIDE_SELECTORS = 8
        const val MAX_HIDE_SELECTOR_LENGTH = 64
        const val MAX_HIDE_SCRIPT_LENGTH = 2048

        /**
         * Temporary verification cookie issued during challenge solving.
         * Never satisfies [matchesAutoCloseCookie]: it appears before the
         * real clearance cookie and closing on it would skip the challenge.
         * (Wire-protocol name, not a per-source config value.)
         */
        const val VERIFICATION_COOKIE = "cookie-verification"

        /**
         * True when [cookieHeader] carries a cookie satisfying the
         * config-driven [pattern]: exact name match, or prefix match when
         * the pattern ends with `*` (e.g. `techaro.lol-anubis-auth-*`
         * written as `techaro.lol-anubis-auth-` + `*`). A `*` anywhere
         * else is literal. The temporary [VERIFICATION_COOKIE] never
         * matches. Cookie names are compared exactly (case-sensitive,
         * per RFC 6265). Pure — unit-testable.
         */
        internal fun matchesAutoCloseCookie(
            cookieHeader: String?,
            pattern: String?,
        ): Boolean {
            // Strict pattern validation: no surrounding whitespace, no
            // separators/assignments inside, and a trailing `*` requires a
            // non-empty prefix (bare `*` never matches).
            if (cookieHeader.isNullOrBlank() || pattern.isNullOrBlank()) return false
            if (pattern != pattern.trim()) return false
            if (pattern.any { it == ';' || it == '=' || it.isWhitespace() }) return false
            val prefix = pattern.endsWith("*")
            val needle = if (prefix) pattern.dropLast(1) else pattern
            if (needle.isEmpty()) return false
            return cookieHeader.split(';').any { part ->
                // Malformed segments (no `=` or empty name) never match.
                val eq = part.indexOf('=')
                if (eq < 0) {
                    false
                } else {
                    val name = part.substring(0, eq).trim()
                    if (name.isEmpty() || name == VERIFICATION_COOKIE) {
                        false
                    } else if (prefix) {
                        name.startsWith(needle)
                    } else {
                        name == needle
                    }
                }
            }
        }

        const val RESULT_USED_SSL_FALLBACK = "result_used_ssl_fallback"
        const val RESULT_COOKIES = "result_cookies" // ArrayList<String>
        const val RESULT_USER_AGENT = "result_user_agent"
        const val RESULT_CURRENT_URL = "result_current_url"
        const val RESULT_RESOLVED_IMAGE_URL = "result_resolved_image_url"
        const val RESULT_RESOLVED_IMAGE_URLS = "result_resolved_image_urls"
        const val RESULT_DOM_LINKS = "result_dom_links"
        const val RESULT_CAPTURED_REQUEST_URL = "result_captured_request_url"
        const val RESULT_PAGE_HTML = "result_page_html"
        const val RESULT_CAPTURED_IMAGE_URLS = "result_captured_image_urls"
        const val RESULT_ERROR_CODE = "result_error_code"
        const val RESULT_ERROR_MESSAGE = "result_error_message"
        const val ERROR_SSL_UNTRUSTED = "SSL_UNTRUSTED"
        const val ERROR_NAVIGATION_DENIED = "NAVIGATION_DENIED"

        // True when a denied main-frame navigation must surface as a
        // recoverable ERROR result instead of leaving a permanently
        // blank WebView: nothing has committed yet (no page finished)
        // and no result was decided. Once a page has committed, a
        // denied divert keeps the current page (deny in place) — the
        // user still sees content and can navigate back. Pure; tested.
        internal fun shouldFinishOnDeniedNavigation(
            hasCommittedPage: Boolean,
            hasFinishedResult: Boolean,
        ): Boolean = !hasCommittedPage && !hasFinishedResult

        // Bounds for the Binder-thread capture path (Finding #9): a page
        // that matches many request patterns must not grow memory without
        // limit, and a huge DOM must not spool an unbounded file.
        const val MAX_CAPTURED_IMAGE_URLS = 200
        const val MAX_SPOOLED_HTML_CHARS = 2 * 1024 * 1024
        const val STALE_SPOOL_AGE_MS = 24 * 60 * 60 * 1000L

        // Total Binder budget for result-Intent extras (P2 #7): the success
        // Intent carries cookies, script results and URL lists of
        // attacker-influenced length, and the Binder transaction limit (~1MB
        // shared with the whole transaction) must never be approached.
        const val MAX_RESULT_EXTRAS_BYTES = 512 * 1024

        /**
         * Builds the outerHTML capture script. Slicing inside JS keeps an
         * unbounded page from ever crossing the evaluateJavascript bridge at
         * full size; the Kotlin-side [shouldSpoolCapturedHtml] gate still
         * decides whether the (now bounded) payload is spooled to file.
         */
        internal fun buildHtmlCaptureScript(maxChars: Int = MAX_SPOOLED_HTML_CHARS): String =
            "(document.documentElement.outerHTML||'').slice(0,$maxChars)"

        /**
         * Drops tail entries so a string list fits [maxBytes] (UTF-16 parcel
         * estimate plus per-entry overhead). Head entries — the most relevant
         * captures — are always kept first. Pure; unit-tested.
         */
        internal fun truncateListToBudget(values: List<String>, maxBytes: Int): List<String> {
            if (values.isEmpty() || maxBytes <= 0) return emptyList()
            val out = ArrayList<String>(values.size)
            var used = 0
            for (v in values) {
                val cost = costOfExtraString(v)
                if (used + cost > maxBytes) break
                out.add(v)
                used += cost
            }
            return out
        }

        internal fun costOfExtraString(value: String): Int = value.length * 2 + 16

        // Spool policy: `raw` is the JSON-quoted outerHTML from
        // evaluateJavascript, so truncation would corrupt the file the Dart
        // side decodes — skip spooling oversized pages instead.
        internal fun shouldSpoolCapturedHtml(
            rawLength: Int,
            maxChars: Int = MAX_SPOOLED_HTML_CHARS,
        ): Boolean = rawLength in 1..maxChars

        internal fun isStaleSpoolFile(
            lastModified: Long,
            now: Long,
            maxAgeMs: Long = STALE_SPOOL_AGE_MS,
        ): Boolean = now - lastModified > maxAgeMs

        // Last two labels of a host, e.g. sub.komiktap.info -> komiktap.info.
        // ponytail: naive last-two-labels; co.uk-type multi-label TLDs out of
        // scope per spec (no PublicSuffixDatabase) — add one if such hosts appear.
        // Pure java.net.URI (no android.*) so plain JUnit can cover it.
        internal fun registrableDomain(host: String): String {
            val labels = host.lowercase().split(".")
            return if (labels.size >= 2) {
                labels.takeLast(2).joinToString(".")
            } else {
                host.lowercase()
            }
        }

        // F1 guard: a page URL is trusted only when it is http(s) and shares
        // the session target's registrable domain. Subdomains (Cloudflare
        // challenge pages) stay allowed; lookalike suffixes
        // (komiktap.info.evil.com) and foreign origins are rejected.
        internal fun isTrustedSessionUrl(url: String?, sessionTargetHost: String?): Boolean {
            if (url.isNullOrBlank() || sessionTargetHost.isNullOrBlank()) return false
            return try {
                val uri = java.net.URI(url.trim())
                val scheme = uri.scheme?.lowercase()
                if (scheme != "http" && scheme != "https") return false
                val host = uri.host ?: return false
                val targetHost = sessionTargetHost.trim().let {
                    if (it.contains("://")) {
                        try {
                            java.net.URI(it).host ?: it
                        } catch (_: Exception) {
                            it
                        }
                    } else {
                        it
                    }
                }
                registrableDomain(host) == registrableDomain(targetHost)
            } catch (_: Exception) {
                false
            }
        }

        // The ONLY Cloudflare origin a main-frame navigation may enter:
        // the exact challenge host (challenges.cloudflare.com). The
        // cloudflare.com apex and every other subdomain (dash, www,
        // account/login surfaces) stay denied — an attacker redirect must
        // never land a credential-bearing session on a real Cloudflare
        // login page. Lookalikes (challenges.cloudflare.com.evil.com,
        // evilchallenges.cloudflare.com) never match the exact-host /
        // dot-anchored-suffix comparison.
        // Pure java.net.URI (no android.*) so plain JUnit can cover it.
        internal fun isCloudflareChallengeUrl(url: String?): Boolean {
            if (url.isNullOrBlank()) return false
            return try {
                val uri = java.net.URI(url.trim())
                val scheme = uri.scheme?.lowercase()
                if (scheme != "http" && scheme != "https") return false
                val host = uri.host?.lowercase() ?: return false
                host == "challenges.cloudflare.com"
            } catch (_: Exception) {
                false
            }
        }

        // F1 main-frame decision for shouldOverrideUrlLoading. Pure; unit
        // tested. There is deliberately NO open-externally outcome: a
        // foreign main-frame navigation during a credential-bearing
        // WebView session is denied in place (caller returns true and
        // logs the host only). Firing ACTION_VIEW hijacked the user to
        // the phone browser and left this WebView blank; explicit
        // user-initiated external opens live outside this guard.
        // - Non-main-frame and non-http(s) keep the previous behavior
        //   (the caller falls through to super) — subframe challenge
        //   iframes and external-scheme handling are untouched.
        // - Same registrable domain as the session target: allowed.
        // - Cloudflare challenge host: allowed ONLY for bypass sessions
        //   ([bypassSession] — the caller passes it solely for explicit
        //   non-reader sessions, i.e. `!isReaderSession`: bypass/login/
        //   challenge flows). Reader sessions — filtered or not — deny
        //   it like any foreign host, so a reader-page redirect can
        //   never escape onto the challenge origin.
        // - Everything else main-frame http(s): deny in place.
        internal fun mainFrameNavigationAction(
            url: String?,
            sessionTargetHost: String?,
            isMainFrame: Boolean,
            bypassSession: Boolean,
        ): BypassNavigationAction {
            if (!isMainFrame) return BypassNavigationAction.ALLOW
            val scheme = try {
                url?.trim()?.let { java.net.URI(it).scheme?.lowercase() }
            } catch (_: Exception) {
                null
            }
            // Fail closed when the scheme cannot be determined (blank /
            // unparseable main-frame URL). Recognized non-http(s)
            // schemes keep the previous behavior untouched.
            if (scheme == null) return BypassNavigationAction.DENY_IN_PLACE
            if (scheme != "http" && scheme != "https") {
                return BypassNavigationAction.ALLOW
            }
            if (isTrustedSessionUrl(url, sessionTargetHost)) {
                return BypassNavigationAction.ALLOW
            }
            if (bypassSession && isCloudflareChallengeUrl(url)) {
                return BypassNavigationAction.ALLOW
            }
            return BypassNavigationAction.DENY_IN_PLACE
        }

        fun createIntent(
            context: Context, 
            url: String, 
            userAgent: String?, 
            successFilters: List<String>?,
            initialCookie: String?,
            autoCloseOnCookie: String? = null,
            ssoRedirectUrl: String? = null,
            domImageSelectors: List<String>? = null,
            domImageAttributes: List<String>? = null,
            domLinkSelectors: List<String>? = null,
            captureRequestPatterns: List<String>? = null,
            allowRequestPatterns: List<String>? = null,
            pageFinishedScript: String? = null,
            blockNetworkImages: Boolean = false,
            enableAdBlock: Boolean = false,
            clearCookies: Boolean = false,
            backgroundColor: String? = null,
            textColor: String? = null,
            readerSession: Boolean = false,
            contentHideSelectors: List<String>? = null
        ): Intent {
            return Intent(context, WebViewActivity::class.java).apply {
                putExtra(EXTRA_URL, url)
                if (userAgent != null) putExtra(EXTRA_USER_AGENT, userAgent)
                if (successFilters != null) putStringArrayListExtra(EXTRA_SUCCESS_FILTERS, ArrayList(successFilters))
                if (initialCookie != null) putExtra(EXTRA_INITIAL_COOKIE, initialCookie)
                if (autoCloseOnCookie != null) putExtra(EXTRA_AUTO_CLOSE_ON_COOKIE, autoCloseOnCookie)
                if (ssoRedirectUrl != null) putExtra(EXTRA_SSO_REDIRECT_URL, ssoRedirectUrl)
                if (domImageSelectors != null) putStringArrayListExtra(EXTRA_DOM_IMAGE_SELECTORS, ArrayList(domImageSelectors))
                if (domImageAttributes != null) putStringArrayListExtra(EXTRA_DOM_IMAGE_ATTRIBUTES, ArrayList(domImageAttributes))
                if (domLinkSelectors != null) putStringArrayListExtra(EXTRA_DOM_LINK_SELECTORS, ArrayList(domLinkSelectors))
                if (captureRequestPatterns != null) putStringArrayListExtra(EXTRA_CAPTURE_REQUEST_PATTERNS, ArrayList(captureRequestPatterns))
                if (allowRequestPatterns != null) putStringArrayListExtra(EXTRA_ALLOW_REQUEST_PATTERNS, ArrayList(allowRequestPatterns))
                if (pageFinishedScript != null) putExtra(EXTRA_PAGE_FINISHED_SCRIPT, pageFinishedScript)
                putExtra(EXTRA_BLOCK_NETWORK_IMAGES, blockNetworkImages)
                putExtra(EXTRA_ENABLE_AD_BLOCK, enableAdBlock)
                if (clearCookies) putExtra(EXTRA_CLEAR_COOKIES, true)
                if (backgroundColor != null) putExtra(EXTRA_BACKGROUND_COLOR, backgroundColor)
                if (textColor != null) putExtra(EXTRA_TEXT_COLOR, textColor)
                if (readerSession) putExtra(EXTRA_READER_SESSION, true)
                if (!contentHideSelectors.isNullOrEmpty()) putStringArrayListExtra(EXTRA_CONTENT_HIDE_SELECTORS, ArrayList(contentHideSelectors))
            }
        }

        // Visible-reader sessions carry no DOM selectors of their own, so
        // Back/Up with no history must report cancellation (quiet reader
        // return) instead of finishing with an empty success payload.
        // Default-off: login/challenge flows keep finishWithSuccess.
        // Pure decision for JVM unit tests (no Activity needed).
        fun backPressCancels(
            canGoBack: Boolean,
            hasDomSelectors: Boolean,
            isReaderSession: Boolean,
        ): Boolean = !canGoBack && (hasDomSelectors || isReaderSession)

        // Declarative ad-slot grammar: a lone class (`.chapter_top_adv`)
        // or a tag plus one class (`ins.pubadx-slot`). Ids, combinators,
        // pseudo-classes and bare tags are rejected — fail closed.
        // Pure decision for JVM unit tests (no Activity needed).
        fun sanitizeHideSelectors(raw: List<String>?): List<String> {
            if (raw.isNullOrEmpty() || raw.size > MAX_HIDE_SELECTORS) {
                return emptyList()
            }
            val grammar = Regex("^(\\.[A-Za-z][A-Za-z0-9_-]+|[A-Za-z][A-Za-z0-9_-]*\\.[A-Za-z][A-Za-z0-9_-]+)$")
            for (entry in raw) {
                if (entry.isEmpty() ||
                    entry.length > MAX_HIDE_SELECTOR_LENGTH ||
                    !grammar.matches(entry)
                ) {
                    return emptyList()
                }
            }
            return raw.toList()
        }

        // Filtering is active only for opted-in visible-reader sessions
        // with at least one validated selector. Every other flow —
        // login, repair, challenge, unconfigured sources — is untouched.
        fun readerFilteringActive(
            isReaderSession: Boolean,
            selectors: List<String>,
        ): Boolean = isReaderSession && selectors.isNotEmpty()

        // Fixed removal program over validated tokens only: no caller
        // input ever becomes code (each token is JSON-quoted). Returns
        // null when there is nothing to hide or the program would exceed
        // the size cap — the page then loads unfiltered, never broken.
        fun buildHideScript(selectors: List<String>): String? {
            if (selectors.isEmpty()) return null
            val quoted = selectors.map { JSONObject.quote(it) }
            val body =
                "(function(){var s=[${quoted.joinToString(",")}];" +
                    "for(var i=0;i<s.length;i++){try{" +
                    "var n=document.querySelectorAll(s[i]);" +
                    "for(var j=0;j<n.length;j++){n[j].remove();}" +
                    "}catch(_){}}})();"
            if (body.length > MAX_HIDE_SCRIPT_LENGTH) return null
            return body
        }
    }

    private lateinit var webView: WebView
    private var successFilters: List<String> = emptyList()
    private var autoCloseOnCookie: String? = null
    private var ssoRedirectUrl: String? = null
    private var enableAdBlock: Boolean = false
    private var domImageSelectors: List<String> = emptyList()
    private var domImageAttributes: List<String> = emptyList()
    private var domLinkSelectors: List<String> = emptyList()
    private var captureRequestPatterns: List<String> = emptyList()
    private var allowRequestPatterns: List<String> = emptyList()
    private var pageFinishedScript: String? = null
    private var blockNetworkImages: Boolean = false
    private var isReaderSession: Boolean = false
    private var contentHideSelectors: List<String> = emptyList()
    // Read on the Binder thread (shouldInterceptRequest) and written on the
    // UI thread — volatile so a finished session is visible immediately.
    @Volatile
    private var hasFinishedResult = false
    private var usedSslFallback = false
    // True after the first main-frame onPageFinished. Gates the
    // deny-before-commit error finish (shouldFinishOnDeniedNavigation).
    private var hasCommittedPage = false
    private var pageFinishedScriptResult: String? = null
    private var capturedPageHtmlPath: String? = null
    // Binder-thread capture; capped + synchronized (see collector).
    private val captureCollector = WebViewCaptureCollector()
    private var sessionTargetHost: String? = null


    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Drop spool files from sessions that never finished (crashes leave
        // them behind; the success path hands its file to Dart instead).
        pruneStaleSpoolFiles()

        // Enable Edge-to-Edge (like PdfReaderActivity)
        WindowCompat.setDecorFitsSystemWindows(window, false)

        // Use NoActionBar theme in Manifest, so we build our own layout
        // Root config
        val rootLayout = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            layoutParams = android.view.ViewGroup.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.view.ViewGroup.LayoutParams.MATCH_PARENT
            )
        }
        
        // Handle System Insets (Status Bar)
        ViewCompat.setOnApplyWindowInsetsListener(rootLayout) { view, windowInsets ->
            val insets = windowInsets.getInsets(WindowInsetsCompat.Type.systemBars())
            // Apply top padding so Toolbar doesn't overlap Status Bar
            view.setPadding(insets.left, insets.top, insets.right, insets.bottom) 
            WindowInsetsCompat.CONSUMED
        }

        // Toolbar
        val toolbar = androidx.appcompat.widget.Toolbar(this).apply {
            layoutParams = android.widget.LinearLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.util.TypedValue.applyDimension(
                    android.util.TypedValue.COMPLEX_UNIT_DIP, 
                    56f, 
                    resources.displayMetrics
                ).toInt()
            )
            elevation = 4f
            translationZ = 4f
        }
        rootLayout.addView(toolbar)
        setSupportActionBar(toolbar)
        
        supportActionBar?.setDisplayHomeAsUpEnabled(true)
        supportActionBar?.title = "Login"


        // WebView
        webView = WebView(this).apply {
            layoutParams = android.widget.LinearLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f // Weight 1 to fill remaining space
            )
        }
        rootLayout.addView(webView)
        
        setContentView(rootLayout)

        val bgColorHex = intent.getStringExtra(EXTRA_BACKGROUND_COLOR)
        val txtColorHex = intent.getStringExtra(EXTRA_TEXT_COLOR)

        if (bgColorHex != null) {
            try {
                val parsedBgColor = android.graphics.Color.parseColor(bgColorHex)
                rootLayout.setBackgroundColor(parsedBgColor)
                toolbar.setBackgroundColor(parsedBgColor)
                webView.setBackgroundColor(parsedBgColor)
                
                // Adjust status bar text color based on luminance
                val luminance = (0.299 * android.graphics.Color.red(parsedBgColor) + 0.587 * android.graphics.Color.green(parsedBgColor) + 0.114 * android.graphics.Color.blue(parsedBgColor)) / 255
                val isLight = luminance > 0.5
                val insetsController = WindowCompat.getInsetsController(window, window.decorView)
                insetsController.isAppearanceLightStatusBars = isLight
                insetsController.isAppearanceLightNavigationBars = isLight
            } catch (e: Exception) {
                // Ignore parsing errors, keep default theme
            }
        } else {
            toolbar.setBackgroundColor(android.graphics.Color.parseColor("#FFFFFF"))
        }

        if (txtColorHex != null) {
            try {
                val parsedTxtColor = android.graphics.Color.parseColor(txtColorHex)
                toolbar.setTitleTextColor(parsedTxtColor)
                
                // Color back button and overflow icons
                toolbar.navigationIcon?.mutate()?.setTint(parsedTxtColor)
                toolbar.overflowIcon?.mutate()?.setTint(parsedTxtColor)
            } catch (e: Exception) {
                // Ignore parsing errors
            }
        }

        val url = intent.getStringExtra(EXTRA_URL) ?: run {
            finish()
            return
        }
        val userAgent = intent.getStringExtra(EXTRA_USER_AGENT)
        val initialCookie = intent.getStringExtra(EXTRA_INITIAL_COOKIE)
        successFilters = intent.getStringArrayListExtra(EXTRA_SUCCESS_FILTERS) ?: emptyList()
        autoCloseOnCookie = intent.getStringExtra(EXTRA_AUTO_CLOSE_ON_COOKIE)
        ssoRedirectUrl = intent.getStringExtra(EXTRA_SSO_REDIRECT_URL)
        enableAdBlock = intent.getBooleanExtra(EXTRA_ENABLE_AD_BLOCK, false)
        domImageSelectors = intent.getStringArrayListExtra(EXTRA_DOM_IMAGE_SELECTORS) ?: emptyList()
        domImageAttributes = intent.getStringArrayListExtra(EXTRA_DOM_IMAGE_ATTRIBUTES) ?: emptyList()
        domLinkSelectors = intent.getStringArrayListExtra(EXTRA_DOM_LINK_SELECTORS) ?: emptyList()
        captureRequestPatterns = intent.getStringArrayListExtra(EXTRA_CAPTURE_REQUEST_PATTERNS) ?: emptyList()
        allowRequestPatterns = intent.getStringArrayListExtra(EXTRA_ALLOW_REQUEST_PATTERNS) ?: emptyList()
        pageFinishedScript = intent.getStringExtra(EXTRA_PAGE_FINISHED_SCRIPT)
        blockNetworkImages = intent.getBooleanExtra(EXTRA_BLOCK_NETWORK_IMAGES, false)
        isReaderSession = intent.getBooleanExtra(EXTRA_READER_SESSION, false)
        // Re-validated here: fail closed on anything the Dart side let
        // through. Empty (absent/invalid config) disables filtering.
        contentHideSelectors = sanitizeHideSelectors(
            intent.getStringArrayListExtra(EXTRA_CONTENT_HIDE_SELECTORS),
        )
        sessionTargetHost = intent.getStringExtra(EXTRA_URL)?.let { getDomainFromUrl(it) }

        // Sync Initial Cookies if provided
        val cookieManager = CookieManager.getInstance()
        cookieManager.setAcceptCookie(true)
        cookieManager.setAcceptThirdPartyCookies(webView, true)

        val clearCookies = intent.getBooleanExtra(EXTRA_CLEAR_COOKIES, false)
        if (clearCookies) {
             android.util.Log.i("KuronNative", "🧹 Clearing cookies requested.")
             cookieManager.removeAllCookies(null)
             cookieManager.flush()
        }

        if (initialCookie != null) {
            val domain = getDomainFromUrl(url)
            val cookies = initialCookie.split(";")
            for (cookie in cookies) {
                 cookieManager.setCookie(domain, cookie.trim())
            }
            cookieManager.flush()
        }

        with(webView.settings) {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            this.blockNetworkImage = blockNetworkImages
            if (userAgent != null) {
                userAgentString = userAgent
            } else {
                userAgentString = userAgentString.replace("; wv", "")
            }
        }



        webView.addJavascriptInterface(object : Any() {
            @android.webkit.JavascriptInterface
            fun sendToken(token: String) {
                android.util.Log.d("KuronNative", "Caught token from JS interface (length=${token.length})")
                // @JavascriptInterface runs on a background binder thread:
                // NEVER touch the WebView here (called off the UI thread
                // it breaks). All WebView access happens inside
                // runOnUiThread below.
                runOnUiThread {
                    if (isDestroyed || isFinishing) return@runOnUiThread
                    // F1: any frame loaded in this WebView can call the
                    // bridge, so ignore calls while the TOP-level page is
                    // outside the session target domain.
                    val bridgeUrl = webView.url
                    if (!isTrustedSessionUrl(bridgeUrl, sessionTargetHost)) {
                        android.util.Log.w("KuronNative", "Ignoring sendToken from untrusted origin: $bridgeUrl")
                        return@runOnUiThread
                    }
                    // Caller binding: @JavascriptInterface carries no
                    // frame/origin identity, so a foreign subframe could
                    // call sendToken while the TOP-level URL is trusted.
                    // Bind the token to the main-frame document: a real
                    // session token is long and must be present as an
                    // exact storage/cookie value (or verbatim in the
                    // main-frame HTML) of THAT document, and the top URL
                    // must still be the dispatch URL. A subframe cannot
                    // plant its token there, and short/empty/common
                    // substrings never bind.
                    val verifyScript = "(function(){try{var t=" +
                        JSONObject.quote(token) +
                        ";if(!t||t.length<16)return false;" +
                        "for(var i=0;i<localStorage.length;i++){if(localStorage.getItem(localStorage.key(i))===t)return true}" +
                        "for(var j=0;j<sessionStorage.length;j++){if(sessionStorage.getItem(sessionStorage.key(j))===t)return true}" +
                        "var pairs=document.cookie.split(';');" +
                        "for(var k=0;k<pairs.length;k++){var eq=pairs[k].indexOf('=');if(eq>0&&pairs[k].slice(eq+1).trim()===t)return true}" +
                        "return document.documentElement.outerHTML.indexOf(t)>=0}catch(e){return false}})()"
                    webView.evaluateJavascript(verifyScript) { verified ->
                        if (isDestroyed || isFinishing) return@evaluateJavascript
                        val bound = verified == "true" && webView.url == bridgeUrl
                        if (!bound) {
                            android.util.Log.w("KuronNative", "Ignoring sendToken not bound to main-frame document")
                            return@evaluateJavascript
                        }
                    // Manual finish path: stop the clearance poller like
                    // finishWithSuccess does.
                    cancelPolling()
                    val cookieManager = android.webkit.CookieManager.getInstance()
                    val harvestUrl = bridgeUrl ?: sessionTargetHost
                    val cookiesStr = cookieManager.getCookie(harvestUrl)?.split(";")?.filter { it.isNotBlank() }?.distinct()?.joinToString("; ") ?: ""

                    val resultIntent = Intent()
                    // Same shared aggregate budget as the success path: every
                    // extra here is charged too, so the token bridge cannot
                    // bypass the total either.
                    val tokenBudget = ResultExtrasBudget()
                    putBudgetedString(
                        resultIntent, RESULT_CURRENT_URL, bridgeUrl, tokenBudget,
                    )
                    putBudgetedString(
                        resultIntent, RESULT_USER_AGENT,
                        webView.settings.userAgentString, tokenBudget,
                    )
                    tokenBudget.charge(8)
                    resultIntent.putExtra(RESULT_USED_SSL_FALLBACK, usedSslFallback)
                    putBudgetedString(
                        resultIntent, "pageFinishedScriptResult", token, tokenBudget,
                    )
                    putBudgetedStringList(
                        resultIntent, RESULT_COOKIES, listOf(cookiesStr), tokenBudget,
                    )
                    setResult(android.app.Activity.RESULT_OK, resultIntent)
                    finish()
                    }
                }
            }

            @android.webkit.JavascriptInterface
            fun logNetwork(log: String) {
                android.util.Log.d("KuronNative", "JS Network Log (chars=${log.length})")
            }
        }, "KuronTokenInterface")

        webView.webViewClient = object : WebViewClient() {

            private fun startPolling(view: WebView?) {
                // Admission gate: never (re-)arm polling once the result is
                // decided or the activity is going away — checkForSuccess can
                // otherwise elect async completion and re-arm the poller
                // after it was cancelled.
                if (pollStarted || hasFinishedResult || isDestroyed || isFinishing) return

                val script = pageFinishedScript
                if (!script.isNullOrBlank()) {
                    pollStarted = true
                    val handler = android.os.Handler(android.os.Looper.getMainLooper())
                    pollHandler = handler
                    val runnable = object : Runnable {
                        override fun run() {
                            if (isDestroyed || isFinishing || !pollStarted) return
                            val target = view
                            if (target == null) return
                            // Document identity at dispatch: the script
                            // runs on this document; if the WebView
                            // navigates before the callback lands, the
                            // result cannot be bound to the new document.
                            val dispatchedUrl = target.url ?: ""
                            target.evaluateJavascript(script) { result ->
                                // Re-check after the bridge round-trip: the
                                // activity may have been destroyed while the
                                // script ran — never requeue work or read the
                                // WebView past that point.
                                if (isDestroyed || isFinishing || !pollStarted) return@evaluateJavascript
                                // Never log the raw script result: it may carry
                                // clearance tokens or session cookies. Presence
                                // and length are enough for diagnostics.
                                val hasResult = result != null && result != "null" && result != "\"\"" && result.isNotBlank()
                                android.util.Log.d("KuronNative", "evaluateJavascript polled (present=$hasResult, chars=${result?.length ?: 0})")
                                // Completion guard: the poll script may
                                // only finish the session from the target
                                // domain or the exact CF challenge host.
                                // A result minted on any other origin is
                                // never harvested (cookies/HTML stay
                                // fail-closed downstream as well).
                                val pageUrl = target.url ?: ""
                                val trustedPage = pageUrl == dispatchedUrl &&
                                    (isTrustedSessionUrl(
                                        dispatchedUrl,
                                        sessionTargetHost,
                                    ) || isCloudflareChallengeUrl(dispatchedUrl))
                                if (hasResult && trustedPage) {
                                    android.util.Log.d("KuronNative", "Clearance found! Closing WebView.")
                                    cancelPolling()
                                    // Route through finishWithSuccess so the real page's
                                    // HTML is captured to file (RESULT_PAGE_HTML) and
                                    // captured image URLs are returned — the raw
                                    // resultIntent path above omitted both, which left
                                    // preferCapturedHtml with no pageHtml and fell back
                                    // to a Dio verify that fails CF fingerprinting.
                                    pageFinishedScriptResult = result
                                    // Single validated URL: pass the value
                                    // checked above, never re-read
                                    // target.url (it may have navigated
                                    // again across the async gap).
                                    finishWithSuccess(pageUrl)
                                } else {
                                    handler.postDelayed(this, 1000)
                                }
                            }
                        }
                    }
                    pollRunnable = runnable
                    handler.postDelayed(runnable, 1000)
                }
            }

            override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                super.onPageStarted(view, url, favicon)
                // Bind request capture to this document: URLs collected
                // under a previous main-frame document never carry over.
                captureCollector.clear()
                // SSO Check on Start
                if (checkSsoRedirect(url)) return
                
                // Inject Network Interceptor to log everything
                val interceptScript = """
                    (function() {
                        if (window.kuronInterceptInjected) return;
                        window.kuronInterceptInjected = true;
                        
                        var originalFetch = window.fetch;
                        window.fetch = function(input, init) {
                            var url = typeof input === 'string' ? input : (input && input.url ? input.url : 'unknown');
                            var headers = (init && init.headers) ? JSON.stringify(init.headers) : 'none';
                            window.KuronTokenInterface.logNetwork('FETCH url: ' + url + ' headers: ' + headers);
                            return originalFetch.apply(this, arguments);
                        };
                        
                        var originalOpen = XMLHttpRequest.prototype.open;
                        XMLHttpRequest.prototype.open = function(method, url) {
                            this._url = url;
                            window.KuronTokenInterface.logNetwork('XHR OPEN url: ' + url);
                            return originalOpen.apply(this, arguments);
                        };
                        
                        var originalSetRequestHeader = XMLHttpRequest.prototype.setRequestHeader;
                        XMLHttpRequest.prototype.setRequestHeader = function(header, value) {
                            window.KuronTokenInterface.logNetwork('XHR HEADER url: ' + this._url + ' header: ' + header + ' value: ' + value);
                            return originalSetRequestHeader.apply(this, arguments);
                        };
                    })();
                """.trimIndent()
                view?.evaluateJavascript(interceptScript, null)

                checkForSuccess(url)
                startPolling(view)
            }

            // Actual visible-commit signal (Codex round 3): fires only
            // when a main-frame page actually commits and becomes
            // visible — unlike onPageStarted (any navigation attempt)
            // or onPageFinished (also fires for blank/error documents).
            // Only a trusted-domain (or exact CF challenge host)
            // commit counts; everything else stays uncommitted so a
            // denied divert before any visible page still finishes
            // with the recoverable error result.
            override fun onPageCommitVisible(view: WebView?, url: String?) {
                super.onPageCommitVisible(view, url)
                if (isTrustedSessionUrl(url, sessionTargetHost) ||
                    isCloudflareChallengeUrl(url)
                ) {
                    hasCommittedPage = true
                }
                android.util.Log.d(
                    "KuronNative",
                    "WV commit-visible host=${VideoDiagnosticSanitizer.hostOf(url)} committed=$hasCommittedPage",
                )
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                android.util.Log.d(
                    "KuronNative",
                    "WV page-finished host=${VideoDiagnosticSanitizer.hostOf(url)} committed=$hasCommittedPage",
                )
                // SSO Check on Finish
                if (checkSsoRedirect(url)) return
                
                checkForSuccess(url)
                startPolling(view)
                
                // Update title
                view?.title?.let {
                    supportActionBar?.title = it
                }
                
                // Force sync cookies on page finish
                CookieManager.getInstance().flush()

                // Declarative ad-slot hiding (visible route only): fixed
                // removal program over validated tokens, session origin
                // only. Foreign origins (challenge pages/iframes), login,
                // repair and unconfigured flows never reach this branch.
                if (readerFilteringActive(isReaderSession, contentHideSelectors)) {
                    val pageUrl = view?.url
                    if (pageUrl != null &&
                        isTrustedSessionUrl(pageUrl, sessionTargetHost)
                    ) {
                        buildHideScript(contentHideSelectors)?.let { script ->
                            view?.evaluateJavascript(script, null)
                        }
                    }
                }

                // Check for Auto-Close Cookie (Generic)
                if (autoCloseOnCookie != null) {
                    val cookies = CookieManager.getInstance().getCookie(url)
                    if (matchesAutoCloseCookie(cookies, autoCloseOnCookie)) {
                        // Skip auto-close if the page is still a CF challenge page.
                        // Turnstile sets cf_clearance pre-challenge — closing early
                        // would skip user-interactive challenge solving.
                        val title = view?.title ?: ""
                        val isChallengePage = title.isBlank() ||
                            title.contains("Just a moment", ignoreCase = true) ||
                            title.contains("Attention Required", ignoreCase = true) ||
                            title.contains("security verification", ignoreCase = true) ||
                            url?.contains("challenge-platform") == true
                        if (!isChallengePage) {
                            android.util.Log.i("KuronNative", "✅ Auto-close cookie '$autoCloseOnCookie' detected! Closing WebView.")
                            finishWithSuccess(url ?: "")
                        } else {
                            android.util.Log.i("KuronNative", "⏳ Auto-close cookie '$autoCloseOnCookie' found but page is still a challenge page ('$title'). Waiting for user interaction.")
                        }
                    }
                }
            }

            // Sanitized load diagnostics (host + numeric codes only —
            // never full URLs, descriptions or query data). These were
            // previously invisible: HTTP/load failures left only a
            // blank WebView with no trace in any device log.
            override fun onReceivedHttpError(
                view: WebView?,
                request: WebResourceRequest?,
                errorResponse: WebResourceResponse?,
            ) {
                super.onReceivedHttpError(view, request, errorResponse)
                android.util.Log.w(
                    "KuronNative",
                    "WV http-error host=${VideoDiagnosticSanitizer.hostOf(request?.url?.toString())} " +
                        "status=${errorResponse?.statusCode ?: 0} " +
                        "mainFrame=${request?.isForMainFrame == true}",
                )
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: android.webkit.WebResourceError?,
            ) {
                super.onReceivedError(view, request, error)
                android.util.Log.w(
                    "KuronNative",
                    "WV load-error host=${VideoDiagnosticSanitizer.hostOf(request?.url?.toString())} " +
                        "code=${error?.errorCode ?: 0} " +
                        "mainFrame=${request?.isForMainFrame == true}",
                )
            }

            override fun onReceivedSslError(view: WebView?, handler: SslErrorHandler?, error: SslError?) {
                val primaryError = error?.primaryError ?: "unknown"
                android.util.Log.w("KuronNative", "SSL error: type=$primaryError host=${VideoDiagnosticSanitizer.hostOf(error?.url)}")
                // Fail closed: an untrusted certificate must never be
                // bypassed. Cancel the load and finish with a recoverable SSL
                // error so the Dart side surfaces it instead of trusting any
                // cookies or HTML captured from the session.
                handler?.cancel()
                if (!hasFinishedResult) {
                    hasFinishedResult = true
                    // Manual finish path: stop the clearance poller.
                    cancelPolling()
                    captureCollector.finished = true
                    val resultIntent = Intent()
                    resultIntent.putExtra(RESULT_ERROR_CODE, ERROR_SSL_UNTRUSTED)
                    resultIntent.putExtra(
                        RESULT_ERROR_MESSAGE,
                        "Untrusted certificate (type=$primaryError). " +
                            "Connection closed without loading the page.",
                    )
                    setResult(Activity.RESULT_CANCELED, resultIntent)
                    finish()
                }
            }

            // AdBlock Implementation
            override fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): android.webkit.WebResourceResponse? {
                val requestUrl = request?.url?.toString() ?: return super.shouldInterceptRequest(view, request)

                // Sniff for Authorization header (Schale Clearance) — same registrable domain as session target only
                val requestHost = request?.url?.host
                val sessionHost = sessionTargetHost // immutable snapshot (mutable field)
                val sniffAllowed = sessionHost != null &&
                    requestHost != null &&
                    registrableDomain(requestHost) == registrableDomain(sessionHost)
                if (sniffAllowed) {
                    val authHeader = request.requestHeaders?.entries?.firstOrNull { it.key.equals("Authorization", ignoreCase = true) }?.value
                    if (authHeader != null && authHeader.startsWith("Bearer ", ignoreCase = true)) {
                        val token = authHeader.substring(7).trim()
                        if (token.isNotBlank() && token != "null" && token.length > 10) {
                            android.util.Log.d("KuronNative", "Caught token from Authorization header (length=${token.length})")
                            view?.postDelayed({
                                // The 1s cookie-settle delay can outlive the
                                // activity: never touch the WebView or finish
                                // with a result after destroy.
                                if (isDestroyed || isFinishing || hasFinishedResult) return@postDelayed
                                val cookieManager = android.webkit.CookieManager.getInstance()
                                cookieManager.flush()
                                // F1: the page may have navigated away during the
                                // delay — harvest only from the session domain.
                                val sniffHarvestUrl = view.url ?: sessionTargetHost
                                // Bind completion to the harvest document:
                                // if the WebView navigated off-domain
                                // during the settle delay, do not finish
                                // (the sniffed token stays unexported).
                                if (!isTrustedSessionUrl(sniffHarvestUrl, sessionTargetHost)) {
                                    android.util.Log.w("KuronNative", "Dropping auth-sniff completion for untrusted URL: $sniffHarvestUrl")
                                    return@postDelayed
                                }
                                val cookiesStr = if (isTrustedSessionUrl(sniffHarvestUrl, sessionTargetHost)) {
                                    cookieManager.getCookie(sniffHarvestUrl)?.split(";")?.filter { it.isNotBlank() }?.distinct()?.joinToString("; ") ?: ""
                                } else {
                                    android.util.Log.w("KuronNative", "Skipping auth-sniff cookie harvest for untrusted URL: $sniffHarvestUrl")
                                    ""
                                }
                                val cookieList = arrayListOf(cookiesStr)

                                val resultIntent = Intent()
                                // Same shared aggregate budget as the other two
                                // success paths: the sniffed bearer token must
                                // never bypass the total either.
                                val sniffBudget = ResultExtrasBudget()
                                putBudgetedString(
                                    resultIntent, RESULT_CURRENT_URL, view.url, sniffBudget,
                                )
                                putBudgetedString(
                                    resultIntent, RESULT_USER_AGENT,
                                    view.settings.userAgentString, sniffBudget,
                                )
                                sniffBudget.charge(8)
                                resultIntent.putExtra(RESULT_USED_SSL_FALLBACK, usedSslFallback)
                                putBudgetedString(
                                    resultIntent, "pageFinishedScriptResult", token, sniffBudget,
                                )
                                putBudgetedStringList(
                                    resultIntent, RESULT_COOKIES, cookieList, sniffBudget,
                                )

                                // Manual finish path: stop the clearance poller.
                                cancelPolling()
                                setResult(android.app.Activity.RESULT_OK, resultIntent)
                                finish()
                            }, 1000) // Delay 1 second to ensure cookies are written
                            return super.shouldInterceptRequest(view, request)
                        }
                    }
                }

                if (captureRequestPatterns.any { requestUrl.contains(it) }) {
                    //  MangaFire captures one AJAX URL and exits; HentaiRead
                    // collects many image URLs, so keep the old list behavior unless
                    // the caller explicitly enabled blockNetworkImages capture mode.
                    if (blockNetworkImages) {
                        view?.post {
                            if (isDestroyed || isFinishing || hasFinishedResult) return@post
                            finishWithSuccess(webView.url ?: url, requestUrl)
                        }
                        return emptyResponse()
                    }
                    captureCollector.tryAdd(requestUrl)
                    // Don't block – let the image load normally in WebView
                }

                if (captureRequestPatterns.isNotEmpty() &&
                    requestUrl != url &&
                    allowRequestPatterns.none { requestUrl.contains(it) }
                ) {
                    return emptyResponse()
                }

                if (enableAdBlock && request != null) {
                    if (AdBlocker.isAd(requestUrl)) {
                        android.util.Log.d("KuronNative", "🚫 Blocked Ad: $requestUrl")
                        // Return empty response to block
                        return emptyResponse()
                    }
                }
                return super.shouldInterceptRequest(view, request)
            }

            // SSO Redirect Interception
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                val url = request?.url?.toString()
                if (checkSsoRedirect(url)) return true
                // F1: keep foreign origins out of this credential-bearing
                // WebView. The pure decision (mainFrameNavigationAction)
                // allows same-domain and — for bypass sessions only — the
                // Cloudflare challenge domain; every other main-frame
                // http(s) navigation is denied IN PLACE (log host only,
                // never the URL). No ACTION_VIEW external hijack: it
                // yanked the user to the phone browser and left this
                // WebView blank (Lagoonscans). Subframe navigations and
                // non-http(s) schemes keep the previous behavior.
                // Explicit session intent: only non-reader sessions are
                // bypass sessions. Filtered AND unfiltered reader
                // sessions deny every foreign main-frame host.
                val bypassSession = !isReaderSession
                val action = mainFrameNavigationAction(
                    url,
                    sessionTargetHost,
                    request?.isForMainFrame ?: true,
                    bypassSession,
                )
                if (action == BypassNavigationAction.DENY_IN_PLACE) {
                    val deniedHost = VideoDiagnosticSanitizer.hostOf(url)
                    android.util.Log.w(
                        "KuronNative",
                        "WV deny-in-place host=${deniedHost ?: "unknown"} " +
                            "committed=$hasCommittedPage readerSession=$isReaderSession",
                    )
                    // Denied before anything committed = permanently
                    // blank screen (the Lagoonscans report). Surface a
                    // recoverable error result instead so Dart shows a
                    // failure, not a dark void. After a commit the
                    // current page stays put (deny in place).
                    if (shouldFinishOnDeniedNavigation(
                            hasCommittedPage,
                            hasFinishedResult,
                        )
                    ) {
                        finishNavigationDenied(deniedHost)
                    }
                    return true
                }
                return super.shouldOverrideUrlLoading(view, request)
            }
        }
        
        android.util.Log.i(
            "KuronNative",
            "WV load host=${VideoDiagnosticSanitizer.hostOf(url)} " +
                "readerSession=$isReaderSession",
        )
        webView.loadUrl(url)
    }

    /**
     * Fail-closed error finish for a main-frame navigation denied
     * before any page committed (see [shouldFinishOnDeniedNavigation]):
     * mirrors the SSL-error path so Dart surfaces a recoverable error
     * (errorCode forwarded by the plugin) instead of a blank WebView.
     * Host-only message — never the denied URL.
     */
    private fun finishNavigationDenied(host: String?) {
        if (hasFinishedResult) return
        hasFinishedResult = true
        cancelPolling()
        captureCollector.finished = true
        android.util.Log.w(
            "KuronNative",
            "WV finish-navigation-denied host=${host ?: "unknown"}",
        )
        val resultIntent = Intent()
        resultIntent.putExtra(RESULT_ERROR_CODE, ERROR_NAVIGATION_DENIED)
        resultIntent.putExtra(
            RESULT_ERROR_MESSAGE,
            "Navigation denied before page load (host=${host ?: "unknown"}).",
        )
        setResult(Activity.RESULT_CANCELED, resultIntent)
        finish()
    }
    
    private fun getDomainFromUrl(url: String): String {
        return try {
            val uri = android.net.Uri.parse(url)
            uri.host ?: url
        } catch (e: Exception) {
            url
        }
    }

    private fun checkForSuccess(url: String?) {
        if (url == null) return

        // 1. Check URL patterns if filters provided
        if (successFilters.isNotEmpty()) {
            for (filter in successFilters) {
                if (url.contains(filter)) {
                    finishWithSuccess(url)
                    return
                }
            }
        }
        
        // 2. Fallback or specific logic could go here
        // For Crotpedia, we might just rely on the user closing the activity 
        // OR the flutter side passing specific success URLs (like 'wp-admin').
    }

    private fun checkSsoRedirect(url: String?): Boolean {
        if (url == null || ssoRedirectUrl == null) return false
        
        // Exact match or starts with (for query params)
        if (url.startsWith(ssoRedirectUrl!!)) {
             android.util.Log.i("KuronNative", "🔐 SSO Redirect Captured: $url")
             finishWithSuccess(url)
             return true
        }
        return false
    }

    private fun finishWithSuccess(currentUrl: String, capturedRequestUrl: String? = null) {
        if (hasFinishedResult) {
            return
        }
        hasFinishedResult = true
        // The result is decided: stop the clearance poller here (not just in
        // onDestroy) so no further script evaluates or requeues past this point.
        cancelPolling()
        // Stop the Binder thread from appending once the result is decided.
        captureCollector.finished = true

        val fallbackCurrentUrl = if (currentUrl.isBlank()) webView.url ?: "" else currentUrl

        if (!capturedRequestUrl.isNullOrBlank()) {
            completeWithSuccessResult(
                currentUrl = fallbackCurrentUrl,
                resolvedImageUrl = null,
                capturedRequestUrl = capturedRequestUrl,
            )
            return
        }

        try {
            // Document identity at dispatch (see poll guard): the
            // extraction script runs on this document. The completion
            // is bound to it only if the extraction's own reported URL
            // agrees; a mismatch means a navigation intervened and the
            // extraction's (foreign) identity wins the label, so the
            // funnel below strips its payloads.
            val dispatchedUrl = webView.url ?: fallbackCurrentUrl
            webView.evaluateJavascript(buildImageExtractionScript()) { rawResult ->
                val extraction = parseImageExtractionResult(rawResult)
                val validatedUrl = if (
                    extraction.currentUrl == null ||
                    extraction.currentUrl == dispatchedUrl
                ) {
                    dispatchedUrl
                } else {
                    extraction.currentUrl
                }
                val maySpoolHtml = isTrustedSessionUrl(
                    validatedUrl,
                    sessionTargetHost,
                ) || isCloudflareChallengeUrl(validatedUrl)
                // Capture HTML to file before finishing (avoids OOM in Intent)
                if (capturedPageHtmlPath == null && maySpoolHtml) {
                    try {
                        webView.evaluateJavascript(buildHtmlCaptureScript()) { raw ->
                            // Callback-time document binding: the HTML
                            // evaluation returns no URL of its own, so
                            // spool only if the top document is still the
                            // dispatched one at callback time.
                            val spoolBound = validatedUrl == dispatchedUrl &&
                                (webView.url ?: "") == dispatchedUrl
                            if (spoolBound && raw != null && shouldSpoolCapturedHtml(raw.length)) {
                                try {
                                    val htmlFile = java.io.File(cacheDir, "captured_${System.currentTimeMillis()}.html")
                                    htmlFile.writeText(raw)
                                    capturedPageHtmlPath = htmlFile.absolutePath
                                } catch (_: Exception) { }
                            } else if (raw != null) {
                                android.util.Log.w(
                                    "KuronNative",
                                    "Skipping HTML spool: page too large (chars=${raw.length}, cap=$MAX_SPOOLED_HTML_CHARS)",
                                )
                            }
                            completeWithSuccessResult(
                                currentUrl = validatedUrl,
                                resolvedImageUrl = extraction.imageUrl,
                                resolvedImageUrls = extraction.imageUrls,
                                domLinks = extraction.domLinks,
                                capturedRequestUrl = null,
                            )
                        }
                    } catch (_: Exception) {
                        completeWithSuccessResult(
                            currentUrl = validatedUrl,
                            resolvedImageUrl = extraction.imageUrl,
                            capturedRequestUrl = null,
                        )
                    }
                } else {
                    completeWithSuccessResult(
                        currentUrl = validatedUrl,
                        resolvedImageUrl = extraction.imageUrl,
                        capturedRequestUrl = null,
                    )
                }
            }
        } catch (_: Exception) {
            completeWithSuccessResult(
                currentUrl = fallbackCurrentUrl,
                resolvedImageUrl = null,
                capturedRequestUrl = null,
            )
        }
    }

    private fun completeWithSuccessResult(
        currentUrl: String,
        resolvedImageUrl: String?,
        capturedRequestUrl: String?,
        resolvedImageUrls: List<String> = emptyList(),
        domLinks: List<String> = emptyList(),
    ) {
        val cookieManager = CookieManager.getInstance()
        cookieManager.flush() // Ensure sync
        
        // F1: never harvest cookies from a page outside the session target
        // domain — return them empty so the flow fails closed downstream.
        val cookies = if (isTrustedSessionUrl(currentUrl, sessionTargetHost)) {
            cookieManager.getCookie(currentUrl) // Returns "key=value; key2=value2"
        } else {
            android.util.Log.w("KuronNative", "Skipping cookie harvest for untrusted WebView URL: $currentUrl")
            null
        }
        android.util.Log.d("KuronNative", "WebView Finishing. URL: $currentUrl")
        android.util.Log.d("KuronNative", "Cookies found: ${cookies?.split(";")?.size ?: 0} cookie(s)")

        // F1 funnel: captured content (HTML spool, captured/DOM image
        // URLs, DOM links) is exported ONLY when the completion's single
        // labeled URL is the session domain or the exact CF challenge
        // host. Every completion path (poll, sniff, captured-request,
        // success-filter, SSO) funnels through here, so a foreign label
        // strips payloads regardless of which trigger fired. Scalars
        // (currentUrl/UA/cookies-empty) still exported for diagnostics;
        // Dart additionally requires strict provenance to serve content.
        val exportTrusted = isTrustedSessionUrl(currentUrl, sessionTargetHost) ||
            isCloudflareChallengeUrl(currentUrl)
        if (!exportTrusted) {
            android.util.Log.w("KuronNative", "Stripping captured payloads for untrusted completion URL: $currentUrl")
        }
        
        // Helper to get cookies for the base domain too if redirected
        // But getCookie(url) usually gets applicable cookies.
        
        val resultIntent = Intent()

        // ONE aggregate budget for every extra below: critical small scalars
        // are charged first (they always fit), then the attacker-influenced
        // variable payloads share whatever remains. Nothing bypasses it.
        val budget = ResultExtrasBudget()

        // We return the raw cookie string, let Dart parse it to list if needed
        // Or we can split it here.
        if (cookies != null) {
            val rawCookies = cookies.split(";")
            val cookieList = budget.takeList(rawCookies.map { it.trim() })
            if (cookieList.size < rawCookies.size) {
                android.util.Log.w(
                    "KuronNative",
                    "Truncated cookies to result extras budget " +
                        "(kept=${cookieList.size}/${rawCookies.size})",
                )
            }
            resultIntent.putStringArrayListExtra(RESULT_COOKIES, ArrayList(cookieList))
        }
        
        putBudgetedString(resultIntent, RESULT_CURRENT_URL, currentUrl, budget)
        putBudgetedString(
            resultIntent, RESULT_USER_AGENT, webView.settings.userAgentString, budget,
        )
        budget.charge(8)
        resultIntent.putExtra(RESULT_USED_SSL_FALLBACK, usedSslFallback)
        putBudgetedString(
            resultIntent, "pageFinishedScriptResult", pageFinishedScriptResult, budget,
        )

        // Pass saved HTML file path if available (trusted completions only)
        putBudgetedString(
            resultIntent,
            RESULT_PAGE_HTML,
            if (exportTrusted) capturedPageHtmlPath else null,
            budget,
        )
        // Pass captured image URLs (from shouldInterceptRequest, capped)
        putBudgetedStringList(
            resultIntent, RESULT_CAPTURED_IMAGE_URLS,
            if (exportTrusted) captureCollector.snapshot().ifEmpty { null } else null,
            budget,
        )

        if (exportTrusted && resolvedImageUrls.isNotEmpty()) {
            putBudgetedStringList(
                resultIntent, RESULT_RESOLVED_IMAGE_URLS, resolvedImageUrls, budget,
            )
        } else if (exportTrusted) {
            putBudgetedStringList(
                resultIntent,
                RESULT_RESOLVED_IMAGE_URLS,
                if (!resolvedImageUrl.isNullOrBlank()) listOf(resolvedImageUrl) else null,
                budget,
            )
        }
        putBudgetedStringList(
            resultIntent,
            RESULT_DOM_LINKS,
            if (exportTrusted) domLinks.ifEmpty { null } else null,
            budget,
        )
        putBudgetedString(
            resultIntent, RESULT_RESOLVED_IMAGE_URL,
            if (exportTrusted) resolvedImageUrl?.ifBlank { null } else null,
            budget,
        )
        putBudgetedString(
            resultIntent, RESULT_CAPTURED_REQUEST_URL,
            if (exportTrusted) capturedRequestUrl?.ifBlank { null } else null,
            budget,
        )
        
        setResult(Activity.RESULT_OK, resultIntent)
        finish()
    }

    /**
     * Puts a scalar extra through the shared [ResultExtrasBudget]: present
     * values are kept whenever they fit, oversized ones are dropped with a
     * warning (fail closed) instead of risking TransactionTooLargeException.
     */
    private fun putBudgetedString(
        intent: Intent,
        name: String,
        value: String?,
        budget: ResultExtrasBudget,
    ) {
        if (value == null) return
        val taken = budget.takeString(value)
        if (taken != null) {
            intent.putExtra(name, taken)
        } else {
            android.util.Log.w(
                "KuronNative",
                "Dropping $name over result extras budget (chars=${value.length})",
            )
        }
    }

    /** Puts a string-list extra through the shared budget, truncating the tail. */
    private fun putBudgetedStringList(
        intent: Intent,
        name: String,
        values: List<String>?,
        budget: ResultExtrasBudget,
    ) {
        if (values.isNullOrEmpty()) return
        val taken = budget.takeList(values)
        if (taken.size < values.size) {
            android.util.Log.w(
                "KuronNative",
                "Truncated $name to result extras budget (kept=${taken.size}/${values.size})",
            )
        }
        intent.putStringArrayListExtra(name, ArrayList(taken))
    }

    private fun emptyResponse(): WebResourceResponse {
        return WebResourceResponse(
            "text/plain",
            "utf-8",
            ByteArrayInputStream(ByteArray(0)),
        )
    }

    private fun buildImageExtractionScript(): String {
        val selectorsJson = JSONArray(domImageSelectors).toString()
        val attributesJson = JSONArray(domImageAttributes).toString()
        val linkSelectorsJson = JSONArray(domLinkSelectors).toString()

        return """
            (function() {
              const imageSelectors = $selectorsJson;
              const imageAttributes = $attributesJson;
              const linkSelectors = $linkSelectorsJson;
              const toAbsolute = (value) => {
                if (!value) return '';
                try {
                  return new URL(value, window.location.href).toString();
                } catch (_) {
                  return value;
                }
              };
              const firstSrcSet = (value) => {
                if (!value) return '';
                const first = value.split(',')[0] || '';
                return first.trim().split(' ')[0] || '';
              };
              const nearestAnchorHref = (node) => {
                let current = node;
                while (current) {
                  if ((current.tagName || '').toLowerCase() === 'a') {
                    const href = current.getAttribute('href');
                    if (href) return toAbsolute(href.trim());
                  }
                  current = current.parentElement;
                }
                return '';
              };
              const extractFromNode = (node) => {
                if (!node) return '';
                const candidates = [node];
                if (typeof node.querySelectorAll === 'function') {
                  node.querySelectorAll('img').forEach((img) => candidates.push(img));
                }
                for (const candidate of candidates) {
                  if (!candidate || typeof candidate.getAttribute !== 'function') continue;
                  for (const attr of imageAttributes) {
                    const value = candidate.getAttribute(attr);
                    if (value) return toAbsolute(value.trim());
                  }
                  const srcSet = firstSrcSet(candidate.getAttribute('srcset'));
                  if (srcSet) return toAbsolute(srcSet);
                  const wrappedLink = nearestAnchorHref(candidate);
                  if (wrappedLink) return wrappedLink;
                }
                const directHref = typeof node.getAttribute === 'function' ? node.getAttribute('href') : '';
                if (directHref) return toAbsolute(directHref.trim());
                const nestedLink = typeof node.querySelector === 'function' ? node.querySelector('a[href]') : null;
                const nestedHref = nestedLink && typeof nestedLink.getAttribute === 'function'
                  ? nestedLink.getAttribute('href')
                  : '';
                if (nestedHref) return toAbsolute(nestedHref.trim());
                return '';
              };

              let imageUrl = '';
              const imageUrls = [];
              const seenImages = new Set();
              for (const selector of imageSelectors) {
                try {
                  const nodes = document.querySelectorAll(selector);
                  for (const node of nodes) {
                    const extracted = extractFromNode(node);
                    if (extracted && !seenImages.has(extracted)) {
                      seenImages.add(extracted);
                      imageUrls.push(extracted);
                      if (!imageUrl) imageUrl = extracted;
                      if (imageUrls.length >= 500) break;
                    }
                  }
                  if (imageUrls.length >= 500) break;
                } catch (_) {}
              }

              const domLinks = [];
              for (const selector of linkSelectors) {
                let linkVal = '';
                try {
                  const node = document.querySelector(selector);
                  const href = node && typeof node.getAttribute === 'function'
                    ? node.getAttribute('href')
                    : '';
                  if (href) {
                    linkVal = toAbsolute(href.trim());
                    if (!imageUrl) imageUrl = linkVal;
                  }
                } catch (_) {}
                domLinks.push(linkVal);
              }

              return {
                currentUrl: window.location.href || '',
                imageUrl: imageUrl || '',
                imageUrls: imageUrls,
                domLinks: domLinks,
              };
            })();
        """.trimIndent()
    }

    private fun parseImageExtractionResult(rawResult: String?): ImageExtractionResult {
        if (rawResult.isNullOrBlank() || rawResult == "null") {
            return ImageExtractionResult()
        }

        return try {
            val normalized = if (rawResult.startsWith("\"")) {
                JSONObject("""{"value":$rawResult}""").optString("value")
            } else {
                rawResult
            }
            val json = JSONObject(normalized)
            val imageUrlsArr = json.optJSONArray("imageUrls")
            val imageUrls = mutableListOf<String>()
            if (imageUrlsArr != null) {
                for (i in 0 until minOf(imageUrlsArr.length(), 500)) {
                    val v = imageUrlsArr.optString(i).trim()
                    if (v.isNotEmpty()) imageUrls.add(v)
                }
            }
            val domLinksArr = json.optJSONArray("domLinks")
            val domLinks = mutableListOf<String>()
            if (domLinksArr != null) {
                for (i in 0 until minOf(domLinksArr.length(), 20)) {
                    domLinks.add(domLinksArr.optString(i).trim())
                }
            }
            ImageExtractionResult(
                currentUrl = json.optString("currentUrl").takeIf { it.isNotBlank() },
                imageUrl = json.optString("imageUrl").takeIf { it.isNotBlank() },
                imageUrls = imageUrls,
                domLinks = domLinks,
            )
        } catch (_: Exception) {
            ImageExtractionResult()
        }
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        if (item.itemId == android.R.id.home) {
            if (backPressCancels(webView.canGoBack(), domImageSelectors.isNotEmpty(), isReaderSession)) {
                setResult(Activity.RESULT_CANCELED)
                finish()
                return true
            }
            // Check for cookies even on manual close, 
            // incase user logged in but didn't trigger a specific URL filter
            finishWithSuccess(webView.url ?: "")
            return true
        }
        return super.onOptionsItemSelected(item)
    }
    
    override fun onBackPressed() {
        if (webView.canGoBack()) {
            webView.goBack()
        } else if (backPressCancels(webView.canGoBack(), domImageSelectors.isNotEmpty(), isReaderSession)) {
            setResult(Activity.RESULT_CANCELED)
            finish()
        } else {
            // Return validation on back press too
            finishWithSuccess(webView.url ?: "")
        }
    }

    private var domExtractionTimeoutRunnable: Runnable? = null

    // Activity-owned script-poll state (P2 #10): the clearance poller used
    // to live inside the anonymous WebViewClient with no teardown handle, so
    // its Handler kept firing until the process noticed isFinishing. Owned
    // here, cancelled on exit and on destroy.
    private var pollStarted = false
    private var pollHandler: android.os.Handler? = null
    private var pollRunnable: Runnable? = null

    private fun cancelPolling() {
        val handler = pollHandler
        val runnable = pollRunnable
        pollHandler = null
        pollRunnable = null
        pollStarted = false
        if (handler != null && runnable != null) {
            handler.removeCallbacks(runnable)
        }
    }

    override fun onDestroy() {
        cancelPolling()
        domExtractionTimeoutRunnable?.let { webView.removeCallbacks(it) }
        domExtractionTimeoutRunnable = null
        // No more Binder callbacks after destroy; release the URLs so a
        // retained activity cannot pin them.
        captureCollector.finished = true
        try {
            webView.stopLoading()
        } catch (_: Exception) {
        }
        // Detach from the window before destroy: a WebView destroyed while
        // still attached can keep its renderer (and this activity) alive.
        try {
            (webView.parent as? android.view.ViewGroup)?.removeView(webView)
        } catch (_: Exception) {
        }
        webView.removeAllViews()
        webView.destroy()
        super.onDestroy()
    }

    private fun pruneStaleSpoolFiles() {
        try {
            val now = System.currentTimeMillis()
            cacheDir.listFiles()?.forEach { file ->
                if (file.name.startsWith("captured_") &&
                    file.name.endsWith(".html") &&
                    isStaleSpoolFile(file.lastModified(), now)
                ) {
                    try {
                        file.delete()
                    } catch (_: Exception) {
                    }
                }
            }
        } catch (_: Exception) {
        }
    }

    private data class ImageExtractionResult(
        val currentUrl: String? = null,
        val imageUrl: String? = null,
        val imageUrls: List<String> = emptyList(),
        val domLinks: List<String> = emptyList(),
    )
}

/**
 * Outcome of the F1 main-frame navigation guard in
 * [WebViewActivity.mainFrameNavigationAction]. Deliberately has no
 * open-externally variant: foreign navigations are denied in place.
 * Top-level so JVM unit tests reference it directly.
 */
internal enum class BypassNavigationAction {
    ALLOW,
    DENY_IN_PLACE,
}

/**
 * Running aggregate byte budget for one result Intent (P2 #7). EVERY success
 * extra — scalars and lists alike, on every success path — is charged here
 * first, so no field can bypass the total or be capped in isolation. Costs
 * use the UTF-16 parcel estimate. Top-level (not companion-nested) so JVM
 * unit tests reference it directly. Pure; no android.* calls.
 */
internal class ResultExtrasBudget(
    totalBytes: Int = WebViewActivity.MAX_RESULT_EXTRAS_BYTES,
) {
    var remaining: Int = totalBytes
        private set

    fun charge(bytes: Int): Boolean {
        if (bytes < 0 || bytes > remaining) return false
        remaining -= bytes
        return true
    }

    /** Returns [value] iff it fits; null means drop-with-warning. */
    fun takeString(value: String?): String? {
        if (value == null) return null
        return if (charge(WebViewActivity.costOfExtraString(value))) value else null
    }

    /** Head-first truncation against the remaining budget. */
    fun takeList(values: List<String>?): List<String> {
        if (values.isNullOrEmpty()) return emptyList()
        return WebViewActivity.truncateListToBudget(values, remaining).also { kept ->
            remaining -= kept.sumOf { WebViewActivity.costOfExtraString(it) }
        }
    }
}
