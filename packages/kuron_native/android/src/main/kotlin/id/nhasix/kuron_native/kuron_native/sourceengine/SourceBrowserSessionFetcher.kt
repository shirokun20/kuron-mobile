package id.nhasix.kuron_native.kuron_native.sourceengine

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import java.net.URI
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import org.json.JSONObject
import org.json.JSONTokener

/**
 * Non-visible browser session fetcher for Cloudflare-protected HTML list
 * operations when a clearance cookie is already persisted in Android
 * [CookieManager].
 */
interface SourceBrowserSessionFetcher {
    fun hasClearanceCookie(
        url: String,
        clearanceCookieName: String = DEFAULT_CLEARANCE_COOKIE_NAME,
    ): Boolean

    @Throws(SourceHttpException::class)
    fun fetchPage(
        url: String,
        baseUrl: String,
        userAgent: String? = null,
        cancellationSignal: EngineCancellationSignal,
    ): SourceHttpResponse

    companion object {
        const val DEFAULT_CLEARANCE_COOKIE_NAME = "cf_clearance"
    }
}

/**
 * Pure helper functions for Cloudflare challenge detection, cookie inspection,
 * and same-origin/trusted-domain session checks.
 */
internal object CloudflareSessionSupport {
    private val CHALLENGE_INDICATORS = listOf(
        "checking your browser",
        "cf-challenge-form",
        "challenge-platform",
        "__cf_chl_",
        "cf-chl-",
        "cf-mitigated",
        "just a moment",
        "attention required",
        "verify you are human",
        "cf-please-wait",
    )

    fun isChallengeHtml(html: String?): Boolean {
        if (html.isNullOrBlank()) return false
        val lower = html.lowercase()
        return CHALLENGE_INDICATORS.any { lower.contains(it) }
    }

    fun hasCookieNamed(cookieHeader: String?, cookieName: String): Boolean {
        if (cookieHeader.isNullOrBlank() || cookieName.isBlank()) return false
        val target = cookieName.trim()
        return cookieHeader.split(";").any { part ->
            val idx = part.indexOf('=')
            if (idx <= 0) return@any false
            val name = part.substring(0, idx).trim()
            val value = part.substring(idx + 1).trim()
            name.equals(target, ignoreCase = true) && value.isNotEmpty()
        }
    }

    fun hasCloudflareBypassEnabled(config: Map<String, Any?>): Boolean {
        val network = config["network"] as? Map<*, *> ?: return false
        if (network["requiresBypass"] == true) return true
        val cloudflare = network["cloudflare"] as? Map<*, *> ?: return false
        return cloudflare["bypassEnabled"] == true
    }

    fun resolveClearanceCookieName(config: Map<String, Any?>): String {
        val network = config["network"] as? Map<*, *>
        val siteProtection = network?.get("siteProtection") as? Map<*, *>
        val siteCookie = (siteProtection?.get("autoCloseOnCookie") as? String)?.trim()
        if (!siteCookie.isNullOrEmpty()) return siteCookie
        val cloudflare = network?.get("cloudflare") as? Map<*, *>
        val cfCookie = (cloudflare?.get("autoCloseOnCookie") as? String)?.trim()
        if (!cfCookie.isNullOrEmpty()) return cfCookie
        return SourceBrowserSessionFetcher.DEFAULT_CLEARANCE_COOKIE_NAME
    }

    fun isSameOriginUrl(targetUrl: String?, baseUrl: String?): Boolean {
        if (targetUrl.isNullOrBlank() || baseUrl.isNullOrBlank()) return false
        return runCatching {
            val target = URI(targetUrl.trim())
            val base = URI(baseUrl.trim())
            val targetScheme = target.scheme?.lowercase() ?: return false
            val baseScheme = base.scheme?.lowercase() ?: return false
            if (targetScheme !in setOf("http", "https") || targetScheme != baseScheme) {
                return false
            }
            val targetHost = target.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false
            val baseHost = base.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false
            if (targetHost != baseHost) return false
            effectivePort(target, targetScheme) == effectivePort(base, baseScheme)
        }.getOrDefault(false)
    }

    fun isTrustedSessionNavigationUrl(currentUrl: String?, baseUrl: String?): Boolean {
        if (currentUrl.isNullOrBlank() || baseUrl.isNullOrBlank()) return false
        return runCatching {
            val current = URI(currentUrl.trim())
            val base = URI(baseUrl.trim())
            val scheme = current.scheme?.lowercase() ?: return false
            if (scheme !in setOf("http", "https")) return false
            val currentHost = current.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false
            val baseHost = base.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false
            currentHost == baseHost || currentHost.endsWith(".$baseHost")
        }.getOrDefault(false)
    }

    private fun effectivePort(uri: URI, scheme: String): Int {
        if (uri.port > 0) return uri.port
        return if (scheme == "https") 443 else 80
    }
}

/**
 * Android [WebView]-backed [SourceBrowserSessionFetcher] that runs completely
 * off-screen (never attached to an Activity or Window) and reuses the shared
 * [CookieManager] session.
 */
class AndroidWebViewSessionFetcher(
    private val contextProvider: () -> Context? = { resolveAndroidApplicationContext() },
    private val timeoutMs: Long = DEFAULT_TIMEOUT_MS,
) : SourceBrowserSessionFetcher {

    override fun hasClearanceCookie(url: String, clearanceCookieName: String): Boolean {
        val cookieHeader = runCatching {
            CookieManager.getInstance().getCookie(url)
        }.getOrNull()
        return CloudflareSessionSupport.hasCookieNamed(cookieHeader, clearanceCookieName)
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun fetchPage(
        url: String,
        baseUrl: String,
        userAgent: String?,
        cancellationSignal: EngineCancellationSignal,
    ): SourceHttpResponse {
        if (cancellationSignal.isCancelled) {
            throw SourceHttpException(
                errorCode = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                safeDiagnostics = "Request cancelled",
            )
        }
        if (!CloudflareSessionSupport.isSameOriginUrl(url, baseUrl)) {
            throw SourceHttpException(
                errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                retryable = false,
                safeDiagnostics = "Cross-origin browser session request blocked",
            )
        }
        val context = contextProvider()
            ?: throw SourceHttpException(
                errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                retryable = false,
                safeDiagnostics = "Browser session context unavailable",
            )

        val mainHandler = Handler(Looper.getMainLooper())
        val latch = CountDownLatch(1)
        val settled = AtomicBoolean(false)
        val sawChallenge = AtomicBoolean(false)
        val sawHttpChallenge = AtomicBoolean(false)
        val challengePolls = AtomicInteger(0)
        val emptyPolls = AtomicInteger(0)
        val resultRef = AtomicReference<SourceHttpResponse?>()
        val errorRef = AtomicReference<SourceHttpException?>()
        val webViewRef = AtomicReference<WebView?>()

        fun destroyOnMainThread() {
            val view = webViewRef.getAndSet(null) ?: return
            val cleanup = Runnable {
                runCatching {
                    view.stopLoading()
                    view.loadUrl("about:blank")
                    view.destroy()
                }
            }
            if (Looper.myLooper() == Looper.getMainLooper()) {
                cleanup.run()
            } else {
                mainHandler.post(cleanup)
            }
        }

        fun settleSuccess(response: SourceHttpResponse) {
            if (!settled.compareAndSet(false, true)) return
            resultRef.set(response)
            destroyOnMainThread()
            latch.countDown()
        }

        fun settleError(exception: SourceHttpException) {
            if (!settled.compareAndSet(false, true)) return
            errorRef.set(exception)
            destroyOnMainThread()
            latch.countDown()
        }

        cancellationSignal.onCancel {
            settleError(
                SourceHttpException(
                    errorCode = SourceEngineErrorCode.CANCELLED,
                    retryable = false,
                    safeDiagnostics = "Request cancelled",
                ),
            )
        }

        fun evaluateLoadedPage(view: WebView) {
            if (settled.get() || cancellationSignal.isCancelled || webViewRef.get() == null) {
                return
            }
            runCatching {
                view.evaluateJavascript(CAPTURE_PAGE_SCRIPT) { rawValue ->
                    if (settled.get()) return@evaluateJavascript
                    if (cancellationSignal.isCancelled) {
                        settleError(
                            SourceHttpException(
                                errorCode = SourceEngineErrorCode.CANCELLED,
                                retryable = false,
                                safeDiagnostics = "Request cancelled",
                            ),
                        )
                        return@evaluateJavascript
                    }
                    val payload = parseCapturedPayload(rawValue)
                    val currentUrl = payload?.first.orEmpty()
                    val html = payload?.second.orEmpty()

                    if (html.isBlank()) {
                        if (sawHttpChallenge.get()) {
                            settleError(
                                SourceHttpException(
                                    errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                                    retryable = false,
                                    safeDiagnostics = "Cloudflare challenge requires interactive WebView",
                                ),
                            )
                        } else if (emptyPolls.incrementAndGet() < MAX_EMPTY_POLLS) {
                            mainHandler.postDelayed({ evaluateLoadedPage(view) }, POLL_DELAY_MS)
                        } else {
                            settleError(
                                SourceHttpException(
                                    errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                                    retryable = false,
                                    safeDiagnostics = "Empty response from browser session",
                                ),
                            )
                        }
                        return@evaluateJavascript
                    }

                    if (CloudflareSessionSupport.isChallengeHtml(html)) {
                        sawChallenge.set(true)
                        if (challengePolls.incrementAndGet() <= MAX_CHALLENGE_POLLS) {
                            mainHandler.postDelayed({ evaluateLoadedPage(view) }, POLL_DELAY_MS)
                        } else {
                            settleError(
                                SourceHttpException(
                                    errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                                    retryable = false,
                                    safeDiagnostics = "Cloudflare clearance expired; interactive WebView required",
                                ),
                            )
                        }
                        return@evaluateJavascript
                    }

                    val effectiveUrl = currentUrl.ifBlank { url }
                    if (!CloudflareSessionSupport.isTrustedSessionNavigationUrl(effectiveUrl, baseUrl)) {
                        settleError(
                            SourceHttpException(
                                errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                                retryable = false,
                                safeDiagnostics = "Untrusted redirect during browser session fetch",
                            ),
                        )
                        return@evaluateJavascript
                    }

                    runCatching { CookieManager.getInstance().flush() }
                    settleSuccess(
                        SourceHttpResponse(
                            statusCode = 200,
                            finalUrl = effectiveUrl,
                            headers = emptyMap(),
                            body = html,
                        ),
                    )
                }
            }.onFailure {
                settleError(
                    SourceHttpException(
                        errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                        retryable = false,
                        safeDiagnostics = "Failed to evaluate browser session page",
                    ),
                )
            }
        }

        mainHandler.post {
            if (settled.get() || cancellationSignal.isCancelled) {
                settleError(
                    SourceHttpException(
                        errorCode = SourceEngineErrorCode.CANCELLED,
                        retryable = false,
                        safeDiagnostics = "Request cancelled",
                    ),
                )
                return@post
            }
            try {
                val webView = WebView(context)
                webViewRef.set(webView)
                webView.layout(0, 0, 1080, 1920)
                val cookieManager = CookieManager.getInstance()
                cookieManager.setAcceptCookie(true)
                cookieManager.setAcceptThirdPartyCookies(webView, true)

                with(webView.settings) {
                    javaScriptEnabled = true
                    domStorageEnabled = true
                    databaseEnabled = true
                    blockNetworkImage = true
                    val normalizedUa = userAgent?.trim()?.takeIf { it.isNotEmpty() }
                        ?: userAgentString.replace("; wv", "")
                    userAgentString = normalizedUa
                }

                webView.webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(
                        view: WebView?,
                        request: WebResourceRequest?,
                    ): Boolean {
                        val target = request?.url?.toString()
                        return !CloudflareSessionSupport.isTrustedSessionNavigationUrl(target, baseUrl)
                    }

                    override fun onReceivedHttpError(
                        view: WebView?,
                        request: WebResourceRequest?,
                        errorResponse: WebResourceResponse?,
                    ) {
                        if (request?.isForMainFrame == true &&
                            errorResponse?.statusCode in setOf(401, 403, 503)
                        ) {
                            sawHttpChallenge.set(true)
                        }
                    }

                    override fun onReceivedError(
                        view: WebView?,
                        request: WebResourceRequest?,
                        error: WebResourceError?,
                    ) {
                        if (request?.isForMainFrame == true) {
                            settleError(
                                SourceHttpException(
                                    errorCode = SourceEngineErrorCode.NETWORK,
                                    retryable = true,
                                    safeDiagnostics = "Browser session network error",
                                ),
                            )
                        }
                    }

                    override fun onPageFinished(view: WebView?, finishedUrl: String?) {
                        if (view != null) {
                            evaluateLoadedPage(view)
                        }
                    }
                }

                webView.loadUrl(url)
            } catch (_: Exception) {
                settleError(
                    SourceHttpException(
                        errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                        retryable = false,
                        safeDiagnostics = "Unable to initialize headless browser session",
                    ),
                )
            }
        }

        try {
            if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
                val isAuth = sawChallenge.get() || sawHttpChallenge.get()
                settleError(
                    SourceHttpException(
                        errorCode = if (isAuth) SourceEngineErrorCode.AUTH_REQUIRED else SourceEngineErrorCode.TIMEOUT,
                        retryable = !isAuth,
                        safeDiagnostics = if (isAuth) {
                            "Cloudflare challenge requires interactive WebView"
                        } else {
                            "Headless browser session timed out"
                        },
                    ),
                )
            }
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            settleError(
                SourceHttpException(
                    errorCode = SourceEngineErrorCode.CANCELLED,
                    retryable = false,
                    safeDiagnostics = "Request interrupted",
                ),
            )
        }

        resultRef.get()?.let { return it }
        throw errorRef.get() ?: SourceHttpException(
            errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
            retryable = false,
            safeDiagnostics = "Browser session failed",
        )
    }

    private fun parseCapturedPayload(rawValue: String?): Pair<String, String>? {
        if (rawValue.isNullOrBlank() || rawValue == "null") return null
        return runCatching {
            val decoded = JSONTokener(rawValue).nextValue()
            val json = when (decoded) {
                is String -> JSONObject(decoded)
                is JSONObject -> decoded
                else -> return null
            }
            val currentUrl = json.optString("url", "")
            val html = json.optString("html", "")
            currentUrl to html
        }.getOrNull()
    }

    companion object {
        private const val DEFAULT_TIMEOUT_MS = 12_000L
        private const val POLL_DELAY_MS = 450L
        private const val MAX_CHALLENGE_POLLS = 2
        private const val MAX_EMPTY_POLLS = 3
        private const val CAPTURE_PAGE_SCRIPT =
            "(function(){return JSON.stringify({url:location.href,html:document.documentElement?document.documentElement.outerHTML:''});})()"

        internal fun resolveAndroidApplicationContext(): Context? {
            return runCatching {
                val activityThread = Class.forName("android.app.ActivityThread")
                activityThread.getMethod("currentApplication").invoke(null) as? Context
            }.getOrNull() ?: runCatching {
                val appGlobals = Class.forName("android.app.AppGlobals")
                appGlobals.getMethod("getInitialApplication").invoke(null) as? Context
            }.getOrNull()
        }
    }
}
