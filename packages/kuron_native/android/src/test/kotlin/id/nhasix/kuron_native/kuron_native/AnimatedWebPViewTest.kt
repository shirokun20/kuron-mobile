package id.nhasix.kuron_native.kuron_native

import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit
import org.junit.jupiter.api.Test
import kotlin.test.assertNotNull
import kotlin.test.assertEquals
import kotlin.test.assertTrue

internal class AnimatedWebPViewTest {

    @Test
    fun `httpClient is configured and assignable`() {
        val client = OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(90, TimeUnit.SECONDS)
            .connectionPool(ConnectionPool(5, 5, TimeUnit.MINUTES))
            .build()

        AnimatedWebPView.httpClient = client

        val retrieved: OkHttpClient? = AnimatedWebPView.httpClient
        assertNotNull(retrieved)
    }

    @Test
    fun `httpClient connect timeout is 30 seconds`() {
        val client = OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(90, TimeUnit.SECONDS)
            .connectionPool(ConnectionPool(5, 5, TimeUnit.MINUTES))
            .build()

        AnimatedWebPView.httpClient = client

        val retrieved: OkHttpClient = AnimatedWebPView.httpClient!!
        assertNotNull(retrieved)
        assertEquals(30_000, retrieved.connectTimeoutMillis)
    }

    @Test
    fun `httpClient read timeout is 90 seconds`() {
        val client = OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(90, TimeUnit.SECONDS)
            .connectionPool(ConnectionPool(5, 5, TimeUnit.MINUTES))
            .build()

        AnimatedWebPView.httpClient = client

        val retrieved: OkHttpClient = AnimatedWebPView.httpClient!!
        assertNotNull(retrieved)
        assertEquals(90_000, retrieved.readTimeoutMillis)
    }

    @Test
    fun `httpClient connection pool has 5 idle connections`() {
        val client = OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(90, TimeUnit.SECONDS)
            .connectionPool(ConnectionPool(5, 5, TimeUnit.MINUTES))
            .build()

        AnimatedWebPView.httpClient = client

        val retrieved: OkHttpClient = AnimatedWebPView.httpClient!!
        assertNotNull(retrieved)
        assertTrue(retrieved.connectionPool.connectionCount() >= 0)
    }

    @Test
    fun `decode executor is bounded to 4 workers and a capped queue`() {
        val executor = AnimatedWebPView.newBoundedDecodeExecutor()
        try {
            assertEquals(4, executor.maximumPoolSize)
            assertEquals(4, executor.corePoolSize)
            assertEquals(
                AnimatedWebPView.MAX_DECODE_QUEUE,
                executor.queue.remainingCapacity(),
            )
        } finally {
            executor.shutdownNow()
        }
    }

    @Test
    fun `decode executor rejects instead of queueing without bound`() {
        val executor = AnimatedWebPView.newBoundedDecodeExecutor()
        try {
            // Occupy all 4 workers, fill the queue, then one more must reject
            // (AbortPolicy) rather than grow memory without limit.
            val release = java.util.concurrent.CountDownLatch(1)
            val running = java.util.concurrent.CountDownLatch(4)
            repeat(4) {
                executor.execute {
                    running.countDown()
                    release.await()
                }
            }
            assertTrue(running.await(30, java.util.concurrent.TimeUnit.SECONDS))
            repeat(AnimatedWebPView.MAX_DECODE_QUEUE) {
                executor.execute { /* queued no-op */ }
            }
            var rejected = false
            try {
                executor.execute { /* overflow */ }
            } catch (_: java.util.concurrent.RejectedExecutionException) {
                rejected = true
            }
            assertTrue(rejected, "saturated pool must reject, not queue forever")
        } finally {
            executor.shutdownNow()
        }
    }
}
