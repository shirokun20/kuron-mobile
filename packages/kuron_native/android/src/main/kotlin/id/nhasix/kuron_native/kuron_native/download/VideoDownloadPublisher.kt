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
        sourceId: String? = null,
        contentId: String? = null,
        write: (OutputStream) -> Unit,
    ): String {
        require(fileName.isNotBlank() && File(fileName).name == fileName &&
            fileName != "." && fileName != ".." && '\\' !in fileName)
        val structured = structuredVideoRelativeDir(sourceId, contentId)
        val relativeDir = structured ?: destinationDir.orEmpty().trim('/')
        require(relativeDir.split('/').none { it == "." || it == ".." })
        return when {
            outputDir != null -> {
                // Structured per-content foldering (mirrors manga nhasix layout);
                // legacy callers without source/content keep the flat root.
                val dir = if (structured != null) File(outputDir, structured) else outputDir
                publishFile(fileName, mimeType, dir, commit, write)
            }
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
        sourceId: String? = null,
        contentId: String? = null,
    ): File {
        val structured = structuredVideoRelativeDir(sourceId, contentId)
        val relativeDir = structured ?: destinationDir.orEmpty().trim('/')
        require(relativeDir.split('/').none { it == "." || it == ".." })
        val dir = fileDestinationDir(relativeDir, outputDir, structured)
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
        totalBytes: Long? = null,
        sourceId: String? = null,
        contentId: String? = null,
    ): String {
        require(fileName.isNotBlank() && File(fileName).name == fileName &&
            fileName != "." && fileName != ".." && '\\' !in fileName)
        val structured = structuredVideoRelativeDir(sourceId, contentId)
        val relativeDir = structured ?: destinationDir.orEmpty().trim('/')
        require(relativeDir.split('/').none { it == "." || it == ".." })
        validateStagedVideoSize(staging.length(), totalBytes)?.let { throw IOException(it) }
        val dir = fileDestinationDir(relativeDir, outputDir, structured)
        if (dir != null) {
            return commitStagedFile(dir, fileName, mimeType, staging)
        }
        try {
            return publish(
                fileName, mimeType, destinationDir, outputDir,
                write = { out -> staging.inputStream().use { it.copyTo(out) } },
                sourceId = sourceId,
                contentId = contentId,
            )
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
    internal fun fileDestinationDir(relativeDir: String, outputDir: File?, structured: String? = null): File? {
        if (outputDir != null) return if (structured != null) File(outputDir, structured) else outputDir
        if (sdkInt < Build.VERSION_CODES.Q) return File(publicDownloads(), relativeDir)
        return null
    }

    /**
     * Sanitizes one user/content-derived path segment: keeps alphanumerics,
     * `-`/`_`, collapses the rest to `_`, caps at 48 chars. Returns [fallback]
     * when nothing usable remains, so `..` traversal can never survive.
     */
    internal fun sanitizeVideoPathSegment(raw: String?, fallback: String): String {
        val cleaned = (raw ?: "").trim()
            .replace(Regex("[^a-zA-Z0-9_-]+"), "_")
            .trim { it == '_' }
        if (cleaned.isEmpty()) return fallback
        return cleaned.take(48)
    }

    /**
     * Structured video dir mirroring the manga `nhasix/<source>/<id>` layout,
     * with a trailing `video/` leaf: `nhasix/<safeSource>/<safeContent>/video`.
     * Null unless BOTH ids sanitize to something non-empty, so legacy callers
     * without ids keep the exact previous flat behavior.
     */
    internal fun structuredVideoRelativeDir(sourceId: String?, contentId: String?): String? {
        val safeSource = sanitizeVideoPathSegment(sourceId, "")
        if (safeSource.isEmpty()) return null
        val safeContent = sanitizeVideoPathSegment(contentId, "")
        if (safeContent.isEmpty()) return null
        return "nhasix/$safeSource/$safeContent/$VIDEO_SUBFOLDER"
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

    companion object {
        private val filePublishLock = Any()

        /**
         * Floor for unknown-total commits: servers/relays that omit
         * Content-Length make ANY EOF prefix look "complete", so anything
         * below this is a truncated/partial file, never a video.
         */
        const val MIN_COMPLETE_VIDEO_BYTES = 256L * 1024

        const val VIDEO_SUBFOLDER = "video"

        /**
         * Returns a rejection reason when [stagedSize] must NOT be committed
         * as a successful download, null when the commit may proceed:
         * empty files always fail; unknown totals below the floor fail; a
         * staged size below a known total is a truncated body. Pure function
         * so the plugin's fail-fast path and [commitResumableStage] share it.
         */
        fun validateStagedVideoSize(stagedSize: Long, totalBytes: Long?): String? {
            if (stagedSize <= 0L) {
                return "incomplete_video_download: staged file is empty (0 bytes)"
            }
            if (totalBytes != null) {
                if (stagedSize < totalBytes) {
                    return "incomplete_video_download: truncated body ($stagedSize/$totalBytes)"
                }
                return null
            }
            if (stagedSize < MIN_COMPLETE_VIDEO_BYTES) {
                return "incomplete_video_download: only $stagedSize bytes with unknown total " +
                    "(below ${MIN_COMPLETE_VIDEO_BYTES / 1024} KB floor)"
            }
            return null
        }
    }
}
