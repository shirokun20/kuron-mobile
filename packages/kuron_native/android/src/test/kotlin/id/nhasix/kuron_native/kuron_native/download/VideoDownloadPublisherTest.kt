package id.nhasix.kuron_native.kuron_native.download

import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import org.mockito.Mockito
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class VideoDownloadPublisherTest {
    @Test
    fun publishingToCustomRootSkipsMediaStoreAndPreservesAnExistingVideo() {
        val context = Mockito.mock(Context::class.java)
        val directory = Files.createTempDirectory("kuron-custom-output-").toFile()
        val uri = Mockito.mock(Uri::class.java)
        val existing = File(directory, "video.mp4").apply { writeText("existing") }
        val expected = File(directory, "video (1).mp4")
        Mockito.doReturn(expected.toURI().toString()).`when`(uri).toString()
        try {
            Mockito.mockStatic(Uri::class.java).use { androidUri ->
                androidUri.`when`<Uri> { Uri.fromFile(expected) }.thenReturn(uri)
                val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
                assertEquals(expected.toURI().toString(), publisher.publish("video.mp4", "video/mp4", "Kuron", directory) {
                    it.write("finished".toByteArray())
                })
            }
            assertEquals("existing", existing.readText())
            assertEquals("finished", expected.readText())
            assertEquals(setOf(existing.name, expected.name), directory.list().orEmpty().toSet())
            Mockito.verify(context, Mockito.never()).contentResolver
        } finally {
            directory.deleteRecursively()
        }
    }

    @Test
    fun failedFileWriteRemovesPartialWithoutTouchingExistingVideo() {
        val directory = Files.createTempDirectory("kuron-custom-output-").toFile()
        val context = Mockito.mock(Context::class.java)
        val existing = File(directory, "video.mp4").apply { writeText("existing") }
        try {
            val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
            assertFailsWith<IOException> {
                publisher.publish("video.mp4", "video/mp4", "Kuron", directory) {
                    it.write("partial".toByteArray())
                    throw IOException("Storage failed")
                }
            }
            assertEquals("existing", existing.readText())
            assertEquals(listOf(existing.name), directory.list().orEmpty().toList())
        } finally {
            directory.deleteRecursively()
        }
    }

    @Test
    fun cancelledPendingPublicationDeletesMediaStoreRowWithoutClearingPending() {
        val context = Mockito.mock(Context::class.java)
        val resolver = Mockito.mock(ContentResolver::class.java)
        val collection = Mockito.mock(Uri::class.java)
        val uri = Mockito.mock(Uri::class.java)
        Mockito.doReturn(resolver).`when`(context).contentResolver
        Mockito.doReturn(ByteArrayOutputStream()).`when`(resolver).openOutputStream(uri)
        Mockito.doReturn(uri).`when`(resolver).insert(Mockito.eq(collection), Mockito.any(ContentValues::class.java))

        Mockito.mockStatic(MediaStore.Downloads::class.java).use { mediaStore ->
            mediaStore.`when`<Uri> { MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY) }
                .thenReturn(collection)
            val job = HlsJob()
            val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
            assertFailsWith<IOException> {
                publisher.publish("video.mp4", "video/mp4", "Kuron", commit = job::commit) {
                    it.write("partial".toByteArray())
                    assertTrue(job.cancel())
                }
            }
        }
        Mockito.verify(resolver).delete(uri, null, null)
        Mockito.verify(resolver, Mockito.never()).update(Mockito.eq(uri), Mockito.any(), Mockito.isNull(), Mockito.isNull())
    }
}
