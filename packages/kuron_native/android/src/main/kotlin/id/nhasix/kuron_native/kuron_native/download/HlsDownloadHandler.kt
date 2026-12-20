package id.nhasix.kuron_native.kuron_native.download

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Environment
import android.os.StatFs
import android.webkit.CookieManager
import id.nhasix.kuron_native.kuron_native.KuronNativePlugin
import id.nhasix.kuron_native.kuron_native.R
import id.nhasix.kuron_native.kuron_native.VideoPlayerActivity
import id.nhasix.kuron_native.kuron_native.VideoPlaylistSession
import id.nhasix.kuron_native.kuron_native.VideoPlaylistSessionStore
import id.nhasix.kuron_native.kuron_native.VideoStreamEntry
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor
import java.util.concurrent.Executors

internal class HlsDownloadHandler(
    private val context: Context,
    private val publisher: VideoDownloadPublisher,
    private val preflightExecutor: Executor,
) {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val jobs = ConcurrentHashMap<String, HlsJob>()
    private val states = ConcurrentHashMap<String, Map<String, Any?>>()
    // Terminal-entry timestamps for bounded retention (count cap + TTL).
    private val terminalAt = ConcurrentHashMap<String, Long>()
    // Last coalesced running emit per id: (uptimeMs, bytes).
    private val lastRunningEmit = ConcurrentHashMap<String, Pair<Long, Long>>()
    private val executor = Executors.newFixedThreadPool(2)

    private val downloader = HlsChunkDownloader(
        cacheDir = context.cacheDir,
        cookieFor = { url -> runCatching { CookieManager.getInstance().getCookie(url.toString()) }.getOrNull() },
        isMetered = { connectivity.isActiveNetworkMetered },
    )

    /**
     * Latest snapshot for [id], or null when unknown. Enforces the terminal
     * TTL on read: an expired terminal that no later publish has pruned is
     * dropped here instead of being served stale forever. A missing terminal
     * timestamp is treated as unexpired (same as KuronNativePlugin): a
     * concurrent read must never delete a fresh terminal entry.
     */
    fun status(id: String): Map<String, Any?>? {
        val entry = states[id] ?: return null
        if (isTerminal(entry)) {
            val at = terminalAt[id] ?: return entry
            if (System.currentTimeMillis() - at >= KuronNativePlugin.VIDEO_TERMINAL_TTL_MS) {
                terminalAt.remove(id)
                states.remove(id)
                lastRunningEmit.remove(id)
                return null
            }
        }
        return entry
    }

    private fun isTerminal(state: Map<String, Any?>): Boolean {
        val s = state["status"]
        return s != "running" && s != "pending"
    }

    fun cancel(call: MethodCall, result: Result) {
        val id = call.argument<String>("downloadId")
        if (id == null || jobs[id]?.cancel() != true) {
            result.success(false)
            return
        }
        states.computeIfPresent(id) { _, state ->
            if (state["status"] == "pending") state + ("status" to "cancelled") else state
        }
        result.success(true)
    }

    fun environment(call: MethodCall, result: Result) = request(result) {
        val (temp, output, shared) = space(outputDirectory(call))
        val network = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
        mapOf(
            "tempBytes" to temp,
            "outputBytes" to output,
            "sharedVolume" to shared,
            "metered" to connectivity.isActiveNetworkMetered,
            "cellular" to (network?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true),
            "legacyStorage" to (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q),
        )
    }

    fun fetchPlaylist(call: MethodCall, result: Result) = request(result) {
        val url = url(call.argument<String>("url"))
        val (finalUrl, text) = downloader.fetchPlaylist(
            url, headers(call, url), call.argument<Boolean>("unmeteredOnly") == true,
        )
        mapOf("url" to finalUrl.toString(), "playlist" to text)
    }

    fun start(call: MethodCall, result: Result) {
        val id = "hls_${UUID.randomUUID()}"
        val job = HlsJob()
        try {
            val video = url(call.argument<String>("url"))
            val audio = call.argument<String>("audioUrl")?.let(::url)
            val fileName = call.argument<String>("fileName")
                ?.takeIf { it.endsWith(".mp4", ignoreCase = true) && File(it).name == it && '\\' !in it }
                ?: throw HlsFailure("HLS_FAILED", "A valid MP4 filename is required")
            val requestHeaders = headers(call, video)
            val outputDir = outputDirectory(call)
            val unmeteredOnly = call.argument<Boolean>("unmeteredOnly") == true
            val notify = call.argument<Boolean>("notifyOnTerminal") != false
            val estimated = call.argument<Number>("estimatedBytes")?.toLong()?.takeIf { it > 0 }
            jobs[id] = job
            states[id] = status("pending", 0, estimated)
            // A restarted id must not inherit the previous terminal entry.
            terminalAt.remove(id)
            lastRunningEmit.remove(id)
            executor.execute {
                runDownload(id, job, video, audio, fileName, outputDir, requestHeaders, unmeteredOnly, estimated, notify)
            }
            result.success(id)
        } catch (error: Exception) {
            jobs.remove(id)
            states.remove(id)
            result.error((error as? HlsFailure)?.code ?: "HLS_FAILED", error.message, null)
        }
    }

    private fun runDownload(
        id: String,
        job: HlsJob,
        video: HttpUrl,
        audio: HttpUrl?,
        fileName: String,
        outputDir: File?,
        headers: HlsRequestHeaders,
        unmeteredOnly: Boolean,
        estimated: Long?,
        notify: Boolean,
    ) {
        var received = 0L
        try {
            job.check()
            val bytes = estimated ?: 0L
            if (bytes > Long.MAX_VALUE / 3) throw HlsFailure("HLS_SPACE", "Not enough storage for HLS download")
            if (outputDir != null && !outputDir.canWrite()) {
                throw HlsFailure("HLS_OUTPUT", "Cannot write to the configured download folder")
            }
            checkSpace(outputDir, bytes * 2, bytes)
            states[id] = status("running", 0, estimated)
            var outputBytes = 0L
            val uri = downloader.download(
                video, audio, headers, unmeteredOnly, job,
                checkSpace = { temp, output -> checkSpace(outputDir, temp, output) },
                onProgress = {
                    received = it
                    // Coalesce running snapshots by time/byte threshold instead
                    // of publishing every chunk — same policy as progressive.
                    val now = android.os.SystemClock.uptimeMillis()
                    val prev = lastRunningEmit[id]
                    if (prev == null ||
                        now - prev.first >= KuronNativePlugin.VIDEO_STATUS_EMIT_INTERVAL_MS ||
                        it - prev.second >= KuronNativePlugin.VIDEO_STATUS_EMIT_MIN_BYTES
                    ) {
                        states[id] = status("running", received, estimated)
                        lastRunningEmit[id] = now to it
                    }
                },
            ) { file ->
                outputBytes = file.length()
                publisher.publish(fileName, "video/mp4", "Kuron", outputDir, job::commit) { output ->
                    file.inputStream().use { input ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            job.check()
                            val count = input.read(buffer)
                            if (count < 0) break
                            output.write(buffer, 0, count)
                        }
                    }
                }
            }
            publishTerminal(id, status("successful", outputBytes, outputBytes, uri))
            if (notify) notifyTerminal(id, successful = true, publishedUri = uri, title = fileName)
        } catch (error: Exception) {
            fail(id, job, received, estimated, notify, (error as? HlsFailure)?.code ?: "HLS_FAILED")
        } catch (error: LinkageError) {
            // FFmpeg may fail to load its JNI library on an unsupported device.
            fail(id, job, received, estimated, notify, "HLS_FAILED")
        } finally {
            jobs.remove(id)
            // Ownership released: prune now instead of waiting for the next
            // publish, so TTL-expired/count-overflow idle terminals never
            // linger just because no further download starts.
            pruneTerminals()
        }
    }

    private fun fail(id: String, job: HlsJob, received: Long, estimated: Long?, notify: Boolean, code: String) {
        val cancelled = job.cancelled
        publishTerminal(
            id,
            status(
                if (cancelled) "cancelled" else "failed", received, estimated,
                errorCode = if (cancelled) null else code,
            ),
        )
        if (notify && !cancelled) notifyTerminal(id, successful = false)
    }

    /**
     * Atomically replaces the status snapshot and stamps terminal retention,
     * evicting oldest/TTL-expired idle terminals (active jobs preserved).
     * The timestamp is written BEFORE the state so a concurrent status()
     * read can never observe a terminal entry with no timestamp (which it
     * would then refuse to expire, or — worse — delete as fresh).
     */
    private fun publishTerminal(id: String, entry: Map<String, Any?>) {
        terminalAt[id] = System.currentTimeMillis()
        states[id] = entry
        lastRunningEmit.remove(id)
        pruneTerminals()
    }

    private fun pruneTerminals(nowMs: Long = System.currentTimeMillis()) {
        val active = jobs.keys + states.entries.mapNotNullTo(mutableSetOf()) { (id, state) ->
            val s = state["status"]
            if (s == "running" || s == "pending") id else null
        }
        KuronNativePlugin.selectTerminalEvictions(terminalAt, active, nowMs).forEach { evicted ->
            terminalAt.remove(evicted)
            states.remove(evicted)
            lastRunningEmit.remove(evicted)
        }
    }

    private fun status(
        status: String,
        received: Long,
        estimated: Long?,
        uri: String? = null,
        errorCode: String? = null,
    ) = mapOf(
        "status" to status, "bytesDownloaded" to received, "totalBytes" to (estimated ?: -1L),
        "reason" to if (errorCode == null) 0 else 1, "errorCode" to errorCode, "localUri" to uri,
    )

    fun dispose() {
        jobs.values.forEach { it.cancel() }
        // Let active workers release their inputs after FFmpeg acknowledges cancellation.
        executor.shutdown()
    }

    private fun headers(call: MethodCall, defaultUrl: HttpUrl) = HlsRequestHeaders(
        sourceUrl = call.argument<String>("sourceUrl")?.let(::url) ?: defaultUrl,
        referer = call.argument<String>("referer"),
        custom = call.argument<Map<String, String>>("headers").orEmpty(),
    )

    private fun url(raw: String?): HttpUrl = raw?.toHttpUrlOrNull()
        ?.takeIf { it.username.isEmpty() && it.password.isEmpty() }
        ?: throw HlsFailure("HLS_UNSUPPORTED", "Expected an HTTP or HTTPS HLS playlist")

    private fun request(result: Result, action: () -> Any) {
        preflightExecutor.execute {
            try {
                result.success(action())
            } catch (error: Exception) {
                result.error((error as? HlsFailure)?.code ?: "HLS_FAILED", "HLS request failed", null)
            }
        }
    }

    private fun outputDirectory(call: MethodCall): File? =
        call.argument<String>("outputDir")?.takeIf { it.isNotBlank() }?.let { path ->
            File(path).takeIf { it.isAbsolute && it.isDirectory }
                ?: throw HlsFailure("HLS_OUTPUT", "The configured download folder is unavailable")
        }

    @Suppress("DEPRECATION")
    private fun space(outputDir: File?): Triple<Long, Long, Boolean> {
        val root = outputDir ?: Environment.getExternalStorageDirectory()
        val temp = StatFs(context.cacheDir.absolutePath).availableBytes
        val output = StatFs(root.absolutePath).availableBytes
        val shared = runCatching { Environment.isExternalStorageEmulated(root) }.getOrDefault(false) ||
            android.system.Os.stat(context.cacheDir.absolutePath).st_dev == android.system.Os.stat(root.absolutePath).st_dev
        return Triple((temp - RESERVE).coerceAtLeast(0), (output - RESERVE).coerceAtLeast(0), shared)
    }

    private fun checkSpace(outputDir: File?, temp: Long, output: Long) {
        val (freeTemp, freeOutput, shared) = space(outputDir)
        if (temp > freeTemp || output > freeOutput ||
            (shared && output > minOf(freeTemp, freeOutput) - temp)) {
            throw HlsFailure("HLS_SPACE", "Not enough storage for HLS download")
        }
    }

    @Suppress("DEPRECATION")
    private fun notifyTerminal(
        id: String,
        successful: Boolean,
        publishedUri: String? = null,
        title: String? = null,
    ) {
        runCatching {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (!manager.areNotificationsEnabled()) return
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(NotificationChannel(
                    NOTIFICATION_CHANNEL, context.getString(R.string.hls_video_downloads),
                    NotificationManager.IMPORTANCE_DEFAULT,
                ))
                Notification.Builder(context, NOTIFICATION_CHANNEL)
            } else {
                Notification.Builder(context)
            }
            if (successful && !publishedUri.isNullOrBlank()) {
                val entry = VideoStreamEntry(
                    id = "hls-$id",
                    label = title ?: "Video",
                    url = publishedUri,
                    kind = "progressive",
                    mimeType = "video/mp4",
                )
                val token = VideoPlaylistSessionStore.put(
                    VideoPlaylistSession(
                        sources = listOf(entry),
                        selectedSourceId = entry.id,
                        fallbackPageUrl = null,
                    )
                )
                val playerIntent = Intent(context, VideoPlayerActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                    putExtra(VideoPlayerActivity.EXTRA_PLAYLIST_SESSION_TOKEN, token)
                    putExtra(VideoPlayerActivity.EXTRA_URL, publishedUri)
                    putExtra(VideoPlayerActivity.EXTRA_TITLE, title ?: "Video")
                }
                val contentIntent = PendingIntent.getActivity(
                    context,
                    id.hashCode(),
                    playerIntent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                builder.setContentIntent(contentIntent)
            }
            manager.notify(id, 0, builder
                .setSmallIcon(if (successful) android.R.drawable.stat_sys_download_done else android.R.drawable.stat_notify_error)
                .setContentTitle(context.getString(if (successful) R.string.hls_video_saved else R.string.hls_video_failed))
                .apply {
                    if (successful && !title.isNullOrBlank()) {
                        setContentText(title)
                    }
                }
                .setAutoCancel(true)
                .build())
        }.onFailure {
            android.util.Log.w("HlsDownload", "Could not post terminal notification")
        }
    }

    private companion object {
        const val RESERVE = 32L * 1024 * 1024
        const val NOTIFICATION_CHANNEL = "hls_video_downloads"
    }
}
