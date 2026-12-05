package id.nhasix.kuron_native.kuron_native.sourceengine

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Hermetic JVM tests for [EhentaiPartResultMapper].
 */
internal class EhentaiPartResultMapperTest {

    @Test
    fun `complete middle part maps to ok with downloadReady true and prev-next navigation`() {
        val reply = EhentaiPartResultMapper.map(
            EhentaiPartResultMapper.SelectedPartInput(
                requestId = "req-part-2",
                partId = "__ehpart__:123:abc:1",
                maxGalleryPage = 2,
                expectedPageCount = 2,
                pages = listOf(
                    EhentaiPartResultMapper.PreResolvedPageInput(3, "https://cdn.example/p3.webp"),
                    EhentaiPartResultMapper.PreResolvedPageInput(4, "https://cdn.example/p4.webp"),
                ),
                globalHeaders = mapOf("User-Agent" to "Kuron/2.0"),
            ),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        assertNull(reply.error)
        val data = reply.data
        assertNotNull(data)
        assertEquals("__ehpart__:123:abc:1", data["chapterId"])
        assertEquals("Part 2", data["chapterTitle"])
        assertEquals("https://e-hentai.org/g/123/abc/?p=1", data["referer"])
        assertEquals(true, data["downloadReady"])
        assertEquals("__ehpart__:123:abc:0", data["prevChapterId"])
        assertEquals("Part 1", data["prevChapterTitle"])
        assertEquals("__ehpart__:123:abc:2", data["nextChapterId"])
        assertEquals("Part 3", data["nextChapterTitle"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(2, pages.size)
        assertEquals(3, pages[0]["pageNumber"])
        assertEquals("https://cdn.example/p3.webp", pages[0]["url"])
        assertEquals("directImage", pages[0]["kind"])
        assertEquals(4, pages[1]["pageNumber"])
        assertEquals("https://cdn.example/p4.webp", pages[1]["url"])
    }

    @Test
    fun `repeated URLs at distinct positions are preserved in order`() {
        val repeatedUrl = "https://cdn.example/shared-blank.png"
        val reply = EhentaiPartResultMapper.map(
            EhentaiPartResultMapper.SelectedPartInput(
                requestId = "req-dup",
                partId = "__ehpart__:123:abc:0",
                maxGalleryPage = 2,
                pages = listOf(
                    EhentaiPartResultMapper.PreResolvedPageInput(1, repeatedUrl),
                    EhentaiPartResultMapper.PreResolvedPageInput(2, "https://cdn.example/p2.png"),
                    EhentaiPartResultMapper.PreResolvedPageInput(3, repeatedUrl),
                ),
            ),
        )

        assertEquals(SourceEngineStatus.OK, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(true, data["downloadReady"])
        assertNull(data["prevChapterId"])
        assertEquals("__ehpart__:123:abc:1", data["nextChapterId"])

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(3, pages.size)
        assertEquals(listOf(1, 2, 3), pages.map { it["pageNumber"] })
        assertEquals(
            listOf(repeatedUrl, "https://cdn.example/p2.png", repeatedUrl),
            pages.map { it["url"] },
        )
    }

    @Test
    fun `missing required pages produce partial reply with downloadReady false`() {
        val reply = EhentaiPartResultMapper.map(
            EhentaiPartResultMapper.SelectedPartInput(
                requestId = "req-partial",
                partId = "__ehpart__:123:abc:2",
                maxGalleryPage = 2,
                expectedPageCount = 3,
                pages = listOf(
                    EhentaiPartResultMapper.PreResolvedPageInput(5, "https://cdn.example/p5.webp"),
                    EhentaiPartResultMapper.PreResolvedPageInput(6, null),
                    EhentaiPartResultMapper.PreResolvedPageInput(7, "   "),
                ),
            ),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(false, data["downloadReady"])
        assertEquals("__ehpart__:123:abc:1", data["prevChapterId"])
        assertNull(data["nextChapterId"])

        val error = assertNotNull(reply.error)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, error.code)
        assertTrue(error.retryable)

        @Suppress("UNCHECKED_CAST")
        val pages = data["pages"] as List<Map<String, Any?>>
        assertEquals(listOf("directImage", "unresolved", "unresolved"), pages.map { it["kind"] })
        assertEquals(listOf("https://cdn.example/p5.webp", null, null), pages.map { it["url"] })
    }

    @Test
    fun `fewer resolved pages than expectedPageCount marks part partial with downloadReady false`() {
        val reply = EhentaiPartResultMapper.map(
            EhentaiPartResultMapper.SelectedPartInput(
                requestId = "req-short",
                partId = "__ehpart__:321:xyz:0",
                maxGalleryPage = 0,
                expectedPageCount = 2,
                pages = listOf(
                    EhentaiPartResultMapper.PreResolvedPageInput(1, "https://cdn.example/p1.webp"),
                ),
            ),
        )

        assertEquals(SourceEngineStatus.PARTIAL, reply.status)
        val data = assertNotNull(reply.data)
        assertEquals(false, data["downloadReady"])
    }

    @Test
    fun `empty pages, all unresolved pages, and invalid part IDs map to typed error`() {
        val emptyReply = EhentaiPartResultMapper.map(
            EhentaiPartResultMapper.SelectedPartInput(
                requestId = "req-empty",
                partId = "__ehpart__:321:xyz:0",
                maxGalleryPage = 0,
                pages = emptyList(),
            ),
        )
        assertEquals(SourceEngineStatus.ERROR, emptyReply.status)
        assertNull(emptyReply.data)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, emptyReply.error?.code)

        val allUnresolvedReply = EhentaiPartResultMapper.map(
            EhentaiPartResultMapper.SelectedPartInput(
                requestId = "req-all-null",
                partId = "__ehpart__:321:xyz:0",
                maxGalleryPage = 0,
                pages = listOf(
                    EhentaiPartResultMapper.PreResolvedPageInput(1, null),
                    EhentaiPartResultMapper.PreResolvedPageInput(2, ""),
                ),
            ),
        )
        assertEquals(SourceEngineStatus.ERROR, allUnresolvedReply.status)
        assertNull(allUnresolvedReply.data)
        assertEquals(SourceEngineErrorCode.PARSE_FAILURE, allUnresolvedReply.error?.code)

        val invalidIdReply = EhentaiPartResultMapper.map(
            EhentaiPartResultMapper.SelectedPartInput(
                requestId = "req-bad-id",
                partId = "invalid-part-id",
                maxGalleryPage = 0,
                pages = listOf(
                    EhentaiPartResultMapper.PreResolvedPageInput(1, "https://cdn.example/p1.webp"),
                ),
            ),
        )
        assertEquals(SourceEngineStatus.ERROR, invalidIdReply.status)
        assertNull(invalidIdReply.data)
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, invalidIdReply.error?.code)
    }
}
