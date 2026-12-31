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
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.URI
import java.net.URLDecoder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Generic, config-driven sniff-time query rewrite rule (zero source-ID
 * hardcoding): while sniffing, a GET whose raw URL contains [urlContains]
 * has the comma-separated values in [stripValues] removed from query param
 * [param] and is re-fetched natively, so the page player receives the
 * stripped response (e.g. an HLS master without an unsupported codec).
 */
data class SniffQueryStripRule(
    val urlContains: String,
    val param: String,
    val stripValues: List<String>,
)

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
 * available — is attached to the Activity window at (0,0), alpha 0 and
 * behind the window content. A 0x0 detached WebView reports
 * `window.innerWidth/innerHeight === 0`, so Chromium's
 * IntersectionObserver never fires and lazy content (reader
 * `.rpage-page` images) never materializes. Attachment makes lazy loading
 * behave like a real viewport. Item #246: the previous
 * `translationX = -99999` placement put the rect fully outside the window,
 * so embedded players/iframes were treated as never intersecting (and the
 * page as occluded) and never auto-initialized a stream even though the
 * same page played in ~2.5s in a real browser viewport; alpha 0 at (0,0)
 * keeps the geometry on-screen (IntersectionObserver fires) while staying
 * invisible behind the opaque Flutter surface.
 */
class ProxyWebViewHandler(
    private val context: Context,
    private val activity: Activity? = null,
) {

    /// Active proxy requests by bridge name. Each entry settles its WebView
    /// as cancelled (detach + stopLoading + destroy) without posting a
    /// result; entries are removed on every settlement path.
    private val activeCancellations = ConcurrentHashMap<String, () -> Unit>()

    // Dedicated client for sniff query-strip refetches: short bounded
    // timeouts and redirects OFF (any 3xx degrades to the original request
    // via the null fallback in shouldInterceptRequest, never off-host).
    private val sniffStripClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(10, TimeUnit.SECONDS)
            .callTimeout(10, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .build()
    }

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

    /**
     * Bounded repeating play-trigger loop for one sniff session. Pure JVM
     * logic over an injectable scheduler/clock so the repeat + cancellation
     * contract is unit-testable without a Handler:
     * - [start] fires immediately, then every interval, strictly before
     *   [deadlineMs] (the sniff deadline); at/past the deadline it is a
     *   no-op and the loop deactivates itself.
     * - [onPageFinished] while active (an intermediate redirect finishing
     *   a new page) fires [action] once immediately and keeps the single
     *   pending loop — never a second overlapping loop.
     * - [stop] removes the pending callback; a stale runnable that the
     *   handler already dequeued is inert (identity-checked).
     */
    internal class RepeatingSniffTrigger(
        private val intervalMs: Long,
        private val clockMs: () -> Long,
        private val postDelayed: (Runnable, Long) -> Unit,
        private val removeCallbacks: (Runnable) -> Unit,
    ) {
        private var pending: Runnable? = null
        private var action: (() -> Unit)? = null
        private var deadlineMs = Long.MAX_VALUE

        // Floor guards against a zero/negative interval busy-spinning
        // the main handler until the deadline.
        private val effectiveIntervalMs = intervalMs.coerceAtLeast(100L)

        var isActive = false
            private set

        @Synchronized
        fun start(deadlineMs: Long, action: () -> Unit) {
            stopLocked()
            if (clockMs() >= deadlineMs) return
            this.deadlineMs = deadlineMs
            this.action = action
            isActive = true
            scheduleLocked(delayMs = 0L)
        }

        fun onPageFinished(deadlineMs: Long, action: () -> Unit) {
            var wasActive = false
            var runNow = false
            synchronized(this) {
                wasActive = isActive
                if (isActive) {
                    // Redirect: run on the new page now, keep the one loop.
                    this.action = action
                    runNow = clockMs() < this.deadlineMs
                }
            }
            // action() runs OUTSIDE the lock: it may reenter (stop/start)
            // without deadlocking on this monitor.
            if (wasActive) {
                if (runNow) action()
                return
            }
            start(deadlineMs, action)
        }

        @Synchronized
        fun stop() = stopLocked()

        @Synchronized
        private fun stopLocked() {
            pending?.let(removeCallbacks)
            pending = null
            action = null
            isActive = false
        }

        @Synchronized
        private fun scheduleLocked(delayMs: Long) {
            val runnable = object : Runnable {
                override fun run() {
                    val current: (() -> Unit)?
                    synchronized(this@RepeatingSniffTrigger) {
                        if (!isActive || pending !== this) return
                        pending = null
                        if (clockMs() >= deadlineMs) {
                            stopLocked()
                            return
                        }
                        current = action
                        if (current == null) {
                            stopLocked()
                            return
                        }
                    }
                    // Outside the lock (reentrancy-safe): action may call
                    // stop()/start(); the re-check below then observes the
                    // new state instead of scheduling a duplicate loop.
                    current?.invoke()
                    synchronized(this@RepeatingSniffTrigger) {
                        if (!isActive || pending != null) return
                        if (clockMs() >= deadlineMs) {
                            stopLocked()
                            return
                        }
                        scheduleLocked(effectiveIntervalMs)
                    }
                }
            }
            pending = runnable
            postDelayed(runnable, delayMs)
        }
    }

    /**
     * One settle-scheduling decision: when [replaceOutstanding] the caller
     * removes the previous delayed runnable before posting the new one, so
     * at most one settle runnable is ever outstanding per sniff session.
     */
    internal data class SettleDecision(
        val replaceOutstanding: Boolean,
        val delayMs: Long,
    )

    /**
     * Bounded, main-confined sniff-settle scheduler. Pure logic over an
     * injectable clock so the coalescing contract is unit-testable:
     * - First media arrival schedules the settle; repeat arrivals of the
     *   exercised kind never extend it (HLS latch preserved).
     * - Kind escalation (progressive -> HLS) extends the due time once.
     * - A newly admitted subtitle track may extend the due time (never
     *   shorten it, never past [deadlineMs]); before any media arrives it
     *   schedules nothing (a subtitle-only sniff must not settle empty).
     * - [close] is terminal: every later call returns null.
     * All state is confined to the main thread by the caller (every
     * callback posts to main first), so no synchronization is needed here.
     */
    internal class SniffSettleScheduler(
        private val clockMs: () -> Long,
    ) {
        /** Sniff deadline (ms on [clockMs]); assigned just before loadUrl. */
        internal var deadlineMs: Long = Long.MAX_VALUE

        private var closed = false
        private var dueMs: Long? = null
        private var mediaSeen = false
        private var hlsLatched = false
        private var immediatePosted = false

        fun onMedia(isHls: Boolean, settleDelayMs: Long): SettleDecision? {
            if (closed) return null
            val now = clockMs()
            if (now >= deadlineMs) return immediateDecision(now)
            if (!mediaSeen) {
                mediaSeen = true
                hlsLatched = isHls
                return schedule(targetMs = now + settleDelayMs, nowMs = now)
            }
            if (isHls && !hlsLatched) {
                hlsLatched = true
                return extendTo(targetMs = now + settleDelayMs, nowMs = now)
            }
            return null
        }

        fun onSubtitle(isNewTrack: Boolean): SettleDecision? {
            if (closed || !mediaSeen || !isNewTrack) return null
            val now = clockMs()
            if (now >= deadlineMs) return immediateDecision(now)
            val due = dueMs ?: return schedule(
                targetMs = now + SUBTITLE_SETTLE_DELAY_MS,
                nowMs = now,
            )
            val extended = maxOf(due, now + SUBTITLE_SETTLE_DELAY_MS)
            if (extended == due) return null
            return schedule(targetMs = extended, nowMs = now)
        }

        fun close() {
            closed = true
            dueMs = null
        }

        /** Post-deadline settle fires once; repeats at the same capped due
         *  time return null instead of reposting an unchanged runnable. */
        private fun immediateDecision(nowMs: Long): SettleDecision? {
            if (immediatePosted) return null
            immediatePosted = true
            dueMs = nowMs
            return SettleDecision(replaceOutstanding = true, delayMs = 0L)
        }

        private fun schedule(targetMs: Long, nowMs: Long): SettleDecision? {
            val capped = minOf(targetMs, deadlineMs)
            // Already due at the capped time (e.g. extension clamped to
            // the deadline): reposting would replace the outstanding
            // runnable with an identical one — no-op instead.
            if (dueMs == capped) return null
            dueMs = capped
            if (capped > nowMs) immediatePosted = false
            return SettleDecision(
                replaceOutstanding = true,
                delayMs = maxOf(0L, capped - nowMs),
            )
        }

        private fun extendTo(targetMs: Long, nowMs: Long): SettleDecision? {
            val due = dueMs ?: return schedule(targetMs = targetMs, nowMs = nowMs)
            val extended = maxOf(due, targetMs)
            if (extended == due) return null
            return schedule(targetMs = extended, nowMs = nowMs)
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
        // Config-only host list for the collected-media gate. Deliberately
        // separate from [allowedHosts] (which Dart augments with page/embed
        // hosts for the main-frame gate): empty = permissive collection.
        enforceAllowedHosts: List<String> = emptyList(),
        // Generic query-strip rewrite for sniffed page requests; null =
        // disabled (prior sniff behavior). See [SniffQueryStripRule].
        sniffQueryStrip: SniffQueryStripRule? = null,
        // Config-only CSS selectors clicked once each by the repeating
        // sniff trigger (embed-button sites); empty = generic-only.
        sniffTriggerSelectors: List<String> = emptyList(),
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
            // Admission gate shared with teardown: flipped under the
            // collectedSubtitles lock by destroyWebView so no new subtitle
            // admission (or immediate post) can start after teardown.
            var admissionOpen = true
            val allowedSet = allowedHosts
                .map { it.trim().lowercase() }
                .filter { it.isNotEmpty() }
                .toMutableSet()
            val extraAdSet = extraAdHosts
                .map { it.trim().lowercase() }
                .filter { it.isNotEmpty() }
                .toSet()
            val collectionGateSet = enforceAllowedHosts
                .map { it.trim().lowercase() }
                .filter { it.isNotEmpty() }
                .toSet()
            runCatching { android.net.Uri.parse(url).host?.lowercase() }
                .getOrNull()
                ?.takeIf { it.isNotEmpty() }
                ?.let { allowedSet.add(it) }

            val sanitizedTriggerSelectors =
                sanitizeSniffTriggerSelectors(sniffTriggerSelectors)

            val webView = try {
                WebView(context)
            } catch (e: Exception) {
                android.util.Log.e(
                    TAG,
                    "sniff WebView init failed host=${safeLogHost(url)} type=${e.javaClass.simpleName}",
                )
                onResult(emptyList())
                return@post
            }

            var settleRunnable: Runnable? = null
            val settleScheduler = SniffSettleScheduler {
                System.nanoTime() / 1_000_000L
            }

            // Bounded repeating play trigger, capped by the sniff deadline
            // (assigned just before loadUrl, below — onPageFinished can
            // only fire after load). Stopped by destroyWebView on every
            // settle/detach/destroy path, so no callback can leak past
            // the session.
            val sniffTrigger = RepeatingSniffTrigger(
                intervalMs = TRIGGER_INTERVAL_MS,
                clockMs = { System.nanoTime() / 1_000_000L },
                postDelayed = { runnable, delayMs -> main.postDelayed(runnable, delayMs) },
                removeCallbacks = { runnable -> main.removeCallbacks(runnable) },
            )
            var sniffDeadlineMs = Long.MAX_VALUE

            // NOTE: androidx.webkit is not a dependency in kuron_native/android/build.gradle,
            // so WebViewCompat.setAudioMuted / WebViewFeature.MUTE_AUDIO is unavailable.
            // Use SNIFF_MUTE_JS (onPageStarted + onPageFinished + MutationObserver +
            // DOMContentLoaded + AudioContext suspend) and pause/mute/destroy BEFORE
            // publishing results to Dart.
            fun destroyWebView() {
                synchronized(collectedSubtitles) { admissionOpen = false }
                settleScheduler.close()
                sniffTrigger.stop()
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
                android.util.Log.d(TAG, "sniff settle streams=${streams.size}")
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

            fun applySettleDecision(decision: SettleDecision?) {
                if (decision == null) return
                if (decision.replaceOutstanding) {
                    settleRunnable?.let { main.removeCallbacks(it) }
                }
                val runnable = Runnable {
                    settleScheduler.close()
                    settle(currentStreams())
                }
                settleRunnable = runnable
                main.postDelayed(runnable, decision.delayMs)
            }

            // Item #242 Fix A/C boundary hardening: channel headers are
            // type-parsed only — re-validate here so a malformed UA (or
            // any CR/LF/control-char key/value) can never reach
            // userAgentString or the loadUrl additional-headers map.
            val safeHeaders = sanitizeSniffHeaders(headers)
            val headerUserAgent = safeHeaders.entries
                .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
                ?.value
                .orEmpty()
            val headerReferer = safeHeaders.entries
                .firstOrNull { it.key.equals("Referer", ignoreCase = true) }
                ?.value

            with(webView.settings) {
                javaScriptEnabled = true
                domStorageEnabled = true
                databaseEnabled = true
                mediaPlaybackRequiresUserGesture = false
                setSupportMultipleWindows(false)
                javaScriptCanOpenWindowsAutomatically = false
                // Parity with VideoPlayerActivity Web Page mode: embeds
                // commonly mix HTTPS pages with HTTP subresources/iframes;
                // COMPATIBILITY lets passive mixed content load instead of
                // silently never mounting the embed (Item #246).
                mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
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

            val earlyExitGate = SniffEarlyExitGate(collected)
            val rejectLogKeys = LinkedHashSet<String>()
            val diagLogKeys = LinkedHashSet<String>()
            fun logMediaReject(rawUrl: String, reason: MediaRejectReason) {
                val host = safeLogHost(rawUrl)
                val key = "$host:${reason.name}"
                val shouldLog = synchronized(rejectLogKeys) {
                    rejectLogKeys.size < MAX_SNIFF_REJECT_LOGS && rejectLogKeys.add(key)
                }
                if (shouldLog) {
                    android.util.Log.d(
                        TAG,
                        "sniff media-reject host=$host reason=${reason.name}",
                    )
                }
            }
            fun canLogDiag(key: String): Boolean = synchronized(diagLogKeys) {
                diagLogKeys.size < MAX_SNIFF_DIAG_LOGS && diagLogKeys.add(key)
            }

            webView.webViewClient = object : WebViewClient() {
                override fun onReceivedSslError(
                    view: WebView?,
                    handler: SslErrorHandler?,
                    error: SslError?,
                ) {
                    handler?.cancel()
                    val host = safeLogHost(error?.url ?: url)
                    android.util.Log.w(
                        TAG,
                        "sniff ssl-error host=$host primaryError=${error?.primaryError}",
                    )
                    settle(emptyList())
                }

                override fun onReceivedHttpError(
                    view: WebView?,
                    request: WebResourceRequest?,
                    errorResponse: WebResourceResponse?,
                ) {
                    if (settled()) return
                    val host = safeLogHost(request?.url?.toString())
                    val statusCode = errorResponse?.statusCode ?: -1
                    val isMainFrame = request?.isForMainFrame ?: false
                    // Basename only (no query/tokens): pins down which
                    // exact nhplayer endpoint 403'd in logcat.
                    val pathBasename = VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                        request?.url?.toString(),
                    )
                    if (canLogDiag("http:$host:$statusCode:$isMainFrame:$pathBasename")) {
                        android.util.Log.w(
                            TAG,
                            "sniff http-error host=$host path=${pathBasename ?: "-"} status=$statusCode mainFrame=$isMainFrame",
                        )
                    }
                    if (earlyExitGate.tryEarlyExit(isMainFrame, statusCode)) {
                        android.util.Log.w(
                            TAG,
                            "sniff early-exit http=$statusCode host=$host",
                        )
                        settle(emptyList())
                    }
                }

                override fun onReceivedError(
                    view: WebView?,
                    request: WebResourceRequest?,
                    error: android.webkit.WebResourceError?,
                ) {
                    if (settled()) return
                    val host = safeLogHost(request?.url?.toString())
                    val errorCode = error?.errorCode ?: -1
                    val isMainFrame = request?.isForMainFrame ?: false
                    if (canLogDiag("err:$host:$errorCode:$isMainFrame")) {
                        android.util.Log.w(
                            TAG,
                            "sniff error host=$host code=$errorCode mainFrame=$isMainFrame",
                        )
                    }
                }

                override fun shouldOverrideUrlLoading(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): Boolean {
                    val targetUri = request?.url ?: return true
                    val rawTarget = targetUri.toString()
                    val host = safeLogHost(rawTarget)
                    val isMainFrame = request.isForMainFrame
                    val isRedirect = request.isRedirect
                    val scheme = targetUri.scheme?.lowercase()
                    if (scheme != "http" && scheme != "https") {
                        if (canLogDiag("nav-reject:$host:$isMainFrame:$isRedirect:SCHEME")) {
                            android.util.Log.d(
                                TAG,
                                "sniff nav-reject host=$host mainFrame=$isMainFrame redirect=$isRedirect reason=SCHEME",
                            )
                        }
                        return true
                    }
                    // During sniffing the main frame must stay on the
                    // entry host or a config-allowed host (subdomains
                    // included): off-origin redirects (popunder/ad
                    // bounces) end the sniff instead of dragging it
                    // across ad domains.
                    if (isMainFrame && allowedSet.isNotEmpty() &&
                        !VideoPlayerActivity.isHostAllowed(targetUri.host, allowedSet)
                    ) {
                        if (canLogDiag("nav-reject:$host:$isMainFrame:$isRedirect:HOST_GATE")) {
                            android.util.Log.d(
                                TAG,
                                "sniff nav-reject host=$host mainFrame=$isMainFrame redirect=$isRedirect reason=HOST_GATE",
                            )
                        }
                        return true
                    }
                    val blockedAd = AdBlocker.isStreamAd(rawTarget, allowedSet, extraAdSet)
                    if (blockedAd) {
                        if (canLogDiag("nav-reject:$host:$isMainFrame:$isRedirect:AD")) {
                            android.util.Log.d(
                                TAG,
                                "sniff nav-reject host=$host mainFrame=$isMainFrame redirect=$isRedirect reason=AD",
                            )
                        }
                    } else if (canLogDiag("nav-allow:$host:$isMainFrame:$isRedirect")) {
                        android.util.Log.d(
                            TAG,
                            "sniff nav-allow host=$host mainFrame=$isMainFrame redirect=$isRedirect",
                        )
                    }
                    return blockedAd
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
                    android.util.Log.d(
                        TAG,
                        "sniff onPageFinished host=${
                            runCatching { URI(finishedUrl.orEmpty()).host }.getOrNull()
                        }",
                    )
                    runCatching { view.evaluateJavascript(SNIFF_MUTE_JS, null) }
                    val triggerJs = buildSniffTriggerJs(sanitizedTriggerSelectors)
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
                                    val rawPairs = mutableListOf<Pair<String, org.json.JSONObject>>()
                                    for (k in 0 until arr.length()) {
                                        val item = arr.optJSONObject(k) ?: continue
                                        val sUrl = item.optString("url").trim()
                                        if (sUrl.startsWith("http", ignoreCase = true)) {
                                            rawPairs.add(sUrl to item)
                                        }
                                    }
                                    // Explicit ad check + collection gate on
                                    // EVERY candidate before it can enter
                                    // `collected` or trigger an early settle.
                                    val acceptedUrls = filterManifestCandidates(
                                        rawPairs.map { it.first },
                                        allowedSet,
                                        extraAdSet,
                                        collectionGateSet,
                                    ).toSet()
                                    var acceptedNew = false
                                    synchronized(collected) {
                                        for ((sUrl, item) in rawPairs) {
                                            if (sUrl !in acceptedUrls) {
                                                val reason = if (AdBlocker.isStreamAd(sUrl, allowedSet, extraAdSet)) {
                                                    MediaRejectReason.AD
                                                } else {
                                                    classifyMediaRejectReason(sUrl)
                                                }
                                                logMediaReject(sUrl, reason)
                                                continue
                                            }
                                            val h = item.optInt("height", 0)
                                            val mime = item.optString("mime", "application/vnd.apple.mpegurl")
                                            val entry = mutableMapOf<String, Any>(
                                                "url" to sUrl,
                                                "referer" to (headerReferer ?: url),
                                                "userAgent" to effectiveUserAgent,
                                                "mimeHint" to mime,
                                            )
                                            if (h > 0) entry["qualityHeight"] = h
                                            val added = earlyExitGate.tryRecordStream {
                                                collected.put(sUrl, entry) == null
                                            }
                                            if (added) {
                                                acceptedNew = true
                                            }
                                        }
                                    }
                                    // Settle early only when at least one
                                    // candidate actually resolved; a manifest
                                    // whose candidates were all rejected must
                                    // not cut the sniff short.
                                    if (acceptedNew) {
                                        applySettleDecision(
                                            settleScheduler.onMedia(
                                                isHls = true,
                                                settleDelayMs = 800L,
                                            ),
                                        )
                                    }
                                }
                            }
                        }
                        pollHanimeManifest()
                        for (attempt in 1..4) {
                            main.postDelayed({ pollHanimeManifest() }, attempt * 900L)
                        }
                    }
                    // Repeating play trigger for lazy-hydrated players
                    // (Video.js, Turnstile, etc.): fires immediately, then
                    // every TRIGGER_INTERVAL_MS until the sniff deadline —
                    // not a fixed retry count that stops long before a
                    // 30s sniff timeout. An intermediate redirect finishing
                    // a new page re-triggers instantly on that page while
                    // the single loop stays alive; settle/detach/destroy
                    // stop it via destroyWebView.
                    sniffTrigger.onPageFinished(sniffDeadlineMs) {
                        if (!settled()) {
                            runCatching { view.evaluateJavascript(SNIFF_MUTE_JS, null) }
                            runCatching { view.evaluateJavascript(triggerJs, null) }
                        }
                    }
                }

                override fun shouldInterceptRequest(
                    view: WebView?,
                    request: WebResourceRequest?,
                ): WebResourceResponse? {
                    val reqUrl = request?.url?.toString() ?: return null
                    val isHanimeProfile = profile == "hanime"
                    val isMediaCandidate = isSniffMediaCandidate(reqUrl, isHanimeProfile)
                    if (AdBlocker.isStreamAd(reqUrl, allowedSet, extraAdSet)) {
                        if (!settled() && isMediaCandidate) {
                            logMediaReject(reqUrl, MediaRejectReason.AD)
                        }
                        return AdBlocker.createEmptyResponse()
                    }
                    // Generic query-strip rewrite: refetch the stripped
                    // URL natively and serve its body so the player never
                    // sees the unstripped response. Any failure returns
                    // null below (original WebView request proceeds).
                    // The rewritten URL itself never re-intercepts: the
                    // stripped values are absent, so the rewrite is null.
                    val stripRule = sniffQueryStrip
                    if (!settled() && stripRule != null &&
                        request.method.equals("GET", ignoreCase = true)
                    ) {
                        val rewritten = rewriteSniffQueryStripUrl(reqUrl, stripRule)
                        if (rewritten != null) {
                            val host = runCatching { URI(rewritten).host }.getOrNull()
                            val refetched = fetchSniffQueryStripRewritten(
                                rewritten = rewritten,
                                reqHeaders = request.requestHeaders,
                                onJsonBody = { jsonBody ->
                                    if (!settled()) {
                                        val candidates = extractStreamUrlsFromJsonBody(jsonBody)
                                        val isHanimeProfile = profile == "hanime"
                                        var addedHls = false
                                        var addedAny = false
                                        for (cand in candidates) {
                                            val isCandMedia = isSniffMediaCandidate(cand, isHanimeProfile)
                                            if (AdBlocker.isStreamAd(cand, allowedSet, extraAdSet)) {
                                                if (isCandMedia) logMediaReject(cand, MediaRejectReason.AD)
                                                continue
                                            }
                                            if (!isCollectedMediaAllowed(cand, collectionGateSet)) {
                                                if (isCandMedia) logMediaReject(cand, classifyMediaRejectReason(cand))
                                                continue
                                            }
                                            val m = if (isHanimeProfile) null else STREAM_URL_REGEX.find(cand)
                                            val ext = if (isHanimeProfile) "m3u8" else m?.groupValues?.get(1)?.lowercase() ?: continue
                                            val mimeHint = when (ext) {
                                                "m3u8" -> "application/vnd.apple.mpegurl"
                                                "mpd" -> "application/dash+xml"
                                                "mp4" -> "video/mp4"
                                                "webm" -> "video/webm"
                                                else -> "application/octet-stream"
                                            }
                                            val reqReferer = request.requestHeaders?.entries
                                                ?.firstOrNull { it.key.equals("Referer", ignoreCase = true) }
                                                ?.value
                                                ?: headerReferer
                                                ?: url
                                            val reqUa = request.requestHeaders?.entries
                                                ?.firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
                                                ?.value
                                                ?: effectiveUserAgent
                                            val isNew = earlyExitGate.tryRecordStream {
                                                if (collected.containsKey(cand)) {
                                                    false
                                                } else {
                                                    collected[cand] = mapOf(
                                                        "url" to cand,
                                                        "referer" to reqReferer,
                                                        "userAgent" to reqUa,
                                                        "mimeHint" to mimeHint,
                                                    )
                                                    true
                                                }
                                            }
                                            if (isNew) {
                                                addedAny = true
                                                if (ext == "m3u8" || ext == "mpd") addedHls = true
                                                android.util.Log.d(
                                                    TAG,
                                                    "sniff collectedJson ext=$ext host=${
                                                        runCatching { URI(cand).host }.getOrNull()
                                                    }",
                                                )
                                            }
                                        }
                                        if (addedAny) {
                                            main.post {
                                                if (settled()) return@post
                                                if (addedHls) {
                                                    applySettleDecision(
                                                        settleScheduler.onMedia(
                                                            isHls = true,
                                                            settleDelayMs = 800L,
                                                        ),
                                                    )
                                                } else {
                                                    applySettleDecision(
                                                        settleScheduler.onMedia(
                                                            isHls = false,
                                                            settleDelayMs = MEDIA_SETTLE_DELAY_MS,
                                                        ),
                                                    )
                                                }
                                            }
                                        }
                                    }
                                },
                            )
                            android.util.Log.d(
                                TAG,
                                "sniffQueryStrip ${if (refetched != null) "rewrite" else "fallback"} " +
                                    "host=$host param=${stripRule.param}",
                            )
                            if (refetched != null) return refetched
                        }
                    }
                    if (!settled() && isSubtitleCandidate(reqUrl) &&
                        isCollectedMediaAllowed(reqUrl, collectionGateSet)
                    ) {
                        // Admission is atomic under the lock (cap checked and
                        // applied in the same synchronized block) and only an
                        // admitted-unique track posts to main, so a burst of
                        // candidates enqueues at most MAX_COLLECTED_SUBTITLES
                        // immediate posts, coalesced into one settle runnable.
                        // Enqueue INSIDE the lock: teardown flips
                        // admissionOpen under the same lock before clearing
                        // the queue, so a post can never land after the
                        // clear (Handler.post only enqueues — no callback
                        // runs inline, so holding the lock is safe).
                        synchronized(collectedSubtitles) {
                            if (admissionOpen &&
                                tryAdmitSubtitle(collectedSubtitles, reqUrl)
                            ) {
                                main.post {
                                    if (!settled()) {
                                        applySettleDecision(
                                            settleScheduler.onSubtitle(isNewTrack = true),
                                        )
                                    }
                                }
                            }
                        }
                    }
                    val isHanimeHls = isHanimeProfile && HANIME_HLS_REGEX.containsMatchIn(reqUrl)
                    val isHanimeHostM3u8 = isHanimeProfile &&
                        (reqUrl.contains("hanime.tv", ignoreCase = true) ||
                            reqUrl.contains("htv-services.com", ignoreCase = true)) &&
                        reqUrl.contains(".m3u8", ignoreCase = true)
                    val match = if (isHanimeProfile) null else STREAM_URL_REGEX.find(reqUrl)
                    if ((match != null || isHanimeHls || isHanimeHostM3u8) && !settled()) {
                        if (!isCollectedMediaAllowed(reqUrl, collectionGateSet)) {
                            logMediaReject(reqUrl, classifyMediaRejectReason(reqUrl))
                            return null
                        }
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

                        val isNew = earlyExitGate.tryRecordStream {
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
                            android.util.Log.d(
                                TAG,
                                "sniff collected ext=$ext host=${
                                    runCatching { URI(reqUrl).host }.getOrNull()
                                }",
                            )
                            main.post {
                                if (settled()) return@post
                                if (ext == "m3u8" || ext == "mpd") {
                                    applySettleDecision(
                                        settleScheduler.onMedia(
                                            isHls = true,
                                            settleDelayMs = M3U8_SETTLE_DELAY_MS,
                                        ),
                                    )
                                } else {
                                    applySettleDecision(
                                        settleScheduler.onMedia(
                                            isHls = false,
                                            settleDelayMs = MEDIA_SETTLE_DELAY_MS,
                                        ),
                                    )
                                }
                            }
                        }
                    }
                    return null
                }
            }

            sniffDeadlineMs = System.nanoTime() / 1_000_000L + timeoutMs.coerceAtLeast(1000L)
            settleScheduler.deadlineMs = sniffDeadlineMs
            main.postDelayed(
                {
                    settleScheduler.close()
                    settle(currentStreams())
                },
                timeoutMs.coerceAtLeast(1000L),
            )
            if (safeHeaders.isEmpty()) {
                webView.loadUrl(url)
            } else {
                webView.loadUrl(url, safeHeaders)
            }
        }
    }

    /**
     * Re-fetches [rewrittenUrl] for a sniff query-strip intercept and
     * wraps the body as a [WebResourceResponse]. Forwards the original
     * request headers plus the WebView cookie for the rewritten URL.
     * Returns null on ANY failure (exception, non-2xx incl. redirects
     * since redirects are disabled, or body over the cap) — the caller
     * then falls back to the original WebView request. Runs on the
     * WebViewClient background thread; the response is always closed.
     */
    private fun fetchSniffQueryStripRewritten(
        rewritten: String,
        reqHeaders: Map<String, String>?,
        onJsonBody: ((String) -> Unit)? = null,
    ): WebResourceResponse? {
        val skipped = setOf("host", "content-length", "accept-encoding")
        val builder = Request.Builder().url(rewritten)
        var hasCookie = false
        reqHeaders?.forEach { (name, value) ->
            val lower = name.lowercase()
            if (lower in skipped) return@forEach
            if (lower == "cookie") hasCookie = true
            builder.header(name, value)
        }
        if (!hasCookie) {
            runCatching { CookieManager.getInstance().getCookie(rewritten) }
                .getOrNull()
                ?.takeIf { it.isNotBlank() }
                ?.let { builder.header("Cookie", it) }
        }
        val response = try {
            sniffStripClient.newCall(builder.build()).execute()
        } catch (_: Exception) {
            return null
        }
        response.use { resp ->
            if (resp.code !in 200..299) return null
            val body = resp.body ?: return null
            if (body.contentLength() > SNIFF_QUERY_STRIP_MAX_BYTES) return null
            val bytes = try {
                val out = ByteArrayOutputStream()
                body.byteStream().use { input ->
                    val buf = ByteArray(8192)
                    var total = 0
                    while (true) {
                        val read = input.read(buf)
                        if (read < 0) break
                        total += read
                        if (total > SNIFF_QUERY_STRIP_MAX_BYTES) return null
                        out.write(buf, 0, read)
                    }
                }
                out.toByteArray()
            } catch (_: Exception) {
                return null
            }
            val contentType = resp.header("Content-Type").orEmpty()
            val mime = contentType.substringBefore(';').trim()
                .ifEmpty { "application/octet-stream" }
            val charset = contentType.substringAfter("charset=", "")
                .trim().trim('"').ifEmpty { "utf-8" }
            if (onJsonBody != null &&
                (mime.contains("json", ignoreCase = true) || bytes.firstOrNull() == '{'.code.toByte())
            ) {
                runCatching { onJsonBody(bytes.toString(Charsets.UTF_8)) }
            }
            val reason = resp.message
                .filter { it.code in 32..126 }.trim().ifEmpty { "OK" }
            return WebResourceResponse(mime, charset, ByteArrayInputStream(bytes))
                .apply { setStatusCodeAndReasonPhrase(resp.code, reason) }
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
                    // Item #246: stay geometrically ON-screen at (0,0)
                    // (alpha 0 + inserted behind the window content at
                    // index 0) instead of translating fully off-window:
                    // off-window rects never intersect, so players/iframes
                    // gated on IntersectionObserver or page visibility
                    // never initialize. Alpha does not affect Chromium
                    // page-visibility, so alpha 0f keeps us invisible
                    // without tripping that throttle.
                    webView.alpha = 0f
                    webView.visibility = View.VISIBLE
                    webView.isFocusable = false
                    webView.isClickable = false
                    webView.importantForAccessibility =
                        View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                    decor.addView(webView, 0, params)
                }
            }
        }
        // Item #246 lifecycle: a freshly created WebView whose host never
        // forwarded onResume (sniff runs while the Flutter activity is
        // merely resumed, and destroyWebView pairs onPause) can sit with
        // timers/JS throttled. Resume explicitly before load so embed
        // players animate/autoplay like a foreground WebView. resumeTimers
        // is global and only ever un-pauses, so this cannot stall siblings.
        runCatching { webView.onResume() }
        runCatching { webView.resumeTimers() }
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
        private const val SUBTITLE_SETTLE_DELAY_MS = 800L
        // Retained/admitted sniff subtitle tracks per session (bounded).
        internal const val MAX_COLLECTED_SUBTITLES = 16

        /**
         * Atomic subtitle admission: caller holds the set's lock (and the
         * session admission gate). Returns true only for a newly-retained
         * track — duplicates and over-cap candidates return false, so
         * immediate main posts stay bounded by [MAX_COLLECTED_SUBTITLES].
         * Pure given the caller's lock — unit-testable.
         */
        internal fun tryAdmitSubtitle(
            collected: MutableSet<String>,
            url: String,
        ): Boolean =
            collected.size < MAX_COLLECTED_SUBTITLES && collected.add(url)
        private const val TRIGGER_INTERVAL_MS = 1200L
        // Sniff query-strip refetch body cap (xhr JSON / manifests are small).
        internal const val SNIFF_QUERY_STRIP_MAX_BYTES = 2 * 1024 * 1024
        internal const val SNIFF_TRIGGER_SELECTOR_MAX = 8
        internal const val SNIFF_TRIGGER_SELECTOR_MAX_LEN = 120
        internal const val MAX_SNIFF_REJECT_LOGS = 32
        internal const val MAX_SNIFF_DIAG_LOGS = 32

        internal class SniffEarlyExitGate(private val lock: Any = Any()) {
            private var hasStreams = false
            private var earlyExited = false

            fun tryRecordStream(insert: () -> Boolean): Boolean = synchronized(lock) {
                if (earlyExited) return false
                val inserted = insert()
                if (inserted) hasStreams = true
                inserted
            }

            fun tryEarlyExit(isMainFrame: Boolean, statusCode: Int): Boolean = synchronized(lock) {
                if (earlyExited) return false
                if (!shouldEarlyExitSniffHttpError(isMainFrame, statusCode, hasStreams)) return false
                earlyExited = true
                true
            }
        }

        internal enum class MediaRejectReason {
            AD,
            SCHEME,
            HOST_GATE,
        }

        internal fun shouldEarlyExitSniffHttpError(
            isMainFrame: Boolean,
            statusCode: Int,
            hasCollectedStreams: Boolean,
        ): Boolean = isMainFrame && statusCode in 400..599 && !hasCollectedStreams

        internal fun safeLogHost(rawUrl: String?): String {
            if (rawUrl.isNullOrBlank()) return "unknown"
            val host = runCatching { URI(rawUrl.trim()).host }.getOrNull()
                ?.trim()
                ?.lowercase()
            return if (host.isNullOrEmpty()) "unknown" else host
        }

        internal fun classifyMediaRejectReason(rawUrl: String): MediaRejectReason {
            val trimmed = rawUrl.trim()
            val schemeEnd = trimmed.indexOf("://")
            if (schemeEnd < 0) return MediaRejectReason.SCHEME
            val rawScheme = trimmed.substring(0, schemeEnd).lowercase()
            if (rawScheme != "http" && rawScheme != "https") return MediaRejectReason.SCHEME
            return MediaRejectReason.HOST_GATE
        }

        private fun isSniffMediaCandidate(url: String, isHanimeProfile: Boolean): Boolean {
            if (STREAM_URL_REGEX.containsMatchIn(url)) return true
            if (!isHanimeProfile) return false
            return HANIME_HLS_REGEX.containsMatchIn(url) ||
                ((url.contains("hanime.tv", ignoreCase = true) ||
                    url.contains("htv-services.com", ignoreCase = true)) &&
                    url.contains(".m3u8", ignoreCase = true))
        }

        /**
         * Item #242 boundary validation for sniff request headers: trim
         * keys/values, drop blank keys, keys containing `:`/CR/LF/control
         * chars, and values containing CR/LF/control chars. Pure.
         */
        internal fun sanitizeSniffHeaders(
            raw: Map<String, String>,
        ): Map<String, String> {
            val out = LinkedHashMap<String, String>()
            for ((key, value) in raw) {
                val k = key.trim()
                val v = value.trim()
                if (k.isEmpty() || v.isEmpty()) continue
                if (k.any { it == ':' || it.code < 0x20 || it.code == 0x7F }) continue
                if (v.any { it.code < 0x20 || it.code == 0x7F }) continue
                out[k] = v
            }
            return out
        }

        /**
         * Pure-JVM sanitization for config-driven sniff trigger selectors:
         * trim, drop blank/oversized (>120 chars), dedupe (order-preserving),
         * cap at 8. Absent/empty/malformed input degrades to empty (generic
         * trigger only), never a crash.
         */
        internal fun sanitizeSniffTriggerSelectors(
            raw: List<String>?,
        ): List<String> {
            if (raw.isNullOrEmpty()) return emptyList()
            val out = LinkedHashSet<String>()
            for (item in raw) {
                val sel = item.trim()
                if (sel.isEmpty() || sel.length > SNIFF_TRIGGER_SELECTOR_MAX_LEN) continue
                out.add(sel)
                if (out.size >= SNIFF_TRIGGER_SELECTOR_MAX) break
            }
            return out.toList()
        }

        /**
         * Builds the repeating sniff-trigger JS. Configured selectors are
         * JSON-encoded via [org.json.JSONArray] (never raw-interpolated),
         * so quotes/backslashes/control chars in a selector cannot break
         * out of the JS string (CWE-79). Each configured selector is
         * clicked at most once per element (`data-kuron-sniff-clicked`),
         * first visible match per invocation; the generic play-button
         * selectors below run unchanged afterwards. Cross-origin frames
         * still throw on `contentDocument` and are caught (follow-up: a
         * nested cross-origin embed that needs its own play click cannot
         * be driven from here; if it auto-requests its manifest once the
         * parent trigger mounts it, sniffing already captures it).
         */
        internal fun buildSniffTriggerJs(configuredRaw: List<String>?): String {
            val configured = sanitizeSniffTriggerSelectors(configuredRaw)
            // Absent/empty: return the EXACT legacy generic trigger JS
            // (no marker helpers, legacy first-match click) so existing
            // sites see zero behavior change.
            if (configured.isEmpty()) return LEGACY_SNIFF_TRIGGER_JS
            val configuredJson = org.json.JSONArray(configured).toString()
                .replace("<", "\\u003c")
                .replace(">", "\\u003e")
                .replace("\u2028", "\\u2028")
                .replace("\u2029", "\\u2029")
            return """
                        (function() {
                          try {
                            var configuredSels = $configuredJson;
                            function triggerDoc(doc) {
                              if (!doc) return;
                              var media = doc.querySelectorAll('video, audio');
                              for (var m = 0; m < media.length; m++) {
                                try { media[m].defaultMuted = true; media[m].muted = true; media[m].volume = 0; } catch (_) {}
                              }
                              var v = doc.querySelector('video');
                              if (v && v.paused) { v.muted = true; v.volume = 0; v.play().catch(function(){}); }
                              function alreadyClicked(el) {
                                try { return el.getAttribute('data-kuron-sniff-clicked') === '1'; } catch (_) { return false; }
                              }
                              function markClicked(el) {
                                try { el.setAttribute('data-kuron-sniff-clicked', '1'); } catch (_) {}
                              }
                              function isVisible(el) {
                                try {
                                  if (el.getClientRects().length === 0) return false;
                                  if (doc.defaultView) {
                                    var cs = doc.defaultView.getComputedStyle(el);
                                    if (cs && (cs.display === 'none' || cs.visibility === 'hidden')) return false;
                                  }
                                  return true;
                                } catch (_) { return false; }
                              }
                              for (var c = 0; c < configuredSels.length; c++) {
                                var matches = null;
                                try { matches = doc.querySelectorAll(configuredSels[c]); } catch (_) { continue; }
                                if (!matches) continue;
                                var clickedConfigured = false;
                                for (var k = 0; k < matches.length; k++) {
                                  var cel = matches[k];
                                  if (alreadyClicked(cel) || !isVisible(cel)) continue;
                                  markClicked(cel);
                                  try { cel.click(); } catch (_) {}
                                  clickedConfigured = true;
                                  break;
                                }
                                if (clickedConfigured) break;
                              }
                              var sels = ['.jw-display-icon-container', '.jw-icon-display', '.plyr__control--overlaid', '.vjs-big-play-button', '#play', '.play-btn', '.btn-play', '[aria-label="Play"]', '#playback'];
                              for (var i = 0; i < sels.length; i++) {
                                var gm = null;
                                try { gm = doc.querySelectorAll(sels[i]); } catch (_) { continue; }
                                if (!gm) continue;
                                var clickedGeneric = false;
                                for (var g = 0; g < gm.length; g++) {
                                  var gel = gm[g];
                                  // Dedupe strictly in configured mode: skip
                                  // elements a configured selector already
                                  // clicked, but never mark generic-only
                                  // elements (legacy click cadence kept).
                                  if (alreadyClicked(gel)) continue;
                                  try { gel.click(); } catch (_) {}
                                  clickedGeneric = true;
                                  break;
                                }
                                if (clickedGeneric) break;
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
        }
        /**
         * Exact pre-config legacy sniff trigger JS, returned verbatim
         * when no configured selectors are present.
         */
        private val LEGACY_SNIFF_TRIGGER_JS = """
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

        private val JSON_HTTP_STRING_REGEX =
            Regex(""""(https?://[^"\\\s]{1,2048})"""", RegexOption.IGNORE_CASE)

        /**
         * Pure-JVM bounded extraction of media URLs directly from a
         * rewritten XHR JSON response (e.g. player `sources` payloads).
         * Avoids racing `onPageFinished`/`triggerJs` against the player XHR:
         * once the JSON arrives, HLS/MP4 URLs matching [STREAM_URL_REGEX]
         * are returned immediately (deduplicated, HLS/MPD ordered first).
         * Never throws; caller still applies ad and host gates.
         */
        internal fun extractStreamUrlsFromJsonBody(
            body: String,
            maxUrls: Int = 64,
        ): List<String> {
            if (body.isBlank() || body.length > SNIFF_QUERY_STRIP_MAX_BYTES) {
                return emptyList()
            }
            val unescaped = body
                .replace("\\/", "/")
                .replace("\\u0026", "&")
                .replace("\\u003d", "=")
                .replace("\\u003D", "=")
                .replace("\\u002f", "/")
                .replace("\\u002F", "/")
            val cap = maxUrls.coerceIn(1, 256)
            val hls = LinkedHashSet<String>()
            val other = LinkedHashSet<String>()
            var scanned = 0
            for (match in JSON_HTTP_STRING_REGEX.findAll(unescaped)) {
                scanned++
                if (scanned > cap * 4) break
                val raw = match.groupValues[1].trim()
                val m = STREAM_URL_REGEX.find(raw) ?: continue
                val ext = m.groupValues[1].lowercase()
                if (ext == "m3u8" || ext == "mpd") {
                    hls.add(raw)
                } else {
                    other.add(raw)
                }
                if (hls.size + other.size >= cap) break
            }
            val result = ArrayList<String>(hls.size + other.size)
            result.addAll(hls)
            result.addAll(other)
            return result
        }

        /**
         * Pure URL rewrite for [SniffQueryStripRule]: when [rawUrl] is a
         * valid http(s) URL containing `rule.urlContains` and query param
         * `rule.param` holds at least one comma-separated value matching
         * `rule.stripValues` (trimmed, case-insensitive), returns the URL
         * with those values removed (param dropped when it empties),
         * preserving every other param, its raw encoding, and order by
         * splicing the raw query string. Null when unchanged, malformed,
         * non-http(s), hostless, or the rule is incomplete.
         */
        internal fun rewriteSniffQueryStripUrl(
            rawUrl: String,
            rule: SniffQueryStripRule,
        ): String? {
            if (rawUrl.isBlank() || rule.urlContains.isBlank() ||
                rule.param.isBlank()
            ) {
                return null
            }
            val stripSet = rule.stripValues
                .map { it.trim().lowercase() }
                .filter { it.isNotEmpty() }
                .toSet()
            if (stripSet.isEmpty() || !rawUrl.contains(rule.urlContains)) return null
            val uri = try {
                URI(rawUrl)
            } catch (_: Exception) {
                return null
            }
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") return null
            if (uri.host.isNullOrEmpty()) return null
            val rawQuery = uri.rawQuery ?: return null

            fun decode(raw: String): String =
                runCatching { URLDecoder.decode(raw, "UTF-8") }.getOrDefault(raw)

            var changed = false
            val keptPairs = ArrayList<String>()
            for (pair in rawQuery.split('&')) {
                if (pair.isEmpty()) continue
                val eq = pair.indexOf('=')
                val rawName = if (eq >= 0) pair.substring(0, eq) else pair
                if (decode(rawName) != rule.param) {
                    keptPairs.add(pair)
                    continue
                }
                val rawValue = if (eq >= 0) pair.substring(eq + 1) else ""
                val tokens = decode(rawValue).split(',')
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }
                val kept = tokens.filter { it.lowercase() !in stripSet }
                if (kept.size == tokens.size) {
                    keptPairs.add(pair)
                    continue
                }
                changed = true
                if (kept.isNotEmpty()) {
                    keptPairs.add("$rawName=${kept.joinToString(",")}")
                }
            }
            if (!changed) return null
            val newQuery = keptPairs.joinToString("&")
            val qStart = rawUrl.indexOf('?')
            if (qStart < 0) return null
            val fragStart = rawUrl.indexOf('#', qStart)
            val suffix = if (fragStart >= 0) rawUrl.substring(fragStart) else ""
            return if (newQuery.isEmpty()) {
                rawUrl.substring(0, qStart) + suffix
            } else {
                rawUrl.substring(0, qStart + 1) + newQuery + suffix
            }
        }
        // Optional "/" before the query: tokenized links look like
        // `.../4294.mp4/?v-acctoken=...` and must still sniff as media.
        internal val STREAM_URL_REGEX = Regex("""\.(m3u8|mpd|mp4|webm)/?(?:\?|$)""", RegexOption.IGNORE_CASE)

        /**
         * Gate for collected sniffed media: empty [allowedHosts] is
         * permissive (backward compat); otherwise the URL's parsed host
         * must equal an entry or be a subdomain of it. Lookalikes
         * (`evileporner.com`) and userinfo spoofs (real host after `@`)
         * never match; malformed/hostless URLs are rejected. Delegates
         * host comparison to [VideoPlayerActivity.isHostAllowed] after
         * normalizing entries (leading/trailing dots stripped there too).
         */
        private val HOST_LABEL_REGEX = Regex("""[a-z0-9]([a-z0-9-]*[a-z0-9])?""")

        private fun isValidHostName(host: String): Boolean =
            host.isNotEmpty() &&
                host.split('.').all { HOST_LABEL_REGEX.matches(it) }

        /**
         * Normalized allow-list entry, or null when blank/malformed
         * (scheme/path/port/wildcard/underscore junk is ignored, mirroring
         * the Dart gate exactly).
         */
        private fun normalizeAllowEntry(raw: String): String? {
            val entry = raw.trim().lowercase().trim('.')
            if (entry.isEmpty() || !isValidHostName(entry)) return null
            return entry
        }

        internal fun isCollectedMediaAllowed(
            url: String?,
            allowedHosts: Set<String>,
        ): Boolean {
            if (allowedHosts.isEmpty()) return true
            // Invalid entries are ignored; if none survive, the gate is
            // permissive rather than rejecting everything (parity w/ Dart).
            val normalized = allowedHosts.mapNotNull { normalizeAllowEntry(it) }.toSet()
            if (normalized.isEmpty()) return true
            if (url.isNullOrBlank()) return false
            val uri = runCatching { android.net.Uri.parse(url) }.getOrNull()
                ?: return false
            // Strict authority gate (Dart/Kotlin parity): http/https only
            // (case-insensitive, incl. raw uppercase schemes), no userinfo,
            // valid hostname, well-formed port when present. Authority is
            // taken from the RAW url substring (between `://` and the first
            // `/`/`?`/`#`), never Uri's decoded authority — encoded
            // smuggling (`eporner%2ecom`, `host%3a443`) must not reconcile.
            val rawUrl = url.trim()
            val schemeEnd = rawUrl.indexOf("://")
            if (schemeEnd < 0) return false
            val rawScheme = rawUrl.substring(0, schemeEnd).lowercase()
            if (rawScheme != "http" && rawScheme != "https") return false
            if (!uri.userInfo.isNullOrEmpty()) return false
            val rest = rawUrl.substring(schemeEnd + 3)
            val authority = rest.takeWhile { it != '/' && it != '?' && it != '#' }
            if (authority.isEmpty() || authority.contains('@')) return false
            val host = uri.host?.trim()?.lowercase().orEmpty()
            if (host.isEmpty() || !isValidHostName(host)) return false
            if (authority.contains(':')) {
                val portPart = authority.substringAfterLast(':')
                if (portPart.isEmpty() || !portPart.all { it.isDigit() }) return false
                val portValue = portPart.toIntOrNull() ?: return false
                if (portValue > 65535) return false
                val authorityHost = authority.substringBeforeLast(':')
                if (!authorityHost.equals(host, ignoreCase = true)) return false
            } else if (!authority.equals(host, ignoreCase = true)) {
                return false
            }
            val parsedPort = uri.port
            if (parsedPort != -1 && parsedPort > 65535) return false
            return VideoPlayerActivity.isHostAllowed(host, normalized)
        }

        /**
         * Filters raw manifest candidate URLs through BOTH gates: the
         * explicit ad check ([AdBlocker.isStreamAd], with [extraAdHosts]
         * winning over [allowedHosts]) and the collected-media host gate.
         * Returns only accepted candidates, in input order — callers must
         * not settle early when the result is empty (every candidate was
         * rejected, nothing resolved cleanly).
         */
        internal fun filterManifestCandidates(
            urls: List<String>,
            allowedHosts: Set<String>,
            extraAdHosts: Set<String>,
            collectionGateHosts: Set<String>,
        ): List<String> = urls.filter { candidate ->
            candidate.isNotBlank() &&
                !AdBlocker.isStreamAd(candidate, allowedHosts, extraAdHosts) &&
                isCollectedMediaAllowed(candidate, collectionGateHosts)
        }
        private val SUBTITLE_URL_REGEX = Regex("""\.(ass|vtt|srt)(\?|$)""", RegexOption.IGNORE_CASE)
        // Media playlists/files are never dialogue sidecars, even when a
        // site serves them under a subtitle-looking path (/subs/master.m3u8).
        private val MEDIA_FILE_REGEX = Regex("""\.(m3u8|mpd|mp4|webm)(\?|#|$)""", RegexOption.IGNORE_CASE)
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

        // Internal (not private) so VideoPlayerActivity's in-activity
        // WebView handoff sniff reuses the exact same candidate rules
        // (extension regexes + sprite rejection) instead of duplicating them.
        internal fun isSubtitleCandidate(url: String): Boolean {
            // Item 154 — sprite/thumbnail preview VTTs are not dialogue tracks;
            // collecting them attaches a bogus "thumbnail.jpg#xywh=..." caption
            // to every stream.
            if (SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl(url)) return false
            // Classify on the parsed URI path only (authority excluded, so
            // a host named "subs" cannot match): query/fragment text must
            // neither admit media (a playlist token mentioning .vtt) nor
            // reject dialogue tracks (a sidecar whose query names an .mp4).
            val pathOnly = runCatching { java.net.URI(url).path }.getOrNull().orEmpty()
            if (MEDIA_FILE_REGEX.containsMatchIn(pathOnly)) return false
            return SUBTITLE_URL_REGEX.containsMatchIn(pathOnly) ||
                EXTENSIONLESS_SUB_REGEX.containsMatchIn(pathOnly)
        }
    }
}
