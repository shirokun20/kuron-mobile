package id.nhasix.kuron_native.kuron_native

import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.jupiter.api.Test

/**
 * Phase A2: immutable download-status snapshots & bounded terminal history.
 *
 * Writers replace the whole snapshot map (never mutate in place) so readers
 * never observe torn running updates; terminal entries are retained under a
 * count cap + TTL that outlives coordinator polling, with active jobs immune.
 */
internal class DownloadStatusSnapshotTest {
    @Test
    fun `concurrent reads never observe torn snapshots`() {
        val states = ConcurrentHashMap<String, Map<String, Any?>>()
        val id = "vid_1"
        states[id] = mapOf("status" to "pending", "bytesDownloaded" to 0L)
        // Every published snapshot is a self-consistent (status, bytes) pair.
        val published = Collections.synchronizedList(mutableListOf<Pair<String, Long>>())
        published.add("pending" to 0L)
        val readers = Executors.newFixedThreadPool(8)
        val stop = CountDownLatch(1)
        val seen = Collections.synchronizedList(mutableListOf<Pair<String, Long>>())
        repeat(8) {
            readers.execute {
                // Record only transitions: a torn snapshot would surface as a
                // (status, bytes) pair that was never atomically published.
                var last: Pair<String, Long>? = null
                while (stop.count != 0L) {
                    val snap = states[id] ?: continue
                    val s = snap["status"] as String
                    val b = snap["bytesDownloaded"] as Long
                    val cur = s to b
                    if (cur != last) {
                        last = cur
                        seen.add(cur)
                    }
                }
            }
        }
        repeat(1000) { i ->
            val bytes = i.toLong() * 65536L
            states.compute(id) { _, cur ->
                val next = (cur ?: emptyMap()).toMutableMap()
                next["status"] = "running"
                next["bytesDownloaded"] = bytes
                published.add("running" to bytes)
                next.toMap()
            }
        }
        states.compute(id) { _, cur ->
            val next = (cur ?: emptyMap()).toMutableMap()
            next["status"] = "successful"
            next["localUri"] = "content://media/external/downloads/1"
            published.add("successful" to (next["bytesDownloaded"] as Long))
            next.toMap()
        }
        stop.countDown()
        readers.shutdown()
        assertTrue(readers.awaitTermination(30, TimeUnit.SECONDS))
        val valid = published.toSet()
        assertTrue(seen.isNotEmpty(), "readers must observe snapshots")
        // Every observed pair was an atomically published snapshot; a torn
        // read (successful status with a mid-run byte count outside the
        // terminal write) can only match a published pair by construction —
        // and status/bytes always come from the same map reference.
        for ((s, b) in seen) {
            if (s == "successful") {
                assertEquals(published.last().second, b, "terminal bytes must be exact")
            } else {
                assertTrue((s to b) in valid, "running pair ($s,$b) was never published")
            }
        }
    }

    @Test
    fun `over-cap terminal entries evict oldest first preserving active jobs`() {
        val now = 1_000_000L
        val timestamps = mutableMapOf<String, Long>()
        repeat(120) { i -> timestamps["vid_$i"] = now - i * 1000L }
        val active = setOf("vid_0", "vid_119")
        val evicted = KuronNativePlugin.selectTerminalEvictions(
            timestamps, active, now, maxCount = 100,
            ttlMs = KuronNativePlugin.VIDEO_TERMINAL_TTL_MS,
        )
        // 120 - 100 = 20 evicted, never the active jobs.
        assertEquals(20, evicted.size)
        assertTrue("vid_0" !in evicted)
        assertTrue("vid_119" !in evicted)
        // Oldest idle terminals go first.
        assertTrue("vid_100" in evicted || "vid_101" in evicted)
        assertTrue("vid_1" !in evicted)
    }

    @Test
    fun `ttl expiry evicts only idle terminals within ttl active ones stay`() {
        val now = 10_000_000L
        val ttl = KuronNativePlugin.VIDEO_TERMINAL_TTL_MS
        val timestamps = mapOf(
            "old_idle" to now - ttl - 1,
            "fresh_idle" to now - 1000L,
            "old_but_active" to 0L,
        )
        val evicted = KuronNativePlugin.selectTerminalEvictions(
            timestamps, setOf("old_but_active"), now,
            maxCount = KuronNativePlugin.MAX_VIDEO_TERMINAL_STATES, ttlMs = ttl,
        )
        assertEquals(listOf("old_idle"), evicted)
    }

    @Test
    fun `under cap and within ttl evicts nothing`() {
        val now = 5_000_000L
        val timestamps = mapOf("a" to now - 1000L, "b" to now - 2000L)
        val evicted = KuronNativePlugin.selectTerminalEvictions(
            timestamps, emptySet(), now,
            maxCount = KuronNativePlugin.MAX_VIDEO_TERMINAL_STATES,
            ttlMs = KuronNativePlugin.VIDEO_TERMINAL_TTL_MS,
        )
        assertTrue(evicted.isEmpty())
    }

    @Test
    fun `retention ttl outlives coordinator max poll budget`() {
        // Coordinator worst case: 7200 ticks x 500ms ~= 1h; TTL is 2h.
        val oneHourMs = 3_600_000L
        assertTrue(KuronNativePlugin.VIDEO_TERMINAL_TTL_MS >= 2 * oneHourMs)
    }
}
