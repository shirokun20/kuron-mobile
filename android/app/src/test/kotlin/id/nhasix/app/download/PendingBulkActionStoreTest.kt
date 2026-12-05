package id.nhasix.app.download

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Unit tests for [PendingBulkActionStore].
 *
 * The store is the durable leg of cold-start bulk delivery: taps made while
 * the MethodChannel is absent must be kept in tap order, never collapsed,
 * and removed exactly once via token ack.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28])
class PendingBulkActionStoreTest {

    private lateinit var context: Context

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        PendingBulkActionStore.clear(context)
    }

    @After
    fun tearDown() {
        PendingBulkActionStore.clear(context)
    }

    private fun action(token: String, action: String, timestamp: Long) =
        PendingBulkAction(
            token = token,
            action = action,
            contentId = null,
            notificationId = 9001,
            timestamp = timestamp,
        )

    @Test
    fun `consecutive taps are kept in order, never collapsed`() {
        PendingBulkActionStore.enqueue(
            context,
            action("tok-1", KuronNotificationBuilder.ACTION_PAUSE_ALL, 1000L),
        )
        PendingBulkActionStore.enqueue(
            context,
            action("tok-2", KuronNotificationBuilder.ACTION_CANCEL_ALL, 2000L),
        )

        val snapshot = PendingBulkActionStore.snapshot(context)

        assertEquals(2, snapshot.size)
        assertEquals("tok-1", snapshot[0].token)
        assertEquals("tok-2", snapshot[1].token)
    }

    @Test
    fun `same token enqueued twice stays a single intent`() {
        val intent = action("tok-dup", KuronNotificationBuilder.ACTION_PAUSE_ALL, 1000L)
        PendingBulkActionStore.enqueue(context, intent)
        PendingBulkActionStore.enqueue(context, intent)

        assertEquals(1, PendingBulkActionStore.snapshot(context).size)
    }

    @Test
    fun `remove drops only the acked token`() {
        PendingBulkActionStore.enqueue(
            context,
            action("tok-1", KuronNotificationBuilder.ACTION_PAUSE_ALL, 1000L),
        )
        PendingBulkActionStore.enqueue(
            context,
            action("tok-2", KuronNotificationBuilder.ACTION_CANCEL_ALL, 2000L),
        )

        assertTrue(PendingBulkActionStore.remove(context, "tok-1"))
        assertFalse(PendingBulkActionStore.remove(context, "tok-1"))

        val snapshot = PendingBulkActionStore.snapshot(context)
        assertEquals(listOf("tok-2"), snapshot.map { it.token })
    }

    @Test
    fun `queue is bounded, oldest entries go first`() {
        for (i in 0 until PendingBulkActionStore.MAX_QUEUE_SIZE + 5) {
            PendingBulkActionStore.enqueue(
                context,
                action("tok-$i", KuronNotificationBuilder.ACTION_PAUSE_ALL, i.toLong()),
            )
        }

        val snapshot = PendingBulkActionStore.snapshot(context)
        assertEquals(PendingBulkActionStore.MAX_QUEUE_SIZE, snapshot.size)
        assertEquals("tok-5", snapshot.first().token)
    }

    @Test
    fun `corrupt payload reads as empty instead of crashing`() {
        context
            .getSharedPreferences("kuron_pending_bulk_actions", Context.MODE_PRIVATE)
            .edit()
            .putString("queue_v1", "not-json{{{")
            .apply()

        assertTrue(PendingBulkActionStore.snapshot(context).isEmpty())
    }
}
