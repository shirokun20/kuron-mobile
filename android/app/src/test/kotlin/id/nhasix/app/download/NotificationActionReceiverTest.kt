package id.nhasix.app.download

import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.test.core.app.ApplicationProvider
import androidx.work.Configuration
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import androidx.work.testing.SynchronousExecutor
import androidx.work.testing.WorkManagerTestInitHelper
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** No-op worker standing in for the native download worker. */
class BulkTestWorker(context: Context, params: WorkerParameters) :
    Worker(context, params) {
    override fun doWork(): Result = Result.success()
}

/**
 * Unit tests for cold-process bulk handling in [NotificationActionReceiver].
 *
 * A bulk tap must (1) stop native workers immediately without opening the
 * app, (2) persist one durable intent per tap so consecutive taps never
 * collapse, and (3) leave unrelated actions untouched.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28])
class NotificationActionReceiverTest {

    private lateinit var context: Context
    private val receiver = NotificationActionReceiver()

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        val config = Configuration.Builder()
            .setMinimumLoggingLevel(Log.DEBUG)
            .setExecutor(SynchronousExecutor())
            .build()
        WorkManagerTestInitHelper.initializeTestWorkManager(context, config)
        PendingBulkActionStore.clear(context)
    }

    @After
    fun tearDown() {
        PendingBulkActionStore.clear(context)
    }

    private fun bulkIntent(action: String) = Intent(action)

    private fun enqueueTaggedWork(): java.util.UUID {
        val request = OneTimeWorkRequestBuilder<BulkTestWorker>()
            .addTag(NotificationActionReceiver.NATIVE_DOWNLOAD_TAG)
            // Park the work as ENQUEUED so the test can observe the
            // receiver cancelling it (an unconstrained worker would run to
            // SUCCEEDED synchronously before the broadcast arrives).
            .setInitialDelay(10, java.util.concurrent.TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context).enqueue(request).result.get()
        return request.id
    }

    private fun workState(id: java.util.UUID): WorkInfo.State =
        WorkManager.getInstance(context).getWorkInfoById(id).get()?.state
            ?: error("No WorkInfo for $id")

    @Test
    fun `pause all cancels tagged workers and persists one intent`() {
        val id = enqueueTaggedWork()

        receiver.onReceive(context, bulkIntent(KuronNotificationBuilder.ACTION_PAUSE_ALL))

        assertEquals(WorkInfo.State.CANCELLED, workState(id))
        val snapshot = PendingBulkActionStore.snapshot(context)
        assertEquals(1, snapshot.size)
        assertEquals(KuronNotificationBuilder.ACTION_PAUSE_ALL, snapshot[0].action)
        assertTrue(snapshot[0].token.isNotEmpty())
    }

    @Test
    fun `consecutive pause then cancel persist two intents with distinct tokens`() {
        val id = enqueueTaggedWork()

        receiver.onReceive(context, bulkIntent(KuronNotificationBuilder.ACTION_PAUSE_ALL))
        receiver.onReceive(context, bulkIntent(KuronNotificationBuilder.ACTION_CANCEL_ALL))

        assertEquals(WorkInfo.State.CANCELLED, workState(id))
        val snapshot = PendingBulkActionStore.snapshot(context)
        assertEquals(2, snapshot.size)
        assertEquals(
            listOf(
                KuronNotificationBuilder.ACTION_PAUSE_ALL,
                KuronNotificationBuilder.ACTION_CANCEL_ALL,
            ),
            snapshot.map { it.action },
        )
        assertEquals(2, snapshot.map { it.token }.toSet().size)
    }

    @Test
    fun `cancel all cancels tagged workers and persists one intent`() {
        val id = enqueueTaggedWork()

        receiver.onReceive(context, bulkIntent(KuronNotificationBuilder.ACTION_CANCEL_ALL))

        assertEquals(WorkInfo.State.CANCELLED, workState(id))
        val snapshot = PendingBulkActionStore.snapshot(context)
        assertEquals(1, snapshot.size)
        assertEquals(KuronNotificationBuilder.ACTION_CANCEL_ALL, snapshot[0].action)
    }

    @Test
    fun `resume all persists intent without stopping workers`() {
        val id = enqueueTaggedWork()

        receiver.onReceive(context, bulkIntent(KuronNotificationBuilder.ACTION_RESUME_ALL))

        // Resume needs Dart to re-queue: running work is left alone.
        assertNotEquals(WorkInfo.State.CANCELLED, workState(id))
        val snapshot = PendingBulkActionStore.snapshot(context)
        assertEquals(1, snapshot.size)
        assertEquals(KuronNotificationBuilder.ACTION_RESUME_ALL, snapshot[0].action)
        assertTrue(snapshot[0].token.isNotEmpty())
    }

    @Test
    fun `pause resume cancel persist in tap order with distinct tokens`() {
        receiver.onReceive(context, bulkIntent(KuronNotificationBuilder.ACTION_PAUSE_ALL))
        receiver.onReceive(context, bulkIntent(KuronNotificationBuilder.ACTION_RESUME_ALL))
        receiver.onReceive(context, bulkIntent(KuronNotificationBuilder.ACTION_CANCEL_ALL))

        val snapshot = PendingBulkActionStore.snapshot(context)
        assertEquals(
            listOf(
                KuronNotificationBuilder.ACTION_PAUSE_ALL,
                KuronNotificationBuilder.ACTION_RESUME_ALL,
                KuronNotificationBuilder.ACTION_CANCEL_ALL,
            ),
            snapshot.map { it.action },
        )
        assertEquals(3, snapshot.map { it.token }.toSet().size)
    }

    @Test
    fun `single-item actions do not touch the bulk queue`() {
        val intent = Intent(KuronNotificationBuilder.ACTION_PAUSE).putExtra(
            KuronNotificationBuilder.EXTRA_CONTENT_ID,
            "content-1",
        )

        receiver.onReceive(context, intent)

        assertTrue(PendingBulkActionStore.snapshot(context).isEmpty())
    }

    @Test
    fun `unknown actions are ignored without touching the queue`() {
        receiver.onReceive(context, Intent("id.nhasix.app.ACTION_BOGUS"))

        assertTrue(PendingBulkActionStore.snapshot(context).isEmpty())
    }
}
