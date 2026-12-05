package id.nhasix.kuron_native.kuron_native.sourceengine

import java.io.File
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import okhttp3.OkHttpClient

internal class DefaultSourceEngineHomeTest {

    private fun readFixture(name: String): String {
        val candidates = listOf(
            "packages/kuron_generic/test/fixtures/native_source_engine/$name",
            "../../kuron_generic/test/fixtures/native_source_engine/$name",
            "../../../packages/kuron_generic/test/fixtures/native_source_engine/$name",
            "../packages/kuron_generic/test/fixtures/native_source_engine/$name",
        )
        for (path in candidates) {
            val file = File(path)
            if (file.exists()) return file.readText()
        }
        error("Missing fixture $name")
    }

    private fun nicomangaSnapshot(
        baseUrl: String = "https://nicomanga.com",
        revision: String = "1.3.5",
    ): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "nicomanga",
        configRevision = revision,
        config = mapOf(
            "source" to "nicomanga",
            "version" to revision,
            "baseUrl" to baseUrl,
            "network" to mapOf(
                "headers" to mapOf(
                    "Referer" to "https://nicomanga.com/",
                    "User-Agent" to "Mozilla/5.0",
                ),
            ),
            "scraper" to mapOf(
                "urlPatterns" to mapOf(
                    "home" to mapOf(
                        "url" to "/manga-list.html?p={page}&v=grid",
                        "list" to mapOf(
                            "container" to ".manga-grid .manga-card",
                            "fields" to mapOf(
                                "id" to mapOf("selector" to "a.manga-title", "attribute" to "href"),
                                "title" to mapOf("selector" to ".manga-title", "transform" to "cleanText"),
                                "coverUrl" to mapOf("selector" to "a.manga-cover img", "attribute" to "src"),
                            ),
                            "pagination" to mapOf(
                                "next" to ".custom-pagination .page-link.next:not(.disabled)",
                                "links" to ".custom-pagination .page-link",
                            ),
                        ),
                    ),
                ),
            ),
        ),
    )

    @Test
    fun `home p1 and opaque continuation p2 issue configured url and headers`() {
        val seenRequests = mutableListOf<SourceHttpRequest>()
        val p1Html = readFixture("nicomanga_home_p1.html")
        val p2Html = readFixture("nicomanga_home_p2.html")

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenRequests.add(request)
                val body = if (request.url.contains("p=2")) p2Html else p1Html
                return SourceHttpResponse(
                    statusCode = 200,
                    finalUrl = request.url,
                    headers = mapOf("Content-Type" to "text/html; charset=utf-8"),
                    body = body,
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val p1Reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-1",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "home",
                params = emptyMap(),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p1Reply.status)
        assertEquals(1, seenRequests.size)
        assertEquals("https://nicomanga.com/manga-list.html?p=1&v=grid", seenRequests[0].url)
        assertEquals("https://nicomanga.com/", seenRequests[0].headers["Referer"])
        assertEquals("Mozilla/5.0", seenRequests[0].headers["User-Agent"])

        @Suppress("UNCHECKED_CAST")
        val pagination1 = p1Reply.data!!["pagination"] as Map<String, Any?>
        val nextToken = pagination1["nextToken"] as String

        val p2Reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-2",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "home",
                params = mapOf("pageToken" to nextToken),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p2Reply.status)
        assertEquals(2, seenRequests.size)
        assertEquals("https://nicomanga.com/manga-list.html?p=2&v=grid", seenRequests[1].url)
        @Suppress("UNCHECKED_CAST")
        val p2Items = p2Reply.data!!["items"] as List<Map<String, Any?>>
        assertEquals(2, p2Items.size)
        assertEquals("https://nicomanga.com/manga7010/aa11bb22.html", p2Items[0]["id"])
    }

    @Test
    fun `stale or mismatched continuation token is rejected before HTTP`() {
        val httpCalls = AtomicInteger(0)
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                httpCalls.incrementAndGet()
                error("HTTP should not be called")
            }
        }
        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaSnapshot(revision = "1.3.6")
        engine.configureSource(snapshot)

        val tokenFromOldRevision = SourceContinuation.encode(
            sourceId = "nicomanga",
            configRevision = "1.3.5",
            operation = "home",
            page = 2,
        )

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-stale",
                sourceId = "nicomanga",
                configRevision = "1.3.6",
                operation = "home",
                params = mapOf("pageToken" to tokenFromOldRevision),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(0, httpCalls.get())
        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, reply.error?.code)
        assertFalse(reply.error!!.retryable)
    }

    @Test
    fun `OkHttpSourceHttpTransport follows redirects, sends headers and cookie, and resolves finalUrl`() {
        val p1Html = readFixture("nicomanga_home_p1.html")
        val seenCookie = AtomicReference<String?>()
        val seenReferer = AtomicReference<String?>()

        val server = ServerSocket(0)
        val port = server.localPort
        val serverThread = Thread {
            repeat(2) {
                val socket: Socket = server.accept()
                socket.use { s ->
                    val reader = s.getInputStream().bufferedReader()
                    val requestLine = reader.readLine() ?: return@use
                    val headers = mutableMapOf<String, String>()
                    while (true) {
                        val line = reader.readLine() ?: break
                        if (line.isEmpty()) break
                        val idx = line.indexOf(':')
                        if (idx > 0) {
                            headers[line.substring(0, idx).trim().lowercase()] =
                                line.substring(idx + 1).trim()
                        }
                    }
                    val out = s.getOutputStream()
                    if (requestLine.startsWith("GET /manga-list.html")) {
                        val head = "HTTP/1.1 302 Found\r\nLocation: /v2/manga-list.html?p=1&v=grid\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        out.write(head.toByteArray())
                        out.flush()
                    } else {
                        seenCookie.set(headers["cookie"])
                        seenReferer.set(headers["referer"])
                        val bodyBytes = p1Html.toByteArray(Charsets.UTF_8)
                        val head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: ${bodyBytes.size}\r\nConnection: close\r\n\r\n"
                        out.write(head.toByteArray())
                        out.write(bodyBytes)
                        out.flush()
                    }
                }
            }
        }
        serverThread.isDaemon = true
        serverThread.start()

        try {
            val transport = OkHttpSourceHttpTransport(
                clientProvider = { OkHttpClient() },
                cookieProvider = { "cf_clearance=test_cookie" },
            )
            val engine = DefaultSourceEngine(httpTransport = transport)
            val snapshot = nicomangaSnapshot(baseUrl = "http://127.0.0.1:$port")
            engine.configureSource(snapshot)

            val reply = engine.execute(
                SourceEngineRequest(
                    version = 1,
                    requestId = "req-http",
                    sourceId = "nicomanga",
                    configRevision = "1.3.5",
                    operation = "home",
                    params = emptyMap(),
                ),
                configuredSnapshot = snapshot,
                cancellationSignal = EngineCancellationSignal(),
            )

            assertEquals(SourceEngineStatus.OK, reply.status)
            assertEquals("cf_clearance=test_cookie", seenCookie.get())
            assertEquals("https://nicomanga.com/", seenReferer.get())
            @Suppress("UNCHECKED_CAST")
            val items = reply.data!!["items"] as List<Map<String, Any?>>
            assertEquals(3, items.size)
            assertNotNull(items[0]["id"])
        } finally {
            runCatching { server.close() }
        }
    }

    private fun encodeCjkXor(plainJson: String, key: String): String {
        val sb = StringBuilder(plainJson.length)
        for (i in plainJson.indices) {
            val xored = plainJson[i].code xor key[i % key.length].code
            sb.append((xored + 0x4E00).toChar())
        }
        return sb.toString()
    }

    private fun nicomangaSecondarySnapshot(): SourceConfigSnapshot {
        val base = nicomangaSnapshot()
        @Suppress("UNCHECKED_CAST")
        val scraper = base.config["scraper"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val urlPatterns = scraper["urlPatterns"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val home = urlPatterns["home"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val list = home["list"] as Map<String, Any?>

        val secondaryFetch = mapOf(
            "enabled" to true,
            "tokenPattern" to "payloadKey\\D{0,8}([lmc]_[a-f0-9]+)",
            "url" to "{origin}/ad-frame/data?k={key}",
            "referer" to "page",
            "payloadPath" to "items",
            "decodeKey" to "NicoManga",
            "itemsPath" to "items",
            "itemFields" to mapOf(
                "id" to mapOf("path" to "ur", "regex" to "^/?(.*)$"),
                "title" to mapOf("path" to "n", "transform" to "cleanText"),
                "coverUrl" to mapOf("path" to "c"),
            ),
            "pagination" to mapOf(
                "page" to "pagination.page",
                "total" to "pagination.total",
                "lastPage" to "pagination.last_page",
            ),
        )

        val updatedConfig = base.config.toMutableMap().apply {
            put(
                "scraper",
                scraper.toMutableMap().apply {
                    put(
                        "urlPatterns",
                        urlPatterns.toMutableMap().apply {
                            put(
                                "home",
                                home.toMutableMap().apply {
                                    put(
                                        "list",
                                        list.toMutableMap().apply {
                                            put("secondaryFetch", secondaryFetch)
                                        },
                                    )
                                },
                            )
                        },
                    )
                },
            )
        }
        return base.copy(config = updatedConfig)
    }

    @Test
    fun `home secondaryFetch decodes CJK-XOR payload and sets page Referer`() {
        val seenRequests = mutableListOf<SourceHttpRequest>()
        val innerJson = """
            {
              "items": [
                {"ur": "/manga6770/395a262c.html", "n": "  NICO   TITLE 1  ", "c": "/uploads/c1.jpg"},
                {"ur": "manga7008/9483f2aa.html", "n": "NICO TITLE 2", "c": "https://cdn.example.com/c2.jpg"}
              ],
              "pagination": {"page": 1, "total": 5480, "last_page": 274}
            }
        """.trimIndent()
        val encoded = encodeCjkXor(innerJson, "NicoManga")
        val secondaryJson = org.json.JSONObject().apply {
            put("items", encoded)
        }.toString()

        val shellHtml = """
            <!DOCTYPE html>
            <html><body><script>self.__next_f.push([1,"{\"payloadKey\":\"l_deadbeef1234\"}"])</script></body></html>
        """.trimIndent()

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenRequests.add(request)
                return if (request.url.contains("/ad-frame/data")) {
                    SourceHttpResponse(200, request.url, emptyMap(), secondaryJson)
                } else {
                    SourceHttpResponse(200, request.url, emptyMap(), shellHtml)
                }
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaSecondarySnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            SourceEngineRequest(1, "req-sec-1", "nicomanga", "1.3.5", "home", emptyMap()),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals(2, seenRequests.size)
        assertEquals("https://nicomanga.com/ad-frame/data?k=l_deadbeef1234", seenRequests[1].url)
        assertEquals("https://nicomanga.com/manga-list.html?p=1&v=grid", seenRequests[1].headers["Referer"])

        @Suppress("UNCHECKED_CAST")
        val items = reply.data!!["items"] as List<Map<String, Any?>>
        assertEquals(2, items.size)
        assertEquals("manga6770/395a262c.html", items[0]["id"])
        assertEquals("NICO TITLE 1", items[0]["title"])
        assertEquals("https://nicomanga.com/uploads/c1.jpg", items[0]["coverUrl"])
        assertTrue(items.all { !it.containsKey("classifications") })

        @Suppress("UNCHECKED_CAST")
        val pagination = reply.data!!["pagination"] as Map<String, Any?>
        assertEquals(true, pagination["hasNext"])
        assertEquals(1, pagination["currentPage"])
        assertEquals(274, pagination["totalPages"])
        assertEquals(5480, pagination["totalItems"])
        assertNotNull(pagination["nextToken"])
    }

    @Test
    fun `home secondaryFetch falls back to static DOM when secondary endpoint returns 404`() {
        val p1Html = readFixture("nicomanga_home_p1.html") +
            """<script>window.__k="payloadKey\":\"l_expired01";</script>"""
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                if (request.url.contains("/ad-frame/data")) {
                    throw SourceHttpException(SourceEngineErrorCode.NETWORK, false, "HTTP 404")
                }
                return SourceHttpResponse(200, request.url, emptyMap(), p1Html)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaSecondarySnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            SourceEngineRequest(1, "req-sec-fallback", "nicomanga", "1.3.5", "home", emptyMap()),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        @Suppress("UNCHECKED_CAST")
        val items = reply.data!!["items"] as List<Map<String, Any?>>
        assertEquals(3, items.size)
        assertEquals("https://nicomanga.com/manga6770/395a262c.html", items[0]["id"])
    }

    @Test
    fun `home secondaryFetch emits normalized classifications when typed itemFields are configured`() {
        val innerJson = """
            {
              "items": [
                {
                  "ur": "manga1/tax.html",
                  "n": "Tax Item",
                  "c": "/c.jpg",
                  "g": ["Action", "Drama", "Action"],
                  "t": ["Action"],
                  "lang": "ja"
                }
              ],
              "pagination": {"page": 1, "total": 1, "last_page": 1}
            }
        """.trimIndent()
        val secondaryJson = org.json.JSONObject().apply {
            put("items", encodeCjkXor(innerJson, "NicoManga"))
        }.toString()
        val shellHtml = """<html><body><script>"payloadKey":"l_abc123"</script></body></html>"""

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                200,
                request.url,
                emptyMap(),
                if (request.url.contains("/ad-frame/data")) secondaryJson else shellHtml,
            )
        }

        val base = nicomangaSecondarySnapshot()
        @Suppress("UNCHECKED_CAST")
        val scraper = (base.config["scraper"] as Map<String, Any?>).toMutableMap()
        @Suppress("UNCHECKED_CAST")
        val urlPatterns = (scraper["urlPatterns"] as Map<String, Any?>).toMutableMap()
        @Suppress("UNCHECKED_CAST")
        val home = (urlPatterns["home"] as Map<String, Any?>).toMutableMap()
        @Suppress("UNCHECKED_CAST")
        val list = (home["list"] as Map<String, Any?>).toMutableMap()
        @Suppress("UNCHECKED_CAST")
        val sec = (list["secondaryFetch"] as Map<String, Any?>).toMutableMap()
        @Suppress("UNCHECKED_CAST")
        val itemFields = (sec["itemFields"] as Map<String, Any?>).toMutableMap()
        itemFields["genres"] = mapOf("path" to "g")
        itemFields["tags"] = mapOf("path" to "t")
        itemFields["language"] = mapOf("path" to "lang")
        sec["itemFields"] = itemFields
        list["secondaryFetch"] = sec
        home["list"] = list
        urlPatterns["home"] = home
        scraper["urlPatterns"] = urlPatterns
        val snapshot = base.copy(config = base.config.toMutableMap().apply { put("scraper", scraper) })

        val engine = DefaultSourceEngine(httpTransport = transport)
        engine.configureSource(snapshot)
        val reply = engine.execute(
            SourceEngineRequest(1, "req-sec-tax", "nicomanga", "1.3.5", "home", emptyMap()),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        @Suppress("UNCHECKED_CAST")
        val items = reply.data!!["items"] as List<Map<String, Any?>>
        @Suppress("UNCHECKED_CAST")
        val classifications = items[0]["classifications"] as List<Map<String, Any?>>
        assertEquals(
            listOf("genre:Action", "genre:Drama", "tag:Action", "language:ja"),
            classifications.map { "${it["kind"]}:${it["label"]}" },
        )
        assertTrue(classifications.none { it["kind"] == "category" })
    }
}
