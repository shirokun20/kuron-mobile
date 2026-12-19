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
                    publisher.commitResumableStage(staging, "video.mp4", "video/mp4", "Kuron", directory, totalBytes = 9L),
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
                    publisher.commitResumableStage(staging, "video.mp4", "video/mp4", "Kuron", directory, totalBytes = 7L),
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
                    publisher.commitResumableStage(staging, "video.mp4", "video/mp4", null, null, totalBytes = 14L),
                )
                assertEquals("bytes-1bytes-2", sink.toString(Charsets.UTF_8))
                assertTrue(!staging.exists())
            }
        } finally {
            cache.deleteRecursively()
        }
    }

    @Test
    fun stagedSizeValidationRejectsEmptyAndUndersizedUnknownTotals() {
        // P0: empty is never committable, with or without a known total.
        assertTrue(VideoDownloadPublisher.validateStagedVideoSize(0L, null)!!.contains("incomplete_video_download"))
        assertTrue(VideoDownloadPublisher.validateStagedVideoSize(0L, 1024L)!!.contains("incomplete_video_download"))
        assertTrue(VideoDownloadPublisher.validateStagedVideoSize(-1L, null)!!.contains("incomplete_video_download"))
        // Unknown total below the 256 KiB floor: truncated prefix, reject.
        assertTrue(
            VideoDownloadPublisher.validateStagedVideoSize(256L * 1024 - 1, null)!!
                .contains("incomplete_video_download"),
        )
        // Unknown total at/above the floor: commit may proceed.
        assertEquals(null, VideoDownloadPublisher.validateStagedVideoSize(256L * 1024, null))
        assertEquals(null, VideoDownloadPublisher.validateStagedVideoSize(10L * 1024 * 1024, null))
        // Known total mismatch: staged below total is a truncated body.
        assertTrue(
            VideoDownloadPublisher.validateStagedVideoSize(100L, 101L)!!
                .contains("truncated body"),
        )
        // Known total met or exceeded: commit may proceed.
        assertEquals(null, VideoDownloadPublisher.validateStagedVideoSize(101L, 101L))
        assertEquals(null, VideoDownloadPublisher.validateStagedVideoSize(200L, 101L))
    }

    @Test
    fun sanitizeBlocksTraversalAndCapsLength() {
        val publisher = VideoDownloadPublisher(Mockito.mock(Context::class.java), Build.VERSION_CODES.Q)
        assertEquals("evil", publisher.sanitizeVideoPathSegment("../../evil", "fallback"))
        assertEquals("a_b", publisher.sanitizeVideoPathSegment("a/../b", "fallback"))
        assertEquals("javtiful", publisher.sanitizeVideoPathSegment(" javtiful ", "fallback"))
        assertEquals("fallback", publisher.sanitizeVideoPathSegment(null, "fallback"))
        assertEquals("fallback", publisher.sanitizeVideoPathSegment("..", "fallback"))
        assertEquals("fallback", publisher.sanitizeVideoPathSegment("///", "fallback"))
        assertEquals(48, publisher.sanitizeVideoPathSegment("a".repeat(100), "fallback").length)
    }

    @Test
    fun structuredRelativeDirRequiresBothIds() {
        val publisher = VideoDownloadPublisher(Mockito.mock(Context::class.java), Build.VERSION_CODES.Q)
        assertEquals(
            "nhasix/javtiful/116975/video",
            publisher.structuredVideoRelativeDir("javtiful", "116975"),
        )
        assertEquals(null, publisher.structuredVideoRelativeDir(null, "116975"))
        assertEquals(null, publisher.structuredVideoRelativeDir("javtiful", null))
        assertEquals(null, publisher.structuredVideoRelativeDir("../..", ".."))
        // Traversal inside ids is sanitized, never escapes the nhasix root.
        assertEquals(
            "nhasix/a_b/c_d/video",
            publisher.structuredVideoRelativeDir("a/../b", "c/d"),
        )
    }

    @Test
    fun commitResumableStagePublishesIntoStructuredVideoFolder() {
        val context = Mockito.mock(Context::class.java)
        val directory = Files.createTempDirectory("kuron-structured-").toFile()
        val cache = Files.createTempDirectory("kuron-structured-cache-").toFile()
        try {
            val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
            val staging = publisher.openResumableStage("Kuron", directory, "vid_struct", cache, "javtiful", "116975")
            assertEquals(
                File(directory, "nhasix/javtiful/116975/video"),
                staging.parentFile,
            )
            staging.writeBytes("structured-bytes".toByteArray())
            val uri = Mockito.mock(Uri::class.java)
            val expected = File(directory, "nhasix/javtiful/116975/video/ep1.mp4")
            Mockito.doReturn(expected.toURI().toString()).`when`(uri).toString()
            Mockito.mockStatic(Uri::class.java).use { androidUri ->
                androidUri.`when`<Uri> { Uri.fromFile(expected) }.thenReturn(uri)
                assertEquals(
                    expected.toURI().toString(),
                    publisher.commitResumableStage(
                        staging, "ep1.mp4", "video/mp4", "Kuron", directory,
                        totalBytes = 16L, sourceId = "javtiful", contentId = "116975",
                    ),
                )
            }
            assertEquals("structured-bytes", expected.readText())
            assertTrue(!staging.exists())
        } finally {
            directory.deleteRecursively()
            cache.deleteRecursively()
        }
    }

    @Test
    fun commitResumableStageRejectsUndersizedUnknownTotalWithoutConsuming() {
        val context = Mockito.mock(Context::class.java)
        val directory = Files.createTempDirectory("kuron-reject-").toFile()
        val cache = Files.createTempDirectory("kuron-reject-cache-").toFile()
        try {
            val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
            val staging = publisher.openResumableStage("Kuron", directory, "vid_tiny", cache)
            staging.writeBytes("tiny".toByteArray())
            val failure = assertFailsWith<IOException> {
                publisher.commitResumableStage(staging, "tiny.mp4", "video/mp4", "Kuron", directory)
            }
            assertTrue(failure.message!!.contains("incomplete_video_download"))
            // Rejected before publish: staging stays for the caller to discard.
            assertTrue(staging.exists())
        } finally {
            directory.deleteRecursively()
            cache.deleteRecursively()
        }
    }

    @Test
    fun mediaStoreCommitWithIdsSucceedsAndConsumesStaging() {
        // NOTE: unitTests.returnDefaultValues makes ContentValues.put a no-op,
        // so RELATIVE_PATH bytes are not observable here; the relative dir
        // itself is pinned by structuredRelativeDirRequiresBothIds, and this
        // test pins the end-to-end MediaStore commit with ids present.
        val context = Mockito.mock(Context::class.java)
        val resolver = Mockito.mock(ContentResolver::class.java)
        val collection = Mockito.mock(Uri::class.java)
        val uri = Mockito.mock(Uri::class.java)
        Mockito.doReturn(resolver).`when`(context).contentResolver
        Mockito.doReturn(uri).`when`(resolver).insert(Mockito.eq(collection), Mockito.any(ContentValues::class.java))
        Mockito.doReturn(ByteArrayOutputStream()).`when`(resolver).openOutputStream(uri)
        Mockito.doReturn(1).`when`(resolver)
            .update(Mockito.eq(uri), Mockito.any(ContentValues::class.java), Mockito.isNull(), Mockito.isNull())
        Mockito.doReturn("content://media/video/9").`when`(uri).toString()
        val cache = Files.createTempDirectory("kuron-ms-struct-cache-").toFile()
        try {
            Mockito.mockStatic(MediaStore.Downloads::class.java).use { mediaStore ->
                mediaStore.`when`<Uri> { MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY) }
                    .thenReturn(collection)
                val publisher = VideoDownloadPublisher(context, Build.VERSION_CODES.Q)
                val staging = publisher.openResumableStage("Kuron", null, "vid_ms", cache, "javtiful", "116975")
                staging.writeBytes("ms-bytes".toByteArray())
                assertEquals(
                    "content://media/video/9",
                    publisher.commitResumableStage(
                        staging, "ep9.mp4", "video/mp4", "Kuron", null,
                        totalBytes = 8L, sourceId = "javtiful", contentId = "116975",
                    ),
                )
                assertTrue(!staging.exists())
            }
            Mockito.verify(resolver).insert(Mockito.eq(collection), Mockito.any(ContentValues::class.java))
        } finally {
            cache.deleteRecursively()
        }
    }
}
