package id.nhasix.kuron_native.kuron_native.sourceengine

import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.atomic.AtomicReference
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import okhttp3.OkHttpClient

internal class DefaultSourceEngineSchaleDataReaderTest {

    private fun schaleNetworkSnapshot(
        baseUrl: String = "https://api.schale.network",
        revision: String = "1.0.2",
        rateLimitEnabled: Boolean = false,
    ): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "schale-network",
        configRevision = revision,
        config = mapOf(
            "source" to "schale-network",
            "version" to revision,
            "baseUrl" to baseUrl,
            "network" to mapOf(
                "requiresBypass" to false,
                "headers" to mapOf(
                    "User-Agent" to "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36",
                    "Referer" to "https://niyaniya.moe/",
                    "Origin" to "https://niyaniya.moe",
                ),
                "rateLimit" to mapOf(
                    "enabled" to rateLimitEnabled,
                    "requestsPerSecond" to 2,
                    "maxConcurrentRequests" to 2,
                ),
            ),
            "api" to mapOf(
                "enabled" to true,
                "url" to baseUrl,
                "images" to mapOf(
                    "mode" to "schaleData",
                    "quality" to "0",
                    "dataSelector" to "$.data.0",
                ),
            ),
        ),
    )

    private fun hdoujinSnapshot(
        baseUrl: String = "https://api.hdoujin.org",
        revision: String = "1.0.2",
    ): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "hdoujin",
        configRevision = revision,
        config = mapOf(
            "source" to "hdoujin",
            "version" to revision,
            "baseUrl" to baseUrl,
            "network" to mapOf(
                "requiresBypass" to false,
                "headers" to mapOf(
                    "User-Agent" to "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36",
                    "Referer" to "https://hdoujin.org/",
                    "Origin" to "https://hdoujin.org",
                ),
                "rateLimit" to mapOf(
                    "enabled" to false,
                    "requestsPerSecond" to 2,
                    "maxConcurrentRequests" to 2,
                ),
            ),
            "api" to mapOf(
                "enabled" to true,
                "url" to baseUrl,
                "images" to mapOf(
                    "mode" to "schaleData",
                    "quality" to "0",
                    "dataSelector" to "$.data.0",
                ),
            ),
        ),
    )

    @Test
    fun `schale-network schaleData two-step reader emits ordered canonical pages with fallback CDN`() {
        val detailJson = """
            {
              "data": {
                "0": {
                  "id": 9901,
                  "key": "qualkey99"
                }
              }
            }
        """.trimIndent()
        val pagesJson = """
            {
              "base": "https://cdn1.erocdn.net/g/12345/",
              "fallback": "https://cdn2.erocdn.net/g/12345/",
              "entries": [
                {"path": "/003.jpg"},
                {"path": "001.jpg"},
                {"path": "002.jpg"}
              ]
            }
        """.trimIndent()

        val recordedCalls = ArrayList<Pair<String, SourceHttpRequest>>()
        val transport = object : SourceHttpTransport {
            override fun post(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                recordedCalls.add("POST" to request)
                return SourceHttpResponse(200, request.url, emptyMap(), detailJson)
            }

            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                recordedCalls.add("GET" to request)
                return SourceHttpResponse(200, request.url, emptyMap(), pagesJson)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = schaleNetworkSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-schale-1",
                sourceId = "schale-network",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf("chapterId" to "12345/abcdef0123"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals(2, recordedCalls.size)
        assertEquals("POST", recordedCalls[0].first)
        assertEquals("https://api.schale.network/books/detail/12345/abcdef0123", recordedCalls[0].second.url)
        assertEquals("https://niyaniya.moe/", recordedCalls[0].second.headers["Referer"])
        assertEquals("https://niyaniya.moe", recordedCalls[0].second.headers["Origin"])

        assertEquals("GET", recordedCalls[1].first)
        assertEquals("https://api.schale.network/books/data/12345/abcdef0123/9901/qualkey99/0", recordedCalls[1].second.url)

        val data = reply.data!!
        assertEquals("12345/abcdef0123", data["chapterId"])
        assertEquals("https://niyaniya.moe/", data["referer"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(3, pages.size)
        assertEquals(1, pages[0]["pageNumber"])
        assertEquals("https://cdn1.erocdn.net/g/12345/003.jpg|https://cdn2.erocdn.net/g/12345/003.jpg", pages[0]["url"])
        assertEquals("directImage", pages[0]["kind"])
        assertEquals(2, pages[1]["pageNumber"])
        assertEquals("https://cdn1.erocdn.net/g/12345/001.jpg|https://cdn2.erocdn.net/g/12345/001.jpg", pages[1]["url"])
        assertEquals(3, pages[2]["pageNumber"])
        assertEquals("https://cdn1.erocdn.net/g/12345/002.jpg|https://cdn2.erocdn.net/g/12345/002.jpg", pages[2]["url"])
    }

    @Test
    fun `hdoujin schaleData two-step reader emits ordered primary URLs when fallback is absent`() {
        val detailJson = """{"data":{"0":{"id":"555","key":"hdkey"}}}"""
        val pagesJson = """
            {
              "base": "https://cdn.hdoujin.org/data/67890",
              "fallback": null,
              "entries": [
                {"path": "page_1.webp"},
                {"path": "page_2.webp"}
              ]
            }
        """.trimIndent()

        val recordedUrls = ArrayList<String>()
        val transport = object : SourceHttpTransport {
            override fun post(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                recordedUrls.add("POST:${request.url}")
                return SourceHttpResponse(200, request.url, emptyMap(), detailJson)
            }

            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                recordedUrls.add("GET:${request.url}")
                return SourceHttpResponse(200, request.url, emptyMap(), pagesJson)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = hdoujinSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-hdoujin-1",
                sourceId = "hdoujin",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf("chapterId" to "67890/fedcba9876"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals(
            listOf(
                "POST:https://api.hdoujin.org/books/detail/67890/fedcba9876",
                "GET:https://api.hdoujin.org/books/data/67890/fedcba9876/555/hdkey/0",
            ),
            recordedUrls,
        )

        val data = reply.data!!
        assertEquals("https://hdoujin.org/", data["referer"])
        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(2, pages.size)
        assertEquals("https://cdn.hdoujin.org/data/67890/page_1.webp", pages[0]["url"])
        assertEquals("https://cdn.hdoujin.org/data/67890/page_2.webp", pages[1]["url"])
    }

    @Test
    fun `malformed quality data returns parseFailure without issuing step 2 GET`() {
        var getCalled = false
        val transport = object : SourceHttpTransport {
            override fun post(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                200,
                request.url,
                emptyMap(),
                """{"data":{"0":{"id":123,"key":""}}}""",
            )

            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                getCalled = true
                return SourceHttpResponse(200, request.url, emptyMap(), "{}")
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = schaleNetworkSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-schale-bad-qual",
                sourceId = "schale-network",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf("chapterId" to "12345/abcdef0123"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, reply.error?.code)
        assertFalse(reply.error?.retryable ?: true)
        assertFalse(getCalled)
    }

    @Test
    fun `empty pages array returns emptyPayload ok matching legacy null semantics`() {
        val transport = object : SourceHttpTransport {
            override fun post(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                200,
                request.url,
                emptyMap(),
                """{"data":{"0":{"id":10,"key":"k10"}}}""",
            )

            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse = SourceHttpResponse(
                200,
                request.url,
                emptyMap(),
                """{"base":"https://cdn1.erocdn.net/g/1/","entries":[]}""",
            )
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = schaleNetworkSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-schale-empty",
                sourceId = "schale-network",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf("chapterId" to "12345/abcdef0123"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        val data = reply.data!!
        assertEquals(true, data["emptyPayload"])
        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<*>
        assertTrue(pages.isEmpty())
    }

    @Test
    fun `cancellation between step 1 and step 2 aborts before step 2 GET`() {
        val signal = EngineCancellationSignal()
        var getCalled = false
        val transport = object : SourceHttpTransport {
            override fun post(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                signal.cancel()
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    """{"data":{"0":{"id":10,"key":"k10"}}}""",
                )
            }

            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                getCalled = true
                return SourceHttpResponse(200, request.url, emptyMap(), "{}")
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = schaleNetworkSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-schale-cancel",
                sourceId = "schale-network",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf("chapterId" to "12345/abcdef0123"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = signal,
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.CANCELLED, reply.error?.code)
        assertFalse(reply.error?.retryable ?: true)
        assertFalse(getCalled)
    }

    @Test
    fun `invalid chapterId format returns invalidRequest with zero transport calls`() {
        var anyTransportCall = false
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                anyTransportCall = true
                return SourceHttpResponse(200, request.url, emptyMap(), "{}")
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = schaleNetworkSnapshot()
        engine.configureSource(snapshot)

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-schale-bad-id",
                sourceId = "schale-network",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf("chapterId" to "12345"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, reply.error?.code)
        assertFalse(anyTransportCall)
    }

    @Test
    fun `OkHttpSourceHttpTransport sends POST with cookies and headers and maps 403 to authRequired`() {
        val seenMethod = AtomicReference<String?>()
        val seenCookie = AtomicReference<String?>()
        val seenReferer = AtomicReference<String?>()
        val seenOrigin = AtomicReference<String?>()

        val server = ServerSocket(0)
        val port = server.localPort
        val serverThread = Thread {
            val socket: Socket = server.accept()
            socket.use { s ->
                val reader = s.getInputStream().bufferedReader()
                val requestLine = reader.readLine() ?: return@use
                seenMethod.set(requestLine)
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
                seenCookie.set(headers["cookie"])
                seenReferer.set(headers["referer"])
                seenOrigin.set(headers["origin"])

                val out = s.getOutputStream()
                val body = """{"error":"clearance required"}"""
                val head = "HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n"
                out.write(head.toByteArray())
                out.write(body.toByteArray())
                out.flush()
            }
        }
        serverThread.isDaemon = true
        serverThread.start()

        try {
            val transport = OkHttpSourceHttpTransport(
                clientProvider = { OkHttpClient() },
                cookieProvider = { "cf_clearance=schale_cookie" },
            )
            val engine = DefaultSourceEngine(httpTransport = transport)
            val snapshot = schaleNetworkSnapshot(baseUrl = "http://127.0.0.1:$port")
            assertTrue(engine.configureSource(snapshot))

            val reply = engine.execute(
                request = SourceEngineRequest(
                    version = 1,
                    requestId = "req-schale-403",
                    sourceId = "schale-network",
                    configRevision = "1.0.2",
                    operation = "reader",
                    params = mapOf("chapterId" to "12345/abcdef0123"),
                ),
                configuredSnapshot = snapshot,
                cancellationSignal = EngineCancellationSignal(),
            )

            assertEquals(SourceEngineStatus.ERROR, reply.status)
            assertEquals(SourceEngineErrorCode.AUTH_REQUIRED, reply.error?.code)
            assertFalse(reply.error?.retryable ?: true)
            assertNotNull(seenMethod.get())
            assertTrue(seenMethod.get()!!.startsWith("POST /books/detail/12345/abcdef0123 "))
            assertEquals("cf_clearance=schale_cookie", seenCookie.get())
            assertEquals("https://niyaniya.moe/", seenReferer.get())
            assertEquals("https://niyaniya.moe", seenOrigin.get())
        } finally {
            server.close()
        }
    }

    @Test
    fun `rate limit is enforced between step 1 POST and step 2 GET`() {
        val timestamps = ArrayList<Long>()
        val transport = object : SourceHttpTransport {
            override fun post(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                timestamps.add(System.currentTimeMillis())
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    """{"data":{"0":{"id":10,"key":"k10"}}}""",
                )
            }

            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                timestamps.add(System.currentTimeMillis())
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    """{"base":"https://cdn1.erocdn.net/g/1/","entries":[{"path":"1.jpg"}]}""",
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = schaleNetworkSnapshot(rateLimitEnabled = true)
        engine.configureSource(snapshot)

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-schale-rl",
                sourceId = "schale-network",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf("chapterId" to "12345/abcdef0123"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals(2, timestamps.size)
        val elapsedMs = timestamps[1] - timestamps[0]
        assertTrue(elapsedMs >= 450L, "Expected rate-limit interval >= 450ms for 2 req/s, got ${elapsedMs}ms")
    }

    @Test
    fun `ephemeral sessionContext supplies crt, Bearer, and UA without leaking into reply or config`() {
        val recordedCalls = ArrayList<Pair<String, SourceHttpRequest>>()
        val transport = object : SourceHttpTransport {
            override fun post(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                recordedCalls.add("POST" to request)
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    """{"data":{"0":{"id":77,"key":"qk77"}}}""",
                )
            }

            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                recordedCalls.add("GET" to request)
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    """{"base":"https://cdn1.erocdn.net/g/1/","entries":[{"path":"1.jpg"}]}""",
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = schaleNetworkSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-schale-session",
                sourceId = "schale-network",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf(
                    "chapterId" to "12345/abcdef0123",
                    "sessionContext" to mapOf(
                        "clearanceToken" to "tok_secret_123",
                        "userAgent" to "CustomClearanceUA/1.0",
                    ),
                ),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals(2, recordedCalls.size)
        assertEquals(
            "https://api.schale.network/books/detail/12345/abcdef0123?crt=tok_secret_123",
            recordedCalls[0].second.url,
        )
        assertEquals("Bearer tok_secret_123", recordedCalls[0].second.headers["Authorization"])
        assertEquals("CustomClearanceUA/1.0", recordedCalls[0].second.headers["User-Agent"])

        assertEquals(
            "https://api.schale.network/books/data/12345/abcdef0123/77/qk77/0?crt=tok_secret_123",
            recordedCalls[1].second.url,
        )
        assertEquals("Bearer tok_secret_123", recordedCalls[1].second.headers["Authorization"])
        assertEquals("CustomClearanceUA/1.0", recordedCalls[1].second.headers["User-Agent"])

        val data = reply.data!!
        assertEquals("https://niyaniya.moe/", data["referer"])
        @Suppress("UNCHECKED_CAST")
        val globalHeaders = data["globalHeaders"] as Map<String, String>
        assertEquals("CustomClearanceUA/1.0", globalHeaders["User-Agent"])
        assertEquals("https://niyaniya.moe/", globalHeaders["Referer"])
        assertEquals("https://niyaniya.moe", globalHeaders["Origin"])
        assertFalse(globalHeaders.containsKey("Authorization"))
        assertFalse(globalHeaders.containsKey("Cookie"))
        assertFalse(globalHeaders.values.any { it.contains("tok_secret_123") })

        @Suppress("UNCHECKED_CAST")
        val configHeaders = (snapshot.config["network"] as Map<String, Any?>)["headers"] as Map<String, Any?>
        assertFalse(configHeaders["User-Agent"] == "CustomClearanceUA/1.0")
    }

    @Test
    fun `sessionContext is isolated per request and never leaks between schale-network and hdoujin`() {
        val recorded = ArrayList<Pair<String, SourceHttpRequest>>()
        val transport = object : SourceHttpTransport {
            override fun post(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                recorded.add("POST" to request)
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    """{"data":{"0":{"id":10,"key":"k10"}}}""",
                )
            }

            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                recorded.add("GET" to request)
                return SourceHttpResponse(
                    200,
                    request.url,
                    emptyMap(),
                    """{"base":"https://cdn.hdoujin.org/data/1/","entries":[{"path":"1.jpg"}]}""",
                )
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val schaleSnapshot = schaleNetworkSnapshot()
        val hdoujinSnapshot = hdoujinSnapshot()
        assertTrue(engine.configureSource(schaleSnapshot))
        assertTrue(engine.configureSource(hdoujinSnapshot))

        val schaleReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-iso-schale",
                sourceId = "schale-network",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf(
                    "chapterId" to "12345/abcdef0123",
                    "sessionContext" to mapOf(
                        "clearanceToken" to "schale_only_tok",
                        "userAgent" to "SchaleUA/1.0",
                    ),
                ),
            ),
            configuredSnapshot = schaleSnapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, schaleReply.status)

        val hdoujinReply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-iso-hdoujin",
                sourceId = "hdoujin",
                configRevision = "1.0.2",
                operation = "reader",
                params = mapOf("chapterId" to "67890/fedcba9876"),
            ),
            configuredSnapshot = hdoujinSnapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, hdoujinReply.status)

        val hdoujinPost = recorded[2].second
        assertFalse(hdoujinPost.url.contains("crt="))
        assertFalse(hdoujinPost.headers.containsKey("Authorization"))
        assertFalse(hdoujinPost.headers["User-Agent"] == "SchaleUA/1.0")

        @Suppress("UNCHECKED_CAST")
        val hdoujinReplyHeaders = hdoujinReply.data!!["globalHeaders"] as Map<String, String>
        assertFalse(hdoujinReplyHeaders["User-Agent"] == "SchaleUA/1.0")
    }
}
