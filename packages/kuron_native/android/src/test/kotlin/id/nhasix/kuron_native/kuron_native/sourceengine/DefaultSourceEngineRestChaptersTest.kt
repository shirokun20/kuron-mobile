package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class DefaultSourceEngineRestChaptersTest {

    private fun mangadexChaptersSnapshot(revision: String = "1.0.0"): SourceConfigSnapshot =
        SourceConfigSnapshot(
            sourceId = "mangadex",
            configRevision = revision,
            config = mapOf(
                "source" to "mangadex",
                "version" to revision,
                "baseUrl" to "https://api.mangadex.org",
                "api" to mapOf(
                    "queryRules" to mapOf(
                        "chapters" to mapOf(
                            "enforceMultiValueParams" to mapOf(
                                "translatedLanguage[]" to listOf("id", "en"),
                            ),
                            "ensureMultiValueParamsIfMissing" to mapOf(
                                "contentRating[]" to listOf("safe", "suggestive"),
                            ),
                        ),
                    ),
                    "detail" to mapOf(
                        "chapters" to mapOf(
                            "endpoint" to "/chapter?manga={id}&limit=2&order[chapter]=desc&translatedLanguage[]=all",
                        ),
                    ),
                ),
            ),
        )

    @Test
    fun `chapters preserve same-number translations, scan groups, unknown volume, external metadata, and stable order across pages`() {
        val page1Json = """
            {
              "result": "ok",
              "total": 4,
              "limit": 3,
              "offset": 0,
              "data": [
                {
                  "id": "uuid-ch10-en-a",
                  "attributes": {
                    "chapter": "10",
                    "volume": null,
                    "title": "Awakening",
                    "translatedLanguage": "en",
                    "readableAt": "2025-01-01T00:00:00Z"
                  },
                  "relationships": [
                    {"type": "scanlation_group", "attributes": {"name": "Group Alpha"}}
                  ]
                },
                {
                  "id": "uuid-ch10-en-b",
                  "attributes": {
                    "chapter": "10",
                    "volume": "",
                    "title": "Awakening",
                    "translatedLanguage": "en",
                    "readableAt": "2025-01-02T00:00:00Z",
                    "externalUrl": "https://mangaplus.shueisha.co.jp/viewer/100"
                  },
                  "relationships": [
                    {"type": "scanlation_group", "attributes": {"name": "Group Beta"}}
                  ]
                }
              ]
            }
        """.trimIndent()

        val page2Json = """
            {
              "result": "ok",
              "total": 4,
              "limit": 3,
              "offset": 3,
              "data": [
                {
                  "id": "uuid-ch10-id-a",
                  "attributes": {
                    "chapter": "10",
                    "volume": "2",
                    "title": "Kebangkitan",
                    "translatedLanguage": "id",
                    "readableAt": "2025-01-03T00:00:00Z"
                  },
                  "relationships": [
                    {"type": "scanlation_group", "attributes": {"name": "Group Indo"}}
                  ]
                }
              ]
            }
        """.trimIndent()

        val seenUrls = ArrayList<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                val body = if (request.url.contains("offset=2")) page2Json else page1Json
                return SourceHttpResponse(200, request.url, emptyMap(), body)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = mangadexChaptersSnapshot()
        assertTrue(engine.configureSource(snapshot))

        val p1 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-ch-1",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "chapters",
                params = mapOf("contentId" to "manga-uuid-1", "page" to 1),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, p1.status)
        assertTrue(seenUrls[0].contains("offset=0"))
        assertTrue(seenUrls[0].contains("translatedLanguage[]=id&translatedLanguage[]=en"))
        assertTrue(seenUrls[0].contains("contentRating[]=safe&contentRating[]=suggestive"))

        @Suppress("UNCHECKED_CAST")
        val p1Chapters = p1.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(2, p1Chapters.size)
        assertEquals("uuid-ch10-en-a", p1Chapters[0]["id"])
        assertEquals("en", p1Chapters[0]["language"])
        assertEquals("Group Alpha", p1Chapters[0]["scanGroup"])
        assertNull(p1Chapters[0]["volume"])
        assertNull(p1Chapters[0]["externalUrl"])

        assertEquals("uuid-ch10-en-b", p1Chapters[1]["id"])
        assertEquals("Group Beta", p1Chapters[1]["scanGroup"])
        assertNull(p1Chapters[1]["volume"])
        assertEquals("https://mangaplus.shueisha.co.jp/viewer/100", p1Chapters[1]["externalUrl"])
        assertEquals(true, p1Chapters[1]["isExternal"])

        @Suppress("UNCHECKED_CAST")
        val p1Page = p1.data!!["pagination"] as Map<String, Any?>
        assertEquals(true, p1Page["hasNext"])
        assertEquals(2, p1Page["totalPages"])
        val token = p1Page["nextToken"] as String
        assertNotNull(token)

        val p2 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-ch-2",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "chapters",
                params = mapOf("contentId" to "manga-uuid-1", "pageToken" to token),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, p2.status)
        assertTrue(seenUrls[1].contains("offset=2"))

        @Suppress("UNCHECKED_CAST")
        val p2Chapters = p2.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(1, p2Chapters.size)
        assertEquals("uuid-ch10-id-a", p2Chapters[0]["id"])
        assertEquals("id", p2Chapters[0]["language"])
        assertEquals("2", p2Chapters[0]["volume"])

        @Suppress("UNCHECKED_CAST")
        val p2Page = p2.data!!["pagination"] as Map<String, Any?>
        assertEquals(false, p2Page["hasNext"])
    }

    @Test
    fun `chapters enforce language-group filtering and reject cross-lane or cross-revision continuation`() {
        val mixedJson = """
            {
              "result": "ok",
              "total": 4,
              "limit": 2,
              "offset": 0,
              "data": [
                {
                  "id": "uuid-en-alpha",
                  "attributes": {"chapter": "1", "translatedLanguage": "en"},
                  "relationships": [{"type": "scanlation_group", "attributes": {"name": "Group Alpha"}}]
                },
                {
                  "id": "uuid-id-beta",
                  "attributes": {"chapter": "1", "translatedLanguage": "id"},
                  "relationships": [{"type": "scanlation_group", "attributes": {"name": "Group Beta"}}]
                }
              ]
            }
        """.trimIndent()

        var httpCalls = 0
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                httpCalls++
                return SourceHttpResponse(200, request.url, emptyMap(), mixedJson)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshotV1 = mangadexChaptersSnapshot("1.0.0")
        assertTrue(engine.configureSource(snapshotV1))

        val filtered = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-ch-filter",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "en",
                    "scanGroup" to "Group Alpha",
                    "page" to 1,
                ),
            ),
            configuredSnapshot = snapshotV1,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, filtered.status)
        @Suppress("UNCHECKED_CAST")
        val chapters = filtered.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(1, chapters.size)
        assertEquals("uuid-en-alpha", chapters[0]["id"])

        @Suppress("UNCHECKED_CAST")
        val token = (filtered.data!!["pagination"] as Map<String, Any?>)["nextToken"] as String
        val callsBeforeInvalid = httpCalls

        // Cross-lane: changing language lane with old token fails before HTTP.
        val crossLang = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-ch-cross-lang",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "id",
                    "scanGroup" to "Group Alpha",
                    "pageToken" to token,
                ),
            ),
            configuredSnapshot = snapshotV1,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, crossLang.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, crossLang.error?.code)
        assertEquals(callsBeforeInvalid, httpCalls)

        // Cross-operation: using chapters token on home fails before HTTP.
        val crossOp = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-ch-cross-op",
                sourceId = "mangadex",
                configRevision = "1.0.0",
                operation = "home",
                params = mapOf("pageToken" to token),
            ),
            configuredSnapshot = snapshotV1,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, crossOp.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, crossOp.error?.code)
        assertEquals(callsBeforeInvalid, httpCalls)

        // Cross-revision: using 1.0.0 token on 1.0.1 fails before HTTP.
        val snapshotV2 = mangadexChaptersSnapshot("1.0.1")
        assertTrue(engine.configureSource(snapshotV2))
        val crossRev = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-ch-cross-rev",
                sourceId = "mangadex",
                configRevision = "1.0.1",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "en",
                    "scanGroup" to "Group Alpha",
                    "pageToken" to token,
                ),
            ),
            configuredSnapshot = snapshotV2,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, crossRev.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, crossRev.error?.code)
        assertEquals(callsBeforeInvalid, httpCalls)
        assertFalse(crossRev.error!!.retryable)
    }

    @Test
    fun `chapters treat Chapter lane sentinel as unfiltered scanGroup and lowercase translatedLanguage`() {
        val frJson = """
            {
              "result": "ok",
              "total": 2,
              "limit": 100,
              "offset": 0,
              "data": [
                {
                  "id": "uuid-fr-1",
                  "attributes": {"chapter": "1", "translatedLanguage": "fr"}
                },
                {
                  "id": "uuid-fr-2",
                  "attributes": {"chapter": "2", "translatedLanguage": "fr"}
                }
              ]
            }
        """.trimIndent()

        var seenUrl = ""
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrl = request.url
                return SourceHttpResponse(200, request.url, emptyMap(), frJson)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = SourceConfigSnapshot(
            sourceId = "mangadex",
            configRevision = "1.1.14",
            config = mapOf(
                "source" to "mangadex",
                "version" to "1.1.14",
                "baseUrl" to "https://api.mangadex.org",
                "api" to mapOf(
                    "detail" to mapOf(
                        "chapters" to mapOf(
                            "endpoint" to "/chapter?manga={id}&translatedLanguage[]={language}&limit=100",
                        ),
                    ),
                ),
            ),
        )
        assertTrue(engine.configureSource(snapshot))

        val reply = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-fr-sentinel",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "FR",
                    "scanGroup" to "Chapter",
                    "page" to 1,
                ),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertTrue(seenUrl.contains("translatedLanguage[]=fr"))
        @Suppress("UNCHECKED_CAST")
        val chapters = reply.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(2, chapters.size)
        assertEquals("uuid-fr-1", chapters[0]["id"])
        assertEquals("uuid-fr-2", chapters[1]["id"])
    }

    @Test
    fun `chapters scope MangaDex volume lane in request and continuation without fabricating unassigned volume`() {
        val vol2Page1Json = """
            {
              "result": "ok",
              "total": 4,
              "limit": 3,
              "offset": 0,
              "data": [
                {
                  "id": "uuid-v2-ch20",
                  "attributes": {
                    "chapter": "20",
                    "volume": "2",
                    "title": "Second Arc",
                    "translatedLanguage": "en"
                  },
                  "relationships": [{"type": "scanlation_group", "attributes": {"name": "Group Alpha"}}]
                },
                {
                  "id": "uuid-v1-ch10",
                  "attributes": {
                    "chapter": "10",
                    "volume": "1",
                    "title": "First Arc",
                    "translatedLanguage": "en"
                  },
                  "relationships": [{"type": "scanlation_group", "attributes": {"name": "Group Alpha"}}]
                },
                {
                  "id": "uuid-unassigned",
                  "attributes": {
                    "chapter": "0",
                    "volume": null,
                    "title": "Prologue",
                    "translatedLanguage": "en"
                  },
                  "relationships": [{"type": "scanlation_group", "attributes": {"name": "Group Alpha"}}]
                }
              ]
            }
        """.trimIndent()

        val vol2Page2Json = """
            {
              "result": "ok",
              "total": 4,
              "limit": 3,
              "offset": 3,
              "data": [
                {
                  "id": "uuid-v2-ch19",
                  "attributes": {
                    "chapter": "19",
                    "volume": "2",
                    "title": "Prelude",
                    "translatedLanguage": "en"
                  },
                  "relationships": [{"type": "scanlation_group", "attributes": {"name": "Group Alpha"}}]
                }
              ]
            }
        """.trimIndent()

        val seenUrls = ArrayList<String>()
        val transport = object : SourceHttpTransport {
            override fun get(
                request: SourceHttpRequest,
                cancellationSignal: EngineCancellationSignal,
            ): SourceHttpResponse {
                seenUrls.add(request.url)
                val body = if (request.url.contains("offset=3")) vol2Page2Json else vol2Page1Json
                return SourceHttpResponse(200, request.url, emptyMap(), body)
            }
        }

        val engine = DefaultSourceEngine(httpTransport = transport)
        val snapshot = SourceConfigSnapshot(
            sourceId = "mangadex",
            configRevision = "1.1.14",
            config = mapOf(
                "source" to "mangadex",
                "version" to "1.1.14",
                "baseUrl" to "https://api.mangadex.org",
                "api" to mapOf(
                    "queryRules" to mapOf(
                        "chapters" to mapOf(
                            "enforceMultiValueParams" to mapOf(
                                "translatedLanguage[]" to emptyList<String>(),
                            ),
                            "ensureMultiValueParamsIfMissing" to mapOf(
                                "contentRating[]" to listOf("safe", "suggestive", "erotica", "pornographic"),
                            ),
                        ),
                    ),
                    "detail" to mapOf(
                        "chapters" to mapOf(
                            "endpoint" to "/chapter?manga={id}&translatedLanguage[]={language}&limit=3&order[chapter]=desc&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic",
                        ),
                    ),
                ),
            ),
        )
        assertTrue(engine.configureSource(snapshot))

        // Absent volume preserves existing behavior: no volume[] param, keeps all volumes + null unassigned.
        val unfiltered = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-vol-absent",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "en",
                    "scanGroup" to "Group Alpha",
                    "page" to 1,
                ),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, unfiltered.status)
        assertFalse(seenUrls[0].contains("volume[]="))
        @Suppress("UNCHECKED_CAST")
        val unfilteredChapters = unfiltered.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(3, unfilteredChapters.size)
        assertEquals("2", unfilteredChapters[0]["volume"])
        assertEquals("1", unfilteredChapters[1]["volume"])
        assertFalse(unfilteredChapters[2].containsKey("volume"))
        assertNull(unfilteredChapters[2]["volume"])

        // Selected volume="2" page 1 scopes request with volume[]=2 and filters out other/unassigned volumes.
        val vol2Page1 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-vol2-p1",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "en",
                    "scanGroup" to "Group Alpha",
                    "volume" to "2",
                    "page" to 1,
                ),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, vol2Page1.status)
        assertTrue(seenUrls[1].contains("volume[]=2"))
        assertTrue(seenUrls[1].contains("translatedLanguage[]=en"))
        @Suppress("UNCHECKED_CAST")
        val vol2P1Chapters = vol2Page1.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(1, vol2P1Chapters.size)
        assertEquals("uuid-v2-ch20", vol2P1Chapters[0]["id"])
        assertEquals("2", vol2P1Chapters[0]["volume"])

        @Suppress("UNCHECKED_CAST")
        val vol2Token = (vol2Page1.data!!["pagination"] as Map<String, Any?>)["nextToken"] as String
        assertNotNull(vol2Token)

        // Next page within volume="2" succeeds and preserves volume[]=2.
        val vol2Page2 = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-vol2-p2",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "en",
                    "scanGroup" to "Group Alpha",
                    "volume" to "2",
                    "pageToken" to vol2Token,
                ),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.OK, vol2Page2.status)
        assertTrue(seenUrls[2].contains("offset=3"))
        assertTrue(seenUrls[2].contains("volume[]=2"))
        @Suppress("UNCHECKED_CAST")
        val vol2P2Chapters = vol2Page2.data!!["chapters"] as List<Map<String, Any?>>
        assertEquals(1, vol2P2Chapters.size)
        assertEquals("uuid-v2-ch19", vol2P2Chapters[0]["id"])
        assertEquals("2", vol2P2Chapters[0]["volume"])
        @Suppress("UNCHECKED_CAST")
        val vol2P2Pagination = vol2Page2.data!!["pagination"] as Map<String, Any?>
        assertEquals(false, vol2P2Pagination["hasNext"])

        val callsBeforeCrossVolume = seenUrls.size

        // Cross-volume continuation (volume="1" with volume="2" token) fails before HTTP.
        val crossVolume = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-vol-cross",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "en",
                    "scanGroup" to "Group Alpha",
                    "volume" to "1",
                    "pageToken" to vol2Token,
                ),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, crossVolume.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, crossVolume.error?.code)
        assertEquals(callsBeforeCrossVolume, seenUrls.size)

        // Switching back to absent volume with volume="2" token also fails before HTTP.
        val crossToAbsent = engine.execute(
            request = SourceEngineRequest(
                version = 1,
                requestId = "req-vol-cross-absent",
                sourceId = "mangadex",
                configRevision = "1.1.14",
                operation = "chapters",
                params = mapOf(
                    "contentId" to "manga-uuid-1",
                    "language" to "en",
                    "scanGroup" to "Group Alpha",
                    "pageToken" to vol2Token,
                ),
            ),
            configuredSnapshot = snapshot,
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, crossToAbsent.status)
        assertEquals(SourceEngineErrorCode.INVALID_CONTINUATION, crossToAbsent.error?.code)
        assertEquals(callsBeforeCrossVolume, seenUrls.size)
    }
}
