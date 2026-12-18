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

    /**
     * Opens the stable `.part` staging file for a resumable download, keyed
     * by [downloadKey] (the plugin's `downloadId`). The file is created on
     * first byte written and kept across retry attempts: transient mid-stream
     * failures append to it via `Range` resume, and only terminal failure or
     * user cancellation removes it through [discardResumableStage].
     *
     * File-backed destinations stage inside the target directory; MediaStore
     * destinations (Android 10+, no `outputDir`) stage under [cacheDir] and
     * are copied into the pending row once by [commitResumableStage].
     */
    fun openResumableStage(
        destinationDir: String?,
        outputDir: File? = null,
        downloadKey: String,
        cacheDir: File,
    ): File {
        val relativeDir = destinationDir.orEmpty().trim('/')
        require(relativeDir.split('/').none { it == "." || it == ".." })
        val dir = fileDestinationDir(relativeDir, outputDir)
            ?: File(cacheDir, "kuron-video-staging")
        if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Cannot create output directory")
        return stagingFileFor(dir, downloadKey)
    }

    /**
     * Publishes a fully downloaded [staging] file produced by
     * [openResumableStage]: atomic unique rename (+ media scan) for
     * file-backed destinations, single copy into a new MediaStore pending row
     * otherwise. Consumes the staging file (renamed or deleted).
     */
    fun commitResumableStage(
        staging: File,
        fileName: String,
        mimeType: String,
        destinationDir: String?,
        outputDir: File? = null,
    ): String {
        require(fileName.isNotBlank() && File(fileName).name == fileName &&
            fileName != "." && fileName != ".." && '\\' !in fileName)
        val relativeDir = destinationDir.orEmpty().trim('/')
        require(relativeDir.split('/').none { it == "." || it == ".." })
        val dir = fileDestinationDir(relativeDir, outputDir)
        if (dir != null) {
            return commitStagedFile(dir, fileName, mimeType, staging)
        }
        try {
            return publish(fileName, mimeType, destinationDir, outputDir) { out ->
                staging.inputStream().use { it.copyTo(out) }
            }
        } finally {
            runCatching { staging.delete() }
        }
    }

    /** Drops a [staging] file from [openResumableStage] after terminal failure or cancel. */
    fun discardResumableStage(staging: File) {
        runCatching { staging.delete() }
    }

    /** Stable staging name inside [directory]; the key is sanitized so it can never traverse. */
    internal fun stagingFileFor(directory: File, downloadKey: String): File {
        val safe = downloadKey.filter { it.isLetterOrDigit() || it == '-' || it == '_' }
            .take(64).ifEmpty { "dl" }
        return File(directory, ".kuron-video-$safe.part")
    }

    /** File-backed destination for [relativeDir], or null when MediaStore publishing applies. */
    internal fun fileDestinationDir(relativeDir: String, outputDir: File?): File? {
        if (outputDir != null) return outputDir
        if (sdkInt < Build.VERSION_CODES.Q) return File(publicDownloads(), relativeDir)
        return null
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
                commitStagedFile(directory, fileName, mimeType, partial)
            }
        } finally {
            partial.delete()
        }
    }

    /**
     * Moves a fully written [staged] file into [directory] under a unique
     * name (existing files are never overwritten) and triggers a media scan.
     * Falls back to a stream copy when the rename crosses volumes.
     */
    private fun commitStagedFile(
        directory: File,
        fileName: String,
        mimeType: String,
        staged: File,
    ): String {
        if (!staged.isFile) throw IOException("Missing staged download")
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
            if (staged.renameTo(target)) {
                target
            } else {
                staged.inputStream().use { ins ->
                    target.outputStream().use { outs -> ins.copyTo(outs) }
                }
                runCatching { staged.delete() }
                target
            }
        }
        runCatching {
            MediaScannerConnection.scanFile(context, arrayOf(file.absolutePath), arrayOf(mimeType), null)
        }
        return Uri.fromFile(file).toString()
    }

    @Suppress("DEPRECATION")
    private fun publicDownloads() =
        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)

    private companion object {
        val filePublishLock = Any()
    }
}
