package id.nhasix.kuron_native.kuron_native

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.graphics.drawable.AnimatedImageDrawable
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.util.LruCache
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import io.flutter.plugin.platform.PlatformView
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Request

private const val TAG = "KuronNativeWebP"

/**
 * Native Android view that renders animated WebP using [AnimatedImageDrawable] (API 28+).
 *
 * Android's [AnimatedImageDrawable] runs on the RenderThread, completely decoupled from
 * Flutter's raster/UI threads. This eliminates the jank caused by libwebp decoding 45+
 * frames × 1416×1608 px on Flutter's CPU raster thread.
 *
 * ## Caching
 * Decoded [AnimatedImageDrawable] instances are stored in a static [LruCache] so that
 * scroll-back in a continuous-scroll ListView doesn't require re-decoding from disk.
 *
 * ## Loading strategy (fast-path first)
 * 1. LruCache hit → reuse decoded drawable instantly (no I/O, no decode).
 * 2. If `filePath` creation param is provided **and the file exists**, load from disk.
 * 3. Otherwise fall back to downloading from `url`.
 *
 * ## Target-size optimisation
 * When `targetWidth` creation param is provided, [ImageDecoder.setTargetSize] scales
 * the decode output to match the display viewport, cutting memory ~75% and decode time
 * ~3-4× for large originals (e.g. 1416×1608 → ~500×568).
 *
 * API < 28 fallback: decodes first frame only via [BitmapFactory].
 */
@SuppressLint("ViewConstructor")
class AnimatedWebPView(
    private val context: Context,
    id: Int,
    args: Any?,
) : PlatformView {

    companion object {
        @Volatile
        var httpClient: OkHttpClient? = null

        private val drawableCache = LruCache<String, AnimatedImageDrawable>(6)

        private val failedAnimatedDecodeKeys = mutableSetOf<String>()

        private const val MAX_FAILED_KEYS = 500

        // Bounded decode pool: concurrent animated decodes (each up to
        // several full-res frames in memory) can never exceed 4 workers, and
        // queued loads for a disposed/superseded view are skipped via epoch.
        // The queue itself is capped so a bind burst cannot pin unbounded
        // Runnables; overflow rejects (AbortPolicy) and the submitter drops
        // the load with a log instead of queuing forever.
        internal const val MAX_DECODE_QUEUE = 64

        internal fun newBoundedDecodeExecutor(): java.util.concurrent.ThreadPoolExecutor =
            java.util.concurrent.ThreadPoolExecutor(
                4,
                4,
                60L,
                java.util.concurrent.TimeUnit.SECONDS,
                java.util.concurrent.LinkedBlockingQueue(MAX_DECODE_QUEUE),
            )

        private val decodeExecutor = newBoundedDecodeExecutor()

        fun rememberFailedKey(key: String) {
            failedAnimatedDecodeKeys.add(key)
            while (failedAnimatedDecodeKeys.size > MAX_FAILED_KEYS) {
                val it = failedAnimatedDecodeKeys.iterator()
                if (it.hasNext()) {
                    it.next()
                    it.remove()
                } else {
                    break
                }
            }
        }

        fun clearCaches() {
            drawableCache.evictAll()
            failedAnimatedDecodeKeys.clear()
            Log.i(TAG, "Cleared native animated WebP caches")
        }
    }

    private val container = FrameLayout(context).also {
        it.layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
    }

    private val imageView = FrameThrottledImageView(context).apply {
        scaleType = ImageView.ScaleType.FIT_CENTER
        layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        )
    }

    @Volatile
    private var disposed = false
    @Volatile
    private var activeCall: Call? = null
    private val loadEpoch = java.util.concurrent.atomic.AtomicInteger(0)
    private var animatedDrawable: AnimatedImageDrawable? = null

    // Every Runnable submitted for this view; dispose() dequeues the ones
    // still waiting so a dead view holds no queue slots after teardown.
    private val pendingLoads =
        java.util.Collections.synchronizedSet(mutableSetOf<Runnable>())

    /** Cache key: prefer URL (unique per image) over file path. */
    private val cacheKey: String?

    /** Target decode width in px (viewport × devicePixelRatio). null = full resolution. */
    private val targetWidth: Int?

    init {
        container.addView(imageView)

        val params = args as? Map<*, *>
        val url = params?.get("url") as? String
        val filePath = params?.get("filePath") as? String
        val staticOnly = params?.get("staticOnly") == true
        targetWidth = (params?.get("targetWidth") as? Number)?.toInt()
        val grayscale = params?.get("grayscale") == true

        if (grayscale) {
            val cm = android.graphics.ColorMatrix().apply { setSaturation(0f) }
            imageView.colorFilter = android.graphics.ColorMatrixColorFilter(cm)
        }

        @Suppress("UNCHECKED_CAST")
        val headers: Map<String, String> = (params?.get("headers") as? Map<*, *>)
            ?.entries
            ?.associate { (k, v) -> k.toString() to v.toString() }
            ?: emptyMap()

        cacheKey = buildCacheKey(
            url = url,
            filePath = filePath,
            pageNumber = (params?.get("pageNumber") as? Number)?.toInt(),
        )

        val shouldSkipAnimatedDecode = cacheKey?.let { failedAnimatedDecodeKeys.contains(it) } == true

        // 1️⃣ LruCache check — instant, no I/O, no decode
        val cached = if (!shouldSkipAnimatedDecode) cacheKey?.let { drawableCache.get(it) } else null
        if (cached != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            Log.i(TAG, "Cache HIT: ${cacheKey?.takeLast(40)}")
            animatedDrawable = cached
            cached.repeatCount = AnimatedImageDrawable.REPEAT_INFINITE
            imageView.setImageDrawable(cached)
            cached.start()
        } else {
            // 2️⃣ Disk / network path
            when {
                //  staticOnly → native BitmapFactory, no animated decode
                staticOnly && !filePath.isNullOrEmpty() -> {
                    Log.i(TAG, "Static native render: $filePath")
                    renderStaticBitmapFromFile(File(filePath))
                }
                !filePath.isNullOrEmpty() -> {
                    Log.i(TAG, "Loading from disk cache: $filePath")
                    var renderedStaticFromKnownFailure = false
                    if (shouldSkipAnimatedDecode) {
                        renderedStaticFromKnownFailure = renderStaticBitmapFromFile(File(filePath))
                        if (renderedStaticFromKnownFailure) {
                            Log.i(TAG, "Skipping animated decode (known unsupported), rendered static from disk")
                        }
                    }
                    if (!renderedStaticFromKnownFailure) {
                        loadFromFile(File(filePath), fallbackUrl = url, fallbackHeaders = headers)
                    }
                }
                url != null -> {
                    Log.i(TAG, "Downloading from network: $url")
                    loadAsync(url, headers)
                }
                else -> Log.w(TAG, "No url or filePath provided")
            }
        }
    }

    /**
     * Submits [work] to the bounded decode pool, tracking it so dispose() can
     * dequeue it. Add-to-set and executor submit happen under the SAME
     * pendingLoads guard, checking `!disposed && epoch` matches: dispose()
     * drains under this lock, so it can neither slip between add and submit
     * (leaving a dead-view task occupying a queue slot) nor let a superseded
     * epoch enqueue behind the drain. [epoch] is the loadEpoch value captured
     * by the caller when the load was requested.
     */
    private fun submitLoad(epoch: Int, work: () -> Unit) {
        lateinit var runnable: Runnable
        runnable = Runnable {
            try {
                work()
            } finally {
                synchronized(pendingLoads) {
                    pendingLoads.remove(runnable)
                }
            }
        }
        synchronized(pendingLoads) {
            if (disposed || epoch != loadEpoch.get()) return
            pendingLoads.add(runnable)
            try {
                decodeExecutor.execute(runnable)
            } catch (e: java.util.concurrent.RejectedExecutionException) {
                pendingLoads.remove(runnable)
                Log.w(
                    TAG,
                    "decode queue saturated " +
                        "(${decodeExecutor.queue.size}/${MAX_DECODE_QUEUE}), dropping load",
                )
            }
        }
    }

    /** Loads from [file] (disk cache); falls back to network if file is missing/corrupt. */
    private fun loadFromFile(
        file: File,
        fallbackUrl: String? = null,
        fallbackHeaders: Map<String, String> = emptyMap(),
    ) {
        val epoch = loadEpoch.incrementAndGet()
        submitLoad(epoch) {
            try {
                // Disposed/superseded check first: no file lookup, no decode,
                // no network fallback for a view that is already gone.
                if (disposed || epoch != loadEpoch.get()) return@submitLoad
                if (!file.exists()) {
                    Log.w(TAG, "Cache file not found: ${file.path}")
                    // Re-check before enqueueing the fallback: dispose() may
                    // have drained the queue while the lookup above ran.
                    if (disposed || epoch != loadEpoch.get()) return@submitLoad
                    if (shouldFallbackToNetwork(fallbackUrl)) {
                        Log.i(TAG, "Falling back to network: $fallbackUrl")
                        loadAsync(fallbackUrl!!, fallbackHeaders)
                    } else if (!fallbackUrl.isNullOrEmpty()) {
                        Log.w(TAG, "Skipping network fallback for non-http URL: $fallbackUrl")
                    }
                    return@submitLoad
                }
                if (disposed || epoch != loadEpoch.get()) return@submitLoad
                Log.i(
                    TAG,
                    "Decoding from disk source: ${file.path} (${file.length()} bytes)",
                )
                renderFile(file)
            } catch (e: Exception) {
                Log.e(TAG, "loadFromFile failed: ${e.message}")
                cacheKey?.let {
                    if (isLikelyAvifSource(it)) {
                        rememberFailedKey(it)
                    }
                }
                // Some OEM decoders fail to create AnimatedImageDrawable for
                // valid AVIF sequences. Fall back to a static first frame
                // from the same local cache file before retrying network.
                if (renderStaticBitmapFromFile(file)) {
                    Log.w(TAG, "Rendered static fallback from disk after animated decode failure")
                    return@submitLoad
                }
                // Same re-check: never enqueue a network retry for a dead view.
                if (disposed || epoch != loadEpoch.get()) return@submitLoad
                if (shouldFallbackToNetwork(fallbackUrl)) {
                    Log.i(TAG, "Falling back to network after error: $fallbackUrl")
                    loadAsync(fallbackUrl!!, fallbackHeaders)
                } else if (!fallbackUrl.isNullOrEmpty()) {
                    Log.w(TAG, "Skipping network fallback for non-http URL: $fallbackUrl")
                }
            }
        }
    }

    private fun shouldFallbackToNetwork(url: String?): Boolean {
        if (url.isNullOrBlank()) return false
        return url.startsWith("http://", ignoreCase = true) ||
            url.startsWith("https://", ignoreCase = true)
    }

    private fun buildCacheKey(
        url: String?,
        filePath: String?,
        pageNumber: Int?,
    ): String? {
        val base = url ?: filePath ?: return null
        return if (pageNumber != null) "${base}_${pageNumber}" else base
    }

    private fun isLikelyAvifSource(source: String): Boolean {
        val lowered = source.lowercase()
        val noQuery = lowered.substringBefore('?')
        return noQuery.endsWith(".avif")
    }

    /**
     * Applies the viewport target plus hard side/pixel caps on every ImageDecoder
     * decode path, so one extreme-dimension frame cannot exhaust the heap.
     * No-op when the source is already within all bounds.
     */
    private fun applyDecodeBounds(decoder: ImageDecoder, info: ImageDecoder.ImageInfo) {
        val (w, h) = WebPPreviewIO.computeBoundedDecodeSize(
            info.size.width,
            info.size.height,
            targetWidth,
            KuronNativePlugin.MAX_WEBP_PREVIEW_PIXELS,
            KuronNativePlugin.MAX_WEBP_DECODE_SIDE,
        )
        if (w != info.size.width || h != info.size.height) {
            decoder.setTargetSize(w, h)
            Log.i(
                TAG,
                "Decode targetSize: ${w}×${h} " +
                    "(original: ${info.size.width}×${info.size.height})",
            )
        }
    }

    private fun loadAsync(url: String, headers: Map<String, String>) {
        val epoch = loadEpoch.incrementAndGet()
        submitLoad(epoch) {
            var downloadedBytes: ByteArray? = null
            try {
                // Disposed/superseded check before the network fetch: a dead
                // view never opens a socket it cannot use.
                if (disposed || epoch != loadEpoch.get()) return@submitLoad
                downloadedBytes = fetchBytes(url, headers)
                if (disposed || epoch != loadEpoch.get()) return@submitLoad
                renderBytes(downloadedBytes)
            } catch (e: Exception) {
                cacheKey?.let {
                    if (isLikelyAvifSource(it)) {
                        rememberFailedKey(it)
                    }
                }
                if (renderStaticBitmapFromBytes(downloadedBytes)) {
                    Log.w(TAG, "Rendered static fallback from network bytes after animated decode failure")
                    return@submitLoad
                }
                // Silently swallow – Flutter's ExtendedImage error UI is shown on top
                // if this widget never renders.
                Log.e(TAG, "loadAsync failed: ${e.message}")
            }
        }
    }

    /** Decodes directly from [file] to avoid copying very large offline WebP files into memory. */
    private fun renderFile(file: File) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val drawable = try {
                val source = ImageDecoder.createSource(file)
                ImageDecoder.decodeDrawable(source) { decoder, info, _ ->
                    applyDecodeBounds(decoder, info)
                }
            } catch (hardwareE: Exception) {
                // Hardware HEIF/AV1 decoder failed (e.g. OEM codec bug for tiled AVIF).
                // Retry with software allocator — slower but bypasses broken HW driver.
                Log.w(TAG, "Hardware decode failed (${hardwareE.message}), retrying with software allocator")
                val source2 = ImageDecoder.createSource(file)
                ImageDecoder.decodeDrawable(source2) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    applyDecodeBounds(decoder, info)
                }
            }

            if (drawable is AnimatedImageDrawable) {
                cacheKey?.let { key ->
                    drawableCache.put(key, drawable)
                    Log.i(TAG, "Cached decoded drawable: ${key.takeLast(40)}")
                }
            }

            imageView.post {
                if (disposed) return@post
                if (drawable is AnimatedImageDrawable) {
                    drawable.repeatCount = AnimatedImageDrawable.REPEAT_INFINITE
                    animatedDrawable = drawable
                    Log.i(TAG, "AnimatedImageDrawable started (API ${Build.VERSION.SDK_INT})")
                } else {
                    Log.i(TAG, "Non-animated drawable rendered (API ${Build.VERSION.SDK_INT})")
                }
                imageView.setImageDrawable(drawable)
                (drawable as? AnimatedImageDrawable)?.start()
            }
        } else {
            val bitmap = BitmapFactory.decodeFile(file.absolutePath)
            imageView.post {
                if (disposed) return@post
                imageView.setImageBitmap(bitmap)
            }
        }
    }

    /** Decodes [bytes] and sets the image on the [ImageView] on the main thread. */
    private fun renderBytes(bytes: ByteArray) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                // API 28+: full animated decode via ImageDecoder.
                // Try hardware first; on failure retry with software allocator to bypass
                // OEM codec bugs (e.g. tiled AVIF crashing hardware HeifDecoder).
                val drawable = try {
                    val source = ImageDecoder.createSource(ByteBuffer.wrap(bytes))
                    ImageDecoder.decodeDrawable(source) { decoder, info, _ ->
                        // Target-size optimisation + hard side/pixel caps: decode at
                        // viewport resolution instead of full original (e.g. 1416×1608 →
                        // ~500×568), cutting per-frame RGBA memory and decode time.
                        applyDecodeBounds(decoder, info)
                    }
                } catch (hardwareE: Exception) {
                    Log.w(TAG, "renderBytes hardware decode failed (${hardwareE.message}), retrying with software allocator")
                    val source2 = ImageDecoder.createSource(ByteBuffer.wrap(bytes))
                    ImageDecoder.decodeDrawable(source2) { decoder, info, _ ->
                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                        applyDecodeBounds(decoder, info)
                    }
                }

                // Cache decoded drawable immediately (before posting to main thread)
                if (drawable is AnimatedImageDrawable) {
                    cacheKey?.let { key ->
                        drawableCache.put(key, drawable)
                        Log.i(TAG, "Cached decoded drawable: ${key.takeLast(40)}")
                    }
                }

                imageView.post {
                    if (disposed) return@post
                    if (drawable is AnimatedImageDrawable) {
                        drawable.repeatCount = AnimatedImageDrawable.REPEAT_INFINITE
                        animatedDrawable = drawable
                        Log.i(TAG, "AnimatedImageDrawable started (API ${Build.VERSION.SDK_INT})")
                    } else {
                        Log.i(TAG, "Non-animated drawable rendered (API ${Build.VERSION.SDK_INT})")
                    }
                    imageView.setImageDrawable(drawable)
                    (drawable as? AnimatedImageDrawable)?.start()
                }
            } catch (e: Exception) {
                Log.e(TAG, "renderBytes animated decode failed: ${e.message}")
                if (!renderStaticBitmapFromBytes(bytes)) {
                    throw e
                }
            }
        } else {
            // API < 28: static first-frame fallback via BitmapFactory
            Log.i(TAG, "API ${Build.VERSION.SDK_INT} < 28: static first-frame fallback")
            val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            imageView.post {
                if (disposed) return@post
                imageView.setImageBitmap(bitmap)
            }
        }
    }

    /** Downloads raw bytes from [url] respecting optional [headers]. */
    @Throws(Exception::class)
    private fun fetchBytes(url: String, headers: Map<String, String>): ByteArray {
        val client = httpClient
            ?: throw IOException("OkHttpClient not initialized")
        val requestBuilder = Request.Builder().url(url)
        headers.forEach { (k, v) -> requestBuilder.header(k, v) }

        if (disposed) throw IOException("disposed before fetch started")

        val call = client.newCall(requestBuilder.build())
        activeCall = call
        if (disposed) {
            call.cancel()
            activeCall = null
            throw IOException("disposed before fetch started")
        }
        return try {
            val response = call.execute()
            if (!response.isSuccessful) {
                response.close()
                throw IOException("HTTP ${response.code}")
            }
            val body = response.body
            if (body == null) {
                response.close()
                throw IOException("Empty response body")
            }
            try {
                // Never buffer an unbounded network body: native playback can run
                // on up to four workers, so cap at the same 32 MiB used by the
                // preview path and close the source stream on every outcome.
                return WebPPreviewIO.readBounded(
                    body.byteStream(),
                    KuronNativePlugin.MAX_WEBP_PREVIEW_BYTES,
                )
            } finally {
                response.close()
            }
        } finally {
            activeCall = null
        }
    }

    private fun renderStaticBitmapFromFile(file: File): Boolean {
        return try {
            val bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                // Try software allocator first (static fallback path is already a last resort;
                // software is safer than hardware for OEM codec bugs on tiled AVIF files).
                try {
                    val source = ImageDecoder.createSource(file)
                    ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                        applyDecodeBounds(decoder, info)
                    }
                } catch (e: Exception) {
                    // Absolute last resort: BitmapFactory (different code path, may succeed
                    // where ImageDecoder fails for certain AVIF encodings).
                    Log.w(TAG, "ImageDecoder static decode failed (${e.message}), trying BitmapFactory")
                    BitmapFactory.decodeFile(file.absolutePath)
                }
            } else {
                BitmapFactory.decodeFile(file.absolutePath)
            } ?: return false

            imageView.post {
                if (disposed) return@post
                imageView.setImageBitmap(bitmap)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun renderStaticBitmapFromBytes(bytes: ByteArray?): Boolean {
        if (bytes == null || bytes.isEmpty()) return false
        return try {
            val bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                try {
                    val source = ImageDecoder.createSource(ByteBuffer.wrap(bytes))
                    ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                        applyDecodeBounds(decoder, info)
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "ImageDecoder bytes static decode failed (${e.message}), trying BitmapFactory")
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                }
            } else {
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            } ?: return false

            imageView.post {
                if (disposed) return@post
                imageView.setImageBitmap(bitmap)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun getView(): View = container

    override fun dispose() {
        disposed = true
        // Supersede any load still queued on decodeExecutor so it skips
        // decode + post instead of rendering into a dead view, and dequeue
        // the ones that never started so no dead-view task lingers.
        // The copy/drain holds the pendingLoads lock throughout: submitLoad
        // mutates the same set, so an unlocked toList() could throw
        // ConcurrentModificationException before cleanup below runs.
        loadEpoch.incrementAndGet()
        val queued: List<Runnable>
        synchronized(pendingLoads) {
            queued = pendingLoads.toList()
            pendingLoads.clear()
        }
        for (task in queued) {
            decodeExecutor.remove(task)
        }
        activeCall?.cancel()
        activeCall = null
        animatedDrawable?.stop()
        imageView.setImageDrawable(null)
        animatedDrawable = null
    }
}

/**
 * [ImageView] subclass that throttles drawable-triggered invalidations to ~30 fps.
 *
 * [AnimatedImageDrawable] calls [invalidateDrawable] on every frame advance at the
 * animation's native frame rate. Inside a Flutter [PlatformView] (Hybrid Composition),
 * each invalidation forces the Flutter compositor to re-composite the entire window,
 * flooding the SurfaceView's [BLASTBufferQueue] with:
 *   `Can't acquire next buffer. Already acquired max frames 4`
 *
 * By capping drawable invalidations at ~30 fps, we keep animations smooth while
 * preventing buffer queue exhaustion. Non-drawable invalidations (layout, visibility)
 * are not throttled.
 */
private class FrameThrottledImageView(context: Context) : ImageView(context) {
    private var lastDrawableInvalidateMs = 0L

    override fun invalidateDrawable(dr: Drawable) {
        val now = SystemClock.uptimeMillis()
        if (now - lastDrawableInvalidateMs >= FRAME_INTERVAL_MS) {
            lastDrawableInvalidateMs = now
            super.invalidateDrawable(dr)
        }
        // Frames arriving faster than the cap are silently dropped.
        // AnimatedImageDrawable advances internally regardless, so the
        // next capped frame will show the latest decoded frame.
    }

    companion object {
        /** ~30 fps cap — smooth enough for animated WebP, gentle on buffer queue. */
        private const val FRAME_INTERVAL_MS = 33L
    }
}
