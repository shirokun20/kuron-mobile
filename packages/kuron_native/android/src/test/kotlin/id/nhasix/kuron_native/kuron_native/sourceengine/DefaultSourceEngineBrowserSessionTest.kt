package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class DefaultSourceEngineBrowserSessionTest {

    private fun manhwaReadSnapshot(
        revision: String = "1.1.3",
        searchUrl: String = "/?s={query}&post_type=wp-manga&paged={page}",
    ): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "manhwaread",
        configRevision = revision,
        config = mapOf(
            "source" to "manhwaread",
            "version" to revision,
            "baseUrl" to "https://manhwaread.com",
            "network" to mapOf(
                "requiresBypass" to true,
                "headers" to mapOf(
                    "Referer" to "https://manhwaread.com/",
                ),
            ),
            "searchForm" to mapOf(
                "urlPattern" to "search",
                "params" to linkedMapOf(
                    "query" to mapOf("queryParam" to "s", "type" to "text"),
                    "genre" to mapOf("queryParam" to "genres[]", "type" to "checkbox"),
                ),
            ),
            "scraper" to mapOf(
                "urlPatterns" to mapOf(
                    "search" to mapOf(
                        "url" to searchUrl,
                        "list" to mapOf(
                            "container" to ".manga-item",
                            "fields" to mapOf(
                                "id" to mapOf(
                                    "selector" to "a",
                                    "attribute" to "href",
                                    "regex" to "^https?://[^/]+/(.+?)/?$",
                                ),
                                "title" to mapOf("selector" to "a"),
                            ),
                            "pagination" to mapOf(
                                "next" to "a.next",
                            ),
                        ),
                    ),
                ),
            ),
        ),
    )

    private fun listHtml(slug: String, title: String, hasNext: Boolean = true): String {
        val nextLink = if (hasNext) """<a class="next" href="/?paged=2">Next</a>""" else ""
        return """
            <html><body>
              <div class="manga-item">
                <a href="https://manhwaread.com/manhwa/$slug/">$title</a>
              </div>
              $nextLink
            </body></html>
        """.trimIndent()
    }

    private fun authRequiredTransport(seenUrls: MutableList<String>): SourceHttpTransport =
        object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                throw SourceHttpException(
                    errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                    retryable = false,
                    safeDiagnostics = "HTTP 403 authentication or clearance required",
                )
            }
        }

    @Test
    fun `submitForm and search pagination reuse persisted browser clearance without recoveryUrl`() {
        val httpUrls = mutableListOf<String>()
        val browserUrls = mutableListOf<String>()
        val browserFetcher = object : SourceBrowserSessionFetcher {
            override fun hasClearanceCookie(url: String, clearanceCookieName: String): Boolean = true

            override fun fetchPage(
                url: String,
                baseUrl: String,
                userAgent: String?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                browserUrls.add(url)
                val pageNum = if (url.contains("paged=2")) 2 else 1
                return SourceHttpResponse(
                    statusCode = 200,
                    finalUrl = url,
                    body = listHtml("solo-$pageNum", "Solo $pageNum", hasNext = pageNum == 1),
                )
            }
        }

        val engine = DefaultSourceEngine(
            httpTransport = authRequiredTransport(httpUrls),
            browserFetcher = browserFetcher,
        )
        val snap = manhwaReadSnapshot()
        engine.configureSource(snap)

        val p1 = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-mr-1",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "submitForm",
                params = mapOf(
                    "values" to mapOf("genre" to listOf("650", "645")),
                ),
            ),
            configuredSnapshot = snap,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p1.status)
        assertNull(p1.error)
        assertEquals(1, httpUrls.size)
        assertEquals(1, browserUrls.size)
        assertTrue(browserUrls[0].contains("genres[]=650"))
        assertTrue(browserUrls[0].contains("genres[]=645"))
        @Suppress("UNCHECKED_CAST")
        val items1 = p1.data!!["items"] as List<Map<String, Any?>>
        assertEquals(1, items1.size)
        assertEquals("https://manhwaread.com/manhwa/solo-1", items1[0]["id"])

        @Suppress("UNCHECKED_CAST")
        val pagination1 = p1.data["pagination"] as Map<String, Any?>
        assertEquals(true, pagination1["hasNext"])
        val nextToken = pagination1["nextToken"] as String

        val p2 = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-mr-2",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "submitForm",
                params = mapOf(
                    "values" to mapOf("genre" to listOf("650", "645")),
                    "pageToken" to nextToken,
                ),
            ),
            configuredSnapshot = snap,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, p2.status)
        assertNull(p2.error)
        assertEquals(2, browserUrls.size)
        assertTrue(browserUrls[1].contains("paged=2"))
        @Suppress("UNCHECKED_CAST")
        val items2 = p2.data!!["items"] as List<Map<String, Any?>>
        assertEquals("https://manhwaread.com/manhwa/solo-2", items2[0]["id"])
    }

    @Test
    fun `absent clearance cookie skips headless browser fetch and emits recoveryUrl`() {
        val httpUrls = mutableListOf<String>()
        var browserCalls = 0
        val browserFetcher = object : SourceBrowserSessionFetcher {
            override fun hasClearanceCookie(url: String, clearanceCookieName: String): Boolean = false

            override fun fetchPage(
                url: String,
                baseUrl: String,
                userAgent: String?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                browserCalls++
                error("must not invoke headless browser when clearance is absent")
            }
        }

        val engine = DefaultSourceEngine(
            httpTransport = authRequiredTransport(httpUrls),
            browserFetcher = browserFetcher,
        )
        val snap = manhwaReadSnapshot()
        engine.configureSource(snap)

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-mr-absent",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "submitForm",
                params = mapOf("values" to mapOf("query" to "leveling")),
            ),
            configuredSnapshot = snap,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.AUTH_REQUIRED, reply.error?.code)
        assertNotNull(reply.error?.recoveryUrl)
        assertTrue(reply.error.recoveryUrl.startsWith("https://manhwaread.com/"))
        assertEquals(0, browserCalls)
    }

    @Test
    fun `expired clearance in headless browser falls back once to authRequired with recoveryUrl`() {
        val httpUrls = mutableListOf<String>()
        var browserCalls = 0
        val browserFetcher = object : SourceBrowserSessionFetcher {
            override fun hasClearanceCookie(url: String, clearanceCookieName: String): Boolean = true

            override fun fetchPage(
                url: String,
                baseUrl: String,
                userAgent: String?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                browserCalls++
                throw SourceHttpException(
                    errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                    retryable = false,
                    safeDiagnostics = "Cloudflare clearance expired; interactive WebView required",
                )
            }
        }

        val engine = DefaultSourceEngine(
            httpTransport = authRequiredTransport(httpUrls),
            browserFetcher = browserFetcher,
        )
        val snap = manhwaReadSnapshot()
        engine.configureSource(snap)

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-mr-expired",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "search",
                params = mapOf("query" to "solo"),
            ),
            configuredSnapshot = snap,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.AUTH_REQUIRED, reply.error?.code)
        assertNotNull(reply.error?.recoveryUrl)
        assertEquals(1, httpUrls.size)
        assertEquals(1, browserCalls)
    }

    @Test
    fun `cancellation during headless browser fetch returns cancelled without recoveryUrl`() {
        val httpUrls = mutableListOf<String>()
        val signal = EngineCancellationSignal()
        val browserFetcher = object : SourceBrowserSessionFetcher {
            override fun hasClearanceCookie(url: String, clearanceCookieName: String): Boolean = true

            override fun fetchPage(
                url: String,
                baseUrl: String,
                userAgent: String?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                cancellationSignal.cancel()
                throw SourceHttpException(
                    errorCode = SourceEngineErrorCode.CANCELLED,
                    retryable = false,
                    safeDiagnostics = "Request cancelled",
                )
            }
        }

        val engine = DefaultSourceEngine(
            httpTransport = authRequiredTransport(httpUrls),
            browserFetcher = browserFetcher,
        )
        val snap = manhwaReadSnapshot()
        engine.configureSource(snap)

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-mr-cancel",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "submitForm",
                params = mapOf("values" to mapOf("query" to "solo")),
            ),
            configuredSnapshot = snap,
            cancellationSignal = signal,
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.CANCELLED, reply.error?.code)
        assertNull(reply.error?.recoveryUrl)
    }

    @Test
    fun `stale capturedHtml for mismatched url or revision is rejected and challenge html yields authRequired`() {
        val httpUrls = mutableListOf<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                httpUrls.add(request.url)
                return SourceHttpResponse(
                    statusCode = 200,
                    finalUrl = request.url,
                    body = listHtml("fresh-item", "Fresh Item", hasNext = false),
                )
            }
        }
        val engine = DefaultSourceEngine(httpTransport = transport, browserFetcher = null)
        val snap = manhwaReadSnapshot()
        engine.configureSource(snap)

        // Mismatched capturedUrl must NOT reuse stale HTML; falls through to transport.
        val staleUrlReply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-stale-url",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "submitForm",
                params = mapOf(
                    "values" to mapOf("query" to "newquery"),
                    "sessionContext" to mapOf(
                        "capturedUrl" to "https://manhwaread.com/?s=oldquery&post_type=wp-manga&paged=1",
                        "capturedHtml" to listHtml("stale-item", "Stale Item", hasNext = false),
                    ),
                ),
            ),
            configuredSnapshot = snap,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, staleUrlReply.status)
        assertEquals(1, httpUrls.size)
        @Suppress("UNCHECKED_CAST")
        val freshItems = staleUrlReply.data!!["items"] as List<Map<String, Any?>>
        assertEquals("https://manhwaread.com/manhwa/fresh-item", freshItems[0]["id"])

        // Mismatched configRevision must NOT reuse stale HTML.
        val staleRevReply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-stale-rev",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "submitForm",
                params = mapOf(
                    "values" to mapOf("query" to "newquery"),
                    "sessionContext" to mapOf(
                        "configRevision" to "1.1.2",
                        "capturedHtml" to listHtml("stale-item", "Stale Item", hasNext = false),
                    ),
                ),
            ),
            configuredSnapshot = snap,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, staleRevReply.status)
        assertEquals(2, httpUrls.size)

        // Challenge page inside capturedHtml must yield authRequired instead of parseFailure.
        val challengeReply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-challenge-html",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "submitForm",
                params = mapOf(
                    "values" to mapOf("query" to "solo"),
                    "sessionContext" to mapOf(
                        "capturedHtml" to "<html><title>Just a moment...</title><div>cf-chl-</div></html>",
                    ),
                ),
            ),
            configuredSnapshot = snap,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, challengeReply.status)
        assertEquals(SourceEngineErrorCode.AUTH_REQUIRED, challengeReply.error?.code)
        assertNotNull(challengeReply.error?.recoveryUrl)
        assertEquals(2, httpUrls.size)
    }

    @Test
    fun `cross-origin url blocks browser session fetch and omits recoveryUrl`() {
        val httpUrls = mutableListOf<String>()
        var browserCalls = 0
        val browserFetcher = object : SourceBrowserSessionFetcher {
            override fun hasClearanceCookie(url: String, clearanceCookieName: String): Boolean = true

            override fun fetchPage(
                url: String,
                baseUrl: String,
                userAgent: String?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                browserCalls++
                error("cross-origin request must not invoke browser fetcher")
            }
        }

        val engine = DefaultSourceEngine(
            httpTransport = authRequiredTransport(httpUrls),
            browserFetcher = browserFetcher,
        )
        val snap = manhwaReadSnapshot(searchUrl = "https://evil.example.com/search?q={query}")
        engine.configureSource(snap)

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-cross-origin",
                sourceId = "manhwaread",
                configRevision = "1.1.3",
                operation = "search",
                params = mapOf("query" to "solo"),
            ),
            configuredSnapshot = snap,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.AUTH_REQUIRED, reply.error?.code)
        assertNull(reply.error?.recoveryUrl)
        assertEquals(0, browserCalls)
    }

    @Test
    fun `CloudflareSessionSupport helpers validate cookies, challenges, and origins`() {
        assertTrue(CloudflareSessionSupport.hasCookieNamed("foo=1; cf_clearance=abc123; bar=2", "cf_clearance"))
        assertFalse(CloudflareSessionSupport.hasCookieNamed("foo=1; cf_clearance=; bar=2", "cf_clearance"))
        assertFalse(CloudflareSessionSupport.hasCookieNamed("foo=1; other_cf_clearance=abc", "cf_clearance"))

        assertTrue(CloudflareSessionSupport.isChallengeHtml("<title>Just a moment...</title>"))
        assertFalse(CloudflareSessionSupport.isChallengeHtml(listHtml("a", "Normal Manga")))

        assertTrue(CloudflareSessionSupport.isSameOriginUrl("https://manhwaread.com/?s=test", "https://manhwaread.com"))
        assertFalse(CloudflareSessionSupport.isSameOriginUrl("https://manhwaread.com.evil.com/?s=test", "https://manhwaread.com"))
        assertFalse(CloudflareSessionSupport.isSameOriginUrl("http://manhwaread.com/?s=test", "https://manhwaread.com"))

        assertTrue(CloudflareSessionSupport.isTrustedSessionNavigationUrl("https://challenges.manhwaread.com/check", "https://manhwaread.com"))
        assertFalse(CloudflareSessionSupport.isTrustedSessionNavigationUrl("https://notmanhwaread.com/check", "https://manhwaread.com"))
    }
}
