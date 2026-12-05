package id.nhasix.kuron_native.kuron_native.download

import kotlin.test.Test
import kotlin.test.assertEquals

class DownloadPagePayloadTest {
    @Test
    fun keepsHeadersWithEachOrderedPageEvenWhenUrlsRepeatAndPositionsStartLater() {
        val pages = parseDownloadPages(
            """
            [
              {"pageNumber":3,"url":"https://example.test/img","referer":"https://example.test/part"},
              {"pageNumber":4,"url":"https://example.test/img","headers":{"referer":"https://example.test/page","X-Page-Token":"4"}}
            ]
            """.trimIndent()
        )

        assertEquals(
            listOf(
                DownloadPage("https://example.test/img", mapOf("Referer" to "https://example.test/part")),
                DownloadPage("https://example.test/img", mapOf("referer" to "https://example.test/page", "X-Page-Token" to "4")),
            ),
            pages,
        )
    }

    @Test
    fun readsLegacyPersistedUrlLists() {
        assertEquals(
            listOf(DownloadPage("https://example.test/img")),
            parseDownloadPages("""["https://example.test/img"]"""),
        )
    }
}
