package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class SniffSessionCoordinatorTest {

    @Test
    fun `settle destroys before publishing result`() {
        val events = mutableListOf<String>()
        val coordinator = ProxyWebViewHandler.SniffSessionCoordinator()

        val session = coordinator.register(
            key = "req-1",
            destroyAction = { events.add("destroy") },
            publishAction = { value -> events.add("publish:$value") },
            cancelledValue = emptyList<String>(),
        )

        assertTrue(session.settle(listOf("https://cdn.example/master.m3u8")))
        assertEquals(
            listOf("destroy", "publish:[https://cdn.example/master.m3u8]"),
            events,
        )
        assertTrue(session.isSettled)
    }

    @Test
    fun `settle is idempotent and never double-destroys or double-publishes`() {
        var destroyCount = 0
        var publishCount = 0
        val coordinator = ProxyWebViewHandler.SniffSessionCoordinator()

        val session = coordinator.register(
            key = "req-1",
            destroyAction = { destroyCount++ },
            publishAction = { publishCount++ },
            cancelledValue = emptyList<String>(),
        )

        assertTrue(session.settle(listOf("a")))
        assertFalse(session.settle(listOf("b")))
        assertFalse(session.cancel())
        assertFalse(coordinator.cancel("req-1"))

        assertEquals(1, destroyCount)
        assertEquals(1, publishCount)
    }

    @Test
    fun `registering a new session cancels and destroys the superseded session first`() {
        val events = mutableListOf<String>()
        val coordinator = ProxyWebViewHandler.SniffSessionCoordinator()

        val first = coordinator.register(
            key = "sniff-1",
            destroyAction = { events.add("destroy:1") },
            publishAction = { value -> events.add("publish:1:$value") },
            cancelledValue = emptyList<String>(),
        )

        val second = coordinator.register(
            key = "sniff-2",
            destroyAction = { events.add("destroy:2") },
            publishAction = { value -> events.add("publish:2:$value") },
            cancelledValue = emptyList<String>(),
        )

        assertTrue(first.isSettled)
        assertFalse(second.isSettled)
        assertEquals(listOf("destroy:1", "publish:1:[]"), events)

        // Settling the first session again must not affect the second session.
        assertFalse(first.settle(listOf("stale")))
        assertFalse(second.isSettled)

        assertTrue(second.settle(listOf("fresh")))
        assertEquals(
            listOf("destroy:1", "publish:1:[]", "destroy:2", "publish:2:[fresh]"),
            events,
        )
    }

    @Test
    fun `cancel by key destroys before publishing cancelled value`() {
        val events = mutableListOf<String>()
        val coordinator = ProxyWebViewHandler.SniffSessionCoordinator()

        coordinator.register(
            key = "req-42",
            destroyAction = { events.add("destroy") },
            publishAction = { value -> events.add("publish:$value") },
            cancelledValue = "cancelled",
        )

        assertFalse(coordinator.cancel("wrong-key"))
        assertTrue(events.isEmpty())

        assertTrue(coordinator.cancel("req-42"))
        assertEquals(listOf("destroy", "publish:cancelled"), events)
        assertFalse(coordinator.cancel("req-42"))
    }

    @Test
    fun `cancelActive tears down active session and returns false when idle`() {
        val events = mutableListOf<String>()
        val coordinator = ProxyWebViewHandler.SniffSessionCoordinator()

        assertFalse(coordinator.cancelActive())

        coordinator.register(
            key = "auto-1",
            destroyAction = { events.add("destroy") },
            publishAction = { value -> events.add("publish:$value") },
            cancelledValue = emptyList<String>(),
        )

        assertTrue(coordinator.cancelActive())
        assertEquals(listOf("destroy", "publish:[]"), events)
        assertFalse(coordinator.cancelActive())
    }

    @Test
    fun `publish still runs when destroy throws`() {
        var published: List<String>? = null
        val coordinator = ProxyWebViewHandler.SniffSessionCoordinator()

        val session = coordinator.register(
            key = "req-err",
            destroyAction = { throw IllegalStateException("webview already dead") },
            publishAction = { value -> published = value },
            cancelledValue = emptyList<String>(),
        )

        assertThrows<IllegalStateException> {
            session.settle(listOf("https://cdn.example/video.mp4"))
        }
        assertEquals(listOf("https://cdn.example/video.mp4"), published)
        assertTrue(session.isSettled)
    }
}
