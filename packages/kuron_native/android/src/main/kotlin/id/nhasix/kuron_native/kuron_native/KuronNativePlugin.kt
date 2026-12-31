package id.nhasix.kuron_native.kuron_native

import android.annotation.SuppressLint
import android.app.DownloadManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.pdf.PdfDocument
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.webkit.WebChromeClient
import android.widget.ImageButton
import android.widget.ProgressBar
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import android.os.Build
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Environment
import android.provider.Settings
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import java.io.File
import java.io.FileOutputStream
import java.io.InterruptedIOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import androidx.browser.customtabs.CustomTabColorSchemeParams
import androidx.browser.customtabs.CustomTabsIntent
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import android.app.Activity
import android.content.Intent
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import androidx.core.content.FileProvider
import android.webkit.CookieManager
import android.webkit.WebView
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.ExecutorService
import okhttp3.MediaType.Companion.toMediaType
import id.nhasix.kuron_native.kuron_native.bubble.BubbleDetectorManager
import id.nhasix.kuron_native.kuron_native.bubble.ModelNotDownloadedException
import id.nhasix.kuron_native.kuron_native.download.HlsDownloadHandler
import id.nhasix.kuron_native.kuron_native.download.VideoDownloadPublisher
import okhttp3.OkHttpClient
import okhttp3.ConnectionPool
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayOutputStream
import kotlin.math.min

/**
 * JVM-testable bounded streaming + atomic publish + sampled-decode helpers
 * for WebP preview downloads (Phase B2). No Android dependencies: pure
 * `java.io` math so `testDebugUnitTest` covers them without Robolectric.
 */
internal object WebPPreviewIO {
    class CapExceededException(val received: Long, val cap: Long) :
        java.io.IOException("WebP preview exceeded $cap bytes ($received received)")

    /**
     * Copies [input] → [output] enforcing [maxBytes] even when the remote
     * length is missing/lying. Throws [CapExceededException] on overflow and
     * [java.util.concurrent.CancellationException] when [isCancelled] fires —
     * the caller must delete the partial tmp file on either outcome.
     */
    @JvmStatic
    @Throws(java.io.IOException::class)
    fun copyBounded(
        input: java.io.InputStream,
        output: java.io.OutputStream,
        maxBytes: Long,
        progressStep: Long = KuronNativePlugin.WEBP_THUMBNAIL_PROGRESS_STEP_BYTES,
        onProgress: ((Long) -> Unit)? = null,
        isCancelled: (() -> Boolean)? = null,
    ): Long {
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        var received = 0L
        var lastReported = 0L
        while (true) {
            if (isCancelled?.invoke() == true) {
                throw java.util.concurrent.CancellationException("WebP thumbnail cancelled")
            }
            val read = input.read(buffer)
            if (read == -1) break
            if (received + read > maxBytes) {
                throw CapExceededException(received + read, maxBytes)
            }
            output.write(buffer, 0, read)
            received += read
            if (onProgress != null && received - lastReported >= progressStep) {
                onProgress(received)
                lastReported = received
            }
        }
        if (onProgress != null && received > lastReported) onProgress(received)
        return received
    }

    /**
     * Reads [input] into a byte array with a hard [maxBytes] cap, closing the
     * stream on both success and failure. For the native playback fallback,
     * which has no `Content-Length` guarantee of its own.
     */
    @JvmStatic
    @Throws(java.io.IOException::class)
    fun readBounded(input: java.io.InputStream, maxBytes: Long): ByteArray {
        val output = java.io.ByteArrayOutputStream()
        try {
            copyBounded(input, output, maxBytes)
            return output.toByteArray()
        } finally {
            input.close()
            output.close()
        }
    }

    /**
     * Bounded `ImageDecoder.setTargetSize` for animated WebP: fit [targetWidth]
     * (never upscale), then cap the longest side and total pixels so an extreme
     * dimension image cannot OOM the heap. Returns a (width, height) pair.
     */
    @JvmStatic
    fun computeBoundedDecodeSize(
        srcW: Int,
        srcH: Int,
        targetWidth: Int?,
        maxPixels: Long,
        maxSide: Int,
    ): Pair<Int, Int> {
        if (srcW <= 0 || srcH <= 0) return srcW to srcH
        var w = srcW
        var h = srcH
        val capW = targetWidth?.takeIf { it > 0 && it < w }
        if (capW != null) {
            h = (h.toLong() * capW / w).toInt().coerceAtLeast(1)
            w = capW
        }
        val longest = maxOf(w, h)
        if (longest > maxSide) {
            val scale = maxSide.toDouble() / longest
            w = (w * scale).toInt().coerceAtLeast(1)
            h = (h * scale).toInt().coerceAtLeast(1)
        }
        while (w.toLong() * h > maxPixels && (w > 1 || h > 1)) {
            if (w >= h && w > 1) w /= 2 else h = (h / 2).coerceAtLeast(1)
        }
        return w to h
    }

    /** Same-directory rename (atomic on ext4) with copy fallback; true on success. */
    @JvmStatic
    fun atomicPublish(tmp: java.io.File, dest: java.io.File): Boolean {
        if (tmp.renameTo(dest)) return true
        return try {
            tmp.copyTo(dest, overwrite = true)
            tmp.delete()
            true
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Power-of-two downsample factor so the decoded bitmap fits [targetWidth]
     * and [maxPixels]; never upscales (returns 1 when already within bounds).
     */
    @JvmStatic
    fun computePreviewSampleSize(srcW: Int, srcH: Int, targetWidth: Int, maxPixels: Long): Int {
        if (srcW <= 0 || srcH <= 0 || maxPixels <= 0) return 1
        val capW = if (targetWidth > 0) targetWidth else srcW
        var sample = 1
        while ((srcW / sample) > capW ||
            (srcW.toLong() / sample) * (srcH / sample) > maxPixels
        ) {
            sample *= 2
            if (sample > 128) break
        }
        return sample
    }
}

/** KuronNativePlugin */
class KuronNativePlugin :
    FlutterPlugin,
    MethodCallHandler,
    ActivityAware,
    PluginRegistry.ActivityResultListener {
    
    private lateinit var channel: MethodChannel
    private lateinit var downloadEventChannel: io.flutter.plugin.common.EventChannel
    private lateinit var videoProgressEventChannel: io.flutter.plugin.common.EventChannel
    private lateinit var videoDiagnosticEventChannel: io.flutter.plugin.common.EventChannel

    /**
     * Item #227 round 6 — immutable per-engine-instance diagnostic
     * owner id (value only; never the plugin/Activity reference).
     * Stamped into every player launch intent so the player's
     * diagnostic session token binds to this launching engine.
     */
    private val diagnosticOwnerId: String = java.util.UUID.randomUUID().toString()
    private lateinit var context: Context
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingResult: Result? = null
    private var pendingPickFileMimeType: String? = null
    private var pendingPickFileMode: String? = null
    private var pendingCaptchaResult: Result? = null
    private lateinit var downloadHandler: id.nhasix.kuron_native.kuron_native.download.DownloadHandler
    private var zipImportHandler: ZipImportHandler? = null
    private lateinit var dnsResolver: id.nhasix.kuron_native.kuron_native.network.DnsResolver
    private val avifConverter = AvifConverter()
    private var bubbleManager: BubbleDetectorManager? = null
    private var onnxModelManager: OnnxModelManager? = null
    private val imageOpsHandler = ImageOpsHandler()
    // Single ProxyWebViewHandler so cancelProxyWebView reaches the same
    // active-request map that runProxyWebView registers into.
    private var proxyWebViewHandler: ProxyWebViewHandler? = null

    /** Models dir is derived from the detector path (single source). */
    private fun modelManager(): OnnxModelManager {
        if (onnxModelManager == null) {
            val dir = BubbleDetector.modelFile(context).parentFile
                ?: java.io.File(context.filesDir, "models")
            onnxModelManager = OnnxModelManager(dir)
            // Fase 2.1: model delete drops the cached OrtSession via the
            // shared owner (no stale session after re-download).
            onnxModelManager!!.onDeleted = { bubbleManager().invalidate() }
        }
        return onnxModelManager!!
    }

    /** Shared ORT session owner (Fase 2.1): one instance per models dir. */
    private fun bubbleManager(): BubbleDetectorManager {
        if (bubbleManager == null) {
            val dir = BubbleDetector.modelFile(context).parentFile
                ?: java.io.File(context.filesDir, "models")
            bubbleManager = BubbleDetectorManager.shared(dir)
        }
        return bubbleManager!!
    }

    private val WEBVIEW_REQUEST_CODE = 1001
    private val PICK_DIRECTORY_REQUEST_CODE = 1002
    private val PICK_FILE_REQUEST_CODE = 1003
    private val CAPTCHA_WEBVIEW_REQUEST_CODE = 1004
    private val CCT_FALLBACK_REQUEST_CODE = 1005
    private val TRACKED_VIDEO_REQUEST_CODE = 1006

    private var pendingWebViewResultData: Map<String, Any?>? = null
    private var pendingVideoResult: Result? = null
    private var pendingVideoSessionToken: String? = null

    @SuppressLint("SetJavaScriptEnabled")
    private fun handleHeadlessGetClearance(call: MethodCall, result: Result) {
        val url = call.argument<String>("url") ?: run {
            result.error("INVALID_ARGS", "url is required", null); return
        }
        val script = call.argument<String>("script") ?: run {
            result.error("INVALID_ARGS", "script is required", null); return
        }
        val timeoutMs = (call.argument<Int>("timeoutMs") ?: 10000).toLong()

        Thread {
            val latch = CountDownLatch(1)
            var jsResult: String? = null
            var webViewRef: android.webkit.WebView? = null
            val startTime = android.os.SystemClock.uptimeMillis()

            Handler(Looper.getMainLooper()).post {
                val webView = android.webkit.WebView(context)
                webViewRef = webView
                with(webView.settings) {
                    javaScriptEnabled = true
                    domStorageEnabled = true
                    databaseEnabled = true
                    blockNetworkImage = true
                }
                // Poll the script until it yields a non-empty result or the
                // caller's timeout fires (macOS headlessEval parity). Needed
                // for JS-rendered pages whose content arrives after
                // onPageFinished (e.g. Next.js Server Action chapters).
                val finished = java.util.concurrent.atomic.AtomicBoolean(false)
                fun settle(value: String?) {
                    if (!finished.compareAndSet(false, true)) return
                    jsResult = value
                    try {
                        webView.stopLoading()
                        webView.destroy()
                    } catch (_: Exception) {}
                    webViewRef = null
                    latch.countDown()
                }
                fun poll() {
                    // stopLoading/destroy (timeout or settle) nulls the ref;
                    // evaluating afterwards only spams "called on a destroyed
                    // WebView" warnings (seen in the wild), so bail out.
                    if (finished.get() || webViewRef == null) return
                    // Hard stop: never outlive the caller's timeout by much,
                    // even if evaluate callbacks stop arriving.
                    if (android.os.SystemClock.uptimeMillis() - startTime >
                        timeoutMs + 5000) return
                    try {
                        webView.evaluateJavascript(script) { value ->
                            if (finished.get()) return@evaluateJavascript
                            val cleaned = value
                                ?.removeSurrounding("\"")
                                ?.takeUnless { it == "null" || it.isEmpty() }
                            if (cleaned != null) {
                                settle(cleaned)
                            } else {
                                Handler(Looper.getMainLooper())
                                    .postDelayed({ poll() }, 500)
                            }
                        }
                    } catch (_: Exception) {
                        Handler(Looper.getMainLooper())
                            .postDelayed({ poll() }, 500)
                    }
                }
                webView.webViewClient = object : android.webkit.WebViewClient() {
                    override fun onPageFinished(view: android.webkit.WebView?, url: String?) {
                        poll()
                    }
                }
                webView.loadUrl(url)
            }

            fun destroyOnMainThread() {
                Handler(Looper.getMainLooper()).post {
                    try {
                        webViewRef?.stopLoading()
                        webViewRef?.destroy()
                        webViewRef = null
                    } catch (_: Exception) {}
                }
            }

            try {
                if (latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
                    result.success(jsResult)
                } else {
                    destroyOnMainThread()
                    result.success(null)
                }
            } catch (e: Exception) {
                destroyOnMainThread()
                result.success(null)
            }
        }.start()
    }

    /// Writes Dart-side jar cookies into the native WebView cookie store so
  /// headless loads (e.g. JS-rendered readers) pass Cloudflare with the
  /// same clearance the Dio stack already holds.
  private fun handleSetCookies(call: MethodCall, result: Result) {
        val url = call.argument<String>("url") ?: run {
            result.error("INVALID_ARGS", "url is required", null); return
        }
        val cookies = call.argument<String>("cookies") ?: run {
            result.error("INVALID_ARGS", "cookies is required", null); return
        }
        try {
            val cookieManager = android.webkit.CookieManager.getInstance()
            cookieManager.setAcceptCookie(true)
            cookies.split(";")
                .map { it.trim() }
                .filter { it.isNotEmpty() && it.contains("=") }
                .forEach { cookieManager.setCookie(url, it) }
            cookieManager.flush()
            result.success(true)
        } catch (e: Exception) {
            result.error("SET_COOKIES_FAILED", e.message, null)
        }
    }
    /// Reads the native WebView cookie store for [url] so direct Dio calls
  /// can ride the same session the proxied WebView already holds.
  private fun handleGetCookies(call: MethodCall, result: Result) {
        val url = call.argument<String>("url") ?: run {
            result.error("INVALID_ARGS", "url is required", null); return
        }
        try {
            val cookieManager = android.webkit.CookieManager.getInstance()
            result.success(cookieManager.getCookie(url) ?: "")
        } catch (e: Exception) {
            result.error("GET_COOKIES_FAILED", e.message, null)
        }
    }
    companion object {
        /** `bytes <start>-<end>/<total>` — total may be `*` (unverifiable). */
        private val CONTENT_RANGE_RE = Regex("""bytes (\d+)-(\d+)/(\d+|\*)""")

        /**
         * Guards [handleOpenInteractiveWebView] auto-dismiss: returns true
         * only when [finishedUrl] is http(s) on the exact same origin
         * (scheme, host, and effective port) as [targetUrl] and has moved
         * away from [challengePath] (decoding percent-encoded paths so
         * encoded challenge paths cannot slip past). Pure JVM helper for
         * unit tests.
         */
        internal fun shouldAutoDismissInteractiveWebView(
            targetUrl: String,
            finishedUrl: String?,
            challengePath: String?,
        ): Boolean {
            if (finishedUrl.isNullOrBlank()) return false
            val target = runCatching { java.net.URI(targetUrl) }.getOrNull() ?: return false
            val finished = runCatching { java.net.URI(finishedUrl) }.getOrNull() ?: return false
            val targetScheme = target.scheme?.lowercase() ?: return false
            val finishedScheme = finished.scheme?.lowercase() ?: return false
            if ((finishedScheme != "http" && finishedScheme != "https") ||
                finishedScheme != targetScheme
            ) {
                return false
            }
            val targetHost = target.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false
            val finishedHost = finished.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false
            if (finishedHost != targetHost) return false
            fun effectivePort(uri: java.net.URI, scheme: String): Int =
                if (uri.port != -1) uri.port else if (scheme == "https") 443 else 80
            if (effectivePort(finished, finishedScheme) != effectivePort(target, targetScheme)) {
                return false
            }
            fun normalizePath(raw: String?): String {
                val base = raw.orEmpty()
                val decoded = runCatching {
                    java.net.URLDecoder.decode(base.replace("+", "%2B"), "UTF-8")
                }.getOrDefault(base)
                return decoded.replace(Regex("/+"), "/").trimEnd('/')
            }
            val normFinished = normalizePath(finished.rawPath)
            val normChallenge = normalizePath(
                challengePath?.takeIf { it.isNotEmpty() } ?: target.rawPath,
            )
            if (normFinished == normChallenge) return false
            val lowerPath = normFinished.lowercase()
            if (lowerPath.contains("/@waf/challenge") ||
                lowerPath.contains("/cdn-cgi/challenge-platform") ||
                lowerPath.contains("/cdn-cgi/l/chk_jschl")
            ) {
                return false
            }
            return true
        }

        /**
         * Safe channel-arg extraction: the argument list itself may be
         * absent or not a list, and members may be non-Strings (the Dart
         * side is trusted only for well-formed calls — a malformed payload
         * must degrade to fewer entries, never ClassCastException).
         */
        internal fun safeStringListArg(call: MethodCall, name: String): List<String> {
            val raw = runCatching { call.argument<Any?>(name) }.getOrNull()
            if (raw !is List<*>) return emptyList()
            return raw.filterIsInstance<String>()
        }

        /**
         * Returns [current] when still live, else a fresh fixed pool.
         * The plugin instance can be reattached after a detach shut the
         * pool down; submitting to a terminated executor would throw.
         */
        internal fun ensureLiveExecutor(current: ExecutorService): ExecutorService =
            if (current.isShutdown) Executors.newFixedThreadPool(4) else current

        /**
         * Safe sniff-query-strip rule arg: expects a Map with String
         * `urlContains`/`param` and a List-of-String `stripValues`.
         * Any malformation (absent, wrong types, blank fields, empty
         * strip list) degrades to null (hook disabled), never a crash.
         */
        internal fun safeSniffQueryStripArg(
            call: MethodCall,
            name: String,
        ): SniffQueryStripRule? {
            val raw = runCatching { call.argument<Any?>(name) }.getOrNull()
            if (raw !is Map<*, *>) return null
            val byKey = LinkedHashMap<String, Any?>()
            for ((k, v) in raw) {
                if (k is String) byKey[k] = v
            }
            val urlContains = (byKey["urlContains"] as? String)
                ?.trim().orEmpty()
            val param = (byKey["param"] as? String)?.trim().orEmpty()
            val stripValues = (byKey["stripValues"] as? List<*>)
                ?.filterIsInstance<String>()
                ?.map { it.trim() }
                ?.filter { it.isNotEmpty() }
                .orEmpty()
            if (urlContains.isEmpty() || param.isEmpty() || stripValues.isEmpty()) {
                return null
            }
            return SniffQueryStripRule(urlContains, param, stripValues)
        }

        /** Safe String→String map arg; non-String keys/values dropped. */
        internal fun safeStringMapArg(call: MethodCall, name: String): Map<String, String> {
            val raw = runCatching { call.argument<Any?>(name) }.getOrNull()
            if (raw !is Map<*, *>) return emptyMap()
            val out = LinkedHashMap<String, String>()
            for ((k, v) in raw) {
                if (k is String && v is String) out[k] = v
            }
            return out
        }

        /**
         * Relay/page-scoped `Cookie` (and `Authorization`-class) headers may
         * only ride along on the original host. Cross-host fallback
         * (relay → direct CDN) must drop them, never forward them.
         */
        internal fun shouldSendCookieToHost(
            attemptHost: String?,
            originalHost: String?,
        ): Boolean =
            !attemptHost.isNullOrBlank() &&
                attemptHost.equals(originalHost, ignoreCase = true)

        /**
         * Origin-scoped variant of [shouldSendCookieToHost]: the cookie rides
         * along only on the same `scheme://host:effective-port`, or inside
         * the same-scheme Iwara CDN family (shared signed-URL session). A
         * scheme downgrade, port change, or unparseable URL fails closed.
         * This is the production path — [shouldSendCookieToHost] stays for
         * host-only callers.
         */
        internal fun shouldSendCookieToUrl(
            attemptUrl: String?,
            originalUrl: String?,
        ): Boolean {
            val attempt =
                id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.originOf(
                    attemptUrl,
                )
            val original =
                id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.originOf(
                    originalUrl,
                )
            if (attempt == null || original == null) return false
            if (attempt == original) return true
            return attempt.scheme == original.scheme &&
                id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.isIwaraHost(
                    attempt.host,
                ) &&
                id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.isIwaraHost(
                    original.host,
                )
        }

        /**
         * Validates a full-file download response code. The downloader never
         * sends `Range` (no resume support), so only `200 OK` is a complete
         * file: an unsolicited `206` is a truncated partial and throws, and
         * any non-2xx is left to the caller's status handling (returns
         * without throwing). A ranged resume (`resuming = true`) accepts
         * `206` only when `Content-Range` parses AND start equals
         * [expectedStart], end covers start (`end >= start`), end stays
         * inside the total (`end < total`), and the total equals
         * [expectedTotal] when provided — arbitrary non-blank values never
         * validate.
         */
        internal fun validateFullDownloadResponseCode(
            code: Int,
            resuming: Boolean,
            expectedStart: Long = 0L,
            contentRange: String? = null,
            expectedTotal: Long? = null,
        ) {
            if (!resuming && code == 206) {
                throw java.io.IOException(
                    "unsolicited 206 on non-ranged download (truncated partial)",
                )
            }
            if (resuming && code == 206) {
                val match = contentRange?.trim()?.let { CONTENT_RANGE_RE.matchEntire(it) }
                val start = match?.groupValues?.get(1)?.toLongOrNull()
                val end = match?.groupValues?.get(2)?.toLongOrNull()
                val total = match?.groupValues?.get(3)?.takeIf { it != "*" }?.toLongOrNull()
                if (start == null || end == null || total == null ||
                    start != expectedStart || end < start || end >= total ||
                    (expectedTotal != null && total != expectedTotal)
                ) {
                    throw java.io.IOException(
                        "206 resume Content-Range $contentRange != expected $expectedStart (+total $expectedTotal)",
                    )
                }
            }
        }

        /**
         * Total file length from a `Content-Range` header
         * (`bytes <start>-<end>/<total>`), or null when absent, `*`, or
         * garbage. Pure — unit-testable.
         */
        internal fun parseContentRangeTotal(contentRange: String?): Long? {
            val match = contentRange?.trim()?.let { CONTENT_RANGE_RE.matchEntire(it) }
                ?: return null
            return match.groupValues[3].takeIf { it != "*" }?.toLongOrNull()
        }

        /**
         * Total file length for a progressive video response, resolved the
         * same way [downloadVideoResumable] does when headers arrive: fresh
         * (`200`) reads `Content-Length`, resume (`206`) parses it from
         * `Content-Range` unless a previous attempt already carried a total.
         * Pure — unit-testable. Returns null while the total is unknown so
         * pollers see `totalBytes = -1` instead of a fake length.
         */
        internal fun resolveVideoTotalBytes(
            bytesWritten: Long,
            contentLength: Long,
            contentRange: String?,
            carriedTotal: Long?,
        ): Long? {
            if (bytesWritten == 0L) {
                return contentLength.takeIf { it > 0 } ?: carriedTotal
            }
            return carriedTotal ?: parseContentRangeTotal(contentRange)
        }

        /**
         * Whether a download failure may resume from [bytesWritten] instead
         * of failing terminally. Mid-stream drops (`SocketException`,
         * `EOFException`, `ProtocolException`) and timeouts
         * (`SocketTimeoutException`) are resumable; a plain
         * `InterruptedIOException` signals thread interrupt (user cancel /
         * engine detach) and every non-`IOException` is a programming or
         * validation error — both terminal. Pure — unit-testable.
         */
        internal fun isResumableDownloadFailure(e: Exception): Boolean =
            e is java.io.IOException &&
                (e !is InterruptedIOException || e is java.net.SocketTimeoutException)

        /**
         * Bounded route sequence for one progressive download: the original
         * (relay) URL first, then the direct Iwara URL when the original is
         * a relay, then untried Iwara CDN hosts rewritten with
         * [RangeChunkedDataSource.withHost] — never duplicating the current
         * host and capped at [maxRoutes]. The caller retries the first route
         * up to 3 times and every later route once (6 attempts max, zero
         * unbounded loops). Non-Iwara URLs yield just the original URL.
         * Pure — unit-testable.
         */
        internal fun buildVideoDownloadRoutes(url: String, maxRoutes: Int = 4): List<String> {
            val routes = mutableListOf(url)
            val direct =
                id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.relayDirectUrl(url)
            if (direct != null && direct != url) routes.add(direct)
            val base = direct ?: url
            if (id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.isIwaraViewUrl(base)) {
                val tried = routes.mapNotNull {
                    id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.hostOf(it)
                }.toMutableSet()
                for (host in id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.IWARA_FALLBACK_HOSTS) {
                    if (routes.size >= maxRoutes) break
                    if (!tried.add(host.lowercase())) continue
                    val rewritten =
                        id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.withHost(base, host)
                    if (rewritten != base && rewritten !in routes) routes.add(rewritten)
                }
            }
            return routes
        }

        /** Total socket attempts across all routes for one progressive download. */
        const val MAX_VIDEO_DOWNLOAD_ATTEMPTS = 6

        const val TAG = "KuronNativePlugin"

        // Webtoon detection threshold (matches Flutter's WebtoonDetector)
        private const val WEBTOON_ASPECT_RATIO_THRESHOLD = 2.5f

        // Maximum chunk height for splitting webtoons (matches Flutter's ImageSplitter)
        private const val MAX_CHUNK_HEIGHT = 3000

        /** Hard cap for a streamed WebP preview download; exceeded → abort + delete tmp. */
        const val MAX_WEBP_PREVIEW_BYTES = 32L * 1024 * 1024

        /** Method-channel error for an oversized preview — Dart must not fall back to playback. */
        const val WEBP_PREVIEW_LIMIT_ERROR_CODE = "LIMIT_EXCEEDED"

        /** Progress emission granularity for streamed thumbnail downloads. */
        const val WEBP_THUMBNAIL_PROGRESS_STEP_BYTES = 128L * 1024

        /** Pixel cap for a bounded WebP preview decode (extreme-aspect guard). */
        const val MAX_WEBP_PREVIEW_PIXELS = 4L * 1024 * 1024

        /** Longest-side cap for native animated-WebP decode (extreme-dimension guard). */
        const val MAX_WEBP_DECODE_SIDE = 4096

        /** Per-emit coalescing for running video-download status snapshots. */
        const val VIDEO_STATUS_EMIT_INTERVAL_MS = 500L
        const val VIDEO_STATUS_EMIT_MIN_BYTES = 256L * 1024

        /**
         * Terminal download-status retention: entries must outlive active
         * coordinator polling (worst case `_maxPollTicks * _pollInterval` ≈ 1h),
         * so the TTL is 2h with a 100-entry cap; oldest-first eviction, active
         * jobs are never evicted.
         */
        const val MAX_VIDEO_TERMINAL_STATES = 100
        const val VIDEO_TERMINAL_TTL_MS = 2L * 60 * 60 * 1000

        /**
         * Pure terminal-retention policy shared by progressive + HLS status maps.
         * Returns ids to evict: TTL-expired idle terminals plus oldest-first
         * overflow beyond [maxCount]. Active jobs are never evicted.
         */
        @JvmStatic
        fun selectTerminalEvictions(
            timestamps: Map<String, Long>,
            activeIds: Set<String>,
            nowMs: Long,
            maxCount: Int = MAX_VIDEO_TERMINAL_STATES,
            ttlMs: Long = VIDEO_TERMINAL_TTL_MS,
        ): List<String> {
            val expired = timestamps
                .filter { (id, at) -> id !in activeIds && nowMs - at >= ttlMs }
                .keys
                .toMutableList()
            val over = timestamps.size - expired.size - maxCount
            if (over > 0) {
                val oldestFirst = (timestamps.keys - expired.toSet() - activeIds)
                    .sortedBy { timestamps[it] ?: 0L }
                expired.addAll(oldestFirst.take(over))
            }
            return expired
        }

        /** File-safe request-id fragment for per-request `.tmp` staging names. */
        @JvmStatic
        fun sanitizeRequestId(requestId: String?): String =
            requestId?.replace(Regex("[^A-Za-z0-9_-]"), "_")?.take(48)?.takeIf { it.isNotEmpty() }
                ?: "noid"
    }

    /**
     * Attach generation counter, incremented on BOTH attach and detach.
     * Async callbacks capture the generation at submit time and only
     * reply while it still matches — a boolean cannot distinguish a
     * stale callback from engine N landing in reattached engine N+1,
     * but a generation can (stale in-flight work fails the check).
     */
    private val attachGeneration = AtomicInteger(0)

    private val conversionExecutor = Executors.newSingleThreadExecutor() // CPU-bound AVIF→WebP + thumbnails (PDF has its own executor below)
    @Volatile
    private var networkExecutor: ExecutorService = Executors.newFixedThreadPool(4) // Native HTTP & binary downloads
    // Dedicated PDF conversion executor (kuron-runtime-concurrency: long AVIF
    // jobs on conversionExecutor must never starve PDF/thumbnail work).
    private val pdfExecutor = Executors.newSingleThreadExecutor()

    // Cancellation state for in-flight PDF conversions. Written on pdfExecutor,
    // cancelled from the platform thread — hence concurrent sets. Mirrors
    // AvifConverter's epoch/flag scheme.
    private val activePdfOutputs = ConcurrentHashMap.newKeySet<String>()
    private val pdfCancelRequested = ConcurrentHashMap.newKeySet<String>()
    // Thumbnail request IDs registered by THIS plugin instance (see
    // handleGetWebPThumbnail). Detach unregisters only these, so a late
    // settle from a racing job cannot resurrect entries after teardown.
    private val ownedThumbnailRequests = ConcurrentHashMap.newKeySet<String>()

    // Per-instance thumbnail cancel registries (P2 #4): requestIds are
    // isolate-local counters (animated_webp_view.dart), so two engines can
    // hold the SAME id for different jobs. Process-wide maps would let one
    // engine cancel/unregister the other's job; instance state makes that
    // impossible. Written on the platform thread and read/written on
    // conversionExecutor — hence ConcurrentHashMap, never plain mutableMapOf.
    // A cancel is only recorded while its job is still registered as active:
    // late cancels for settled or cache-hit IDs are ignored, so the registry
    // drains back to empty (zero retained IDs) and a stale flag can never
    // poison a future job reusing the same ID.
    internal val cancelledThumbnailRequests = ConcurrentHashMap<String, Boolean>()
    internal val activeThumbnailRequests = ConcurrentHashMap.newKeySet<String>()

    // Serializes the active/cancel registries against each other: without
    // this, a cancel could check-then-insert between unregister's two
    // removes and leak a flag for a settled job (TOCTOU).
    private val thumbnailRegistryLock = Any()

    /** Mark [requestId] cancelled (platform thread). Job aborts at next checkpoint. */
    internal fun markThumbnailCancelled(requestId: String) {
        // Late cancels for settled or cache-hit IDs are ignored: without
        // an active job the flag could never be consumed, so it would
        // linger forever (or poison a future job reusing the same ID).
        // Atomic with unregister: a cancel racing settle is either fully
        // recorded-then-cleared or fully ignored — never half-retained.
        synchronized(thumbnailRegistryLock) {
            if (activeThumbnailRequests.contains(requestId)) {
                cancelledThumbnailRequests[requestId] = true
            }
        }
    }

    /** Mark [requestId]'s thumbnail job active (conversionExecutor). */
    internal fun registerThumbnailRequest(requestId: String?) {
        if (requestId.isNullOrEmpty()) return
        synchronized(thumbnailRegistryLock) {
            activeThumbnailRequests.add(requestId)
        }
    }

    /** Mark [requestId]'s thumbnail job settled; drops any pending cancel flag with it. */
    internal fun unregisterThumbnailRequest(requestId: String?) {
        if (requestId.isNullOrEmpty()) return
        synchronized(thumbnailRegistryLock) {
            activeThumbnailRequests.remove(requestId)
            cancelledThumbnailRequests.remove(requestId)
        }
    }

    /**
     * Atomically take a pending cancel flag. Returns true iff a cancel was
     * pending; late cancels (completed or cache-hit jobs) return false and
     * leave no residue, so dispose-after-completion is a safe no-op.
     */
    internal fun takeThumbnailCancelled(requestId: String?): Boolean {
        if (requestId == null) return false
        synchronized(thumbnailRegistryLock) {
            return cancelledThumbnailRequests.remove(requestId) != null
        }
    }
    private lateinit var videoDownloadPublisher: VideoDownloadPublisher
    private lateinit var hlsDownloads: HlsDownloadHandler
    // Immutable per-download status snapshots: readers on the platform thread
    // (handleGetDownloadStatus) always see an atomically published map, while
    // writers on networkExecutor replace (never mutate) the entry.
    private val videoDownloadStates = ConcurrentHashMap<String, Map<String, Any?>>()
    private val videoDownloadTerminalAt = ConcurrentHashMap<String, Long>()
    private val videoDownloadCounter = java.util.concurrent.atomic.AtomicLong(1L)
    @Volatile
    private var pdfConvertEpoch = 0L

    // Thrown to unwind a PDF conversion at a page boundary on cancel.
    private class PdfConversionCancelledException(
        message: String = "PDF conversion cancelled",
    ) : Exception(message)

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        attachGeneration.incrementAndGet()
        // A previous detach shut the pool down: never submit to a
        // terminated executor from a reattached plugin instance.
        networkExecutor = ensureLiveExecutor(networkExecutor)
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "kuron_native")
        channel.setMethodCallHandler(this)
        context = flutterPluginBinding.applicationContext
        // Fase 2.1: track live engines so detaching one never closes the
        // OrtSession while another engine is active.
        bubbleManager().onEngineAttached()
        videoDownloadPublisher = VideoDownloadPublisher(context)
        hlsDownloads = HlsDownloadHandler(context, videoDownloadPublisher, networkExecutor)

        // Initialize download event channel and handler
        downloadEventChannel = io.flutter.plugin.common.EventChannel(flutterPluginBinding.binaryMessenger, "kuron_native/download_progress")
        downloadHandler = id.nhasix.kuron_native.kuron_native.download.DownloadHandler(context, downloadEventChannel)

        videoProgressEventChannel = io.flutter.plugin.common.EventChannel(
            flutterPluginBinding.binaryMessenger,
            "kuron_native/video_progress",
        )
        videoProgressEventChannel.setStreamHandler(
            object : io.flutter.plugin.common.EventChannel.StreamHandler {
                override fun onListen(
                    arguments: Any?,
                    events: io.flutter.plugin.common.EventChannel.EventSink?,
                ) {
                    VideoProgressDispatcher.setSink(events)
                }

                override fun onCancel(arguments: Any?) {
                    VideoProgressDispatcher.setSink(null)
                }
            }
        )

        // Item #227 — Web Page diagnostics, same pattern as video_progress.
        videoDiagnosticEventChannel = io.flutter.plugin.common.EventChannel(
            flutterPluginBinding.binaryMessenger,
            "kuron_native/video_diagnostic",
        )
        videoDiagnosticEventChannel.setStreamHandler(
            object : io.flutter.plugin.common.EventChannel.StreamHandler {
                override fun onListen(
                    arguments: Any?,
                    events: io.flutter.plugin.common.EventChannel.EventSink?,
                ) {
                    VideoDiagnosticDispatcher.setSink(diagnosticOwnerId, events)
                }

                override fun onCancel(arguments: Any?) {
                    VideoDiagnosticDispatcher.setSink(diagnosticOwnerId, null)
                }
            }
        )

        // Initialize DNS resolver
        val prefs = context.getSharedPreferences("kuron_dns", Context.MODE_PRIVATE)
        dnsResolver = id.nhasix.kuron_native.kuron_native.network.DnsResolver(context, prefs)

        // Warm Cloudflare DoH off-thread so the first video open pays no
        // 1.1.1.1 handshake (non-blocking, idempotent).
        id.nhasix.kuron_native.kuron_native.download.VideoHttpClient.warmUpAsync()

        // Register native animated-WebP PlatformView.
        // AnimatedWebPView guards API level internally:
        //   ≥ API 28 → AnimatedImageDrawable (full animation, RenderThread)
        //   < API 28 → BitmapFactory first-frame fallback
        flutterPluginBinding.platformViewRegistry.registerViewFactory(
            "kuron_animated_webp_view",
            AnimatedWebPViewFactory(),
        )

        AnimatedWebPView.httpClient = OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(90, TimeUnit.SECONDS)
            .connectionPool(ConnectionPool(5, 5, TimeUnit.MINUTES))
            .build()
    }

    override fun onMethodCall(
        call: MethodCall,
        result: Result
    ) {
        when (call.method) {
            "getPlatformVersion" -> {
                result.success("Android ${android.os.Build.VERSION.RELEASE}")
            }
            "setVideoDiagnosticsEnabled" -> {
                // Item #227 — opt-in gate, default OFF in Kotlin.
                val enabled = call.argument<Boolean>("enabled") ?: false
                VideoDiagnosticDispatcher.setCollectionEnabled(diagnosticOwnerId, enabled)
                result.success(null)
            }
            "startDownload" -> {
                handleStartDownload(call, result)
            }
            "deleteContentUri" -> {
                handleDeleteContentUri(call, result)
            }
            "startHlsDownload" -> hlsDownloads.start(call, result)
            "cancelHlsDownload" -> hlsDownloads.cancel(call, result)
            "getHlsDownloadEnvironment" -> hlsDownloads.environment(call, result)
            "fetchHlsPlaylist" -> hlsDownloads.fetchPlaylist(call, result)
            "getDownloadStatus" -> {
                handleGetDownloadStatus(call, result)
            }
            "convertImagesToPdf" -> {
                handleConvertToPdf(call, result)
            }
            "openWebView" -> {
                handleOpenWebView(call, result)
            }
            "openInteractiveWebView" -> {
                handleOpenInteractiveWebView(call, result)
            }
            "openVideoPlayer" -> {
                handleOpenVideoPlayer(call, result)
            }
            "openVideoPlaylist" -> {
                handleOpenVideoPlaylist(call, result)
            }
            "openTrackedVideoPlaylist" -> {
                handleOpenTrackedVideoPlaylist(call, result)
            }
            "openPdf" -> {
                handleOpenPdf(call, result)
            }
            "openAvif" -> {
                handleOpenAvif(call, result)
            }
            "convertAvifToWebP" -> {
                handleConvertAvifToWebP(call, result)
            }
            "cancelAvifConvert" -> {
                // Direct call on the handler thread: conversionExecutor is
                // single-threaded and may be blocked in latch.await for
                // minutes, so routing cancel through it would never run.
                avifConverter.cancelConvert(
                    call.argument<String>("outputPath").orEmpty(),
                )
                result.success(null)
            }
            "cancelAllAvifConverts" -> {
                avifConverter.cancelAllConverts()
                result.success(null)
            }
            "cancelConvertPdf" -> {
                // Direct call on the handler thread: pdfExecutor may be blocked
                // rendering pages, so routing cancel through it would never run
                // (same reason as cancelAvifConvert above).
                cancelPdfConvert(call.argument<String>("outputPath"))
                result.success(null)
            }
            "showLoginWebView" -> {
                handleShowLoginWebView(call, result)
            }
            "getHeadlessClearance" -> {
                val url = call.argument<String>("url") ?: "https://niyaniya.moe/"
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    try {
                        val webview = android.webkit.WebView(context)
                        webview.settings.apply {
                            javaScriptEnabled = true
                            domStorageEnabled = true
                            databaseEnabled = true
                            blockNetworkImage = true
                        }
                        
                        var tokenFound = false
                        
                        webview.webViewClient = object : android.webkit.WebViewClient() {
                            override fun onPageFinished(view: android.webkit.WebView?, pageUrl: String?) {
                                if (tokenFound) return

                                val checkRunnable = object : Runnable {
                                    var attempts = 0
                                    override fun run() {
                                        if (tokenFound) return
                                        
                                        view?.evaluateJavascript("window.localStorage.getItem('clearance')") { res ->
                                            if (tokenFound) return@evaluateJavascript
                                            
                                            val token = res?.replace("\"", "")
                                            if (!token.isNullOrEmpty() && token != "null") {
                                                tokenFound = true
                                                webview.stopLoading()
                                                webview.destroy()
                                                
                                                val cookieManager = android.webkit.CookieManager.getInstance()
                                                val raw = cookieManager.getCookie(url) ?: ""
                                                val cookies = raw.split("; ").filter { it.isNotBlank() }.distinct().joinToString("; ")
                                                
                                                val resultMap = mapOf(
                                                    "token" to token,
                                                    "userAgent" to webview.settings.userAgentString,
                                                    "cookies" to cookies
                                                )
                                                result.success(resultMap)
                                            } else if (attempts < 30) { // 15 seconds
                                                attempts++
                                                android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(this, 500)
                                            } else {
                                                webview.stopLoading()
                                                webview.destroy()
                                                result.success(null)
                                            }
                                        }
                                    }
                                }
                                android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(checkRunnable, 1000)
                            }
                        }
                        
                        webview.loadUrl(url)
                    } catch (e: Exception) {
                        result.error("HEADLESS_WEBVIEW_ERROR", e.message, null)
                    }
                }
            }
            "showCaptchaWebView" -> {
                handleShowCaptchaWebView(call, result)
            }
            "headlessGetClearance" -> {
                handleHeadlessGetClearance(call, result)
            }
            "runProxyWebView" -> {
                val handler = proxyWebViewHandler
                    ?: ProxyWebViewHandler(context, activityBinding?.activity)
                        .also { proxyWebViewHandler = it }
                handler.handle(call, result)
            }
            "cancelProxyWebView" -> {
                val bridgeName = call.argument<String>("bridgeName")
                if (bridgeName.isNullOrEmpty()) {
                    result.error("INVALID_ARGS", "bridgeName is required", null)
                } else {
                    val cancelled =
                        proxyWebViewHandler?.cancel(bridgeName) ?: false
                    result.success(cancelled)
                }
            }
            "sniffVideoStreams" -> {
                val url = call.argument<String>("url")
                if (url.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "url is required", null)
                } else {
                    val headers = safeStringMapArg(call, "headers")
                    val timeoutMs = call.argument<Number>("timeoutMs")?.toLong() ?: 15000L
                    val allowedHosts = safeStringListArg(call, "allowedHosts")
                    val extraAdHosts = safeStringListArg(call, "extraAdHosts")
                    val enforceAllowedHosts = safeStringListArg(call, "enforceAllowedHosts")
                    val sniffQueryStrip = safeSniffQueryStripArg(call, "sniffQueryStrip")
                    val sniffTriggerSelectors =
                        safeStringListArg(call, "sniffTriggerSelectors")
                    val profile = call.argument<String>("profile")
                    val requestId = call.argument<String>("requestId")
                    val handler = proxyWebViewHandler
                        ?: ProxyWebViewHandler(context, activityBinding?.activity)
                            .also { proxyWebViewHandler = it }
                    val gen = attachGeneration.get()
                    handler.sniffVideoStreams(
                        url = url,
                        headers = headers,
                        timeoutMs = timeoutMs,
                        allowedHosts = allowedHosts,
                        extraAdHosts = extraAdHosts,
                        enforceAllowedHosts = enforceAllowedHosts,
                        sniffQueryStrip = sniffQueryStrip,
                        sniffTriggerSelectors = sniffTriggerSelectors,
                        profile = profile,
                        requestId = requestId,
                    ) { streams ->
                        // Sniff settles async: reply only while still on
                        // the same attach generation that submitted it.
                        if (attachGeneration.get() == gen) {
                            runCatching { result.success(streams) }
                        }
                    }
                }
            }
            "cancelSniffVideoStreams" -> {
                val requestId = call.argument<String>("requestId")
                if (requestId.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "requestId is required", null)
                } else {
                    val cancelled = proxyWebViewHandler?.cancelSniff(requestId) ?: false
                    result.success(cancelled)
                }
            }
            "setCookies" -> {
                handleSetCookies(call, result)
            }
            "getCookies" -> {
                handleGetCookies(call, result)
            }
            "clearCookies" -> {
                handleClearCookies(result)
            }
            "clearAnimatedWebPCache" -> {
                AnimatedWebPView.clearCaches()
                result.success(true)
            }
            "getSystemInfo" -> {
                handleGetSystemInfo(call, result)
            }
            "pickDirectory" -> {
                handlePickDirectory(result)
            }
            "pickTextFile" -> {
                handlePickTextFile(call, result)
            }
            "pickBinaryFile" -> {
                handlePickBinaryFile(call, result)
            }
            "pickZipFile" -> {
                handlePickZipFile(result)
            }
            "pickZipFiles" -> {
                handlePickZipFiles(result)
            }
            "readZipBytes" -> {
                handleReadZipBytes(call, result)
            }
            "getZipDisplayName" -> {
                handleGetZipDisplayName(call, result)
            }
            "extractZipFile" -> {
                handleExtractZipFile(call, result)
            }
            // Delegate native download methods to handler
            "kuronNativeStartDownload", 
            "kuronNativeCancelDownload",
            "kuronNativePauseDownload", 
            "kuronNativeGetDownloadStatus",
            "kuronNativeGetDownloadedFiles",
            "kuronNativeGetDownloadPath",
            "kuronNativeDeleteDownloadedContent",
            "kuronNativeCountDownloadedFiles" -> {
                downloadHandler.handleMethodCall(call, result)
            }
            "getThumbnailForWebP" -> {
                handleGetWebPThumbnail(call, result)
            }
            "cancelWebPThumbnail" -> {
                val requestId = call.argument<String>("requestId")
                if (requestId != null) {
                    markThumbnailCancelled(requestId)
                    // Best-effort: drop this request's staged tmp so no
                    // partial file lingers for a later run to reuse.
                    runCatching {
                        val webpDir = File(context.cacheDir, "webp_cache")
                        val suffix = ".${sanitizeRequestId(requestId)}.tmp"
                        webpDir.listFiles { f -> f.name.endsWith(suffix) }
                            ?.forEach { it.delete() }
                    }
                    result.success(null)
                } else {
                    result.error("INVALID_ARGS", "requestId required", null)
                }
            }
            "setDohProvider" -> {
                handleSetDohProvider(call, result)
            }
            "getDohProvider" -> {
                handleGetDohProvider(result)
            }
            "makeHttpRequest" -> {
                handleMakeHttpRequest(call, result)
            }
            "downloadBinary" -> {
                handleDownloadBinary(call, result)
            }
            "getDnsProviderState" -> {
                handleGetDnsProviderState(result)
            }
            "getPrivateDnsDiagnostics" -> {
                handleGetPrivateDnsDiagnostics(result)
            }
            "openDnsSettings" -> {
                handleOpenDnsSettings(result)
            }
            "detectBubbles" -> {
                handleDetectBubbles(call, result)
            }
            "getModelStatus" -> {
                val version = call.argument<String>("version")
                result.success(modelManager().status(version))
            }
            "startModelDownload" -> {
                val url = call.argument<String>("url")
                val sha256 = call.argument<String>("sha256")
                if (url == null || sha256 == null) {
                    result.error("INVALID_ARGS", "url and sha256 required", null)
                } else {
                    // Ack immediately; the transfer runs on networkExecutor and
                    // Dart polls getModelStatus for progress.
                    networkExecutor.execute { modelManager().startDownload(url, sha256) }
                    result.success(true)
                }
            }
            "cancelModelDownload" -> {
                modelManager().cancel()
                result.success(true)
            }
            "deleteModel" -> {
                // Fase 2.1: deletion + invalidation share the manager lock;
                // blocking file I/O stays off the Main Thread.
                conversionExecutor.execute {
                    val removed = bubbleManager().deleteModel(modelManager())
                    mainThread { result.success(removed) }
                }
            }
            "compressImageFile" -> {
                imageOpsHandler.handleCompressImageFile(call, result)
            }
            "buildBubbleMosaicFile" -> {
                imageOpsHandler.handleBuildBubbleMosaicFile(call, result)
            }
            "decodeStaticPreviewFile" -> {
                imageOpsHandler.handleDecodeStaticPreviewFile(call, result)
            }
            else -> {
                result.notImplemented()
            }
        }
    }

    // ──────────────────────────────────────────────────
    // WebP Thumbnail
    // ──────────────────────────────────────────────────

    /**
     * Extracts the first frame of an animated WebP as a compressed JPEG and
     * caches it in [context.cacheDir]/webp_thumbnails/.
     *
     * Params (from MethodCall):
     *   filePath – absolute path to an already-cached WebP file (preferred).
     *   url      – fallback HTTP URL to download if filePath is absent.
     *
     * Returns a map: {"thumbnailPath": <JPEG path>, "webpPath": <raw WebP disk cache path>}
     * Both values are non-null on success; result.success(null) on failure.
     *
     * The raw WebP is cached so [AnimatedWebPView] can load from disk immediately on
     * first play — no second network download required.
     */
    private fun handleGetWebPThumbnail(call: MethodCall, result: Result) {
        val filePath = call.argument<String>("filePath")
        val url = call.argument<String>("url")
        val requestId = call.argument<String>("requestId")

        @Suppress("UNCHECKED_CAST")
        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
        val targetWidthPx = (call.argument<Number>("targetWidth"))?.toInt()?.takeIf { it > 0 }

        val cacheKey = filePath ?: url ?: run {
            result.success(null)
            return
        }

        val thumbDir = File(context.cacheDir, "webp_thumbnails").also { it.mkdirs() }
        val thumbFile = File(thumbDir, "${Math.abs(cacheKey.hashCode())}.jpg")

        val webpDir = File(context.cacheDir, "webp_cache").also { it.mkdirs() }
        val webpFile = File(webpDir, "${Math.abs(cacheKey.hashCode())}.webp")

        val localSourceFile = filePath
            ?.takeIf { it.isNotEmpty() }
            ?.let(::File)
            ?.takeIf { it.exists() && it.length() > 0L }
        val cachedSourceFile = webpFile.takeIf { it.exists() && it.length() > 0L }
        val preferredSourceFile = localSourceFile ?: cachedSourceFile

        // Fast-path: thumbnail already exists and we have a usable source file.
        // Nothing in flight, so this is a pure no-op — deliberately no
        // takeThumbnailCancelled here, which could steal an unrelated active
        // job's flag if the ID was ever reused.
        if (thumbFile.exists() && thumbFile.length() > 0 && preferredSourceFile != null) {
            result.success(
                mapOf(
                    "thumbnailPath" to thumbFile.absolutePath,
                    "webpPath" to preferredSourceFile.absolutePath,
                ),
            )
            return
        }

        // Register BEFORE submitting: a cancel arriving while the job is
        // still queued behind other executor work must already find the ID
        // active, otherwise the queued job would miss it and run anyway.
        registerThumbnailRequest(requestId)
        if (requestId != null) ownedThumbnailRequests.add(requestId)
        try {
            conversionExecutor.execute {
            try {
                // Early exit if cancelled before download starts.
                if (takeThumbnailCancelled(requestId)) {
                    mainThread { result.success(null) }
                    return@execute
                }

                val sourceFile: File = when {
                    localSourceFile != null -> localSourceFile
                    cachedSourceFile != null -> cachedSourceFile
                    url != null -> {
                        // Stage to a per-request `.tmp` and atomically publish
                        // only on success — a killed process can never leave a
                        // nonzero partial `.webp` that gets reused forever.
                        val tmpFile = File(
                            webpDir,
                            "${Math.abs(cacheKey.hashCode())}.${sanitizeRequestId(requestId)}.tmp",
                        )
                        try {
                            downloadThumbnailToFile(
                                url, headers, requestId, tmpFile, MAX_WEBP_PREVIEW_BYTES,
                            )
                        } catch (e: java.util.concurrent.CancellationException) {
                            // Cancelled mid-download — drop the partial tmp.
                            tmpFile.delete()
                            mainThread { result.success(null) }
                            return@execute
                        } catch (e: WebPPreviewIO.CapExceededException) {
                            tmpFile.delete()
                            android.util.Log.w(TAG, "WebP preview over byte cap, aborted: $url")
                            // Explicit error rather than success(null): null is the
                            // "no thumbnail" signal that makes Dart fall through to
                            // native playback, which re-downloads the unbounded body.
                            mainThread {
                                result.error(
                                    WEBP_PREVIEW_LIMIT_ERROR_CODE,
                                    "WebP preview exceeds $MAX_WEBP_PREVIEW_BYTES byte cap",
                                    null,
                                )
                            }
                            return@execute
                        } catch (e: Exception) {
                            tmpFile.delete()
                            throw e
                        }
                        if (!WebPPreviewIO.atomicPublish(tmpFile, webpFile)) {
                            tmpFile.delete()
                            mainThread { result.success(null) }
                            return@execute
                        }
                        webpFile
                    }
                    else -> {
                        mainThread { result.success(null) }
                        return@execute
                    }
                }

                if (takeThumbnailCancelled(requestId)) {
                    mainThread { result.success(null) }
                    return@execute
                }

                // Decode first frame directly from file so large offline WebP files
                // do not need to be copied into a giant ByteArray just to build the preview.
                val bitmap = decodeWebPPreviewBitmap(sourceFile, targetWidthPx)
                if (bitmap == null) { mainThread { result.success(null) }; return@execute }

                FileOutputStream(thumbFile).use { fos ->
                    bitmap.compress(Bitmap.CompressFormat.JPEG, 75, fos)
                }
                bitmap.recycle()

                mainThread {
                    result.success(
                        mapOf(
                            "thumbnailPath" to thumbFile.absolutePath,
                            "webpPath" to sourceFile.absolutePath,
                        ),
                    )
                }
            } catch (e: Exception) {
                android.util.Log.e(TAG, "getThumbnailForWebP failed: ${e.message}")
                mainThread { result.success(null) }
            } finally {
                // Job settled: unregister so late cancels are ignored and both
                // registries return to empty (no leak across create/dispose cycles).
                unregisterThumbnailRequest(requestId)
                if (requestId != null) ownedThumbnailRequests.remove(requestId)
            }
            } // conversionExecutor.execute
        } catch (t: Throwable) {
            // Submit itself threw (e.g. RejectedExecutionException after a
            // racing detach shut the executor down): the job will never run,
            // so unregister here — otherwise the ID would stay active forever
            // with no job to settle it.
            unregisterThumbnailRequest(requestId)
            if (requestId != null) ownedThumbnailRequests.remove(requestId)
            android.util.Log.w(TAG, "getThumbnailForWebP submit failed: ${t.message}")
            mainThread { result.success(null) }
        }
    }

    private fun decodeWebPPreviewBitmap(file: File, targetWidth: Int? = null): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                val source = ImageDecoder.createSource(file)
                return ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                    val tw = targetWidth?.takeIf { it > 0 && it < info.size.width }
                    if (tw != null) {
                        val scale = tw.toDouble() / info.size.width
                        val th = (info.size.height * scale).toInt().coerceAtLeast(1)
                        // Extreme-aspect guard: never decode past the preview pixel cap.
                        val cappedH = if (tw.toLong() * th > MAX_WEBP_PREVIEW_PIXELS) {
                            (MAX_WEBP_PREVIEW_PIXELS / tw).toInt().coerceAtLeast(1)
                        } else {
                            th
                        }
                        decoder.setTargetSize(tw, cappedH)
                    }
                }
            } catch (_: Exception) {
                // Fall through to the sampled BitmapFactory path below.
            }
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        val sample = if (targetWidth != null && targetWidth > 0 && bounds.outWidth > 0) {
            WebPPreviewIO.computePreviewSampleSize(
                bounds.outWidth, bounds.outHeight, targetWidth, MAX_WEBP_PREVIEW_PIXELS,
            )
        } else {
            1
        }
        return try {
            BitmapFactory.decodeFile(
                file.absolutePath,
                BitmapFactory.Options().apply { inSampleSize = sample },
            )
        } catch (_: Exception) {
            null
        }
    }

    /** Runs [block] on the Android main thread (required by Flutter Result callbacks). */
    private fun mainThread(block: () -> Unit) =
        Handler(Looper.getMainLooper()).post(block)

    private fun emitWebPThumbnailProgress(
        requestId: String,
        receivedBytes: Long,
        totalBytes: Long?,
    ) {
        mainThread {
            channel.invokeMethod(
                "onWebPThumbnailProgress",
                mapOf(
                    "requestId" to requestId,
                    "receivedBytes" to receivedBytes,
                    "totalBytes" to totalBytes,
                ),
            )
        }
    }

    /**
     * Streams a WebP preview to [tmpFile] with a hard [maxBytes] cap,
     * cancelling via [requestId] and emitting progress every 128 KiB.
     * Returns bytes written; throws `CancellationException` on cancel and
     * [WebPPreviewIO.CapExceededException] when the cap is exceeded — both
     * leave a partial tmp the caller must delete (never published).
     */
    private fun downloadThumbnailToFile(
        url: String,
        headers: Map<String, String>,
        requestId: String?,
        tmpFile: File,
        maxBytes: Long,
    ): Long {
        val conn = java.net.URL(url).openConnection() as java.net.HttpURLConnection
        try {
            conn.connectTimeout = 15_000
            conn.readTimeout = 90_000
            conn.requestMethod = "GET"
            headers.forEach { (key, value) ->
                conn.setRequestProperty(key, value)
            }
            conn.connect()

            val totalBytes = conn.contentLengthLong.takeIf { it > 0L }

            FileOutputStream(tmpFile).use { out ->
                conn.inputStream.use { input ->
                    return WebPPreviewIO.copyBounded(
                        input,
                        out,
                        maxBytes,
                        onProgress = { received ->
                            if (requestId != null) {
                                emitWebPThumbnailProgress(requestId, received, totalBytes)
                            }
                        },
                        isCancelled = { takeThumbnailCancelled(requestId) },
                    )
                }
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun handleStartDownload(call: MethodCall, result: Result) {
        try {
            val url = call.argument<String>("url")
            val fileName = call.argument<String>("fileName")
            val destinationDir = call.argument<String>("destinationDir")
            val outputDirPath = call.argument<String>("outputDir")?.trim()?.takeIf { it.isNotEmpty() }
            val mimeType = call.argument<String>("mimeType")
            val cookie = call.argument<String>("cookie")
            val userAgent = call.argument<String>("userAgent")
            val referer = call.argument<String>("referer")

            if (url.isNullOrBlank() || fileName.isNullOrBlank()) {
                result.error("INVALID_ARGS", "Url and fileName are required", null)
                return
            }
            val outputDir = outputDirPath?.let { path ->
                java.io.File(path).takeIf { it.isAbsolute && it.isDirectory }
            }
            val sourceId = call.argument<String>("sourceId")?.trim()?.takeIf { it.isNotEmpty() }
            val contentId = call.argument<String>("contentId")?.trim()?.takeIf { it.isNotEmpty() }

            val downloadId = "vid_${videoDownloadCounter.getAndIncrement()}"
            videoDownloadStates[downloadId] = mapOf(
                "status" to "pending",
                "bytesDownloaded" to 0L,
                "totalBytes" to -1L,
                "reason" to 0,
                "localUri" to null,
            )
            // A restarted download must not inherit the previous terminal entry.
            videoDownloadTerminalAt.remove(downloadId)
            result.success(downloadId)

            val effectiveCookie = if (!cookie.isNullOrBlank()) {
                cookie
            } else {
                try {
                    CookieManager.getInstance().getCookie(url)
                } catch (_: Exception) {
                    null
                }
            }

            networkExecutor.execute {
                downloadVideoWithOkHttp(
                    downloadId = downloadId,
                    url = url,
                    fileName = fileName,
                    destinationDir = destinationDir,
                    outputDir = outputDir,
                    mimeType = mimeType ?: "video/mp4",
                    cookie = effectiveCookie,
                    userAgent = userAgent,
                    referer = referer,
                    sourceId = sourceId,
                    contentId = contentId,
                )
            }
        } catch (e: Exception) {
            result.error("DOWNLOAD_FAILED", e.message, null)
        }
    }

    private fun downloadVideoWithOkHttp(
        downloadId: String,
        url: String,
        fileName: String,
        destinationDir: String?,
        outputDir: java.io.File?,
        mimeType: String,
        cookie: String?,
        userAgent: String?,
        referer: String?,
        sourceId: String? = null,
        contentId: String? = null,
    ) {
        // Held for the whole transfer so MIUI/Android doze cannot kill the
        // socket mid-stream (ECONNABORTED). Both locks always release in
        // `finally`, even on error or cancel — a null lock (service lookup
        // failed) simply skips acquisition, never the download.
        val wakeLock = runCatching {
            val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
            power.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "KuronNative:VideoDownload:$downloadId",
            ).apply {
                setReferenceCounted(false)
                acquire(15 * 60 * 1000L)
            }
        }.getOrNull()
        val wifiLock = runCatching {
            val wifi = context.getSystemService(Context.WIFI_SERVICE) as WifiManager
            wifi.createWifiLock(
                WifiManager.WIFI_MODE_FULL_HIGH_PERF,
                "KuronNative:VideoDownload:$downloadId",
            ).apply {
                setReferenceCounted(false)
                acquire()
            }
        }.getOrNull()
        try {
            downloadVideoResumable(
                downloadId = downloadId,
                url = url,
                fileName = fileName,
                destinationDir = destinationDir,
                outputDir = outputDir,
                mimeType = mimeType,
                cookie = cookie,
                userAgent = userAgent,
                referer = referer,
                sourceId = sourceId,
                contentId = contentId,
            )
        } finally {
            runCatching { if (wakeLock?.isHeld == true) wakeLock.release() }
            runCatching { if (wifiLock?.isHeld == true) wifiLock.release() }
        }
    }

    /**
     * Progressive download with mid-stream resume. The `.part` staging file
     * survives retries: a `SocketException`/`EOFException` mid-body resumes
     * from `bytesWritten` with `Range` (strict `Content-Range` validation,
     * append on `206`, truncate on `200`), and only terminal failure or user
     * cancellation discards it. Routes are bounded (relay x3 -> direct ->
     * Iwara CDNs, 6 attempts max); `VideoDownloadPublisher` commits the file
     * only after the final byte lands cleanly.
     */
    private fun downloadVideoResumable(
        downloadId: String,
        url: String,
        fileName: String,
        destinationDir: String?,
        outputDir: java.io.File?,
        mimeType: String,
        cookie: String?,
        userAgent: String?,
        referer: String?,
        sourceId: String? = null,
        contentId: String? = null,
    ) {
        if (!videoDownloadStates.containsKey(downloadId)) return
        // Per-route client selection (Item 239): HTTP/2+1.1 generally,
        // HTTP/1.1 pinned only for the ss.ixq.pp.ua relay (its HTTP/2
        // streams reset with INTERNAL_ERROR). Selected per attempt below
        // from routeUrl; the 60s read timeout plus 10m call timeout turn a
        // dead mid-stream socket into a retryable timeout instead of
        // hanging forever.
        val staging = try {
            videoDownloadPublisher.openResumableStage(
                destinationDir, outputDir, downloadId, context.cacheDir,
                sourceId, contentId,
            )
        } catch (e: Exception) {
            failVideoDownload(downloadId, e)
            return
        }
        var bytesWritten = if (staging.exists()) staging.length() else 0L
        var totalBytes: Long? = null
        var restartedOnce = false
        var attempts = 0
        var canceled = false
        var reason = 1
        var terminalError: String? = null
        val routes = buildVideoDownloadRoutes(url)
        val buffer = ByteArray(64 * 1024)
        // Coalesced running emits: headers publish the total immediately,
        // body bytes publish at most every 500ms / 256 KiB instead of every
        // 64 KiB chunk — readers still see atomic immutable snapshots.
        var lastEmitMs = android.os.SystemClock.uptimeMillis()
        var lastEmitBytes = bytesWritten
        fun emitRunning(force: Boolean = false) {
            val now = android.os.SystemClock.uptimeMillis()
            if (!force &&
                now - lastEmitMs < VIDEO_STATUS_EMIT_INTERVAL_MS &&
                bytesWritten - lastEmitBytes < VIDEO_STATUS_EMIT_MIN_BYTES
            ) {
                return
            }
            updateVideoState(downloadId) {
                it["status"] = "running"
                it["bytesDownloaded"] = bytesWritten
                it["totalBytes"] = totalBytes ?: -1L
            }
            lastEmitMs = now
            lastEmitBytes = bytesWritten
        }
        emitRunning(force = true)

        outer@ for ((routeIndex, routeUrl) in routes.withIndex()) {
            val maxAttempts = if (routeIndex == 0) 3 else 1
            for (attemptInRoute in 1..maxAttempts) {
                if (attempts >= MAX_VIDEO_DOWNLOAD_ATTEMPTS) break@outer
                if (Thread.currentThread().isInterrupted) {
                    canceled = true
                    break@outer
                }
                attempts++
                val routeHost =
                    id.nhasix.kuron_native.kuron_native.download.RangeChunkedDataSource.hostOf(routeUrl)
                        ?: "unparseable-url"
                val client = id.nhasix.kuron_native.kuron_native.download.VideoHttpClient
                    .clientForUrl(
                        routeUrl,
                        connectTimeoutSeconds = 30,
                        readTimeoutSeconds = 60,
                        callTimeoutMinutes = 10,
                    )
                try {
                    val attemptBuilder = okhttp3.Request.Builder()
                        .url(routeUrl)
                        .header(
                            "User-Agent",
                            if (!userAgent.isNullOrBlank()) userAgent
                            else "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Mobile Safari/537.36",
                        )
                    if (!referer.isNullOrBlank()) {
                        attemptBuilder.header("Referer", referer)
                    }
                    // Resume offset. The relay Cookie rides along only on the
                    // same origin (or the same-scheme Iwara CDN family) and
                    // is dropped, never forwarded, on cross-origin fallback.
                    if (bytesWritten > 0) {
                        attemptBuilder.header("Range", "bytes=$bytesWritten-")
                    }
                    if (!cookie.isNullOrBlank()) {
                        if (shouldSendCookieToUrl(routeUrl, url)) {
                            attemptBuilder.header("Cookie", cookie)
                        } else {
                            android.util.Log.d(
                                TAG,
                                "dropping relay-scoped Cookie on cross-origin fallback to $routeHost",
                            )
                        }
                    }
                    client.newCall(attemptBuilder.build()).execute().use { response ->
                        if (bytesWritten > 0 && response.code == 200) {
                            // Server ignored Range: discard the partial prefix
                            // and take the full body from 0. Counts as the one
                            // restart, so a flapping route still terminates.
                        runCatching { FileOutputStream(staging).close() }
                        bytesWritten = 0L
                        totalBytes = null
                        restartedOnce = true
                        emitRunning(force = true)
                        }
                        if (bytesWritten == 0L) {
                            validateFullDownloadResponseCode(response.code, resuming = false)
                        } else {
                            validateFullDownloadResponseCode(
                                response.code,
                                resuming = true,
                                expectedStart = bytesWritten,
                                contentRange = response.header("Content-Range"),
                                expectedTotal = totalBytes,
                            )
                        }
                        if (!response.isSuccessful) {
                            if (response.code == 408 || response.code == 429 || response.code >= 500) {
                                throw java.io.IOException("HttpException: HTTP ${response.code}")
                            }
                            reason = response.code
                            terminalError = "HttpException: HTTP ${response.code}"
                            break@outer
                        }
                        val body = response.body
                            ?: throw java.io.IOException("empty response body")
                        // Publish the total as soon as headers arrive so
                        // Dart polling sees real totalBytes mid-run instead
                        // of -1 (stuck at 0%).
                        totalBytes = resolveVideoTotalBytes(
                            bytesWritten = bytesWritten,
                            contentLength = body.contentLength(),
                            contentRange = response.header("Content-Range"),
                            carriedTotal = totalBytes,
                        )
                        updateVideoState(downloadId) {
                            it["totalBytes"] = totalBytes ?: -1L
                        }
                        FileOutputStream(staging, true).use { out ->
                            body.byteStream().use { input ->
                                while (true) {
                                    if (Thread.currentThread().isInterrupted) {
                                        throw InterruptedIOException("download canceled")
                                    }
                                    val read = input.read(buffer)
                                    if (read == -1) break
                                    out.write(buffer, 0, read)
                                    bytesWritten += read
                                    emitRunning()
                                }
                            }
                        }
                        val total = totalBytes
                        if (total != null && bytesWritten < total) {
                            throw java.io.IOException(
                                "truncated body: $bytesWritten/$total",
                            )
                        }
                        // P0: never commit garbage. When the total is unknown
                        // (no Content-Length/Range), any EOF prefix would
                        // otherwise publish as "successful" — fail those (and
                        // any empty staging) before the file reaches its final
                        // destination. Staging is deleted, nothing published.
                        val stagedSize = staging.length()
                        val rejection =
                            id.nhasix.kuron_native.kuron_native.download.VideoDownloadPublisher
                                .validateStagedVideoSize(stagedSize, total)
                        if (rejection != null) {
                            videoDownloadPublisher.discardResumableStage(staging)
                            publishVideoTerminal(
                                downloadId = downloadId,
                                status = "failed",
                                bytes = stagedSize,
                                total = total ?: -1L,
                                error = "IOException: incomplete_video_download ($rejection)",
                                reason = reason,
                            )
                            return
                        }
                        publishVideoTerminal(
                            downloadId = downloadId,
                            status = "successful",
                            bytes = stagedSize,
                            total = totalBytes ?: stagedSize,
                            localUri = videoDownloadPublisher.commitResumableStage(
                                staging, fileName, mimeType, destinationDir, outputDir,
                                total, sourceId, contentId,
                            ),
                        )
                        return
                    }
                } catch (e: Exception) {
                    if (e is InterruptedException ||
                        (e is InterruptedIOException && e.message == "download canceled") ||
                        Thread.currentThread().isInterrupted
                    ) {
                        canceled = true
                        break@outer
                    }
                    val mismatch = e is java.io.IOException &&
                        (e.message?.startsWith("206 resume Content-Range") == true)
                    if (mismatch && !restartedOnce) {
                        // Route serves different bytes than the staged prefix:
                        // one clean restart from 0, then the budget applies.
                        restartedOnce = true
                        runCatching { FileOutputStream(staging).close() }
                        bytesWritten = 0L
                        totalBytes = null
                        emitRunning(force = true)
                        android.util.Log.w(
                            TAG,
                            "downloadVideo retry ($downloadId): Content-Range mismatch, restarting from 0",
                        )
                        continue
                    }
                    terminalError = "${e::class.java.simpleName}: ${e.message ?: "unknown"}"
                    android.util.Log.w(
                        TAG,
                        "downloadVideo retry ($downloadId): route=$routeHost " +
                            "attempt=$attempts/$MAX_VIDEO_DOWNLOAD_ATTEMPTS " +
                            "bytesWritten=$bytesWritten ${e::class.java.simpleName}: ${e.message}",
                    )
                    if (!isResumableDownloadFailure(e)) break@outer
                    if (attempts < MAX_VIDEO_DOWNLOAD_ATTEMPTS &&
                        (routeIndex < routes.lastIndex || attemptInRoute < maxAttempts)
                    ) {
                        // Short backoff before the next attempt; interrupt-aware.
                        try {
                            Thread.sleep(500)
                        } catch (_: InterruptedException) {
                            Thread.currentThread().interrupt()
                            canceled = true
                            terminalError = null
                            break@outer
                        }
                    }
                }
            }
        }
        if (canceled) {
            videoDownloadPublisher.discardResumableStage(staging)
            publishVideoTerminal(
                downloadId = downloadId,
                status = "failed",
                bytes = bytesWritten,
                total = totalBytes ?: -1L,
                error = "InterruptedException: canceled",
                reason = 1,
            )
            return
        }
        if (terminalError == null) terminalError = "IOException: retry budget exhausted"
        videoDownloadPublisher.discardResumableStage(staging)
        publishVideoTerminal(
            downloadId = downloadId,
            status = "failed",
            bytes = bytesWritten,
            total = totalBytes ?: -1L,
            error = terminalError,
            reason = reason,
        )
    }

    private fun failVideoDownload(downloadId: String, e: Exception) {
        android.util.Log.w(
            TAG,
            "downloadVideoWithOkHttp failed ($downloadId): ${e::class.java.simpleName}: ${e.message}",
            e,
        )
        publishVideoTerminal(
            downloadId = downloadId,
            status = "failed",
            bytes = (videoDownloadStates[downloadId]?.get("bytesDownloaded") as? Long) ?: 0L,
            total = -1L,
            error = "${e::class.java.simpleName}: ${e.message ?: "unknown"}",
            reason = 1,
        )
    }

    /**
     * Atomically replaces the status snapshot for [downloadId] (immutable
     * `mapOf` copy, never in-place mutation) so platform-thread readers in
     * `handleGetDownloadStatus` never observe a torn running update.
     * Terminal statuses stamp [videoDownloadTerminalAt] and prune.
     */
    private fun updateVideoState(downloadId: String, mutate: (MutableMap<String, Any?>) -> Unit) {
        videoDownloadStates.compute(downloadId) { _, cur ->
            val next = cur?.toMutableMap() ?: mutableMapOf()
            mutate(next)
            next.toMap()
        }
        val status = videoDownloadStates[downloadId]?.get("status")
        if (status == "successful" || status == "failed" || status == "cancelled") {
            videoDownloadTerminalAt[downloadId] = System.currentTimeMillis()
            pruneVideoTerminalStates()
        }
    }

    private fun publishVideoTerminal(
        downloadId: String,
        status: String,
        bytes: Long,
        total: Long,
        localUri: String? = null,
        error: String? = null,
        reason: Int = 0,
    ) {
        updateVideoState(downloadId) {
            it["status"] = status
            it["bytesDownloaded"] = bytes
            it["totalBytes"] = total
            it["reason"] = reason
            it["localUri"] = localUri
            if (error != null) it["error"] = error
        }
    }

    private fun pruneVideoTerminalStates(nowMs: Long = System.currentTimeMillis()) {
        val active = videoDownloadStates.entries.mapNotNullTo(mutableSetOf()) { (id, state) ->
            val s = state["status"]
            if (s == "running" || s == "pending" || s == "paused") id else null
        }
        selectTerminalEvictions(videoDownloadTerminalAt, active, nowMs).forEach { id ->
            videoDownloadTerminalAt.remove(id)
            videoDownloadStates.remove(id)
        }
    }

    /**
     * Terminal-TTL gate for status lookups (P2 #15): a terminal older than
     * [VIDEO_TERMINAL_TTL_MS] that no later publish has pruned is dropped
     * here instead of being served stale forever. Returns true when dropped.
     */
    private fun isVideoTerminalExpired(downloadId: String, state: Map<String, Any?>): Boolean {
        val s = state["status"]
        if (s != "successful" && s != "failed" && s != "cancelled") return false
        val at = videoDownloadTerminalAt[downloadId] ?: return false
        if (System.currentTimeMillis() - at < VIDEO_TERMINAL_TTL_MS) return false
        videoDownloadTerminalAt.remove(downloadId)
        videoDownloadStates.remove(downloadId)
        return true
    }

    private fun handleDeleteContentUri(call: MethodCall, result: Result) {
        val rawUri = call.argument<String>("uri")?.trim()
        if (rawUri.isNullOrEmpty()) {
            result.success(false)
            return
        }
        networkExecutor.execute {
            val deleted = runCatching {
                val uri = android.net.Uri.parse(rawUri)
                when (uri.scheme?.lowercase()) {
                    "content" -> context.contentResolver.delete(uri, null, null) > 0
                    "file" -> uri.path?.let { path -> java.io.File(path).delete() } ?: false
                    else -> false
                }
            }.getOrDefault(false)
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                result.success(deleted)
            }
        }
    }

    private fun handleGetDownloadStatus(call: MethodCall, result: Result) {
        val rawId = call.argument<String>("downloadId")
        if (rawId.isNullOrBlank()) {
            result.error("INVALID_ARGS", "downloadId is required", null)
            return
        }
        val hlsState = hlsDownloads.status(rawId)
        val videoState = videoDownloadStates[rawId]?.takeUnless { state ->
            isVideoTerminalExpired(rawId, state)
        }
        val activeState = hlsState ?: videoState
        if (activeState != null) {
            result.success(HashMap(activeState))
            return
        }
        val downloadId = rawId.toLongOrNull()
        if (downloadId == null) {
            result.success(null)
            return
        }
        // DownloadManager.query is a synchronous Binder/ContentProvider call:
        // keep it off the platform-channel (main) thread on networkExecutor
        // and post the reply back. The polled Dart side runs this at a steady
        // cadence, so a slow provider must never stall the UI thread.
        val gen = attachGeneration.get()
        try {
            networkExecutor.execute {
                if (attachGeneration.get() != gen) return@execute
                val outcome = runCatching { queryDownloadManagerStatus(downloadId) }
                Handler(Looper.getMainLooper()).post {
                    // Detach/reattach may have landed while queued: drop
                    // the reply instead of throwing on a dead Result.
                    if (attachGeneration.get() != gen) return@post
                    runCatching {
                        outcome.fold(
                            onSuccess = { payload -> result.success(payload) },
                            onFailure = { e ->
                                result.error("DOWNLOAD_STATUS_FAILED", e.message, null)
                            },
                        )
                    }
                }
            }
        } catch (e: Exception) {
            if (attachGeneration.get() == gen) {
                runCatching { result.error("DOWNLOAD_STATUS_FAILED", e.message, null) }
            }
        }
    }

    /**
     * Synchronous DownloadManager status lookup — call from a background
     * thread only (see [handleGetDownloadStatus]). Returns null when the
     * provider has no row for [downloadId]. The cursor is consumed via
     * `use {}` and fully materialized into a plain map before returning,
     * so no cursor-backed laziness escapes the block.
     */
    private fun queryDownloadManagerStatus(
        downloadId: Long,
    ): Map<String, Any?>? {
        val manager = context.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
        val query = DownloadManager.Query().setFilterById(downloadId)
        return manager.query(query)?.use { cursor ->
            if (!cursor.moveToFirst()) {
                null
            } else {
                val statusCol = cursor.getColumnIndex(DownloadManager.COLUMN_STATUS)
                val downloadedCol = cursor.getColumnIndex(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR)
                val totalCol = cursor.getColumnIndex(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)
                val reasonCol = cursor.getColumnIndex(DownloadManager.COLUMN_REASON)
                val localUriCol = cursor.getColumnIndex(DownloadManager.COLUMN_LOCAL_URI)

                val rawStatus = if (statusCol >= 0) cursor.getInt(statusCol) else -1
                val statusName = when (rawStatus) {
                    DownloadManager.STATUS_PENDING -> "pending"
                    DownloadManager.STATUS_RUNNING -> "running"
                    DownloadManager.STATUS_PAUSED -> "paused"
                    DownloadManager.STATUS_SUCCESSFUL -> "successful"
                    DownloadManager.STATUS_FAILED -> "failed"
                    else -> "unknown"
                }
                val bytesDownloaded = if (downloadedCol >= 0) cursor.getLong(downloadedCol) else 0L
                val totalBytes = if (totalCol >= 0) cursor.getLong(totalCol) else -1L
                val reason = if (reasonCol >= 0) cursor.getInt(reasonCol) else 0
                val localUri = if (localUriCol >= 0) cursor.getString(localUriCol) else null

                mapOf(
                    "status" to statusName,
                    "bytesDownloaded" to bytesDownloaded,
                    "totalBytes" to totalBytes,
                    "reason" to reason,
                    "localUri" to localUri,
                )
            }
        }
    }
    
    // Helper for older Android versions or robust path handling
    private fun DownloadManager.Request.setDestinationInExternalProhibitedDir(context: Context, dirType: String, subPath: String) {
        // Simple wrapper to use setDestinationInExternalFilesDir which is generally safe/scoped
        // Or setDestinationInExternalPublicDir if we want it visible to other apps
        // For 'Downloads', public is usually better for user visibility.
        this.setDestinationInExternalPublicDir(dirType, subPath)
    }

    private fun handleConvertToPdf(call: MethodCall, result: Result) {
        val imagePaths = call.argument<List<String>>("imagePaths")
        val outputPath = call.argument<String>("outputPath")

        if (imagePaths == null || outputPath == null) {
            result.error("INVALID_ARGS", "Image list and output path required", null)
            return
        }

        // Epoch captured at submit: a task still queued when cancel arrived
        // (cancelPdfConvert bumped the epoch) reports cancellation without
        // rendering pages for nobody — mirrors handleConvertAvifToWebP.
        val submitEpoch = pdfConvertEpoch
        activePdfOutputs.add(outputPath)
        // Dedicated PDF executor: long AVIF jobs on conversionExecutor must
        // never starve PDF work (kuron-runtime-concurrency).
        pdfExecutor.execute {
            val partFile = File("$outputPath.part")
            val finalFile = File(outputPath)
            try {
                if (submitEpoch != pdfConvertEpoch || outputPath in pdfCancelRequested) {
                    throw PdfConversionCancelledException()
                }
                // Ensure parent exists
                finalFile.parentFile?.mkdirs()
                // Drop a stale .part left by a killed run before starting.
                if (partFile.exists()) {
                    partFile.delete()
                }

                val document = PdfDocument()
                var totalPages = 0
                try {
                    val total = imagePaths.size
                    for ((index, path) in imagePaths.withIndex()) {
                        // Stop at page boundaries: no new renders after cancel.
                        if (submitEpoch != pdfConvertEpoch || outputPath in pdfCancelRequested) {
                            throw PdfConversionCancelledException()
                        }
                        // Load bitmap with error handling and optimization
                        val bitmap = loadBitmap(path)

                        if (bitmap != null) {
                            // Check if webtoon (extreme aspect ratio)
                            val aspectRatio = bitmap.height.toFloat() / bitmap.width
                            val isWebtoon = aspectRatio > WEBTOON_ASPECT_RATIO_THRESHOLD

                            if (isWebtoon) {
                                // Split webtoon into chunks
                                val chunks = splitBitmap(bitmap, MAX_CHUNK_HEIGHT)

                                chunks.forEach { chunk ->
                                    if (addPageToPdf(document, chunk, totalPages)) {
                                        totalPages++
                                    }
                                    chunk.recycle() // Free memory immediately
                                }
                            } else {
                                 // Normal image, add as single page
                                 if (addPageToPdf(document, bitmap, totalPages)) {
                                     totalPages++
                                 }
                            }

                            bitmap.recycle() // Free memory for original bitmap

                        } else {
                             android.util.Log.w("KuronNative", "Failed to load bitmap: $path");
                        }

                        // Report Progress (Always report, even if failed)
                        val progress = ((index + 1).toFloat() / total * 100).toInt()
                        mainThread {
                            try {
                                channel.invokeMethod("onProgress", mapOf(
                                    "progress" to progress,
                                    "message" to "Processing page $totalPages (Image ${index + 1}/$total)"
                                ))
                            } catch (e: Exception) {
                                // Ignore if channel closed or ui gone
                            }
                        }
                    }

                    // Cancel arriving on the final page lands after the last
                    // in-loop check: re-check before writeTo/renameTo so the
                    // .part is deleted instead of publishing a torn output.
                    if (submitEpoch != pdfConvertEpoch || outputPath in pdfCancelRequested) {
                        throw PdfConversionCancelledException()
                    }

                    // Write to .part first: readers never see a truncated PDF,
                    // and cancel only ever deletes the .part — never a good file.
                    FileOutputStream(partFile).use { outputStream ->
                        document.writeTo(outputStream)
                    }
                    document.close()

                    // Atomic publish.
                    if (!partFile.renameTo(finalFile)) {
                        throw java.io.IOException("Failed to publish ${finalFile.absolutePath}")
                    }

                    // Switch back to main thread for result
                    mainThread {
                        val fileSize = finalFile.length()
                        val resultMap = mapOf(
                            "success" to true,
                            "pdfPath" to outputPath,
                            "pageCount" to totalPages,
                            "fileSize" to fileSize
                        )
                        result.success(resultMap)
                    }
                } catch (cancelled: PdfConversionCancelledException) {
                    try { document.close() } catch (ignored: Throwable) {}
                    throw cancelled
                } catch (t: Throwable) {
                    try { document.close() } catch (ignored: Throwable) {}
                    throw t
                }
            } catch (cancelled: PdfConversionCancelledException) {
                try {
                    if (partFile.exists()) {
                        partFile.delete()
                    }
                } catch (ignored: Throwable) {}
                mainThread {
                    result.error("PDF_CONVERSION_CANCELLED", cancelled.message, null)
                }
            } catch (t: Throwable) {
                try {
                    if (partFile.exists()) {
                        partFile.delete()
                    }
                } catch (ignored: Throwable) {}
                mainThread {
                    result.error("PDF_CONVERSION_FAILED", t.message ?: "Unknown error", null)
                }
            } finally {
                activePdfOutputs.remove(outputPath)
                // Always clear: a cancel landing after the last boundary check
                // must never poison the *next* convert of this path.
                pdfCancelRequested.remove(outputPath)
            }
        }
    }

    // Best-effort cancel of in-flight PDF conversion(s). Runs on the platform
    // thread so it never blocks behind pdfExecutor. A null/blank outputPath
    // cancels everything: the epoch bump makes queued tasks exit before
    // rendering, and every active output is flagged for its next boundary.
    private fun cancelPdfConvert(outputPath: String?) {
        if (outputPath.isNullOrBlank()) {
            pdfConvertEpoch++
            val paths = activePdfOutputs.toList()
            if (paths.isNotEmpty()) {
                android.util.Log.i(TAG, "Cancelling ${paths.size} in-flight PDF conversion(s)")
            }
            pdfCancelRequested.addAll(paths)
        } else if (activePdfOutputs.contains(outputPath)) {
            android.util.Log.i(TAG, "Cancelling in-flight PDF conversion: $outputPath")
            pdfCancelRequested.add(outputPath)
        }
    }

    /**
     * Load bitmap from file with proper error handling and optimization
     */
    private fun loadBitmap(imagePath: String): Bitmap? {
        return try {
            val options = BitmapFactory.Options().apply {
                inJustDecodeBounds = true
            }
            BitmapFactory.decodeFile(imagePath, options)

            // OPTIMIZATION 1: Calculate sample size to downscale huge images
            // Target width ~900px is usually enough for phones/tablets reading
            val targetWidth = 900
            var sampleSize = 1
            if (options.outWidth > targetWidth) {
                sampleSize = Math.round(options.outWidth.toFloat() / targetWidth.toFloat())
            }

            // Perform actual decode with optimizations
            val decodeOptions = BitmapFactory.Options().apply {
                inJustDecodeBounds = false
                inSampleSize = sampleSize
                // OPTIMIZATION 2: Use RGB_565 for 50% memory/size reduction (no alpha needed)
                inPreferredConfig = Bitmap.Config.RGB_565
            }

            var bitmap = BitmapFactory.decodeFile(imagePath, decodeOptions)

            if (bitmap != null) {
                // Ensure width consistency if sampleSize didn't get us exactly to target
                if (bitmap.width > targetWidth + 100) { // Tolerance +100px
                    val scaledHeight = (bitmap.height * targetWidth.toFloat() / bitmap.width).toInt()
                    val scaledBitmap = Bitmap.createScaledBitmap(bitmap, targetWidth, scaledHeight, true)
                    if (scaledBitmap != bitmap) {
                        bitmap.recycle()
                        bitmap = scaledBitmap
                    }
                }
            }
            bitmap
        } catch (e: OutOfMemoryError) {
            System.gc() // Suggest garbage collection
            null
        } catch (e: Exception) {
            null
        }
    }

    /**
     * Split a bitmap into vertical chunks
     */
    private fun splitBitmap(bitmap: Bitmap, maxHeight: Int): List<Bitmap> {
        val chunks = mutableListOf<Bitmap>()
        val width = bitmap.width
        val height = bitmap.height

        var y = 0
        while (y < height) {
            val chunkHeight = Integer.min(maxHeight, height - y)

            try {
                // Create chunk using Bitmap.createBitmap (memory-efficient)
                val chunk = Bitmap.createBitmap(bitmap, 0, y, width, chunkHeight)
                chunks.add(chunk)
            } catch (e: OutOfMemoryError) {
                System.gc()
                break
            }

            y += maxHeight
        }

        return chunks
    }

    /**
     * Add a bitmap as a page to the PDF document
     */
    private fun addPageToPdf(document: PdfDocument, bitmap: Bitmap, pageNumber: Int): Boolean {
        var page: PdfDocument.Page? = null
        return try {
            val pageInfo = PdfDocument.PageInfo.Builder(
                bitmap.width,
                bitmap.height,
                pageNumber
            ).create()

            page = document.startPage(pageInfo)
            val canvas: Canvas = page.canvas

            // Draw bitmap on canvas (no scaling, preserves quality)
            canvas.drawBitmap(bitmap, 0f, 0f, Paint())
            
            true
        } catch (e: Exception) {
            false
        } finally {
            // CRITICAL: Must always finish the page if it was started
            if (page != null) {
                try {
                    document.finishPage(page)
                } catch (e: Exception) {
                }
            }
        }
    }

    private fun handleOpenWebView(call: MethodCall, result: Result) {
        try {
            val url = call.argument<String>("url")
            val enableJs = call.argument<Boolean>("enableJavaScript") ?: true
            
            if (url == null) {
                result.error("INVALID_ARGS", "URL is required", null)
                return
            }

            val builder = CustomTabsIntent.Builder()

            // Item 208 (Option A) — theme the Custom Tab toolbar with the
            // caller-supplied background when provided (already in the
            // project via androidx.browser 1.8.0; no new dependency).
            val backgroundColor = call.argument<String>("backgroundColor")
            val parsedToolbarColor = backgroundColor?.let { raw ->
                runCatching { android.graphics.Color.parseColor(raw) }.getOrNull()
            }
            if (parsedToolbarColor != null) {
                builder.setDefaultColorSchemeParams(
                    CustomTabColorSchemeParams.Builder()
                        .setToolbarColor(parsedToolbarColor)
                        .build(),
                )
            }

            val customTabsIntent = builder.build()
            // Ensure flag is set when launching from non-Activity context
            customTabsIntent.intent.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            customTabsIntent.launchUrl(context, Uri.parse(url))
            
            result.success(null)
        } catch (e: Exception) {
            result.error("WEBVIEW_ERROR", e.message, null)
        }
    }

    /**
     * Interactive challenge/verification WebView in an in-app dialog.
     *
     * Unlike [handleOpenWebView] (a Custom Tab with an isolated cookie jar),
     * this uses `android.webkit.WebView`, which shares `CookieManager` with
     * the headless proxy WebViews — cookies set while solving a WAF
     * challenge are visible to subsequent proxy requests. The dialog shows
     * a title bar with a Done button; `result` resolves ONLY on dismiss so
     * callers can await actual completion before retrying.
     */
    private fun handleOpenInteractiveWebView(call: MethodCall, result: Result) {
        val url = call.argument<String>("url")
        if (url.isNullOrEmpty()) {
            result.error("INVALID_ARGS", "url is required", null)
            return
        }
        val userAgent = call.argument<String>("userAgent")
        val title = call.argument<String>("title") ?: "Security Check"
        val hostActivity = activityBinding?.activity
        if (hostActivity == null ||
            hostActivity.isFinishing ||
            hostActivity.isDestroyed
        ) {
            result.error(
                "NO_ACTIVITY",
                "No foreground activity for interactive WebView",
                null,
            )
            return
        }
        hostActivity.runOnUiThread {
            val settled = AtomicBoolean(false)
            fun settle(value: Boolean) {
                if (settled.compareAndSet(false, true)) {
                    runCatching { result.success(value) }
                }
            }
            var dialogRef: android.app.Dialog? = null
            var rootRef: LinearLayout? = null
            var webViewRef: WebView? = null
            val cleanedUp = AtomicBoolean(false)
            fun cleanup() {
                if (!cleanedUp.compareAndSet(false, true)) return
                runCatching { CookieManager.getInstance().flush() }
                rootRef?.let { r ->
                    runCatching { ViewCompat.setOnApplyWindowInsetsListener(r, null) }
                }
                webViewRef?.let { wv ->
                    runCatching { wv.webChromeClient = null }
                    runCatching { wv.webViewClient = android.webkit.WebViewClient() }
                    runCatching { wv.stopLoading() }
                    runCatching { (wv.parent as? ViewGroup)?.removeView(wv) }
                    runCatching { wv.destroy() }
                }
                dialogRef?.let { d ->
                    runCatching { d.setOnDismissListener(null) }
                }
                webViewRef = null
                rootRef = null
                dialogRef = null
            }
            try {
                // Item 208 (Option A) — optional caller theme colors: pick
                // the light Material dialog theme for a light background
                // instead of always using the dark theme. Absent/invalid
                // colors keep the previous dark-theme behavior.
                fun parseHexColor(raw: String?): Int? = raw?.let {
                    runCatching { android.graphics.Color.parseColor(it) }.getOrNull()
                }
                val bgColor = parseHexColor(call.argument<String>("backgroundColor"))
                val txtColor = parseHexColor(call.argument<String>("textColor"))
                val bgIsLight = bgColor?.let { color ->
                    (0.299 * android.graphics.Color.red(color) +
                        0.587 * android.graphics.Color.green(color) +
                        0.114 * android.graphics.Color.blue(color)) / 255 > 0.5
                } ?: false
                val dialog = android.app.Dialog(
                    hostActivity,
                    if (bgIsLight) {
                        android.R.style.Theme_Material_Light_NoActionBar
                    } else {
                        android.R.style.Theme_Material_NoActionBar
                    },
                )
                dialog.window?.let { win ->
                    WindowCompat.setDecorFitsSystemWindows(win, false)
                    val insetsController = WindowCompat.getInsetsController(win, win.decorView)
                    insetsController.isAppearanceLightStatusBars = bgIsLight
                    insetsController.isAppearanceLightNavigationBars = bgIsLight
                }
                // Codex fix — build dialog children with the dialog's themed
                // context (Material light/dark per above), not the host
                // activity context, so widget defaults match the dialog theme.
                dialogRef = dialog
                val dialogContext = dialog.context
                val density = hostActivity.resources.displayMetrics.density
                fun dp(value: Float): Int = (value * density).toInt()
                val resolvedBgColor = bgColor ?: if (bgIsLight) {
                    android.graphics.Color.WHITE
                } else {
                    android.graphics.Color.parseColor("#121212")
                }
                val resolvedTxtColor = txtColor ?: if (bgIsLight) {
                    android.graphics.Color.parseColor("#1F1B16")
                } else {
                    android.graphics.Color.parseColor("#F5F2EE")
                }
                val subtitleColor = (resolvedTxtColor and 0x00FFFFFF) or (0x99 shl 24)
                val dividerColor = if (bgIsLight) 0x1F000000 else 0x26FFFFFF
                val accentColor = android.graphics.Color.parseColor("#B85C38")
                val parsedHost = runCatching { android.net.Uri.parse(url)?.host }.getOrNull().orEmpty()

                val root = LinearLayout(dialogContext).apply {
                    orientation = LinearLayout.VERTICAL
                    setBackgroundColor(resolvedBgColor)
                    layoutParams = ViewGroup.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT,
                    )
                }
                rootRef = root
                val baseBarHeight = dp(56f)
                val baseBarLeft = dp(4f)
                val baseBarRight = dp(16f)
                val bar = LinearLayout(dialogContext).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setBackgroundColor(resolvedBgColor)
                    setPadding(baseBarLeft, 0, baseBarRight, 0)
                    layoutParams = LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        baseBarHeight,
                    )
                }
                val closeButton = ImageButton(dialogContext).apply {
                    layoutParams = LinearLayout.LayoutParams(dp(48f), dp(48f))
                    setImageResource(android.R.drawable.ic_menu_close_clear_cancel)
                    setColorFilter(resolvedTxtColor)
                    val outValue = android.util.TypedValue()
                    if (dialogContext.theme.resolveAttribute(
                            android.R.attr.selectableItemBackgroundBorderless,
                            outValue,
                            true,
                        )
                    ) {
                        setBackgroundResource(outValue.resourceId)
                    } else {
                        background = null
                    }
                    contentDescription = "Close"
                    setOnClickListener { dialog.dismiss() }
                }
                val titleContainer = LinearLayout(dialogContext).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(dp(4f), 0, dp(8f), 0)
                    layoutParams = LinearLayout.LayoutParams(
                        0,
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                        1f,
                    )
                }
                val titleView = TextView(dialogContext).apply {
                    text = title
                    textSize = 16f
                    typeface = Typeface.DEFAULT_BOLD
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    setTextColor(resolvedTxtColor)
                }
                val subtitleView = TextView(dialogContext).apply {
                    text = parsedHost
                    textSize = 12f
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    setTextColor(subtitleColor)
                    visibility = if (parsedHost.isNotEmpty()) View.VISIBLE else View.GONE
                }
                titleContainer.addView(titleView)
                titleContainer.addView(subtitleView)
                val doneButton = Button(dialogContext).apply {
                    text = "Done"
                    isAllCaps = false
                    textSize = 13f
                    typeface = Typeface.DEFAULT_BOLD
                    setTextColor(android.graphics.Color.WHITE)
                    gravity = Gravity.CENTER
                    minWidth = 0
                    minimumWidth = 0
                    minHeight = dp(34f)
                    minimumHeight = dp(34f)
                    setPadding(dp(16f), 0, dp(16f), 0)
                    stateListAnimator = null
                    background = GradientDrawable().apply {
                        shape = GradientDrawable.RECTANGLE
                        cornerRadius = dp(999f).toFloat()
                        setColor(accentColor)
                    }
                    layoutParams = LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                        dp(34f),
                    )
                    setOnClickListener { dialog.dismiss() }
                }
                bar.addView(closeButton)
                bar.addView(titleContainer)
                bar.addView(doneButton)
                val divider = View(dialogContext).apply {
                    setBackgroundColor(dividerColor)
                    layoutParams = LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        dp(1f).coerceAtLeast(1),
                    )
                }
                val progressBar = ProgressBar(
                    dialogContext,
                    null,
                    android.R.attr.progressBarStyleHorizontal,
                ).apply {
                    max = 100
                    progress = 0
                    visibility = View.GONE
                    progressTintList = android.content.res.ColorStateList.valueOf(accentColor)
                    layoutParams = LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        dp(2f).coerceAtLeast(2),
                    )
                }
                val webView = WebView(dialogContext)
                webViewRef = webView
                webView.setBackgroundColor(resolvedBgColor)
                with(webView.settings) {
                    javaScriptEnabled = true
                    domStorageEnabled = true
                    databaseEnabled = true
                    if (!userAgent.isNullOrEmpty()) userAgentString = userAgent
                }
                CookieManager.getInstance().setAcceptCookie(true)
                CookieManager.getInstance()
                    .setAcceptThirdPartyCookies(webView, true)
                val challengePath: String? = try {
                    android.net.Uri.parse(url)?.path
                } catch (e: Exception) {
                    null
                }
                webView.webChromeClient = object : WebChromeClient() {
                    override fun onProgressChanged(view: WebView?, newProgress: Int) {
                        if (newProgress in 1..99) {
                            progressBar.visibility = View.VISIBLE
                            progressBar.progress = newProgress
                        } else {
                            progressBar.visibility = View.GONE
                        }
                    }
                }
                webView.webViewClient = object : android.webkit.WebViewClient() {
                    override fun shouldOverrideUrlLoading(
                        view: android.webkit.WebView?,
                        request: android.webkit.WebResourceRequest?,
                    ): Boolean {
                        // Keep http/https navigation inside the dialog
                        // WebView: without this, the post-challenge redirect
                        // fires an external browser intent (denied without a
                        // user gesture) instead of navigating in place.
                        return false
                    }

                    override fun onPageFinished(
                        view: android.webkit.WebView?,
                        finishedUrl: String?,
                    ) {
                        super.onPageFinished(view, finishedUrl)
                        runCatching { CookieManager.getInstance().flush() }
                        if (shouldAutoDismissInteractiveWebView(
                                targetUrl = url,
                                finishedUrl = finishedUrl,
                                challengePath = challengePath,
                            )
                        ) {
                            // Solved and redirected on target origin away from
                            // the challenge — flush again and close cleanly.
                            runCatching { CookieManager.getInstance().flush() }
                            if (dialog.isShowing) {
                                runCatching { dialog.dismiss() }
                            }
                        }
                    }
                }
                webView.layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    0,
                    1f,
                )
                root.addView(bar)
                root.addView(divider)
                root.addView(progressBar)
                root.addView(webView)
                ViewCompat.setOnApplyWindowInsetsListener(root) { _, windowInsets ->
                    val insets = windowInsets.getInsets(WindowInsetsCompat.Type.systemBars())
                    bar.setPadding(baseBarLeft, insets.top, baseBarRight, 0)
                    bar.layoutParams = bar.layoutParams.apply {
                        height = baseBarHeight + insets.top
                    }
                    root.setPadding(insets.left, 0, insets.right, 0)
                    webView.setPadding(0, 0, 0, insets.bottom)
                    WindowInsetsCompat.CONSUMED
                }
                dialog.setContentView(root)
                dialog.setOnDismissListener {
                    cleanup()
                    settle(true)
                }
                webView.loadUrl(url)
                dialog.show()
            } catch (e: Exception) {
                runCatching {
                    if (dialogRef?.isShowing == true) dialogRef?.dismiss()
                }
                cleanup()
                if (settled.compareAndSet(false, true)) {
                    runCatching { result.error("WEBVIEW_ERROR", e.message, null) }
                }
            }
        }
    }

    private fun handleOpenVideoPlayer(call: MethodCall, result: Result) {
        try {
            val url = call.argument<String>("url")
            if (url == null) {
                result.error("INVALID_ARGS", "URL is required", null)
                return
            }
            // Native stream referer and Web-only fallback referer stay in
            // distinct extras/fields — never overwrite one with the other.
            val referer = call.argument<String>("referer")
            val fallbackReferer = call.argument<String>("fallbackReferer")
                ?.trim()?.takeIf { it.isNotEmpty() }

            val playerIntent = android.content.Intent(
                context,
                id.nhasix.kuron_native.kuron_native.VideoPlayerActivity::class.java
            ).apply {
                // Item 237 — fixed handoff type (closed label only).
                putExtra(
                    id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_HANDOFF_TYPE,
                    "single",
                )
                putExtra(id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_URL, url)
                call.argument<String>("sourceId")?.trim()?.takeIf { it.isNotEmpty() }?.let {
                    putExtra(
                        id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_SOURCE_ID,
                        it,
                    )
                }
                if (!referer.isNullOrBlank()) {
                    putExtra(
                        id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_REFERER,
                        referer,
                    )
                }
                if (!fallbackReferer.isNullOrBlank()) {
                    putExtra(
                        id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_FALLBACK_REFERER,
                        fallbackReferer,
                    )
                }
                call.argument<String>("title")?.let {
                    putExtra(id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_TITLE, it)
                }
                call.argument<String>("openInBrowserLabel")?.let {
                    putExtra(
                        id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_OPEN_IN_BROWSER_LABEL,
                        it,
                    )
                }
                call.argument<String>("copyLinkLabel")?.let {
                    putExtra(
                        id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_COPY_LINK_LABEL,
                        it,
                    )
                }
                call.argument<List<String>>("subtitles")?.takeIf { it.isNotEmpty() }?.let {
                    putStringArrayListExtra(
                        id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_SUBTITLES,
                        ArrayList(it),
                    )
                }
                applyWebPlayerExtras(call, this)
                applyThemeExtras(call, this)
                addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(playerIntent)
            result.success(null)
        } catch (e: Exception) {
            result.error("VIDEO_PLAYER_ERROR", e.message, null)
        }
    }

    private fun handleOpenVideoPlaylist(call: MethodCall, result: Result) {
        try {
            val rawSources = call.argument<List<Map<*, *>>>("sources")
            val sources = VideoPlaylistSessionStore.parseSources(rawSources)
            val fallbackPageUrl = call.argument<String>("fallbackPageUrl")?.trim()?.takeIf { it.isNotEmpty() }
            val rescueFallbackPageUrl = call.argument<String>("rescueFallbackPageUrl")?.trim()?.takeIf { it.isNotEmpty() }
            if (sources.isEmpty() && fallbackPageUrl == null) {
                result.error("INVALID_ARGS", "At least one source or fallbackPageUrl is required", null)
                return
            }

            val selectedId = call.argument<String>("selectedSourceId")?.trim()?.takeIf { it.isNotEmpty() }
            val playlistSourceId = call.argument<String>("sourceId")?.trim()?.takeIf { it.isNotEmpty() }
            val sessionToken = VideoPlaylistSessionStore.put(
                VideoPlaylistSession(
                    sources = sources,
                    selectedSourceId = selectedId,
                    fallbackPageUrl = fallbackPageUrl,
                    rescueFallbackPageUrl = rescueFallbackPageUrl,
                    subtitlePreferredLanguage = call.argument<String>("subtitlePreferredLanguage")
                        ?.trim()?.takeIf { it.isNotEmpty() },
                    sourceId = playlistSourceId,
                    fallbackReferer = call.argument<String>("fallbackReferer")
                        ?.trim()?.takeIf { it.isNotEmpty() },
                )
            )
            val initialUrl = sources.firstOrNull { it.id == selectedId }?.url
                ?: sources.firstOrNull()?.url
                ?: fallbackPageUrl!!

            val playerIntent = android.content.Intent(
                context,
                id.nhasix.kuron_native.kuron_native.VideoPlayerActivity::class.java
            ).apply {
                putExtra(VideoPlayerActivity.EXTRA_HANDOFF_TYPE, "playlist")
                putExtra(VideoPlayerActivity.EXTRA_PLAYLIST_SESSION_TOKEN, sessionToken)
                putExtra(VideoPlayerActivity.EXTRA_URL, initialUrl)
                call.argument<String>("title")?.let {
                    putExtra(VideoPlayerActivity.EXTRA_TITLE, it)
                }
                call.argument<String>("sourcesLabel")?.let {
                    putExtra(VideoPlayerActivity.EXTRA_SOURCES_LABEL, it)
                }
                call.argument<String>("openInBrowserLabel")?.let {
                    putExtra(VideoPlayerActivity.EXTRA_OPEN_IN_BROWSER_LABEL, it)
                }
                call.argument<String>("copyLinkLabel")?.let {
                    putExtra(VideoPlayerActivity.EXTRA_COPY_LINK_LABEL, it)
                }
                applyWebPlayerExtras(call, this)
                applyThemeExtras(call, this)
                addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(playerIntent)
            result.success(null)
        } catch (e: Exception) {
            result.error("VIDEO_PLAYER_ERROR", e.message, null)
        }
    }

    private fun handleOpenTrackedVideoPlaylist(call: MethodCall, result: Result) {
        try {
            val sessionId = call.argument<String>("sessionId")?.trim()?.takeIf { it.isNotEmpty() }
            if (sessionId == null) {
                result.error("INVALID_ARGS", "sessionId is required", null)
                return
            }
            val rawSources = call.argument<List<Map<*, *>>>("sources")
            val sources = VideoPlaylistSessionStore.parseSources(rawSources)
            val fallbackPageUrl = call.argument<String>("fallbackPageUrl")?.trim()?.takeIf { it.isNotEmpty() }
            val rescueFallbackPageUrl = call.argument<String>("rescueFallbackPageUrl")?.trim()?.takeIf { it.isNotEmpty() }
            if (sources.isEmpty() && fallbackPageUrl == null) {
                result.error("INVALID_ARGS", "At least one source or fallbackPageUrl is required", null)
                return
            }

            val activity = activityBinding?.activity
            if (activity == null) {
                result.error("NO_ACTIVITY", "No foreground activity available", null)
                return
            }

            // Complete any stale in-flight tracked result before registering a new one.
            pendingVideoResult?.success(null)
            pendingVideoResult = null
            pendingVideoSessionToken?.let { VideoPlaylistSessionStore.remove(it) }
            pendingVideoSessionToken = null

            val selectedId = call.argument<String>("selectedSourceId")?.trim()?.takeIf { it.isNotEmpty() }
            val initialPositionMs =
                ((call.argument<Number>("initialPositionMs"))?.toLong() ?: 0L).coerceAtLeast(0L)
            val sessionToken = VideoPlaylistSessionStore.put(
                VideoPlaylistSession(
                    sources = sources,
                    selectedSourceId = selectedId,
                    fallbackPageUrl = fallbackPageUrl,
                    rescueFallbackPageUrl = rescueFallbackPageUrl,
                    trackingSessionId = sessionId,
                    subtitlePreferredLanguage = call.argument<String>("subtitlePreferredLanguage")
                        ?.trim()?.takeIf { it.isNotEmpty() },
                    initialPositionMs = initialPositionMs,
                    sourceId = call.argument<String>("sourceId")?.trim()?.takeIf { it.isNotEmpty() },
                    fallbackReferer = call.argument<String>("fallbackReferer")
                        ?.trim()?.takeIf { it.isNotEmpty() },
                )
            )
            val initialUrl = sources.firstOrNull { it.id == selectedId }?.url
                ?: sources.firstOrNull()?.url
                ?: fallbackPageUrl!!

            val playerIntent = android.content.Intent(
                activity,
                id.nhasix.kuron_native.kuron_native.VideoPlayerActivity::class.java
            ).apply {
                putExtra(VideoPlayerActivity.EXTRA_HANDOFF_TYPE, "tracked")
                putExtra(VideoPlayerActivity.EXTRA_PLAYLIST_SESSION_TOKEN, sessionToken)
                putExtra(VideoPlayerActivity.EXTRA_URL, initialUrl)
                call.argument<String>("title")?.let {
                    putExtra(VideoPlayerActivity.EXTRA_TITLE, it)
                }
                call.argument<String>("sourcesLabel")?.let {
                    putExtra(VideoPlayerActivity.EXTRA_SOURCES_LABEL, it)
                }
                call.argument<String>("openInBrowserLabel")?.let {
                    putExtra(VideoPlayerActivity.EXTRA_OPEN_IN_BROWSER_LABEL, it)
                }
                call.argument<String>("copyLinkLabel")?.let {
                    putExtra(VideoPlayerActivity.EXTRA_COPY_LINK_LABEL, it)
                }
                applyWebPlayerExtras(call, this)
                applyThemeExtras(call, this)
            }

            pendingVideoResult = result
            pendingVideoSessionToken = sessionToken
            try {
                activity.startActivityForResult(playerIntent, TRACKED_VIDEO_REQUEST_CODE)
            } catch (launchError: Exception) {
                VideoPlaylistSessionStore.remove(sessionToken)
                pendingVideoResult = null
                pendingVideoSessionToken = null
                result.error("VIDEO_PLAYER_ERROR", launchError.message, null)
            }
        } catch (e: Exception) {
            result.error("VIDEO_PLAYER_ERROR", e.message, null)
        }
    }

    // Item 208 — active Dart theme colors (opaque ARGB ints) for the native
    // video player chrome. Absent keys keep the activity's dark defaults.
    private fun applyThemeExtras(call: MethodCall, intent: android.content.Intent) {
        // Item #227 round 6 — bind every plugin-launched player to
        // this engine as diagnostic owner (all launch sites funnel
        // through here). Intent carries the id VALUE only.
        intent.putExtra(
            id.nhasix.kuron_native.kuron_native.VideoPlayerActivity.EXTRA_DIAGNOSTIC_OWNER_ID,
            diagnosticOwnerId,
        )
        val colors = call.argument<Map<*, *>>("themeColors") ?: return
        val keys = listOf(
            "primary",
            "onPrimary",
            "surface",
            "onSurface",
            "onSurfaceVariant",
            "primaryContainer",
            "surfaceContainerHighest",
            "outline",
            "scrim",
            "inverseSurface",
            "onInverseSurface",
        )
        for (key in keys) {
            val value = (colors[key] as? Number)?.toInt() ?: continue
            intent.putExtra("extra_theme_$key", value)
        }
    }

    private fun applyWebPlayerExtras(call: MethodCall, intent: android.content.Intent) {
        call.argument<String>("orientationMode")?.trim()?.takeIf { it.isNotEmpty() }?.let {
            intent.putExtra(VideoPlayerActivity.EXTRA_ORIENTATION_MODE, it)
        }
        call.argument<List<String>>("webAllowedHosts")
            ?.map { it.trim().lowercase() }
            ?.filter { it.isNotEmpty() }
            ?.takeIf { it.isNotEmpty() }
            ?.let {
                intent.putStringArrayListExtra(
                    VideoPlayerActivity.EXTRA_WEB_ALLOWED_HOSTS,
                    ArrayList(it),
                )
            }
        call.argument<String>("webSourceStripSelector")?.trim()?.takeIf { it.isNotEmpty() }?.let {
            intent.putExtra(VideoPlayerActivity.EXTRA_WEB_SOURCE_STRIP_SELECTOR, it)
        }
        call.argument<List<String>>("webSourceHostKeywords")
            ?.map { it.trim() }
            ?.filter { it.isNotEmpty() }
            ?.takeIf { it.isNotEmpty() }
            ?.let {
                intent.putStringArrayListExtra(
                    VideoPlayerActivity.EXTRA_WEB_SOURCE_HOST_KEYWORDS,
                    ArrayList(it),
                )
            }
        call.argument<List<String>>("extraAdHosts")
            ?.map { it.trim().lowercase() }
            ?.filter { it.isNotEmpty() }
            ?.takeIf { it.isNotEmpty() }
            ?.let {
                intent.putStringArrayListExtra(
                    VideoPlayerActivity.EXTRA_EXTRA_AD_HOSTS,
                    ArrayList(it),
                )
            }
        call.argument<List<String>>("excludeMediaPatterns")
            ?.let { StreamCandidateScorer.sanitizeExcludePatterns(it) }
            ?.takeIf { it.isNotEmpty() }
            ?.let {
                intent.putStringArrayListExtra(
                    VideoPlayerActivity.EXTRA_EXCLUDE_MEDIA_PATTERNS,
                    ArrayList(it),
                )
            }
        call.argument<String>("webBaseHost")?.trim()?.lowercase()
            ?.takeIf { it.isNotEmpty() }
            ?.let {
                intent.putExtra(VideoPlayerActivity.EXTRA_WEB_BASE_HOST, it)
            }
        call.argument<String>("webBaseOrigin")?.trim()?.takeIf { it.isNotEmpty() }
            ?.let {
                intent.putExtra(VideoPlayerActivity.EXTRA_WEB_BASE_ORIGIN, it)
            }
        // Item #242 Fix A: bypass-source UA precedence for the Web Page hop.
        if (call.argument<Boolean>("webRequiresBypass") == true) {
            intent.putExtra(VideoPlayerActivity.EXTRA_WEB_REQUIRES_BYPASS, true)
        }
        call.argument<String>("webBypassUserAgent")?.trim()?.takeIf { it.isNotEmpty() }
            ?.let {
                if (!it.contains('\r') && !it.contains('\n')) {
                    intent.putExtra(VideoPlayerActivity.EXTRA_WEB_BYPASS_USER_AGENT, it)
                }
            }
        // Sanitized `network.headers` for the Web Page fallback initial
        // load, flattened as key,value pairs. CR/LF and blank entries are
        // dropped here and again in the activity (defense in depth).
        val webHeaders = safeStringMapArg(call, "webHeaders")
        if (webHeaders.isNotEmpty()) {
            val flat = ArrayList<String>()
            for ((key, value) in webHeaders) {
                val k = key.trim()
                val v = value.trim()
                if (k.isEmpty() || v.isEmpty()) continue
                if (k.contains('\r') || k.contains('\n') || k.contains(':')) continue
                if (v.contains('\r') || v.contains('\n')) continue
                flat.add(k)
                flat.add(v)
            }
            if (flat.isNotEmpty()) {
                intent.putStringArrayListExtra(
                    VideoPlayerActivity.EXTRA_WEB_HEADERS,
                    flat,
                )
            }
        }
    }

    private fun handleOpenPdf(call: MethodCall, result: Result) {
        val filePath = call.argument<String>("filePath")
        val title = call.argument<String>("title") ?: ""
        val startPage = call.argument<Int>("startPage") ?: 0
        val backgroundColor = call.argument<String>("backgroundColor")
        val textColor = call.argument<String>("textColor")

        if (filePath == null) {
            result.error("INVALID_ARGUMENT", "File path is null", null)
            return
        }

        try {
            // Launch Activity from context
            val intent = id.nhasix.kuron_native.kuron_native.pdf.PdfReaderActivity.createIntent(context, filePath, title, startPage, backgroundColor, textColor)
            intent.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            result.success(null)
        } catch (e: Exception) {
            result.error("OPEN_PDF_FAILED", e.message, null)
        }
    }

    private fun handleOpenAvif(call: MethodCall, result: Result) {
        val filePath = call.argument<String>("filePath")

        if (filePath.isNullOrBlank()) {
            result.error("INVALID_ARGUMENT", "File path is null", null)
            return
        }

        val file = File(filePath)
        if (!file.exists() || !file.isFile) {
            result.error("FILE_NOT_FOUND", "AVIF file not found", null)
            return
        }

        try {
            val authority = "${context.packageName}.kuron_native.fileprovider"
            val contentUri = FileProvider.getUriForFile(context, authority, file)

            val mimeCandidates = listOf("image/avif", "image/*", "*/*")
            var lastError: Exception? = null

            for (mimeType in mimeCandidates) {
                try {
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(contentUri, mimeType)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }

                    context.startActivity(Intent.createChooser(intent, null).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    })
                    result.success(null)
                    return
                } catch (e: Exception) {
                    lastError = e
                }
            }

            result.error("OPEN_AVIF_FAILED", lastError?.message, null)
        } catch (e: Exception) {
            result.error("OPEN_AVIF_FAILED", e.message, null)
        }
    }

    private fun handleConvertAvifToWebP(call: MethodCall, result: Result) {
        val inputPath = call.argument<String>("inputPath")
        if (inputPath.isNullOrBlank()) {
            result.error("INVALID_ARGUMENT", "inputPath is required", null)
            return
        }

        val quality = (call.argument<Int>("quality") ?: 45).coerceIn(0, 100)
        val outputPath = call.argument<String>("outputPath")
            ?.takeIf { it.isNotBlank() }
            ?: buildDefaultAvifWebPOutputPath(inputPath)

        // Epoch captured at submit: a task still queued when the reader exits
        // (cancelAllConverts bumped the epoch) reports a miss without running
        // ffmpeg for nobody.
        val submitEpoch = avifConverter.convertEpoch
        conversionExecutor.execute {
            if (submitEpoch != avifConverter.convertEpoch) {
                mainThread {
                    result.success(mapOf("outputPath" to null))
                }
                return@execute
            }
            try {
                val convertedPath = avifConverter.convert(
                    inputPath = inputPath,
                    quality = quality,
                    outputPath = outputPath,
                    onProgress = { progress ->
                        mainThread {
                            channel.invokeMethod(
                                "onAvifConvertProgress",
                                mapOf(
                                    "outputPath" to outputPath,
                                    "progress" to progress.toDouble(),
                                ),
                            )
                        }
                    },
                )
                mainThread {
                    result.success(mapOf("outputPath" to convertedPath))
                }
            } catch (t: Throwable) {
                android.util.Log.e(TAG, "convertAvifToWebP failed: ${t.message}", t)
                mainThread {
                    // Return soft failure so Flutter side can continue with reader fallback.
                    result.success(mapOf("outputPath" to null))
                }
            }
        }
    }

    private fun buildDefaultAvifWebPOutputPath(inputPath: String): String {
        val cacheDir = File(context.cacheDir, "avif_webp_cache")
        if (!cacheDir.exists()) {
            cacheDir.mkdirs()
        }
        val hash = inputPath.hashCode().toUInt().toString(16)
        return File(cacheDir, "$hash.webp").absolutePath
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attachGeneration.incrementAndGet()
        bubbleManager?.onEngineDetached()
        channel.setMethodCallHandler(null)
        videoProgressEventChannel.setStreamHandler(null)
        VideoProgressDispatcher.setSink(null)
        videoDiagnosticEventChannel.setStreamHandler(null)
        // Actual engine detach: retire this owner's session entry.
        // (Listener onCancel above only releases the sink and keeps
        // the entry for opt-out -> re-enable within this engine.)
        VideoDiagnosticDispatcher.retireOwner(diagnosticOwnerId)
        downloadHandler.dispose()
        dnsResolver.clearCache()
        // Detach-safe: unregister only the thumbnail jobs this instance
        // registered (each unregister is atomic under the registry lock).
        // The registries themselves are per-instance, so no other engine's
        // entries can be touched here by construction.
        for (id in ownedThumbnailRequests.toList()) {
            unregisterThumbnailRequest(id)
        }
        ownedThumbnailRequests.clear()
        conversionExecutor.shutdownNow()
        pdfConvertEpoch++
        pdfCancelRequested.clear()
        pdfExecutor.shutdownNow()
        hlsDownloads.dispose()
        networkExecutor.shutdownNow()
        imageOpsHandler.dispose()
    }

    // ActivityAware Implementation
    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
        pendingVideoResult?.success(null)
        pendingVideoResult = null
        pendingVideoSessionToken?.let { VideoPlaylistSessionStore.remove(it) }
        pendingVideoSessionToken = null
    }

    private fun handleShowLoginWebView(call: MethodCall, result: Result) {
        val url = call.argument<String>("url")
        val successFilters = call.argument<List<String>>("successUrlFilters")
        val userAgent = call.argument<String>("userAgent")
        val initialCookie = call.argument<String>("initialCookie")
        val autoCloseOnCookie = call.argument<String>("autoCloseOnCookie")
        val ssoRedirectUrl = call.argument<String>("ssoRedirectUrl")
        val domImageSelectors = call.argument<List<String>>("domImageSelectors")
        val domImageAttributes = call.argument<List<String>>("domImageAttributes")
        val domLinkSelectors = call.argument<List<String>>("domLinkSelectors")
        val captureRequestPatterns = call.argument<List<String>>("captureRequestPatterns")
        val allowRequestPatterns = call.argument<List<String>>("allowRequestPatterns")
        val pageFinishedScript = call.argument<String>("pageFinishedScript")
        val blockNetworkImages = call.argument<Boolean>("blockNetworkImages") ?: false
        val readerSession = call.argument<Boolean>("readerSession") ?: false
        val contentHideSelectors = call.argument<List<String>>("contentHideSelectors")
        val enableAdBlock = call.argument<Boolean>("enableAdBlock") ?: false
        val backgroundColor = call.argument<String>("backgroundColor")
        val textColor = call.argument<String>("textColor")

        if (url == null) {
            result.error("INVALID_ARGS", "Url is required", null)
            return
        }

        if (pendingResult != null) {
            result.error("BUSY", "Another login operation is in progress", null)
            return
        }
        
        val activity = activityBinding?.activity
        if (activity == null) {
             result.error("NO_ACTIVITY", "Activity is not available", null)
             return
        }

        pendingResult = result
        
        try {
            val intent = id.nhasix.kuron_native.kuron_native.WebViewActivity.createIntent(
                context, 
                url, 
                userAgent, 
                successFilters, 
                initialCookie,
                autoCloseOnCookie,
                ssoRedirectUrl,
                domImageSelectors,
                domImageAttributes,
                domLinkSelectors,
                captureRequestPatterns,
                allowRequestPatterns,
                pageFinishedScript,
                blockNetworkImages,
                enableAdBlock,
                call.argument<Boolean>("clearCookies") ?: false,
                backgroundColor,
                textColor,
                readerSession,
                contentHideSelectors
            )
            activity.startActivityForResult(intent, WEBVIEW_REQUEST_CODE)
        } catch (e: Exception) {
             pendingResult = null
             result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    private fun handleShowCaptchaWebView(call: MethodCall, result: Result) {
        val provider = call.argument<String>("provider")?.trim()
        val siteKey = call.argument<String>("siteKey")?.trim()
        val baseUrl = call.argument<String>("baseUrl")
        val backgroundColor = call.argument<String>("backgroundColor")
        val textColor = call.argument<String>("textColor")

        if (provider.isNullOrEmpty() || siteKey.isNullOrEmpty()) {
            result.error("INVALID_ARGS", "provider and siteKey are required", null)
            return
        }

        if (pendingCaptchaResult != null) {
            result.error("BUSY", "Another captcha operation is in progress", null)
            return
        }

        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available", null)
            return
        }

        pendingCaptchaResult = result

        try {
            val intent = CaptchaWebViewActivity.createIntent(
                context = context,
                provider = provider,
                siteKey = siteKey,
                baseUrl = baseUrl,
                backgroundColor = backgroundColor,
                textColor = textColor
            )
            activity.startActivityForResult(intent, CAPTCHA_WEBVIEW_REQUEST_CODE)
        } catch (e: Exception) {
            pendingCaptchaResult = null
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        // Handle ZIP import first
        if (zipImportHandler?.onActivityResult(requestCode, resultCode, data) == true) {
            return true
        }

        if (requestCode == TRACKED_VIDEO_REQUEST_CODE) {
            val res = pendingVideoResult
            val token = pendingVideoSessionToken
            pendingVideoResult = null
            pendingVideoSessionToken = null
            VideoPlaylistSessionStore.remove(token)

            if (res != null) {
                if (resultCode == Activity.RESULT_OK &&
                    data != null &&
                    data.hasExtra(VideoPlayerActivity.RESULT_SESSION_ID)
                ) {
                    val sessionId = data.getStringExtra(VideoPlayerActivity.RESULT_SESSION_ID)
                    val seq = data.getLongExtra(VideoPlayerActivity.RESULT_SEQUENCE, 0L)
                    val pos = data.getLongExtra(VideoPlayerActivity.RESULT_POSITION_MS, 0L)
                    val dur = if (data.hasExtra(VideoPlayerActivity.RESULT_DURATION_MS)) {
                        data.getLongExtra(VideoPlayerActivity.RESULT_DURATION_MS, -1L)
                            .takeIf { it > 0L }
                    } else {
                        null
                    }
                    val completed = data.getBooleanExtra(VideoPlayerActivity.RESULT_COMPLETED, false)
                    res.success(
                        mapOf<String, Any?>(
                            "sessionId" to sessionId,
                            "sequence" to seq,
                            "positionMs" to pos,
                            "durationMs" to dur,
                            "completed" to completed,
                        )
                    )
                } else {
                    res.success(null)
                }
            }
            return true
        }

        if (requestCode == WEBVIEW_REQUEST_CODE) {
            if (pendingResult != null) {
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val cookies = data.getStringArrayListExtra(WebViewActivity.RESULT_COOKIES)
                    val userAgent = data.getStringExtra(WebViewActivity.RESULT_USER_AGENT)
                    val currentUrl = data.getStringExtra(WebViewActivity.RESULT_CURRENT_URL)
                    val resolvedImageUrl = data.getStringExtra(WebViewActivity.RESULT_RESOLVED_IMAGE_URL)
                    val resolvedImageUrls = data.getStringArrayListExtra(WebViewActivity.RESULT_RESOLVED_IMAGE_URLS)
                    val domLinks = data.getStringArrayListExtra(WebViewActivity.RESULT_DOM_LINKS)
                    val capturedRequestUrl = data.getStringExtra(WebViewActivity.RESULT_CAPTURED_REQUEST_URL)
                    val pageHtml = data.getStringExtra(WebViewActivity.RESULT_PAGE_HTML)
                    val capturedImageUrls = data.getStringArrayListExtra(WebViewActivity.RESULT_CAPTURED_IMAGE_URLS)
                    val pageFinishedScriptResult = data.getStringExtra("pageFinishedScriptResult")
                    val usedSslFallback = data.getBooleanExtra(WebViewActivity.RESULT_USED_SSL_FALLBACK, false)

                    val resultMap = HashMap<String, Any?>()
                    resultMap["cookies"] = cookies
                    resultMap["userAgent"] = userAgent
                    resultMap["currentUrl"] = currentUrl
                    resultMap["resolvedImageUrl"] = resolvedImageUrl
                    resultMap["resolvedImageUrls"] = resolvedImageUrls
                    resultMap["domLinks"] = domLinks
                    resultMap["capturedRequestUrl"] = capturedRequestUrl
                    resultMap["pageHtml"] = pageHtml
                    resultMap["capturedImageUrls"] = capturedImageUrls
                    resultMap["pageFinishedScriptResult"] = pageFinishedScriptResult
                    resultMap["usedSslFallback"] = usedSslFallback
                    resultMap["success"] = true

                    if (usedSslFallback && currentUrl != null) {
                        android.util.Log.w(TAG, "WebView used SSL fallback. Launching Chrome Custom Tab for: $currentUrl")
                        pendingWebViewResultData = resultMap
                        val activity = activityBinding?.activity
                        if (activity != null) {
                            try {
                                val cctIntent = CustomTabFallbackActivity.createIntent(context, currentUrl)
                                activity.startActivityForResult(cctIntent, CCT_FALLBACK_REQUEST_CODE)
                            } catch (e: Exception) {
                                android.util.Log.e(TAG, "Failed to launch CCT fallback: ${e.message}")
                                pendingWebViewResultData = null
                                pendingResult?.success(resultMap)
                                pendingResult = null
                            }
                        } else {
                            pendingWebViewResultData = null
                            pendingResult?.success(resultMap)
                            pendingResult = null
                        }
                    } else {
                        pendingResult?.success(resultMap)
                        pendingResult = null
                    }
                } else {
                    val resultMap = HashMap<String, Any?>()
                    resultMap["success"] = false
                    resultMap["cancelled"] = (resultCode == Activity.RESULT_CANCELED &&
                        data?.getStringExtra(WebViewActivity.RESULT_ERROR_CODE) == null)
                    // Forward fail-closed errors (e.g. SSL_UNTRUSTED from
                    // WebViewActivity.onReceivedSslError) so Dart can surface
                    // a recoverable error instead of a bare cancellation.
                    if (data != null) {
                        data.getStringExtra(WebViewActivity.RESULT_ERROR_CODE)?.let {
                            resultMap["errorCode"] = it
                        }
                        data.getStringExtra(WebViewActivity.RESULT_ERROR_MESSAGE)?.let {
                            resultMap["errorMessage"] = it
                        }
                    }
                    pendingResult?.success(resultMap)
                    pendingResult = null
                }
            }
            return true
        }

        if (requestCode == CCT_FALLBACK_REQUEST_CODE) {
            if (pendingResult != null) {
                val resultMap = if (pendingWebViewResultData != null) {
                    val map = HashMap(pendingWebViewResultData!!)
                    pendingWebViewResultData = null

                    if (resultCode == Activity.RESULT_OK && data != null) {
                        val cctCookies = data.getStringArrayListExtra(CustomTabFallbackActivity.RESULT_COOKIES)
                        if (cctCookies != null && cctCookies.isNotEmpty()) {
                            map["cookies"] = cctCookies
                            android.util.Log.i(TAG, "CCT fallback: replaced cookies with ${cctCookies.size} CCT cookie(s)")
                        }
                    } else {
                        android.util.Log.w(TAG, "CCT fallback returned non-OK: $resultCode, keeping WebView cookies")
                    }
                    map
                } else {
                    android.util.Log.w(TAG, "CCT fallback triggered without pending WebView data — returning empty result")
                    HashMap<String, Any?>().apply {
                        put("success", false)
                    }
                }
                pendingResult?.success(resultMap)
                pendingResult = null
            }
            return true
        }

        if (requestCode == CAPTCHA_WEBVIEW_REQUEST_CODE) {
            if (pendingCaptchaResult != null) {
                val resultMap = HashMap<String, Any?>()
                if (data != null) {
                    resultMap["success"] = data.getBooleanExtra(CaptchaWebViewActivity.RESULT_SUCCESS, false)
                    resultMap["token"] = data.getStringExtra(CaptchaWebViewActivity.RESULT_TOKEN)
                    resultMap["errorCode"] = data.getStringExtra(CaptchaWebViewActivity.RESULT_ERROR_CODE)
                    resultMap["errorMessage"] = data.getStringExtra(CaptchaWebViewActivity.RESULT_ERROR_MESSAGE)
                } else {
                    resultMap["success"] = false
                }
                pendingCaptchaResult?.success(resultMap)
                pendingCaptchaResult = null
            }
            return true
        }
        
        if (requestCode == PICK_DIRECTORY_REQUEST_CODE) {
            if (pendingResult != null) {
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val uri = data.data
                    if (uri != null) {
                        // Persist permissions (optional but good practice)
                        try {
                            val takeFlags: Int = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                            context.contentResolver.takePersistableUriPermission(uri, takeFlags)
                        } catch (e: Exception) {
                            // Ignore
                        }

                        // Return content URI string — Dart side uses it via DocumentFile
                        pendingResult?.success(uri.toString())
                    } else {
                         pendingResult?.error("NO_URI", "No directory selected", null)
                    }
                } else {
                     pendingResult?.success(null) // Cancelled
                }
                pendingResult = null
            }
            return true
        }

        if (requestCode == PICK_FILE_REQUEST_CODE) {
            if (pendingResult != null) {
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val uri = data.data
                    if (uri != null) {
                        try {
                            val takeFlags: Int = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                            context.contentResolver.takePersistableUriPermission(uri, takeFlags)
                        } catch (e: Exception) {
                            // Ignore persist permission failures.
                        }

                        try {
                            val stream = context.contentResolver.openInputStream(uri)
                            if (stream == null) {
                                pendingResult?.error("READ_FILE_FAILED", "Unable to open selected file", null)
                            } else {
                                stream.use { input ->
                                    if (pendingPickFileMode == "binary") {
                                        val bytes = input.readBytes()
                                        pendingResult?.success(bytes)
                                    } else {
                                        val content = input.bufferedReader().use { it.readText() }
                                        pendingResult?.success(content)
                                    }
                                }
                            }
                        } catch (e: Exception) {
                            pendingResult?.error("READ_FILE_FAILED", e.message, null)
                        }
                    } else {
                        pendingResult?.error("NO_URI", "No file selected", null)
                    }
                } else {
                    pendingResult?.success(null) // Cancelled
                }

                pendingPickFileMimeType = null
                pendingPickFileMode = null
                pendingResult = null
            }
            return true
        }
        return false
    }

    private fun handleClearCookies(result: Result) {
        try {
            val cookieManager = android.webkit.CookieManager.getInstance()
            cookieManager.removeAllCookies { success ->
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    result.success(success)
                }
            }
        } catch (e: Exception) {

            result.error("CLEAR_COOKIES_FAILED", e.message, null)
        }
    }

    private fun handleGetSystemInfo(call: MethodCall, result: Result) {
        val type = call.argument<String>("type")
        try {
            val data = when (type) {
                "ram" -> SystemInfoUtils.getMemoryInfo(context)
                "storage" -> SystemInfoUtils.getStorageInfo()
                "battery" -> SystemInfoUtils.getBatteryInfo(context)
                else -> null
            }
            
            if (data != null) {
                result.success(data)
            } else {
                result.error("INVALID_TYPE", "Unknown info type: $type", null)
            }
        } catch (e: Exception) {
            result.error("SYSTEM_INFO_FAILED", e.message, null)
        }
    }

    private fun handlePickDirectory(result: Result) {
        // If MANAGE_EXTERNAL_STORAGE is granted, skip SAF entirely.
        // SAF on Android 15 blocks many folders with "Can't use this folder".
        // Use in-app directory picker via Flutter that lists subdirectories.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            android.os.Environment.isExternalStorageManager()
        ) {
            result.success("__HSH_PICKER__")
            return
        }

        // Without full permission, fall back to SAF picker.
        val activity = activityBinding?.activity
        if (activity == null) {
             result.error("NO_ACTIVITY", "Activity is not available", null)
             return
        }

        if (pendingResult != null) {
            result.error("BUSY", "Another operation is in progress", null)
            return
        }

        pendingResult = result

        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            activity.startActivityForResult(intent, PICK_DIRECTORY_REQUEST_CODE)
        } catch (e: Exception) {
            pendingResult = null
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    private fun handlePickTextFile(call: MethodCall, result: Result) {
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available", null)
            return
        }

        if (pendingResult != null) {
            result.error("BUSY", "Another operation is in progress", null)
            return
        }

        pendingResult = result
        pendingPickFileMimeType = call.argument<String>("mimeType")
        pendingPickFileMode = "text"

        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = pendingPickFileMimeType ?: "*/*"
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            }
            activity.startActivityForResult(intent, PICK_FILE_REQUEST_CODE)
        } catch (e: Exception) {
            pendingPickFileMimeType = null
            pendingPickFileMode = null
            pendingResult = null
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    private fun handlePickBinaryFile(call: MethodCall, result: Result) {
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available", null)
            return
        }

        if (pendingResult != null) {
            result.error("BUSY", "Another operation is in progress", null)
            return
        }

        pendingResult = result
        pendingPickFileMimeType = call.argument<String>("mimeType")
        pendingPickFileMode = "binary"

        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = pendingPickFileMimeType ?: "*/*"
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            }
            activity.startActivityForResult(intent, PICK_FILE_REQUEST_CODE)
        } catch (e: Exception) {
            pendingPickFileMimeType = null
            pendingPickFileMode = null
            pendingResult = null
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    private fun handlePickZipFile(result: Result) {
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available", null)
            return
        }

        if (zipImportHandler == null) {
            zipImportHandler = ZipImportHandler(activity)
        }

        zipImportHandler?.pickZipFile(result)
    }

    private fun handlePickZipFiles(result: Result) {
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available", null)
            return
        }

        if (zipImportHandler == null) {
            zipImportHandler = ZipImportHandler(activity)
        }

        zipImportHandler?.pickZipFiles(result)
    }

    private fun handleReadZipBytes(call: MethodCall, result: Result) {
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available", null)
            return
        }

        val contentUri = call.argument<String>("contentUri")
        if (contentUri == null) {
            result.error("INVALID_ARGUMENT", "contentUri is required", null)
            return
        }

        if (zipImportHandler == null) {
            zipImportHandler = ZipImportHandler(activity)
        }

        zipImportHandler?.readZipBytes(contentUri, result)
    }

    private fun handleGetZipDisplayName(call: MethodCall, result: Result) {
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available", null)
            return
        }

        val contentUri = call.argument<String>("contentUri")
        if (contentUri == null) {
            result.error("INVALID_ARGUMENT", "contentUri is required", null)
            return
        }

        if (zipImportHandler == null) {
            zipImportHandler = ZipImportHandler(activity)
        }

        zipImportHandler?.getZipDisplayName(contentUri, result)
    }

    private fun handleExtractZipFile(call: MethodCall, result: Result) {
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("NO_ACTIVITY", "Activity is not available", null)
            return
        }

        val contentUri = call.argument<String>("contentUri")
        val destinationPath = call.argument<String>("destinationPath")

        if (contentUri == null || destinationPath == null) {
            result.error("INVALID_ARGUMENT", "contentUri and destinationPath are required", null)
            return
        }

        if (zipImportHandler == null) {
            zipImportHandler = ZipImportHandler(activity)
        }

        zipImportHandler?.extractZipFile(contentUri, destinationPath, channel, result)
    }

    // ──────────────────────────────────────────────────
    // DNS over HTTPS
    // ──────────────────────────────────────────────────

    private fun handleSetDohProvider(call: MethodCall, result: Result) {
        val provider = call.argument<Int>("provider")
        if (provider == null) {
            result.error("INVALID_ARGS", "provider is required", null)
            return
        }

        try {
            dnsResolver.setDohProvider(provider)
            result.success(true)
        } catch (e: Exception) {
            result.error("SET_DOH_FAILED", e.message, null)
        }
    }

    private fun handleGetDohProvider(result: Result) {
        try {
            val provider = dnsResolver.getDohProvider()
            result.success(provider)
        } catch (e: Exception) {
            result.error("GET_DOH_FAILED", e.message, null)
        }
    }

    private fun handleGetDnsProviderState(result: Result) {
        try {
            result.success(dnsResolver.getDnsProviderState())
        } catch (e: Exception) {
            result.error("DNS_PROVIDER_STATE_FAILED", e.message, null)
        }
    }

    private fun handleGetPrivateDnsDiagnostics(result: Result) {
        try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                result.success(mapOf("isActive" to false, "serverName" to null, "reason" to "API_29_REQUIRED"))
                return
            }
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val activeNetwork = cm.activeNetwork
            if (activeNetwork == null) {
                result.success(mapOf("isActive" to false, "serverName" to null, "reason" to "NO_ACTIVE_NETWORK"))
                return
            }
            val lp = cm.getLinkProperties(activeNetwork)
            if (lp == null) {
                result.success(mapOf("isActive" to false, "serverName" to null, "reason" to "NO_LINK_PROPERTIES"))
                return
            }
            result.success(mapOf(
                "isActive" to lp.isPrivateDnsActive,
                "serverName" to lp.privateDnsServerName
            ))
        } catch (e: Exception) {
            result.error("PRIVATE_DNS_DIAG_FAILED", e.message, null)
        }
    }

    private fun handleOpenDnsSettings(result: Result) {
        try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                Intent("android.settings.PRIVATE_DNS_SETTINGS")
            } else Intent(Settings.ACTION_WIRELESS_SETTINGS)
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            try {
                context.startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                result.success(true)
            } catch (_: Exception) { result.success(false) }
        }
    }

    private fun handleDetectBubbles(call: MethodCall, result: Result) {
        val imageBytes = call.argument<ByteArray>("imageBytes")
        val imageWidth = call.argument<Int>("imageWidth")
        val imageHeight = call.argument<Int>("imageHeight")

        if (imageBytes == null || imageWidth == null || imageHeight == null) {
            result.error("INVALID_ARGS", "imageBytes, imageWidth, imageHeight required", null)
            return
        }

        conversionExecutor.execute {
            try {
                val detections = bubbleManager().detect(context, imageBytes, imageWidth, imageHeight)
                mainThread { result.success(detections) }
            } catch (e: ModelNotDownloadedException) {
                // Honest status: model is a runtime download, not an APK asset.
                // Dart treats this as "not downloaded" → full-image fallback.
                mainThread { result.error("MODEL_NOT_DOWNLOADED", e.message, null) }
            } catch (e: IllegalArgumentException) {
                mainThread { result.error("INVALID_ARGS", e.message, null) }
            } catch (e: Exception) {
                android.util.Log.e(TAG, "detectBubbles failed: ${e.message}")
                mainThread { result.error("DETECTION_FAILED", e.message, null) }
            }
        }
    }

    private fun handleMakeHttpRequest(call: MethodCall, result: Result) {
        val url = call.argument<String>("url")
        val method = call.argument<String>("method") ?: "GET"
        @Suppress("UNCHECKED_CAST")
        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
        val body = call.argument<String>("body")

        if (url == null) {
            result.error("INVALID_ARGS", "url is required", null)
            return
        }

        networkExecutor.execute {
            try {
                val client = dnsResolver.getHttpClient()
                val requestBuilder = okhttp3.Request.Builder().url(url)

                headers.forEach { (key, value) ->
                    requestBuilder.addHeader(key, value)
                }

                when (method.uppercase()) {
                    "GET" -> requestBuilder.get()
                    "POST" -> {
                        val requestBody = (body ?: "").toRequestBody(
                            "application/json; charset=utf-8".toMediaType(),
                        )
                        requestBuilder.post(requestBody)
                    }
                    "PUT" -> {
                        val requestBody = (body ?: "").toRequestBody(
                            "application/json; charset=utf-8".toMediaType(),
                        )
                        requestBuilder.put(requestBody)
                    }
                    "DELETE" -> requestBuilder.delete()
                    else -> {
                        mainThread { result.error("INVALID_METHOD", "Unsupported HTTP method: $method", null) }
                        return@execute
                    }
                }

                val response = client.newCall(requestBuilder.build()).execute()
                val responseBody = response.body?.string()

                mainThread {
                    result.success(mapOf(
                        "statusCode" to response.code,
                        "body" to responseBody,
                        "headers" to response.headers.toMultimap()
                    ))
                }
            } catch (e: Exception) {
                mainThread {
                    result.error("HTTP_REQUEST_FAILED", e.message, null)
                }
            }
        }
    }

    private fun handleDownloadBinary(call: MethodCall, result: Result) {
        val url = call.argument<String>("url")
        @Suppress("UNCHECKED_CAST")
        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()

        if (url == null) {
            result.error("INVALID_ARGS", "url is required", null)
            return
        }

        networkExecutor.execute {
            try {
                val uri = Uri.parse(url)
                val fragment = uri.fragment
                val sanitizedUrl = buildString {
                    append(uri.scheme ?: "https")
                    append("://")
                    append(uri.encodedAuthority ?: "")
                    append(uri.encodedPath ?: "")
                    if (!uri.encodedQuery.isNullOrEmpty()) {
                        append('?')
                        append(uri.encodedQuery)
                    }
                }

                val client = dnsResolver.getHttpClient()
                val requestBuilder = okhttp3.Request.Builder().url(sanitizedUrl)

                headers.forEach { (key, value) ->
                    requestBuilder.addHeader(key, value)
                }

                val response = client.newCall(requestBuilder.build()).execute()
                val rawBytes = response.body?.bytes()
                val bytes = if (rawBytes != null && fragment?.contains("scrambled_") == true) {
                    descrambleIfNeeded(rawBytes, fragment)
                } else {
                    rawBytes
                }

                mainThread {
                    if (bytes != null) {
                        result.success(bytes)
                    } else {
                        result.error("DOWNLOAD_FAILED", "Empty response body", null)
                    }
                }
            } catch (e: Exception) {
                mainThread {
                    result.error("DOWNLOAD_FAILED", e.message, null)
                }
            }
        }
    }

    private fun descrambleIfNeeded(bytes: ByteArray, fragment: String): ByteArray {
        val offset = fragment.substringAfterLast('_').toIntOrNull() ?: return bytes
        return try {
            descrambleImage(bytes, offset)
        } catch (_: Exception) {
            bytes
        }
    }

    private fun descrambleImage(bytes: ByteArray, offset: Int): ByteArray {
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return bytes
        val width = bitmap.width
        val height = bitmap.height
        val pieceWidth = min(200, ceilDiv(width, 5))
        val pieceHeight = min(200, ceilDiv(height, 5))
        val xMax = ceilDiv(width, pieceWidth) - 1
        val yMax = ceilDiv(height, pieceHeight) - 1

        val resultBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(resultBitmap)

        for (y in 0..yMax) {
            for (x in 0..xMax) {
                val xDst = pieceWidth * x
                val yDst = pieceHeight * y
                val w = min(pieceWidth, width - xDst)
                val h = min(pieceHeight, height - yDst)

                val xSrc = pieceWidth * if (x == xMax || xMax <= 0) {
                    x
                } else {
                    (xMax - x + offset) % xMax
                }
                val ySrc = pieceHeight * if (y == yMax || yMax <= 0) {
                    y
                } else {
                    (yMax - y + offset) % yMax
                }

                val srcRect = Rect(xSrc, ySrc, xSrc + w, ySrc + h)
                val dstRect = Rect(xDst, yDst, xDst + w, yDst + h)
                canvas.drawBitmap(bitmap, srcRect, dstRect, null)
            }
        }

        return ByteArrayOutputStream().use { output ->
            resultBitmap.compress(Bitmap.CompressFormat.JPEG, 90, output)
            output.toByteArray()
        }
    }

    private fun ceilDiv(value: Int, divisor: Int): Int {
        return (value + (divisor - 1)) / divisor
    }

}
