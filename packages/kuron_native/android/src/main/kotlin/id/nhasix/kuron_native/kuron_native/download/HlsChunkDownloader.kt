package id.nhasix.kuron_native.kuron_native.download

import com.antonkarpenko.ffmpegkit.FFmpegKit
import com.antonkarpenko.ffmpegkit.ReturnCode
import okhttp3.Call
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

internal data class HlsRequestHeaders(
    val sourceUrl: HttpUrl,
    val referer: String?,
    val custom: Map<String, String>,
)

internal class HlsJob {
    @Volatile var cancelled = false
        private set
    private var activeCall: Call? = null
    private var committed = false

    @Synchronized
    fun cancel(): Boolean {
        if (cancelled || committed) return false
        cancelled = true
        activeCall?.cancel()
        return true
    }

    fun check() {
        if (cancelled) throw InterruptedIOException("HLS download cancelled")
    }

    @Synchronized
    fun attach(call: Call?) {
        if (call != null) check()
        activeCall = call
    }

    @Synchronized
    fun commit(publish: () -> String): String {
        check()
        return publish().also { committed = true }
    }
}

internal class HlsChunkDownloader(
    private val cacheDir: File,
    private val cookieFor: (HttpUrl) -> String?,
    private val isMetered: () -> Boolean,
    private val mux: (File, File?, File, HlsJob) -> Unit = ::muxHls,
) {
    private val client = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .callTimeout(2, TimeUnit.MINUTES)
        .addNetworkInterceptor { chain ->
            val original = chain.request()
            val headers = checkNotNull(original.tag(HlsRequestHeaders::class.java))
            val request = original.newBuilder().removeHeader("Cookie")
            val sameOrigin = with(headers.sourceUrl) {
                scheme == original.url.scheme && host == original.url.host && port == original.url.port
            }
            val customCookie = headers.custom.entries.firstOrNull { it.key.equals("Cookie", true) }?.value
            val cookie = (customCookie?.takeIf { sameOrigin } ?: cookieFor(original.url))
            if (!cookie.isNullOrBlank()) request.header("Cookie", cookie)
            if (!sameOrigin) request.removeHeader("Authorization").removeHeader("Proxy-Authorization")
            chain.proceed(request.build())
        }
        .build()

    fun fetchPlaylist(
        url: HttpUrl,
        headers: HlsRequestHeaders,
        unmeteredOnly: Boolean,
        job: HlsJob = HlsJob(),
    ): Pair<HttpUrl, String> = request(url, headers, unmeteredOnly, job) { response ->
        val source = response.body.source()
        if (source.request(MAX_PLAYLIST_BYTES + 1)) {
            throw HlsFailure("HLS_UNSUPPORTED", "HLS playlist exceeds the size limit")
        }
        response.request.url to source.readUtf8()
    }

    fun download(
        videoUrl: HttpUrl,
        audioUrl: HttpUrl?,
        headers: HlsRequestHeaders,
        unmeteredOnly: Boolean,
        job: HlsJob,
        checkSpace: (temp: Long, output: Long) -> Unit,
        onProgress: (Long) -> Unit,
        publish: (File) -> String,
    ): String {
        fun media(url: HttpUrl): HlsMediaPlaylist {
            val (finalUrl, text) = fetchPlaylist(url, headers, unmeteredOnly, job)
            return HlsMediaPlaylist.parse(text, finalUrl)
        }

        val video = media(videoUrl)
        val audio = audioUrl?.let(::media)
        val work = File(cacheDir, "kuron-hls-${UUID.randomUUID()}")
        if (!work.mkdir()) throw IOException("Cannot create HLS workspace")
        try {
            var downloaded = 0L
            fun write(playlist: HlsMediaPlaylist, name: String): File =
                localize(playlist, work, name, headers, unmeteredOnly, job, checkSpace) { bytes ->
                    downloaded += bytes
                    onProgress(downloaded)
                }

            val videoFile = write(video, "video")
            val audioFile = audio?.let { write(it, "audio") }
            job.check()
            // Input slices are already on disk. Leave space for muxing and publication.
            checkSpace(downloaded, downloaded)
            val output = File(work, "output.mp4")
            mux(videoFile, audioFile, output, job)
            job.check()
            if (output.length() == 0L) throw HlsFailure("HLS_FAILED", "HLS mux produced no output")
            checkSpace(0L, output.length())
            return publish(output)
        } finally {
            work.deleteRecursively()
        }
    }

    private fun localize(
        playlist: HlsMediaPlaylist,
        directory: File,
        name: String,
        headers: HlsRequestHeaders,
        unmeteredOnly: Boolean,
        job: HlsJob,
        checkSpace: (Long, Long) -> Unit,
        onProgress: (Long) -> Unit,
    ): File {
        val maps = mutableMapOf<HlsResource, String>()
        var hasMap = false
        fun save(resource: HlsResource, filename: String) {
            val output = File(directory, filename)
            val bytes = fetchSegment(resource, output, headers, unmeteredOnly, job, checkSpace)
            onProgress(bytes)
        }

        val local = File(directory, "$name.m3u8")
        local.bufferedWriter().use { writer ->
            writer.appendLine("#EXTM3U")
            for ((index, part) in playlist.parts.withIndex()) {
                job.check()
                when (part) {
                    is HlsPart.Tag -> writer.appendLine(part.line)
                    is HlsPart.Map -> {
                        hasMap = true
                        val file = maps.getOrPut(part.resource) {
                            "$name-init-$index.mp4".also { save(part.resource, it) }
                        }
                        writer.appendLine("#EXT-X-MAP:URI=\"$file\"")
                    }
                    is HlsPart.Segment -> {
                        val extension = if (hasMap) "m4s" else {
                            part.resource.url.pathSegments.last().substringAfterLast('.', "")
                                .lowercase().takeIf { it in MEDIA_EXTENSIONS } ?: "ts"
                        }
                        val file = "$name-$index.$extension"
                        save(part.resource, file)
                        writer.appendLine("#EXTINF:${part.duration},")
                        writer.appendLine(file)
                    }
                }
            }
            writer.appendLine("#EXT-X-ENDLIST")
        }
        return local
    }

    private fun fetchSegment(
        resource: HlsResource,
        output: File,
        headers: HlsRequestHeaders,
        unmeteredOnly: Boolean,
        job: HlsJob,
        checkSpace: (Long, Long) -> Unit,
    ): Long {
        for (attempt in 1..SEGMENT_ATTEMPTS) {
            try {
                return request(resource.url, headers, unmeteredOnly, job, resource.range) { response ->
                    writeSlice(response, resource.range, output, job, checkSpace)
                }
            } catch (error: IOException) {
                output.delete()
                job.check()
                if (error is HlsFailure || attempt == SEGMENT_ATTEMPTS) throw error
                Thread.sleep(250L * attempt)
            }
        }
        error("Unreachable segment retry")
    }

    private fun writeSlice(
        response: Response,
        range: HlsByteRange?,
        output: File,
        job: HlsJob,
        checkSpace: (Long, Long) -> Unit,
    ): Long {
        val body = response.body
        val length = range?.length ?: body.contentLength().takeIf { it >= 0 }
        checkSpace(length ?: 0, 0)
        return body.byteStream().use { input ->
            if (range != null) {
                if (response.code == 206) {
                    val expected = "bytes ${range.offset}-${range.end}/"
                    if (!response.header("Content-Range").orEmpty().startsWith(expected)) {
                        throw IOException("Invalid HLS Content-Range")
                    }
                } else {
                    // Some origins return the full object for Range requests.
                    var remaining = range.offset
                    while (remaining > 0) {
                        job.check()
                        val skipped = input.skip(minOf(remaining, SPACE_CHECK_INTERVAL))
                        if (skipped > 0) remaining -= skipped
                        else if (input.read() == -1) throw IOException("Truncated HLS byte range")
                        else remaining--
                    }
                }
            } else if (response.code == 206) {
                throw IOException("Unexpected partial HLS segment")
            }

            output.outputStream().buffered().use { sink ->
                val buffer = ByteArray(64 * 1024)
                var bytes = 0L
                var nextSpaceCheck = 0L
                while (length == null || bytes < length) {
                    job.check()
                    val count = minOf(buffer.size.toLong(), length?.minus(bytes) ?: Long.MAX_VALUE).toInt()
                    val read = input.read(buffer, 0, count)
                    if (read == -1) break
                    if (bytes >= nextSpaceCheck) {
                        checkSpace(read.toLong(), 0)
                        nextSpaceCheck = bytes + SPACE_CHECK_INTERVAL
                    }
                    sink.write(buffer, 0, read)
                    bytes += read
                }
                if (bytes == 0L || (length != null && bytes != length)) {
                    throw IOException("Truncated HLS segment")
                }
                bytes
            }
        }
    }

    private fun <T> request(
        url: HttpUrl,
        headers: HlsRequestHeaders,
        unmeteredOnly: Boolean,
        job: HlsJob,
        range: HlsByteRange? = null,
        read: (Response) -> T,
    ): T {
        job.check()
        if (unmeteredOnly && isMetered()) {
            throw HlsFailure("HLS_METERED", "An unmetered connection is required")
        }
        val builder = Request.Builder().url(url)
            .tag(HlsRequestHeaders::class.java, headers)
            .header("User-Agent", DEFAULT_USER_AGENT)
        headers.referer?.takeIf { it.isNotBlank() }?.let { builder.header("Referer", it) }
        for ((key, value) in headers.custom) {
            if (key.lowercase() !in MANAGED_HEADERS) builder.header(key, value)
        }
        if (range != null) {
            builder.header("Range", "bytes=${range.offset}-${range.end}")
            builder.header("Accept-Encoding", "identity")
        }
        val call = client.newCall(builder.build())
        job.attach(call)
        try {
            return call.execute().use { response ->
                if (!response.isSuccessful) {
                    val message = "HLS request failed (HTTP ${response.code})"
                    if (response.code >= 500 || response.code == 408 || response.code == 429) {
                        throw IOException(message)
                    }
                    throw HlsFailure("HLS_FAILED", message)
                }
                read(response)
            }
        } finally {
            job.attach(null)
        }
    }

    private companion object {
        const val MAX_PLAYLIST_BYTES = 2L * 1024 * 1024
        const val SPACE_CHECK_INTERVAL = 4L * 1024 * 1024
        const val SEGMENT_ATTEMPTS = 3
        const val DEFAULT_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Mobile Safari/537.36"
        val MANAGED_HEADERS = setOf("cookie", "host", "range", "accept-encoding", "connection", "content-length", "transfer-encoding")
        val MEDIA_EXTENSIONS = setOf("ts", "m4s", "mp4", "m4a", "aac", "mp3", "ac3", "ec3")
    }
}

private fun muxHls(video: File, audio: File?, output: File, job: HlsJob) {
    fun input(file: File): List<String> = listOf(
        "-protocol_whitelist", "file", "-allowed_extensions", "ALL",
        "-f", "hls", "-i", file.absolutePath,
    )
    val args = listOf("-nostdin", "-v", "error", "-xerror", "-y") +
        input(video) + (audio?.let(::input) ?: emptyList()) +
        listOf("-map", "0:v:0", "-map", if (audio == null) "0:a:0?" else "1:a:0") +
        listOf("-c", "copy", "-movflags", "+faststart", output.absolutePath)

    val completed = CountDownLatch(1)
    job.check()
    val session = FFmpegKit.executeWithArgumentsAsync(args.toTypedArray()) { completed.countDown() }
    // Cancellation may arrive before FFmpeg starts executing the queued session.
    while (!completed.await(100, TimeUnit.MILLISECONDS)) {
        if (job.cancelled) FFmpegKit.cancel(session.sessionId)
    }
    job.check()
    if (!ReturnCode.isSuccess(session.returnCode)) {
        throw HlsFailure("HLS_FAILED", "HLS stream copy to MP4 failed")
    }
}
