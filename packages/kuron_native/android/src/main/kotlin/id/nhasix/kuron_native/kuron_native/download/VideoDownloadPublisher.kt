package id.nhasix.kuron_native.kuron_native.download

import android.content.ContentValues
import android.content.Context
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.IOException
import java.io.OutputStream

/** Publishes both progressive and muxed video after the final byte is written. */
internal class VideoDownloadPublisher(
    private val context: Context,
    private val sdkInt: Int = Build.VERSION.SDK_INT,
) {
    fun publish(
        fileName: String,
        mimeType: String,
        destinationDir: String?,
        outputDir: File? = null,
        commit: (() -> String) -> String = { it() },
        write: (OutputStream) -> Unit,
    ): String {
        require(fileName.isNotBlank() && File(fileName).name == fileName &&
            fileName != "." && fileName != ".." && '\\' !in fileName)
        val relativeDir = destinationDir.orEmpty().trim('/')
        require(relativeDir.split('/').none { it == "." || it == ".." })
        return when {
            outputDir != null -> publishFile(fileName, mimeType, outputDir, commit, write)
            sdkInt >= Build.VERSION_CODES.Q -> publishPending(fileName, mimeType, relativeDir, commit, write)
            else -> publishFile(fileName, mimeType, File(publicDownloads(), relativeDir), commit, write)
        }
    }

    private fun publishPending(
        fileName: String,
        mimeType: String,
        relativeDir: String,
        commit: (() -> String) -> String,
        write: (OutputStream) -> Unit,
    ): String {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, fileName)
            put(MediaStore.Downloads.MIME_TYPE, mimeType)
            put(MediaStore.Downloads.RELATIVE_PATH, listOfNotNull(Environment.DIRECTORY_DOWNLOADS, relativeDir.takeIf(String::isNotEmpty)).joinToString("/"))
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val uri = resolver.insert(collection, values)
            ?: throw IOException("Cannot create pending download")
        var published = false
        try {
            val output = resolver.openOutputStream(uri) ?: throw IOException("Cannot open pending download")
            output.use(write)
            return commit {
                val ready = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
                if (resolver.update(uri, ready, null, null) != 1) {
                    throw IOException("Cannot publish pending download")
                }
                published = true
                uri.toString()
            }
        } finally {
            if (!published) {
                runCatching { resolver.delete(uri, null, null) }
                    .onFailure { android.util.Log.w("VideoDownload", "Could not remove pending download") }
            }
        }
    }

    private fun publishFile(
        fileName: String,
        mimeType: String,
        directory: File,
        commit: (() -> String) -> String,
        write: (OutputStream) -> Unit,
    ): String {
        if (!directory.isDirectory && !directory.mkdirs()) throw IOException("Cannot create output directory")
        val partial = File.createTempFile(".kuron-video-", ".part", directory)
        try {
            partial.outputStream().use(write)
            return commit {
                val file = synchronized(filePublishLock) {
                    var target = File(directory, fileName)
                    val stem = fileName.substringBeforeLast('.')
                    val extension = fileName.substringAfterLast('.', "")
                        .takeIf { '.' in fileName && it.isNotEmpty() }?.let { ".$it" }.orEmpty()
                    var suffix = 1
                    while (target.exists()) {
                        target = File(directory, "$stem ($suffix)$extension")
                        suffix++
                    }
                    if (!partial.renameTo(target)) throw IOException("Cannot publish download")
                    target
                }
                runCatching {
                    MediaScannerConnection.scanFile(context, arrayOf(file.absolutePath), arrayOf(mimeType), null)
                }
                Uri.fromFile(file).toString()
            }
        } finally {
            partial.delete()
        }
    }

    @Suppress("DEPRECATION")
    private fun publicDownloads() =
        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)

    private companion object {
        val filePublishLock = Any()
    }
}
