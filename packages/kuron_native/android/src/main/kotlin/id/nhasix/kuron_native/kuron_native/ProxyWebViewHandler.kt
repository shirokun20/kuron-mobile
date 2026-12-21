package id.nhasix.kuron_native.kuron_native

import android.app.Activity
import android.content.Context
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.view.View
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.CookieManager
import android.webkit.SslErrorHandler
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result
import java.io.ByteArrayInputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Per-request headless WebView for the WebView proxy engine.
 *
 * Exact behavior port of keiyoushi Comix.kt `runInWebView`:
 * - loads the caller-provided page HTML via loadDataWithBaseURL with the
 *   bootstrap script (atob hijack + payload bridges) prepended to <head>
 * - blocks images, applies the caller user-agent
 * - interceptRequest allowlists only the given hosts (exact match, or
 *   parent-domain match for entries starting with '.'), everything else
 *   gets an empty text/plain response
 * - evaluates the capture script onPageStarted / onPageFinished and every
 *   [pollMs]; resolves when the payload bridge posts, rejects on the error
 *   bridge or after 120s (deadline extended on chapter-list API traffic
 *   when requested)
 * - destroys the WebView exactly once on completion (no reuse)
 *
 * The WebView gets a real 1080x1920 viewport and — when an Activity is
 * available — is attached off-screen and invisible to the Activity window.
 * A 0x0 detached WebView reports `window.innerWidth/innerHeight === 0`,
 * so Chromium's IntersectionObserver never fires and lazy content (reader
 * `.rpage-page` images) never materializes. Attachment makes lazy loading
 * behave like a real viewport.
 */
class ProxyWebViewHandler(
    private val context: Context,
    private val activity: Activity? = null,
) {

    /// Active proxy requests by bridge name. Each entry settles its WebView
    /// as cancelled (detach + stopLoading + destroy) without posting a
    /// result; entries are removed on every settlement path.
    private val activeCancellations = ConcurrentHashMap<String, () -> Unit>()

    /// Cancels the in-flight request registered under [bridgeName].
    /// Returns true when an active WebView was torn down.
    fun cancel(bridgeName: String): Boolean {
        val settle = activeCancellations.remove(bridgeName) ?: return false
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            runCatching { settle() }
        }
        return true
    }

    fun handle(call: MethodCall, result: Result) {
        val pageUrl = call.argument<String>("pageUrl") ?: run {
            result.error("INVALID_ARGS", "pageUrl is required", null); return
        }
        val html = call.argument<String>("html") ?: run {
            result.error("INVALID_ARGS", "html is required", null); return
        }
        val userAgent = call.argument<String>("userAgent").orEmpty()
        @Suppress("UNCHECKED_CAST")
        val allowedHosts = (call.argument<List<String>>("allowedHosts") ?: emptyList())
        val bootstrapScript = call.argument<String>("bootstrapScript").orEmpty()
        val captureScript = call.argument<String>("captureScript") ?: run {
            result.error("INVALID_ARGS", "captureScript is required", null); return
        }
        val bridgeName = call.argument<String>("bridgeName") ?: run {
            result.error("INVALID_ARGS", "bridgeName is required", null); return
        }
        val errorBridgeName = call.argument<String>("errorBridgeName") ?: run {
            result.error("INVALID_ARGS", "errorBridgeName is required", null); return
        }
        val pollMs = (call.argument<Int>("pollIntervalMs") ?: 100).toLong()
        val extendDeadline = call.argument<Boolean>("extendDeadlineOnApiTraffic") ?: false

        Handler(Looper.getMainLooper()).post {
            try {
                runRequest(
                    pageUrl, html, userAgent, allowedHosts, bootstrapScript,
                    captureScript, bridgeName, errorBridgeName, pollMs,
                    extendDeadline, result,
                )
            } catch (e: Exception) {
                // Never leave the Dart side hanging: every path settles.
                android.util.Log.e(TAG, "runProxyWebView failed for $pageUrl", e)
                runCatching {
                    result.error(
                        "WEBVIEW_PROXY",
                        "Proxy WebView failed: ${e.message}",
                        null,
                    )
                }
            }
        }
    }

    @Suppress("SetJavaScriptEnabled")
    private fun runRequest(
        pageUrl: String,
        html: String,
        userAgent: String,
        allowedHosts: List<String>,
        bootstrapScript: String,
        captureScript: String,
        bridgeName: String,
        errorBridgeName: String,
        pollMs: Long,
        extendDeadline: Boolean,
        result: Result,
    ) {
        val deadline = AtomicLong(System.nanoTime() + TIMEOUT_SECONDS * 1_000_000_000L)
        val settled = AtomicBoolean(false)
        val main = Handler(Looper.getMainLooper())

        fun settleSuccess(payload: String, webView: WebView) {
            if (!settled.compareAndSet(false, true)) return
            activeCancellations.remove(bridgeName)
            android.util.Log.i(
                TAG,
                "captured ${payload.length} chars for $pageUrl",
            )
            main.removeCallbacksAndMessages(null)
            // Bridges fire on the JavaBridge thread: WebView methods must
            // run on the main thread (StrictMode violation otherwise).
            main.post {
                runCatching { webView.stopLoading() }
                runCatching {
                    (webView.parent as? ViewGroup)?.removeView(webView)
                }
                runCatching { webView.destroy() }
            }
            result.success(payload)
        }

        fun settleError(message: String, webView: WebView) {
            if (!settled.compareAndSet(false, true)) return
            activeCancellations.remove(bridgeName)
            android.util.Log.w(TAG, "failed for $pageUrl: $message")
            main.removeCallbacksAndMessages(null)
            main.post {
                runCatching { webView.stopLoading() }
                runCatching {
                    (webView.parent as? ViewGroup)?.removeView(webView)
                }
                runCatching { webView.destroy() }
            }
            result.error("WEBVIEW_PROXY", message, null)
        }

        val webView = WebView(context)
        with(webView.settings) {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            blockNetworkImage = true
            if (userAgent.isNotEmpty()) this.userAgentString = userAgent
        }
        // Share the app CookieManager jar (including challenge cookies saved
        // by the interactive verification dialog) on every proxy request.
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)
        // A 0x0 detached WebView reports window.innerWidth/innerHeight === 0
        // and Chromium's IntersectionObserver never fires, so lazy content
        // (reader `.rpage-page` images) never materializes. Give the WebView
        // a real 1080x1920 viewport, and attach it off-screen and invisible
        // to the Activity window when one is available.
        attachOffscreenWebView(webView)

        val emptyResponse: () -> WebResourceResponse = {
            WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)))
        }

        webView.addJavascriptInterface(object {
            @JavascriptInterface
            fun post(message: String) = settleSuccess(message, webView)
        }, bridgeName)
        webView.addJavascriptInterface(object {
            @JavascriptInterface
            fun post(message: String) = settleError(message.ifEmpty { "WebView error" }, webView)
        }, errorBridgeName)

        // Cancellation entry: tears the WebView down without posting a
        // result (the Dart side reports the cancellation itself). Removed
        // on every settlement path above.
        activeCancellations[bridgeName] = {
            main.removeCallbacksAndMessages(null)
            runCatching { webView.stopLoading() }
            runCatching {
                (webView.parent as? ViewGroup)?.removeView(webView)
            }
            runCatching { webView.destroy() }
        }

        fun evaluateCapture() {
            if (settled.get()) return
            runCatching { webView.evaluateJavascript(captureScript, null) }
        }

        val poller = object : Runnable {
            override fun run() {
                if (settled.get()) return
                if (System.nanoTime() >= deadline.get()) {
                    settleError("Timed out waiting for WebView", webView)
                    return
                }
                evaluateCapture()
                main.postDelayed(this, pollMs)
            }
        }

        webView.webChromeClient = object : android.webkit.WebChromeClient() {
            override fun onConsoleMessage(
                message: android.webkit.ConsoleMessage?,
            ): Boolean {
                android.util.Log.d(
                    TAG,
                    "console [${message?.messageLevel()}] ${message?.message()}",
                )
                return true
            }
        }

        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): WebResourceResponse? {
                val url = request?.url?.toString() ?: return emptyResponse()
                val host = request.url?.host.orEmpty()
                if (extendDeadline && url.contains("/api/v1/manga/") && url.contains("chapters")) {
                    deadline.set(System.nanoTime() + TIMEOUT_SECONDS * 1_000_000_000L)
                }
                val allowed = allowedHosts.any { entry ->
                    if (entry.startsWith(".")) {
                        host == entry.drop(1) || host.endsWith(entry)
                    } else {
                        host == entry
                    }
                }
                if (!allowed) {
                    android.util.Log.d(TAG, "blocked $url")
                }
                return if (allowed) null else emptyResponse()
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: android.webkit.WebResourceError?,
            ) {
                android.util.Log.w(
                    TAG,
                    "resource error ${request?.url} ${error?.description}",
                )
            }

            override fun onPageStarted(view: WebView?, url: String?, favicon: android.graphics.Bitmap?) {
                evaluateCapture()
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                evaluateCapture()
            }
        }

        val withBootstrap = injectBootstrap(html, bootstrapScript)
        webView.loadDataWithBaseURL(pageUrl, withBootstrap, "text/html", "utf-8", null)
        main.postDelayed(poller, pollMs)
    }

    /**
     * Pure JVM-testable single-active-session coordinator for offscreen video
     * sniffs. Guarantees:
     * - at most one active sniffer session at any time (registering a new
     *   session or calling [cancelActive] cancels any superseded session),
     * - destroy always completes before publish is invoked, and
     * - each session settles idempotently at most once.
     */
    internal class SniffSessionCoordinator {
        private val lock = Any()
        private var activeKey: String? = null
        private var activeSession: Session<*>? = null

        class Session<T>(
            val key: String,
            private val coordinator: SniffSessionCoordinator,
            private val destroyAction: () -> Unit,
            private val publishAction: (T) -> Unit,
            private val cancelledValue: T,
        ) {
            private val settled = AtomicBoolean(false)

            val isSettled: Boolean
                get() = settled.get()

            fun settle(value: T): Boolean {
                if (!settled.compareAndSet(false, true)) return false
                coordinator.clearIfActive(this)
                try {
                    destroyAction()
                } finally {
                    publishAction(value)
                }
                return true
            }

            fun cancel(): Boolean = settle(cancelledValue)
        }

        private fun clearIfActive(session: Session<*>) {
            synchronized(lock) {
                if (activeSession === session) {
                    activeSession = null
                    activeKey = null
                }
            }
        }

        fun <T> register(
            key: String,
            destroyAction: () -> Unit,
            publishAction: (T) -> Unit,
            cancelledValue: T,
        ): Session<T> {
            val previous: Session<*>?
            val session = Session(key, this, destroyAction, publishAction, cancelledValue)
            synchronized(lock) {
                previous = activeSession
                activeKey = key
                activeSession = session
            }
            // Cancel superseded session outside the lock so destroy/publish
            // callbacks cannot deadlock with coordinator registration.
            previous?.cancel()
            return session
        }

        fun cancel(key: String): Boolean {
            val target = synchronized(lock) {
                if (activeKey == key) {
                    activeKey = null
                    val s = activeSession
                    activeSession = null
                    s
                } else {
                    null
                }
            } ?: return false
            return target.cancel()
        }

        fun cancelActive(): Boolean {
            val target = synchronized(lock) {
                activeKey = null
                val s = activeSession
                activeSession = null
                s
            } ?: return false
            return target.cancel()
        }
    }

    private val sniffCoordinator = SniffSessionCoordinator()
    private val sniffSeq = AtomicLong(0L)

    fun cancelSniff(requestId: String): Boolean {
        return sniffCoordinator.cancel(requestId)
    }

    @Suppress("SetJavaScriptEnabled")
    fun sniffVideoStreams(
        url: String,
        headers: Map<String, String> = emptyMap(),
        timeoutMs: Long = 15000L,
        allowedHosts: List<String> = emptyList(),
        // Explicit ad hosts win over [allowedHosts] in [AdBlocker.isStreamAd];
        // empty (Dart does not send it yet) keeps prior sniff behavior.
        extraAdHosts: List<String> = emptyList(),
        profile: String? = null,
        requestId: String? = null,
        onResult: (List<Map<String, Any?>>) -> Unit,
    ) {
        val main = Handler(Looper.getMainLooper())
        fun runOnMain(block: () -> Unit) {
            if (Looper.myLooper() == Looper.getMainLooper()) {
                block()
            } else {
                main.post(block)
            }
        }

        main.post {
            // Ensure at most one offscreen sniffer WebView exists at a time:
            // tear down any superseded sniff BEFORE allocating the new WebView.
            sniffCoordinator.cancelActive()

            val sessionKey = requestId?.takeIf { it.isNotBlank() }
                ?: "sniff-${sniffSeq.incrementAndGet()}"
            val collected = LinkedHashMap<String, Map<String, Any?>>()
            val collectedSubtitles = LinkedHashSet<String>()
            val allowedSet = allowedHosts
                .map { it.trim().lowercase() }
                .filter { it.isNotEmpty() }
                .toMutableSet()
            val extraAdSet = extraAdHosts
                .map { it.trim().lowercase() }
                .filter { it.isNotEmpty() }
                .toSet()
            runCatching { android.net.Uri.parse(url).host?.lowercase() }
                .getOrNull()
                ?.takeIf { it.isNotEmpty() }
                ?.let { allowedSet.add(it) }

            val webView = try {
                WebView(context)
            } catch (e: Exception) {
                android.util.Log.e(TAG, "sniffVideoStreams WebView init failed for $url", e)
                onResult(emptyList())
                return@post
            }

            var settleRunnable: Runnable? = null
            var m3u8Scheduled = false

            // NOTE: androidx.webkit is not a dependency in kuron_native/android/build.gradle,
            // so WebViewCompat.setAudioMuted / WebViewFeature.MUTE_AUDIO is unavailable.
            // Use SNIFF_MUTE_JS (onPageStarted + onPageFinished + MutationObserver +
            // DOMContentLoaded + AudioContext suspend) and pause/mute/destroy BEFORE
            // publishing results to Dart.
            fun destroyWebView() {
                main.removeCallbacksAndMessages(null)
                runCatching { webView.evaluateJavascript(SNIFF_PAUSE_AND_MUTE_JS, null) }
                runCatching { webView.stopLoading() }
                runCatching { webView.onPause() }
                runCatching { webView.webChromeClient = null }
                runCatching { webView.webViewClient = WebViewClient() }
                runCatching { webView.loadUrl("about:blank") }
                runCatching {
                    (webView.parent as? ViewGroup)?.removeView(webView)
                }
                runCatching { webView.removeAllViews() }
                runCatching { webView.destroy() }
            }

            val session = sniffCoordinator.register<List<Map<String, Any?>>>(
                key = sessionKey,
                destroyAction = { destroyWebView() },
                publishAction = { streams -> onResult(streams) },
                cancelledValue = emptyList(),
            )
            val settled: () -> Boolean = { session.isSettled }

            fun settle(streams: List<Map<String, Any?>>) {
                runOnMain { session.settle(streams) }
            }

            fun currentStreams(): List<Map<String, Any?>> {
                val subs = synchronized(collectedSubtitles) { collectedSubtitles.toList() }
                return synchronized(collected) {
                    collected.values.map { entry ->
                        if (subs.isEmpty()) entry else entry + ("subtitles" to subs)
                    }
                }
            }

            fun scheduleSettle(delayMs: Long) {
                settleRunnable?.let { main.removeCallbacks(it) }
                val runnable = Runnable { settle(currentStreams()) }
                settleRunnable = runnable
                main.postDelayed(runnable, delayMs)
            }

            val headerUserAgent = headers.entries
                .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
                ?.value
                .orEmpty()
            val headerReferer = headers.entries
                .firstOrNull { it.key.equals("Referer", ignoreCase = true) }
                ?.value

            with(webView.settings) {
                javaScriptEnabled = true
                domStorageEnabled = true
                databaseEnabled = true
                mediaPlaybackRequiresUserGesture = false
                setSupportMultipleWindows(false)
                javaScriptCanOpenWindowsAutomatically = false
                if (headerUserAgent.isNotEmpty()) {
                    userAgentString = headerUserAgent
                }
            }
            val effectiveUserAgent = webView.settings.userAgentString.orEmpty()

            CookieManager.getInstance().setAcceptCookie(true)
            CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)
            attachOffscreenWebView(webView)

            webView.webChromeClient = object : android.webkit.WebChromeClient() {
                override fun onCreateWindow(
                    view: WebView?,
                    isDialog: Boolean,
                    isUserGesture: Boolean,
                    resultMsg: Message?,
                ): Boolean = false
            }

            webView.webViewClient = object : WebViewClient() {
                override fun onReceivedSslError(
                    view: WebView?,
                    handler: SslErrorHandler?,
                    error: SslError?,
                ) {
                    handler?.cancel()
                    android.util.Log.w(TAG, "sniffVideoStreams SSL error for $url: ${error?.primaryError}")
                    settle(emptyList())
                }

                override fun shouldOverrideUrlLoading(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): Boolean {
                    val targetUri = request?.url ?: return true
                    val scheme = targetUri.scheme?.lowercase()
                    if (scheme != "http" && scheme != "https") {
                        return true
                    }
                    // During sniffing the main frame must stay on the
                    // entry host or a config-allowed host (subdomains
                    // included): off-origin redirects (popunder/ad
                    // bounces) end the sniff instead of dragging it
                    // across ad domains.
                    if (request.isForMainFrame && allowedSet.isNotEmpty() &&
                        !VideoPlayerActivity.isHostAllowed(targetUri.host, allowedSet)
                    ) {
                        return true
                    }
                    return AdBlocker.isStreamAd(targetUri.toString(), allowedSet, extraAdSet)
                }

                override fun onPageStarted(
                    view: WebView?,
                    startedUrl: String?,
                    favicon: android.graphics.Bitmap?,
                ) {
                    super.onPageStarted(view, startedUrl, favicon)
                    if (settled() || view == null) return
                    runCatching { view.evaluateJavascript(SNIFF_MUTE_JS, null) }
                }

                override fun onPageFinished(view: WebView?, finishedUrl: String?) {
                    super.onPageFinished(view, finishedUrl)
                    if (settled() || view == null) return
                    runCatching { view.evaluateJavascript(SNIFF_MUTE_JS, null) }
                    val triggerJs = """
                        (function() {
                          try {
                            function triggerDoc(doc) {
                              if (!doc) return;
                              var media = doc.querySelectorAll('video, audio');
                              for (var m = 0; m < media.length; m++) {
                                try { media[m].defaultMuted = true; media[m].muted = true; media[m].volume = 0; } catch (_) {}
                              }
                              var v = doc.querySelector('video');
                              if (v && v.paused) { v.muted = true; v.volume = 0; v.play().catch(function(){}); }
                              var sels = ['.jw-display-icon-container', '.jw-icon-display', '.plyr__control--overlaid', '.vjs-big-play-button', '#play', '.play-btn', '.btn-play', '[aria-label="Play"]', '#playback'];
                              for (var i = 0; i < sels.length; i++) {
                                var el = doc.querySelector(sels[i]);
                                if (el) { el.click(); break; }
                              }
                            }
                            triggerDoc(document);
                            var frames = document.querySelectorAll('iframe');
                            for (var j = 0; j < frames.length; j++) {
                              try { triggerDoc(frames[j].contentDocument); } catch (_) {}
                            }
                          } catch (_) {}
                        })();
                    """.trimIndent()
                    view.evaluateJavascript(triggerJs, null)
                    if (profile == "hanime") {
                        // Install fetch/XHR tee + scan window.__NUXT__ for Hanime's
                        // videos_manifest so all resolutions (1080/720/480/360) are
                        // extracted cleanly without waiting for manual player switch.
                        val hanimeExtractJs = """
                            (function() {
                              try {
                                function collectManifest(obj) {
                                  if (!obj || typeof obj !== 'object') return [];
                                  var manifest = obj.videos_manifest || (obj.state && obj.state.data && obj.state.data.video && obj.state.data.video.videos_manifest);
                                  if (!manifest || !Array.isArray(manifest.servers)) return [];
                                  var out = [];
                                  for (var i = 0; i < manifest.servers.length; i++) {
                                    var srv = manifest.servers[i] || {};
                                    var streams = srv.streams || [];
                                    for (var j = 0; j < streams.length; j++) {
                                      var st = streams[j] || {};
                                      if (st.url && (st.is_guest_allowed === undefined || st.is_guest_allowed)) {
                                        var h = parseInt(st.height, 10) || 0;
                                        out.push({ url: st.url, height: h, mime: st.mime_type || 'application/vnd.apple.mpegurl' });
                                      }
                                    }
                                  }
                                  return out;
                                }
                                if (!window.__kuronHanimeHooked) {
                                  window.__kuronHanimeHooked = true;
                                  window.__kuronHanimeManifest = window.__kuronHanimeManifest || [];
                                  var origOpen = XMLHttpRequest.prototype.open;
                                  var origSend = XMLHttpRequest.prototype.send;
                                  XMLHttpRequest.prototype.open = function(m, u) { this.__kuUrl = u; return origOpen.apply(this, arguments); };
                                  XMLHttpRequest.prototype.send = function() {
                                    this.addEventListener('load', function() {
                                      try {
                                        if (this.responseText && this.responseText.indexOf('videos_manifest') !== -1) {
                                          var found = collectManifest(JSON.parse(this.responseText));
                                          if (found.length) window.__kuronHanimeManifest = found;
                                        }
                                      } catch (_) {}
                                    });
                                    return origSend.apply(this, arguments);
                                  };
                                  var origFetch = window.fetch;
                                  if (origFetch) {
                                    window.fetch = function() {
                                      return origFetch.apply(this, arguments).then(function(res) {
                                        try {
                                          res.clone().text().then(function(txt) {
                                            if (txt && txt.indexOf('videos_manifest') !== -1) {
                                              var found = collectManifest(JSON.parse(txt));
                                              if (found.length) window.__kuronHanimeManifest = found;
                                            }
                                          }).catch(function(){});
                                        } catch (_) {}
                                        return res;
                                      });
                                    };
                                  }
                                }
                                var nuxtFound = window.__NUXT__ ? collectManifest(window.__NUXT__) : [];
                                var list = (window.__kuronHanimeManifest && window.__kuronHanimeManifest.length)
                                  ? window.__kuronHanimeManifest
                                  : nuxtFound;
                                return JSON.stringify(list);
                              } catch (_) { return '[]'; }
                            })();
                        """.trimIndent()
                        fun pollHanimeManifest() {
                            if (settled()) return
                            view.evaluateJavascript(hanimeExtractJs) { rawJson ->
                                if (settled() || rawJson.isNullOrBlank() || rawJson == "null") return@evaluateJavascript
                                runCatching {
                                    val unescaped = org.json.JSONTokener(rawJson).nextValue()?.toString() ?: return@runCatching
                                    val arr = org.json.JSONArray(unescaped)
                                    if (arr.length() == 0) return@runCatching
                                    synchronized(collected) {
                                        for (k in 0 until arr.length()) {
                                            val item = arr.optJSONObject(k) ?: continue
                                            val sUrl = item.optString("url").trim()
                                            if (!sUrl.startsWith("http")) continue
                                            val h = item.optInt("height", 0)
                                            val mime = item.optString("mime", "application/vnd.apple.mpegurl")
                                            val entry = mutableMapOf<String, Any>(
                                                "url" to sUrl,
                                                "referer" to (headerReferer ?: url),
                                                "userAgent" to effectiveUserAgent,
                                                "mimeHint" to mime,
                                            )
                                            if (h > 0) entry["qualityHeight"] = h
                                            collected[sUrl] = entry
                                        }
                                    }
                                    // Drop any non-Hanime stream entries if manifest resolved cleanly.
                                    if (!m3u8Scheduled) {
                                        m3u8Scheduled = true
                                        scheduleSettle(800L)
                                    }
                                }
                            }
                        }
                        pollHanimeManifest()
                        for (attempt in 1..4) {
                            main.postDelayed({ pollHanimeManifest() }, attempt * 900L)
                        }
                    }
                    // Retry play trigger periodically for lazy-hydrated players (Video.js, Turnstile, etc.)
                    for (attempt in 1..4) {
                        main.postDelayed({
                            if (!settled()) {
                                runCatching { view.evaluateJavascript(SNIFF_MUTE_JS, null) }
                                runCatching { view.evaluateJavascript(triggerJs, null) }
                            }
                        }, attempt * 1200L)
                    }
                }

                override fun shouldInterceptRequest(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): WebResourceResponse? {
                    val reqUrl = request?.url?.toString() ?: return null
                    if (AdBlocker.isStreamAd(reqUrl, allowedSet, extraAdSet)) {
                        return AdBlocker.createEmptyResponse()
                    }
                    if (!settled() && isSubtitleCandidate(reqUrl)) {
                        synchronized(collectedSubtitles) { collectedSubtitles.add(reqUrl) }
                    }
                    val isHanimeProfile = profile == "hanime"
                    val isHanimeHls = isHanimeProfile && HANIME_HLS_REGEX.containsMatchIn(reqUrl)
                    val isHanimeHostM3u8 = isHanimeProfile &&
                        (reqUrl.contains("hanime.tv", ignoreCase = true) ||
                            reqUrl.contains("htv-services.com", ignoreCase = true)) &&
                        reqUrl.contains(".m3u8", ignoreCase = true)
                    val match = if (isHanimeProfile) null else STREAM_URL_REGEX.find(reqUrl)
                    if ((match != null || isHanimeHls || isHanimeHostM3u8) && !settled()) {
                        val ext = if (isHanimeProfile) "m3u8" else match!!.groupValues[1].lowercase()
                        val mimeHint = when (ext) {
                            "m3u8" -> "application/vnd.apple.mpegurl"
                            "mpd" -> "application/dash+xml"
                            "mp4" -> "video/mp4"
                            "webm" -> "video/webm"
                            else -> "application/octet-stream"
                        }
                        val reqHeaders = request.requestHeaders
                        val reqReferer = reqHeaders?.entries
                            ?.firstOrNull { it.key.equals("Referer", ignoreCase = true) }
                            ?.value
                            ?: headerReferer
                            ?: url
                        val reqUa = reqHeaders?.entries
                            ?.firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
                            ?.value
                            ?: effectiveUserAgent

                        val isNew = synchronized(collected) {
                            if (collected.containsKey(reqUrl)) {
                                false
                            } else {
                                collected[reqUrl] = mapOf(
                                    "url" to reqUrl,
                                    "referer" to reqReferer,
                                    "userAgent" to reqUa,
                                    "mimeHint" to mimeHint,
                                )
                                true
                            }
                        }

                        if (isNew) {
                            main.post {
                                if (settled()) return@post
                                if (ext == "m3u8" || ext == "mpd") {
                                    if (!m3u8Scheduled) {
                                        m3u8Scheduled = true
                                        scheduleSettle(M3U8_SETTLE_DELAY_MS)
                                    }
                                } else if (!m3u8Scheduled && settleRunnable == null) {
                                    scheduleSettle(MEDIA_SETTLE_DELAY_MS)
                                }
                            }
                        }
                    }
                    return null
                }
            }

            main.postDelayed({ settle(currentStreams()) }, timeoutMs.coerceAtLeast(1000L))
            if (headers.isEmpty()) {
                webView.loadUrl(url)
            } else {
                webView.loadUrl(url, headers)
            }
        }
    }

    private fun attachOffscreenWebView(webView: WebView) {
        webView.measure(
            View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(1920, View.MeasureSpec.EXACTLY),
        )
        webView.layout(0, 0, 1080, 1920)
        val hostActivity = activity
        if (hostActivity != null &&
            !hostActivity.isFinishing &&
            !hostActivity.isDestroyed
        ) {
            runCatching {
                val decor = hostActivity.window?.decorView as? ViewGroup
                if (webView.parent == null && decor != null) {
                    val params = FrameLayout.LayoutParams(1080, 1920)
                    webView.layoutParams = params
                    webView.alpha = 0f
                    webView.translationX = -99999f
                    webView.isFocusable = false
                    webView.isClickable = false
                    webView.importantForAccessibility =
                        View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                    decor.addView(webView)
                }
            }
        }
    }

    private fun injectBootstrap(html: String, bootstrap: String): String {
        if (bootstrap.isEmpty()) return html
        val tag = "<script>$bootstrap</script>"
        val headIndex = html.indexOf("<head", ignoreCase = true)
        if (headIndex != -1) {
            val close = html.indexOf('>', headIndex)
            if (close != -1) {
                return html.substring(0, close + 1) + tag + html.substring(close + 1)
            }
        }
        return tag + html
    }

    companion object {
        private const val TAG = "MFPROXY"
        private const val TIMEOUT_SECONDS = 120L
        private const val M3U8_SETTLE_DELAY_MS = 2500L
        private const val MEDIA_SETTLE_DELAY_MS = 1500L
        // Optional "/" before the query: tokenized links look like
        // `.../4294.mp4/?v-acctoken=...` and must still sniff as media.
        internal val STREAM_URL_REGEX = Regex("""\.(m3u8|mpd|mp4|webm)/?(?:\?|$)""", RegexOption.IGNORE_CASE)
        private val SUBTITLE_URL_REGEX = Regex("""\.(ass|vtt|srt)(\?|$)""", RegexOption.IGNORE_CASE)
        private val HANIME_HLS_REGEX = Regex("""^https?://[^/]*hanime\.tv/hls/[^/?#]+/[^?#]+""", RegexOption.IGNORE_CASE)
        private val EXTENSIONLESS_SUB_REGEX = Regex("""/(?:sub|subs|subtitle|subtitles|caption|captions|vtt)/[^/?#]+""", RegexOption.IGNORE_CASE)

        // Fallback muting script used because androidx.webkit (WebViewCompat.setAudioMuted /
        // WebViewFeature.MUTE_AUDIO) is not present in kuron_native/android/build.gradle.
        private val SNIFF_MUTE_JS = """
            (function() {
              try {
                function muteMediaEl(el) {
                  if (!el || typeof el !== 'object') return;
                  try {
                    el.defaultMuted = true;
                    el.muted = true;
                    el.volume = 0;
                    if (typeof el.pause === 'function' && window.__kuronSniffStopping) {
                      el.pause();
                    }
                  } catch (_) {}
                }
                function muteDoc(doc) {
                  if (!doc) return;
                  var els = doc.querySelectorAll('video, audio');
                  for (var i = 0; i < els.length; i++) muteMediaEl(els[i]);
                  var frames = doc.querySelectorAll('iframe');
                  for (var j = 0; j < frames.length; j++) {
                    try { muteDoc(frames[j].contentDocument); } catch (_) {}
                  }
                }
                if (!window.__kuronSniffMuteInstalled) {
                  window.__kuronSniffMuteInstalled = true;
                  window.__kuronSniffAudioContexts = window.__kuronSniffAudioContexts || [];
                  if (window.HTMLMediaElement && HTMLMediaElement.prototype.play) {
                    var origPlay = HTMLMediaElement.prototype.play;
                    HTMLMediaElement.prototype.play = function() {
                      muteMediaEl(this);
                      return origPlay.apply(this, arguments);
                    };
                  }
                  function wrapAudioCtx(ctorName) {
                    var Orig = window[ctorName];
                    if (!Orig || Orig.__kuronWrapped) return;
                    var Wrapped = function() {
                      var ctx = new (Function.prototype.bind.apply(Orig, [null].concat(Array.prototype.slice.call(arguments))))();
                      window.__kuronSniffAudioContexts.push(ctx);
                      try { if (typeof ctx.suspend === 'function') ctx.suspend().catch(function(){}); } catch (_) {}
                      return ctx;
                    };
                    Wrapped.prototype = Orig.prototype;
                    Wrapped.__kuronWrapped = true;
                    window[ctorName] = Wrapped;
                  }
                  wrapAudioCtx('AudioContext');
                  wrapAudioCtx('webkitAudioContext');
                  function installObserver(doc) {
                    if (!doc || !window.MutationObserver) return;
                    var target = doc.documentElement || doc;
                    if (!target || target.__kuronMuteObserved) return;
                    target.__kuronMuteObserved = true;
                    var obs = new MutationObserver(function(mutations) {
                      for (var i = 0; i < mutations.length; i++) {
                        var added = mutations[i].addedNodes || [];
                        for (var j = 0; j < added.length; j++) {
                          var n = added[j];
                          if (!n || n.nodeType !== 1) continue;
                          var tag = (n.tagName || '').toLowerCase();
                          if (tag === 'video' || tag === 'audio') {
                            muteMediaEl(n);
                          } else if (tag === 'iframe') {
                            try { muteDoc(n.contentDocument); } catch (_) {}
                            try { n.addEventListener('load', function() { try { muteDoc(this.contentDocument); installObserver(this.contentDocument); } catch (_) {} }); } catch (_) {}
                          } else if (n.querySelectorAll) {
                            muteDoc(n);
                          }
                        }
                      }
                    });
                    obs.observe(target, { childList: true, subtree: true });
                  }
                  installObserver(document);
                  if (document.readyState === 'loading') {
                    document.addEventListener('DOMContentLoaded', function() {
                      muteDoc(document);
                      installObserver(document);
                    }, { once: true });
                  }
                }
                muteDoc(document);
                var ctxs = window.__kuronSniffAudioContexts || [];
                for (var k = 0; k < ctxs.length; k++) {
                  try { if (ctxs[k] && typeof ctxs[k].suspend === 'function') ctxs[k].suspend().catch(function(){}); } catch (_) {}
                }
              } catch (_) {}
            })();
        """.trimIndent()

        private val SNIFF_PAUSE_AND_MUTE_JS = """
            (function() {
              try {
                window.__kuronSniffStopping = true;
                function stopDoc(doc) {
                  if (!doc) return;
                  var els = doc.querySelectorAll('video, audio');
                  for (var i = 0; i < els.length; i++) {
                    try { els[i].muted = true; els[i].volume = 0; els[i].pause(); } catch (_) {}
                  }
                  var frames = doc.querySelectorAll('iframe');
                  for (var j = 0; j < frames.length; j++) {
                    try { stopDoc(frames[j].contentDocument); } catch (_) {}
                  }
                }
                stopDoc(document);
                var ctxs = window.__kuronSniffAudioContexts || [];
                for (var k = 0; k < ctxs.length; k++) {
                  try { if (ctxs[k] && typeof ctxs[k].suspend === 'function') ctxs[k].suspend().catch(function(){}); } catch (_) {}
                }
              } catch (_) {}
            })();
        """.trimIndent()

        private fun isSubtitleCandidate(url: String): Boolean {
            // Item 154 — sprite/thumbnail preview VTTs are not dialogue tracks;
            // collecting them attaches a bogus "thumbnail.jpg#xywh=..." caption
            // to every stream.
            if (SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl(url)) return false
            return SUBTITLE_URL_REGEX.containsMatchIn(url) ||
                EXTENSIONLESS_SUB_REGEX.containsMatchIn(url)
        }
    }
}
