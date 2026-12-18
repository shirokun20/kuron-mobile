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
    @Test
    fun resumableStageAppendsAcrossRetriesAndCommitsOnce() {
        val context = Mockito.mock(Context::class.java)
        val directory = Files.createTempDirectory("kuron-resume-").toFile()
        val cache = Files.createTempDirectory("kuron-resume-cache-").toFile()
        try {
            val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
            val staging = publisher.openResumableStage("Kuron", directory, "vid_127", cache)
            // Same key reopens the same file: an intermediate retry must not delete it.
            assertEquals(staging, publisher.openResumableStage("Kuron", directory, "vid_127", cache))
            java.io.FileOutputStream(staging, true).use { it.write("HEAD".toByteArray()) }
            java.io.FileOutputStream(staging, true).use { it.write("-TAIL".toByteArray()) }
            assertEquals("HEAD-TAIL", staging.readText())
            assertTrue(staging.exists())
            val uri = Mockito.mock(Uri::class.java)
            val expected = File(directory, "video.mp4")
            Mockito.doReturn(expected.toURI().toString()).`when`(uri).toString()
            Mockito.mockStatic(Uri::class.java).use { androidUri ->
                androidUri.`when`<Uri> { Uri.fromFile(expected) }.thenReturn(uri)
                assertEquals(
                    expected.toURI().toString(),
                    publisher.commitResumableStage(staging, "video.mp4", "video/mp4", "Kuron", directory),
                )
            }
            assertEquals("HEAD-TAIL", expected.readText())
            assertTrue(!staging.exists())
        } finally {
            directory.deleteRecursively()
            cache.deleteRecursively()
        }
    }

    @Test
    fun resumableStageKeyCannotTraverseAndCommitUniquifies() {
        val context = Mockito.mock(Context::class.java)
        val directory = Files.createTempDirectory("kuron-resume-").toFile()
        val cache = Files.createTempDirectory("kuron-resume-cache-").toFile()
        try {
            val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
            val staging = publisher.openResumableStage("Kuron", directory, "../../evil", cache)
            assertEquals(directory, staging.parentFile)
            assertTrue(".." !in staging.name && '/' !in staging.name && '\\' !in staging.name)
            val existing = File(directory, "video.mp4").apply { writeText("existing") }
            staging.writeBytes("resumed".toByteArray())
            val uri = Mockito.mock(Uri::class.java)
            val uniquified = File(directory, "video (1).mp4")
            Mockito.doReturn(uniquified.toURI().toString()).`when`(uri).toString()
            Mockito.mockStatic(Uri::class.java).use { androidUri ->
                androidUri.`when`<Uri> { Uri.fromFile(uniquified) }.thenReturn(uri)
                assertEquals(
                    uniquified.toURI().toString(),
                    publisher.commitResumableStage(staging, "video.mp4", "video/mp4", "Kuron", directory),
                )
            }
            assertEquals("existing", existing.readText())
            assertEquals("resumed", uniquified.readText())
        } finally {
            directory.deleteRecursively()
            cache.deleteRecursively()
        }
    }

    @Test
    fun discardRemovesPartialOnlyOnTerminalOrCancel() {
        val context = Mockito.mock(Context::class.java)
        val directory = Files.createTempDirectory("kuron-resume-").toFile()
        val cache = Files.createTempDirectory("kuron-resume-cache-").toFile()
        try {
            val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
            val staging = publisher.openResumableStage("Kuron", directory, "vid_9", cache)
            staging.writeBytes("partial".toByteArray())
            publisher.discardResumableStage(staging)
            assertTrue(!staging.exists())
        } finally {
            directory.deleteRecursively()
            cache.deleteRecursively()
        }
    }

    @Test
    fun mediaStoreResumableStageCopiesFromCacheOnceComplete() {
        val context = Mockito.mock(Context::class.java)
        val resolver = Mockito.mock(ContentResolver::class.java)
        val collection = Mockito.mock(Uri::class.java)
        val uri = Mockito.mock(Uri::class.java)
        val sink = ByteArrayOutputStream()
        Mockito.doReturn(resolver).`when`(context).contentResolver
        Mockito.doReturn(uri).`when`(resolver).insert(Mockito.eq(collection), Mockito.any(ContentValues::class.java))
        Mockito.doReturn(sink).`when`(resolver).openOutputStream(uri)
        Mockito.doReturn(1).`when`(resolver)
            .update(Mockito.eq(uri), Mockito.any(ContentValues::class.java), Mockito.isNull(), Mockito.isNull())
        Mockito.doReturn("content://media/video/1").`when`(uri).toString()
        val cache = Files.createTempDirectory("kuron-resume-cache-").toFile()
        try {
            Mockito.mockStatic(MediaStore.Downloads::class.java).use { mediaStore ->
                mediaStore.`when`<Uri> { MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY) }
                    .thenReturn(collection)
                val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
                val staging = publisher.openResumableStage(null, null, "vid_133", cache)
                assertEquals(File(cache, "kuron-video-staging"), staging.parentFile)
                staging.writeBytes("bytes-1".toByteArray())
                staging.appendBytes("bytes-2".toByteArray())
                assertEquals(
                    "content://media/video/1",
                    publisher.commitResumableStage(staging, "video.mp4", "video/mp4", null, null),
                )
                assertEquals("bytes-1bytes-2", sink.toString(Charsets.UTF_8))
                assertTrue(!staging.exists())
            }
        } finally {
            cache.deleteRecursively()
        }
    }
}
