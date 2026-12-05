package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class DefaultSourceEngineReaderTest {

    private fun obfuscate(plain: String, key: String): String {
        val sb = StringBuilder(plain.length)
        for (i in plain.indices) {
            val code = plain[i].code xor key[i % key.length].code
            sb.append((code + 0x4E00).toChar())
        }
        return sb.toString()
    }

    private fun nicomangaReaderSnapshot(): SourceConfigSnapshot = SourceConfigSnapshot(
        sourceId = "nicomanga",
        configRevision = "1.3.5",
        config = mapOf(
            "source" to "nicomanga",
            "version" to "1.3.5",
            "baseUrl" to "https://nicomanga.com",
            "network" to mapOf(
                "headers" to mapOf(
                    "Referer" to "https://nicomanga.com/",
                    "User-Agent" to "Mozilla/5.0",
                ),
            ),
            "scraper" to mapOf(
                "urlPatterns" to mapOf(
                    "chapter" to "/{id}",
                ),
                "selectors" to mapOf(
                    "reader" to mapOf(
                        "mode" to "chaoticPayload",
                        "chaoticKey" to "NicoMangaX2",
                        "secondaryFetch" to mapOf(
                            "enabled" to true,
                            "tokenPattern" to """payloadKey\D{0,8}([lmc]_[a-f0-9]+)""",
                            "url" to "{origin}/ad-frame/data?k={key}",
                            "referer" to "page",
                            "payloadPath" to "chaotic_payload",
                            "decodeKey" to "NicoMangaX2",
                            "imagesPath" to "images",
                        ),
                        "nav" to mapOf(
                            "next" to ".control-button.next-chapter",
                            "prev" to ".control-button.prev-chapter",
                        ),
                    ),
                ),
            ),
        ),
    )

    @Test
    fun `reader secondaryFetch preserves order, repeated URLs, request context, prev-next, and incomplete pages`() {
        val decodedJson = """
            {
              "images": [
                "https://cdn.example.com/1.webp",
                "https://cdn.example.com/spacer.webp",
                "https://cdn.example.com/2.webp",
                "https://cdn.example.com/spacer.webp",
                ""
              ]
            }
        """.trimIndent()
        val encodedPayload = obfuscate(decodedJson, "NicoMangaX2")
        val seenRequests = ArrayList<SourceHttpRequest>()

        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenRequests.add(request)
                return if (request.url.contains("/ad-frame/data")) {
                    SourceHttpResponse(
                        statusCode = 200,
                        finalUrl = request.url,
                        headers = emptyMap(),
                        body = """{"chaotic_payload":"$encodedPayload"}""",
                    )
                } else {
                    SourceHttpResponse(
                        statusCode = 200,
                        finalUrl = "https://nicomanga.com/manga1/ch-2.html",
                        headers = emptyMap(),
                        body = """
                            <html><body>
                              <script>var payloadKey = "c_0123abcd";</script>
                              <a class="control-button prev-chapter" href="/manga1/ch-1.html">Prev</a>
                              <a class="control-button next-chapter" href="/manga1/ch-3.html">Next</a>
                            </body></html>
                        """.trimIndent(),
                    )
                }
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaReaderSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-reader-1",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "reader",
                params = mapOf("chapterId" to "manga1/ch-2.html"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertEquals(2, seenRequests.size)
        assertEquals("https://nicomanga.com/manga1/ch-2.html", seenRequests[1].headers["Referer"])

        val data = reply.data!!
        assertEquals("manga1/ch-2.html", data["chapterId"])
        assertEquals("https://nicomanga.com/manga1/ch-2.html", data["referer"])
        assertEquals("manga1/ch-1.html", data["prevChapterId"])
        assertEquals("manga1/ch-3.html", data["nextChapterId"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(5, pages.size)
        assertEquals("https://cdn.example.com/1.webp", pages[0]["url"])
        assertEquals("https://cdn.example.com/spacer.webp", pages[1]["url"])
        assertEquals("https://cdn.example.com/2.webp", pages[2]["url"])
        assertEquals("https://cdn.example.com/spacer.webp", pages[3]["url"])
        assertEquals("directImage", pages[3]["kind"])
        assertNull(pages[4]["url"])
        assertEquals("unresolved", pages[4]["kind"])
    }

    @Test
    fun `reader honours cancellation signal`() {
        val signal = EngineCancellationSignal()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                signal.cancel()
                return SourceHttpResponse(
                    statusCode = 200,
                    finalUrl = request.url,
                    headers = emptyMap(),
                    body = """<html><script>var payloadKey = "c_0123abcd";</script></html>""",
                )
            }
        }
        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = nicomangaReaderSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-reader-cancel",
                sourceId = "nicomanga",
                configRevision = "1.3.5",
                operation = "reader",
                params = mapOf("chapterId" to "manga1/ch-2.html"),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = signal,
        )

        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.CANCELLED, reply.error?.code)
        assertFalse(reply.error!!.retryable)
    }
}
