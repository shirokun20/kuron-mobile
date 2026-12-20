package id.nhasix.kuron_native.kuron_native.bubble

import android.content.Context
import id.nhasix.kuron_native.kuron_native.BubbleDetector as OrtBubbleDetector
import id.nhasix.kuron_native.kuron_native.OnnxModelManager
import java.io.Closeable
import java.io.File

/** Thrown when the ONNX model file is absent (runtime download, not an asset). */
class ModelNotDownloadedException(message: String = "bubble_detector.onnx not downloaded") :
    Exception(message)

/** Thrown when inference fails after the stale detector was dropped. */
class DetectionFailedException(message: String?, cause: Throwable? = null) :
    Exception(message, cause)

/**
 * Synchronized shared owner for the ORT-backed bubble detector (Fase 2.1).
 *
 * One process-wide instance per models dir (see [shared]): model existence
 * check, lazy publication, deletion, detection, and invalidation all take
 * the same lock, and multi-engine reference counting keeps `detach` from
 * one engine from closing the `OrtSession` while another engine is active.
 *
 * Blocking calls ([detect], [deleteModel]) must run off the Main Thread —
 * the plugin dispatches them on `conversionExecutor`.
 */
class BubbleDetectorManager(
    internal val modelsDir: File,
    private val modelFileName: String = DEFAULT_MODEL_FILE_NAME,
    private val detectorFactory: (Context) -> Detector = { ctx -> AndroidDetector(ctx) },
) {
    /** Minimal detector surface so unit tests can inject fakes (no ORT). */
    interface Detector : Closeable {
        fun detect(imageBytes: ByteArray, origWidth: Int, origHeight: Int): List<Map<String, Any>>
    }

    private class AndroidDetector(context: Context) : Detector {
        private val delegate = OrtBubbleDetector(context)
        override fun detect(
            imageBytes: ByteArray,
            origWidth: Int,
            origHeight: Int,
        ): List<Map<String, Any>> = delegate.detect(imageBytes, origWidth, origHeight)
        override fun close() = delegate.close()
    }

    private val lock = Any()
    private var detector: Detector? = null
    private var engines = 0

    fun onEngineAttached() {
        synchronized(lock) { engines++ }
    }

    fun onEngineDetached() {
        synchronized(lock) {
            if (engines > 0) engines--
            if (engines == 0) closeLocked()
        }
    }

    @Throws(
        ModelNotDownloadedException::class,
        DetectionFailedException::class,
        IllegalArgumentException::class,
    )
    fun detect(
        context: Context,
        imageBytes: ByteArray,
        origWidth: Int,
        origHeight: Int,
    ): List<Map<String, Any>> {
        if (imageBytes.isEmpty() || origWidth <= 0 || origHeight <= 0) {
            throw IllegalArgumentException("imageBytes, origWidth, origHeight required")
        }
        synchronized(lock) {
            // Admission control: a detect with no attached engine would build
            // a detector nobody will ever close (onEngineDetached is what
            // closes it), leaking the native session. This also rejects
            // workers arriving after teardown (engines back to zero).
            if (engines <= 0) {
                throw IllegalStateException("detect requires an attached engine")
            }
            if (!File(modelsDir, modelFileName).exists()) {
                throw ModelNotDownloadedException()
            }
            var current = detector
            if (current == null) {
                // applicationContext is non-null on device; fall back to the
                // given context for JVM unit tests (Mockito stub).
                val appContext = try {
                    context.applicationContext ?: context
                } catch (_: Exception) {
                    context
                }
                try {
                    current = detectorFactory(appContext)
                } catch (e: Exception) {
                    throw DetectionFailedException(e.message, e)
                }
                detector = current
            }
            try {
                return current.detect(imageBytes, origWidth, origHeight)
            } catch (e: ModelNotDownloadedException) {
                throw e
            } catch (e: IllegalArgumentException) {
                throw e
            } catch (e: Exception) {
                // Stale detector (model deleted after load): drop it so the
                // next call re-checks the file instead of crashing.
                closeLocked()
                throw DetectionFailedException(e.message, e)
            }
        }
    }

    /**
     * Deletes the model via [manager] and drops the cached detector so the
     * next `detect` re-checks the file. Blocking — call off Main Thread.
     */
    fun deleteModel(manager: OnnxModelManager): Boolean {
        synchronized(lock) {
            val removed = manager.delete()
            if (removed) closeLocked()
            return removed
        }
    }

    /** Drops the cached detector (model deleted or session stale). */
    fun invalidate() {
        synchronized(lock) { closeLocked() }
    }

    private fun closeLocked() {
        try {
            detector?.close()
        } catch (_: Exception) {
        }
        detector = null
    }

    companion object {
        const val DEFAULT_MODEL_FILE_NAME: String = OrtBubbleDetector.MODEL_FILE_NAME

        @Volatile
        private var sharedInstance: BubbleDetectorManager? = null

        /**
         * Process-wide owner for [modelsDir]. First-wins per directory; use
         * [resetSharedForTest] in unit tests.
         */
        @JvmStatic
        @Synchronized
        fun shared(modelsDir: File): BubbleDetectorManager {
            val current = sharedInstance
            if (current != null && current.modelsDir == modelsDir) return current
            return BubbleDetectorManager(modelsDir).also { sharedInstance = it }
        }

        @JvmStatic
        @Synchronized
        fun resetSharedForTest() {
            try {
                sharedInstance?.invalidate()
            } catch (_: Exception) {
            }
            sharedInstance = null
        }
    }
}
