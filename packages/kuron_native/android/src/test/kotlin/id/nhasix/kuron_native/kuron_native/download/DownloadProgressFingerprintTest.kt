package id.nhasix.kuron_native.kuron_native.download

import org.junit.jupiter.api.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals

// Regression test for the 19/20 stall: while the final image streams (or
// restarts after pause/resume), the dedup fingerprint must keep emitting on
// forward byte movement and stay silent on identical repeats. Completed
// counts are never fabricated here — only movement visibility is asserted.
class DownloadProgressFingerprintTest {
    @Test
    fun frozenFinalImageWithoutBytesDedupes() {
        val first = DownloadHandler.progressFingerprint("RUNNING", 19, 20)
        val repeat = DownloadHandler.progressFingerprint("RUNNING", 19, 20)
        assertEquals(first, repeat)
    }

    @Test
    fun advancingBytesChangeFingerprintAtSameCompletedCount() {
        val start = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 102400L, activeTotal = 409600L
        )
        val moved = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 256000L, activeTotal = 409600L
        )
        assertNotEquals(start, moved)
    }

    @Test
    fun identicalBytesWithinBucketStaySilent() {
        val first = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 102400L, activeTotal = 409600L
        )
        // Same 10% bucket (25% vs 26%): no new emission, no spam.
        val repeat = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 106500L, activeTotal = 409600L
        )
        assertEquals(first, repeat)
    }

    @Test
    fun resumeRestartFromByteZeroEmitsAgain() {
        // Pre-pause: final image mid-transfer at 250 KiB of 400 KiB.
        val prePause = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 256000L, activeTotal = 409600L
        )
        // Post-resume: worker rescans 19 valid pages and restarts page 20
        // from byte 0. Same completed count, fresh byte signal → must emit
        // so the UI leaves the frozen 19/20 behind.
        val restarted = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 8192L, activeTotal = 409600L
        )
        assertNotEquals(prePause, restarted)

        // Re-emitting the exact restarted state stays silent.
        val restartedRepeat = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 8192L, activeTotal = 409600L
        )
        assertEquals(restarted, restartedRepeat)
    }

    @Test
    fun unknownLengthBucketsByBytes() {
        val first = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 48000L, activeTotal = -1L
        )
        // Same 256 KiB bucket: silent (indeterminate, but not spammy).
        val sameBucket = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 90000L, activeTotal = -1L
        )
        assertEquals(first, sameBucket)

        // Next 256 KiB bucket: visible forward movement.
        val nextBucket = DownloadHandler.progressFingerprint(
            "RUNNING", 19, 20,
            activePage = 20, activeBytes = 300000L, activeTotal = -1L
        )
        assertNotEquals(first, nextBucket)
    }

    @Test
    fun differentActivePagesFingerprintDifferently() {
        val page19 = DownloadHandler.progressFingerprint(
            "RUNNING", 18, 20,
            activePage = 19, activeBytes = 100000L, activeTotal = 400000L
        )
        val page20 = DownloadHandler.progressFingerprint(
            "RUNNING", 18, 20,
            activePage = 20, activeBytes = 100000L, activeTotal = 400000L
        )
        assertNotEquals(page19, page20)
    }

    @Test
    fun idleCompletionEmissionKeepsLegacyShape() {
        // Completion-only emissions carry no active page: identical shape to
        // the pre-in-flight fingerprint, so terminal dedup is unchanged.
        assertEquals(
            "COMPLETED:tier_100:20",
            DownloadHandler.progressFingerprint("COMPLETED", 20, 20)
        )
        assertEquals(
            "RUNNING:tier_95:20",
            DownloadHandler.progressFingerprint("RUNNING", 19, 20)
        )
    }
}
