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
                // F1: any page loaded in this WebView can call the bridge, so
                // ignore calls from origins outside the session target domain
                // instead of harvesting their cookies into the session.
                val bridgeUrl = webView.url
                if (!isTrustedSessionUrl(bridgeUrl, sessionTargetHost)) {
                    android.util.Log.w("KuronNative", "Ignoring sendToken from untrusted origin: $bridgeUrl")
                    return
                }
                runOnUiThread {
                    if (isDestroyed || isFinishing) return@runOnUiThread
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
                                if (hasResult) {
                                    android.util.Log.d("KuronNative", "Clearance found! Closing WebView.")
                                    cancelPolling()
                                    // Route through finishWithSuccess so the real page's
                                    // HTML is captured to file (RESULT_PAGE_HTML) and
                                    // captured image URLs are returned — the raw
                                    // resultIntent path above omitted both, which left
                                    // preferCapturedHtml with no pageHtml and fell back
                                    // to a Dio verify that fails CF fingerprinting.
                                    pageFinishedScriptResult = result
                                    finishWithSuccess(target.url ?: sessionTargetHost ?: "")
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

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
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

            override fun onReceivedSslError(view: WebView?, handler: SslErrorHandler?, error: SslError?) {
                val primaryError = error?.primaryError ?: "unknown"
                android.util.Log.w("KuronNative", "SSL error: type=$primaryError url=${error?.url}")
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
                // WebView. Only main-frame http(s) navigations are diverted;
                // subframe navigations (e.g. Cloudflare challenge iframes)
                // and non-http(s) schemes keep the previous behavior.
                val isMainFrame = request?.isForMainFrame ?: true
                val isHttp = request?.url?.scheme?.lowercase() == "http" ||
                    request?.url?.scheme?.lowercase() == "https"
                if (isMainFrame && isHttp && url != null &&
                    !isTrustedSessionUrl(url, sessionTargetHost)
                ) {
                    if (readerFilteringActive(isReaderSession, contentHideSelectors)) {
                        // Visible-reader ad boundary: deny the popup /
                        // redirect in place (log host only, never the URL)
                        // instead of yanking the user to an external browser.
                        android.util.Log.w(
                            "KuronNative",
                            "Denying foreign navigation in filtered reader: " +
                                (request?.url?.host ?: "unknown"),
                        )
                        return true
                    }
                    android.util.Log.w("KuronNative", "Blocking untrusted WebView navigation: $url")
                    openUntrustedExternally(url)
                    return true
                }
                return super.shouldOverrideUrlLoading(view, request)
            }
        }
        
        webView.loadUrl(url)
    }
    
    private fun getDomainFromUrl(url: String): String {
        return try {
            val uri = android.net.Uri.parse(url)
            uri.host ?: url
        } catch (e: Exception) {
            url
        }
    }

    private fun openUntrustedExternally(url: String) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url)))
        } catch (_: Exception) {
            android.util.Log.w("KuronNative", "No handler for untrusted URL, dropping navigation: $url")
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
            webView.evaluateJavascript(buildImageExtractionScript()) { rawResult ->
                val extraction = parseImageExtractionResult(rawResult)
                // Capture HTML to file before finishing (avoids OOM in Intent)
                if (capturedPageHtmlPath == null) {
                    try {
                        webView.evaluateJavascript(buildHtmlCaptureScript()) { raw ->
                            if (raw != null && shouldSpoolCapturedHtml(raw.length)) {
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
                                currentUrl = extraction.currentUrl ?: fallbackCurrentUrl,
                                resolvedImageUrl = extraction.imageUrl,
                                resolvedImageUrls = extraction.imageUrls,
                                domLinks = extraction.domLinks,
                                capturedRequestUrl = null,
                            )
                        }
                    } catch (_: Exception) {
                        completeWithSuccessResult(
                            currentUrl = extraction.currentUrl ?: fallbackCurrentUrl,
                            resolvedImageUrl = extraction.imageUrl,
                            capturedRequestUrl = null,
                        )
                    }
                } else {
                    completeWithSuccessResult(
                        currentUrl = extraction.currentUrl ?: fallbackCurrentUrl,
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

        // Pass saved HTML file path if available
        putBudgetedString(resultIntent, RESULT_PAGE_HTML, capturedPageHtmlPath, budget)
        // Pass captured image URLs (from shouldInterceptRequest, capped)
        putBudgetedStringList(
            resultIntent, RESULT_CAPTURED_IMAGE_URLS,
            captureCollector.snapshot().ifEmpty { null }, budget,
        )

        if (resolvedImageUrls.isNotEmpty()) {
            putBudgetedStringList(
                resultIntent, RESULT_RESOLVED_IMAGE_URLS, resolvedImageUrls, budget,
            )
        } else {
            putBudgetedStringList(
                resultIntent,
                RESULT_RESOLVED_IMAGE_URLS,
                if (!resolvedImageUrl.isNullOrBlank()) listOf(resolvedImageUrl) else null,
                budget,
            )
        }
        putBudgetedStringList(
            resultIntent, RESULT_DOM_LINKS, domLinks.ifEmpty { null }, budget,
        )
        putBudgetedString(
            resultIntent, RESULT_RESOLVED_IMAGE_URL,
            resolvedImageUrl?.ifBlank { null }, budget,
        )
        putBudgetedString(
            resultIntent, RESULT_CAPTURED_REQUEST_URL,
            capturedRequestUrl?.ifBlank { null }, budget,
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
