package id.nhasix.kuron_native.kuron_native.bubble

import java.io.Closeable
import java.io.File
import java.nio.file.Files
import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Fase 2.1 — [BubbleDetectorManager] shared-owner contracts on plain JVM.
 *
 * A fake [BubbleDetectorManager.Detector] stands in for the ORT-backed
 * `BubbleDetector` (native lib unavailable in unit tests); the production
 * factory is only referenced, never constructed, here.
 */
internal class BubbleDetectorManagerTest {

    private class FakeDetector(
        val onDetect: (ByteArray, Int, Int) -> List<Map<String, Any>> = { _, _, _ ->
            listOf(mapOf("x" to 1, "y" to 2, "w" to 3, "h" to 4, "confidence" to 0.9))
        },
    ) : BubbleDetectorManager.Detector {
        var closes = 0
        var detects = 0
        override fun detect(imageBytes: ByteArray, origWidth: Int, origHeight: Int): List<Map<String, Any>> {
            detects++
            return onDetect(imageBytes, origWidth, origHeight)
        }
        override fun close() {
            closes++
        }
    }

    private fun managerIn(
        dir: File,
        withModel: Boolean = true,
        factory: (android.content.Context) -> BubbleDetectorManager.Detector = {
            throw AssertionError("factory must not run without model file")
        },
    ): BubbleDetectorManager {
        if (withModel) File(dir, BubbleDetectorManager.DEFAULT_MODEL_FILE_NAME).apply {
            parentFile?.mkdirs()
            writeBytes(byteArrayOf(1, 2, 3))
        }
        return BubbleDetectorManager(dir, detectorFactory = factory)
    }

    private fun mockContext(): android.content.Context =
        org.mockito.Mockito.mock(android.content.Context::class.java)

    @Test
    fun detect_withoutAttachedEngine_isRejectedBeforeTouchingDetector() {
        val dir = Files.createTempDirectory("no-engine").toFile()
        var built = 0
        val manager = managerIn(dir, factory = { FakeDetector().also { built++ } })
        assertFailsWith<IllegalStateException> {
            manager.detect(mockContext(), byteArrayOf(1), 10, 10)
        }
        assertEquals(0, built)
    }

    @Test
    fun detect_afterFullDetach_isRejected() {
        val dir = Files.createTempDirectory("detached").toFile()
        val fake = FakeDetector()
        val manager = managerIn(dir, factory = { fake })
        val ctx = mockContext()
        manager.onEngineAttached()
        manager.detect(ctx, byteArrayOf(1), 10, 10)
        manager.onEngineDetached()
        assertFailsWith<IllegalStateException> {
            manager.detect(ctx, byteArrayOf(1), 10, 10)
        }
        assertEquals(1, fake.detects)
    }

    @Test
    fun detect_withoutModelFile_throwsNotDownloadedAndNeverBuildsDetector() {
        val dir = Files.createTempDirectory("no-model").toFile()
        val manager = managerIn(dir, withModel = false)
        manager.onEngineAttached()
        assertFailsWith<ModelNotDownloadedException> {
            manager.detect(mockContext(), byteArrayOf(1), 10, 10)
        }
    }

    @Test
    fun detect_invalidArgs_throwsBeforeTouchingDetector() {
        val dir = Files.createTempDirectory("bad-args").toFile()
        var built = 0
        val manager = managerIn(dir, factory = { FakeDetector().also { built++ } })
        val ctx = mockContext()
        assertFailsWith<IllegalArgumentException> { manager.detect(ctx, byteArrayOf(), 10, 10) }
        assertFailsWith<IllegalArgumentException> { manager.detect(ctx, byteArrayOf(1), 0, 10) }
        assertFailsWith<IllegalArgumentException> { manager.detect(ctx, byteArrayOf(1), 10, -1) }
        assertEquals(0, built)
    }

    @Test
    fun detect_factoryFailure_surfacesAsDetectionFailedAndClearsStale() {
        val dir = Files.createTempDirectory("factory-fail").toFile()
        var attempts = 0
        val manager = managerIn(
            dir,
            factory = {
                attempts++
                throw RuntimeException("nnapi boom")
            },
        )
        manager.onEngineAttached()
        assertFailsWith<DetectionFailedException> {
            manager.detect(mockContext(), byteArrayOf(1), 10, 10)
        }
        // Stale reference cleared: the next call retries the factory.
        assertFailsWith<DetectionFailedException> {
            manager.detect(mockContext(), byteArrayOf(1), 10, 10)
        }
        assertEquals(2, attempts)
    }

    @Test
    fun multiEngine_detachKeepsActiveEngineAlive() {
        val dir = Files.createTempDirectory("engines").toFile()
        val fake = FakeDetector()
        val manager = managerIn(dir, factory = { fake })
        val ctx = mockContext()
        manager.onEngineAttached()
        manager.onEngineAttached()
        manager.detect(ctx, byteArrayOf(1), 10, 10)
        manager.onEngineDetached()
        // One engine still active: detector must NOT be closed.
        assertEquals(0, fake.closes)
        manager.detect(ctx, byteArrayOf(1), 10, 10)
        assertEquals(2, fake.detects)
        manager.onEngineDetached()
        // Last engine out: session closed exactly once.
        assertEquals(1, fake.closes)
    }

    @Test
    fun deleteModel_invalidatesDetectorSoNextDetectRebuilds() {
        val dir = Files.createTempDirectory("delete-race").toFile()
        var builds = 0
        val fakes = mutableListOf<FakeDetector>()
        val manager = managerIn(
            dir,
            factory = { FakeDetector().also { builds++; fakes.add(it) } },
        )
        val ctx = mockContext()
        manager.onEngineAttached()
        manager.detect(ctx, byteArrayOf(1), 10, 10)
        assertEquals(1, builds)
        // Simulate model deletion on disk, then invalidate like the
        // OnnxModelManager.onDeleted callback does.
        File(dir, BubbleDetectorManager.DEFAULT_MODEL_FILE_NAME).delete()
        manager.invalidate()
        assertEquals(1, fakes.single().closes)
        assertFailsWith<ModelNotDownloadedException> {
            manager.detect(ctx, byteArrayOf(1), 10, 10)
        }
        assertEquals(1, builds)
    }

    @Test
    fun deleteModel_delegatesToOnnxManagerAndReturnsRemoved() {
        val dir = Files.createTempDirectory("delete-delegate").toFile()
        val modelsDir = Files.createTempDirectory("onnx-models").toFile()
        File(modelsDir, "bubble_detector.onnx").writeBytes(byteArrayOf(9))
        val onnx = id.nhasix.kuron_native.kuron_native.OnnxModelManager(modelsDir)
        val manager = BubbleDetectorManager(modelsDir, detectorFactory = { FakeDetector() })
        assertTrue(manager.deleteModel(onnx))
        assertFalse(File(modelsDir, "bubble_detector.onnx").exists())
        assertFalse(manager.deleteModel(onnx))
    }
}
