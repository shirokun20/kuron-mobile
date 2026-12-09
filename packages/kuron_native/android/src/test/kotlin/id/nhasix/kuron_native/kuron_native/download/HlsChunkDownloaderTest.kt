package id.nhasix.kuron_native.kuron_native.download

import okhttp3.HttpUrl.Companion.toHttpUrl
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class HlsChunkDownloaderTest {
    @Test
    fun followsRedirectsRetriesSlicesAndMuxesAlternateAudio() = withServer { server, cache ->
        val attempts = AtomicInteger()
        val requestHeaders = ConcurrentLinkedQueue<List<String?>>()
        server.createContext("/first") {
            it.responseHeaders.put("Location", "/vod/video.m3u8")
            it.respond(302)
        }
        server.createContext("/vod/video.m3u8") {
            it.respond(200, """
                #EXTM3U
                #EXT-X-VERSION:7
                #EXT-X-TARGETDURATION:10
                #EXT-X-MAP:URI="init,custom.bin",BYTERANGE="3@1"
                #EXTINF:10,
                #EXT-X-BYTERANGE:4@5
                segment.bin
                #EXT-X-ENDLIST
            """.trimIndent())
        }
        server.createContext("/vod/init,custom.bin") {
            requestHeaders.add(it.savedHeaders())
            // Exercise origins that ignore Range and return the complete object.
            it.respond(200, "01234567")
        }
        server.createContext("/vod/segment.bin") {
            requestHeaders.add(it.savedHeaders())
            if (attempts.incrementAndGet() == 1) {
                it.respond(503)
            } else {
                it.responseHeaders.put("Content-Range", "bytes 5-8/10")
                it.respond(206, "5678")
            }
        }
        server.createContext("/audio.m3u8") { it.respond(200, media("audio.aac")) }
        server.createContext("/audio.aac") {
            requestHeaders.add(it.savedHeaders())
            it.respond(200, "audio")
        }
        val video = server.url("/first").toHttpUrl()
        val downloader = HlsChunkDownloader(cache, { "session=ok" }, { false }) { media, audio, output, _ ->
            assertEquals("123", media.resolveSibling("video-init-2.mp4").readText())
            assertTrue(media.readText().contains("#EXT-X-MAP:URI=\"video-init-2.mp4\""))
            assertEquals("5678", media.resolveSibling("video-3.m4s").readText())
            assertEquals("audio", checkNotNull(audio).resolveSibling("audio-1.aac").readText())
            output.writeText("muxed")
        }
        val progress = mutableListOf<Long>()
        val job = HlsJob()
        val result = downloader.download(
            video, server.url("/audio.m3u8").toHttpUrl(),
            HlsRequestHeaders(video, "https://test.example/watch", mapOf("User-Agent" to "test", "X-Test" to "value")),
            false, job, checkSpace = { _, _ -> }, onProgress = progress::add,
        ) {
            assertEquals("muxed", it.readText())
            job.commit { "content://saved" }
        }
        assertEquals("content://saved", result)
        assertEquals(listOf(3L, 7L, 12L), progress)
        assertEquals(listOf("bytes=1-3", "bytes=5-8", "bytes=5-8", null), requestHeaders.map { it.last() })
        requestHeaders.forEach {
            assertEquals(listOf("https://test.example/watch", "test", "value", "session=ok"), it.dropLast(1))
        }
        assertTrue(cache.listFiles().orEmpty().isEmpty())
    }

    @Test
    fun retriesAreBoundedAndFailureCleansPreviouslyDownloadedSegments() = withServer { server, cache ->
        val attempts = AtomicInteger()
        server.createContext("/video") { it.respond(200, media("one.ts", "two.ts")) }
        server.createContext("/one.ts") { it.respond(200, "one") }
        server.createContext("/two.ts") {
            attempts.incrementAndGet()
            it.respond(503)
        }
        val video = server.url("/video").toHttpUrl()
        val downloader = HlsChunkDownloader(cache, { null }, { false }) { _, _, _, _ ->
            error("Partial input reached muxing")
        }
        assertFailsWith<IOException> {
            downloader.download(video, null, HlsRequestHeaders(video, null, emptyMap()), false,
                HlsJob(), checkSpace = { _, _ -> }, onProgress = {}) {
                error("Partial input reached publication")
            }
        }
        assertEquals(3, attempts.get())
        assertTrue(cache.listFiles().orEmpty().isEmpty())
    }

    @Test
    fun cancellationAfterFirstSegmentCleansWorkspaceAndSkipsPublication() = withServer { server, cache ->
        val secondRequests = AtomicInteger()
        server.createContext("/video") { it.respond(200, media("one.ts", "two.ts")) }
        server.createContext("/one.ts") { it.respond(200, "one") }
        server.createContext("/two.ts") {
            secondRequests.incrementAndGet()
            it.respond(200, "two")
        }
        val video = server.url("/video").toHttpUrl()
        val job = HlsJob()
        val downloader = HlsChunkDownloader(cache, { null }, { false }) { _, _, _, _ ->
            error("Cancelled input reached muxing")
        }
        assertFailsWith<InterruptedIOException> {
            downloader.download(video, null, HlsRequestHeaders(video, null, emptyMap()), false,
                job, checkSpace = { _, _ -> }, onProgress = { assertTrue(job.cancel()) }) {
                error("Cancelled input reached publication")
            }
        }
        assertEquals(0, secondRequests.get())
        assertTrue(cache.listFiles().orEmpty().isEmpty())
    }

    private fun media(vararg names: String) = buildString {
        appendLine("#EXTM3U")
        appendLine("#EXT-X-TARGETDURATION:10")
        names.forEach {
            appendLine("#EXTINF:10,")
            appendLine(it)
        }
        appendLine("#EXT-X-ENDLIST")
    }

    private fun withServer(run: (FixtureServer, File) -> Unit) {
        val cache = Files.createTempDirectory("kuron-hls-test-").toFile()
        try {
            FixtureServer().use { run(it, cache) }
        } finally {
            cache.deleteRecursively()
        }
    }

    private class FixtureServer : AutoCloseable {
        private val socket = ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))
        private val routes = java.util.concurrent.ConcurrentHashMap<String, (Exchange) -> Unit>()
        private val worker = thread(isDaemon = true, name = "hls-test-http") {
            while (!socket.isClosed) {
                val client = try {
                    socket.accept()
                } catch (_: IOException) {
                    break
                }
                client.use {
                    val reader = it.getInputStream().bufferedReader()
                    val path = reader.readLine()?.split(' ')?.getOrNull(1) ?: return@use
                    val headers = generateSequence { reader.readLine()?.takeIf(String::isNotEmpty) }
                        .associate { line -> line.substringBefore(':').lowercase() to line.substringAfter(':').trim() }
                    val exchange = Exchange(it, headers)
                    routes[path]?.invoke(exchange) ?: exchange.respond(404)
                }
            }
        }

        fun createContext(path: String, action: (Exchange) -> Unit) {
            routes[path] = action
        }

        fun url(path: String) = "http://127.0.0.1:${socket.localPort}$path"

        override fun close() {
            socket.close()
            worker.join(1000)
        }
    }

    private class Exchange(private val socket: Socket, private val headers: Map<String, String>) {
        val responseHeaders = mutableMapOf<String, String>()

        fun respond(status: Int, text: String = "") {
            val bytes = text.toByteArray()
            val response = buildString {
                append("HTTP/1.1 $status Response\r\n")
                append("Connection: close\r\nContent-Length: ${bytes.size}\r\n")
                responseHeaders.forEach { (name, value) -> append("$name: $value\r\n") }
                append("\r\n")
            }
            socket.getOutputStream().apply {
                write(response.toByteArray())
                write(bytes)
                flush()
            }
        }

        fun savedHeaders() = listOf("referer", "user-agent", "x-test", "cookie", "range")
            .map(headers::get)
    }
}
