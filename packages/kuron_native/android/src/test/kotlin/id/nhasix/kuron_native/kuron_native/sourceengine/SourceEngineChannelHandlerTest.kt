package id.nhasix.kuron_native.kuron_native.sourceengine

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

internal class SourceEngineChannelHandlerTest {

    private class RecordingResult : MethodChannel.Result {
        val successes = CopyOnWriteArrayList<Any?>()
        val errors = CopyOnWriteArrayList<Triple<String, String?, Any?>>()
        val notImplementedCount = AtomicInteger(0)
        private val settledLatch = CountDownLatch(1)

        override fun success(result: Any?) {
            successes.add(result)
            settledLatch.countDown()
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            errors.add(Triple(errorCode, errorMessage, errorDetails))
            settledLatch.countDown()
        }

        override fun notImplemented() {
            notImplementedCount.incrementAndGet()
            settledLatch.countDown()
        }

        fun await(timeoutMs: Long = 2000): Boolean =
            settledLatch.await(timeoutMs, TimeUnit.MILLISECONDS)

        fun totalSettlements(): Int =
            successes.size + errors.size + notImplementedCount.get()
    }

    private fun newHandler(
        engine: SourceEngine,
        maxPoolSize: Int = 2,
        queueCapacity: Int = 16,
    ): SourceEngineChannelHandler {
        val executor = ThreadPoolExecutor(
            1,
            maxPoolSize,
            30L,
            TimeUnit.SECONDS,
            LinkedBlockingQueue(queueCapacity),
        )
        return SourceEngineChannelHandler(
            engine = engine,
            executor = executor,
            mainDispatcher = { runnable -> runnable.run() },
        )
    }

    @Test
    fun `configureSource forwards snapshot and returns true`() {
        val captured = AtomicReference<SourceConfigSnapshot?>()
        val engine = object : SourceEngine {
            override fun configureSource(snapshot: SourceConfigSnapshot): Boolean {
                captured.set(snapshot)
                return true
            }

            override fun execute(
                request: SourceEngineRequest,
                configuredSnapshot: SourceConfigSnapshot?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceEngineReply = SourceEngineReply.ok(request.requestId, emptyMap())
        }
        val handler = newHandler(engine)
        val result = RecordingResult()

        handler.onMethodCall(
            MethodCall(
                "configureSource",
                mapOf(
                    "version" to 1,
                    "sourceId" to "src-1",
                    "configRevision" to "rev-1",
                    "config" to mapOf("baseUrl" to "https://example.com"),
                ),
            ),
            result,
        )

        assertEquals(listOf<Any?>(true), result.successes)
        assertEquals(0, result.errors.size)
        assertEquals("src-1", captured.get()?.sourceId)
        assertEquals("rev-1", captured.get()?.configRevision)
        handler.detach()
    }

    @Test
    fun `configureSource invalid args returns PlatformException error`() {
        val handler = newHandler(DefaultSourceEngine())
        val result = RecordingResult()

        handler.onMethodCall(
            MethodCall("configureSource", mapOf("version" to 99)),
            result,
        )

        assertEquals(0, result.successes.size)
        assertEquals(1, result.errors.size)
        assertEquals("invalidRequest", result.errors[0].first)
        handler.detach()
    }

    @Test
    fun `execute runs on worker thread and correlates requestId`() {
        val callerThread = Thread.currentThread()
        val workerThreadRef = AtomicReference<Thread?>()
        val engine = object : SourceEngine {
            override fun configureSource(snapshot: SourceConfigSnapshot): Boolean = true

            override fun execute(
                request: SourceEngineRequest,
                configuredSnapshot: SourceConfigSnapshot?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceEngineReply {
                workerThreadRef.set(Thread.currentThread())
                return SourceEngineReply.ok(
                    request.requestId,
                    mapOf("items" to emptyList<Any?>(), "source" to request.sourceId),
                )
            }
        }
        val handler = newHandler(engine)
        val result = RecordingResult()

        handler.onMethodCall(
            MethodCall(
                "execute",
                mapOf(
                    "version" to 1,
                    "requestId" to "req-worker-1",
                    "sourceId" to "src-1",
                    "configRevision" to "rev-1",
                    "operation" to "home",
                    "params" to mapOf("pageToken" to null),
                ),
            ),
            result,
        )

        assertTrue(result.await())
        assertEquals(1, result.totalSettlements())
        assertNotNull(workerThreadRef.get())
        assertFalse(workerThreadRef.get() === callerThread)

        @Suppress("UNCHECKED_CAST")
        val reply = result.successes[0] as Map<String, Any?>
        assertEquals(1, reply["version"])
        assertEquals("req-worker-1", reply["requestId"])
        assertEquals("ok", reply["status"])
        handler.detach()
    }

    @Test
    fun `execute with bad version returns typed invalidRequest without calling engine`() {
        val executeCalled = AtomicInteger(0)
        val engine = object : SourceEngine {
            override fun configureSource(snapshot: SourceConfigSnapshot): Boolean = true

            override fun execute(
                request: SourceEngineRequest,
                configuredSnapshot: SourceConfigSnapshot?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceEngineReply {
                executeCalled.incrementAndGet()
                return SourceEngineReply.ok(request.requestId, emptyMap())
            }
        }
        val handler = newHandler(engine)
        val result = RecordingResult()

        handler.onMethodCall(
            MethodCall(
                "execute",
                mapOf(
                    "version" to 99,
                    "requestId" to "req-bad-ver",
                    "sourceId" to "src-1",
                    "configRevision" to "rev-1",
                    "operation" to "home",
                ),
            ),
            result,
        )

        assertTrue(result.await())
        assertEquals(0, executeCalled.get())
        assertEquals(1, result.totalSettlements())
        @Suppress("UNCHECKED_CAST")
        val reply = result.successes[0] as Map<String, Any?>
        assertEquals("error", reply["status"])
        @Suppress("UNCHECKED_CAST")
        val error = reply["error"] as Map<String, Any?>
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, error["code"])
        assertEquals(false, error["retryable"])
        handler.detach()
    }

    @Test
    fun `cancel settles active request once as cancelled and ignores late engine completion`() {
        val startedLatch = CountDownLatch(1)
        val releaseLatch = CountDownLatch(1)
        val engine = object : SourceEngine {
            override fun configureSource(snapshot: SourceConfigSnapshot): Boolean = true

            override fun execute(
                request: SourceEngineRequest,
                configuredSnapshot: SourceConfigSnapshot?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceEngineReply {
                startedLatch.countDown()
                releaseLatch.await(2, TimeUnit.SECONDS)
                return SourceEngineReply.ok(request.requestId, mapOf("late" to true))
            }
        }
        val handler = newHandler(engine)
        val execResult = RecordingResult()

        handler.onMethodCall(
            MethodCall(
                "execute",
                mapOf(
                    "version" to 1,
                    "requestId" to "req-cancel-1",
                    "sourceId" to "src-1",
                    "configRevision" to "rev-1",
                    "operation" to "home",
                ),
            ),
            execResult,
        )

        assertTrue(startedLatch.await(2, TimeUnit.SECONDS))

        val cancelResult1 = RecordingResult()
        handler.onMethodCall(MethodCall("cancel", mapOf("requestId" to "req-cancel-1")), cancelResult1)
        assertEquals(listOf<Any?>(true), cancelResult1.successes)

        // Idempotent second cancel returns false
        val cancelResult2 = RecordingResult()
        handler.onMethodCall(MethodCall("cancel", mapOf("requestId" to "req-cancel-1")), cancelResult2)
        assertEquals(listOf<Any?>(false), cancelResult2.successes)

        // Let the worker finish late
        releaseLatch.countDown()
        Thread.sleep(100)

        assertTrue(execResult.await())
        assertEquals(1, execResult.totalSettlements())
        @Suppress("UNCHECKED_CAST")
        val reply = execResult.successes[0] as Map<String, Any?>
        assertEquals("error", reply["status"])
        @Suppress("UNCHECKED_CAST")
        val error = reply["error"] as Map<String, Any?>
        assertEquals(SourceEngineErrorCode.CANCELLED, error["code"])
        handler.detach()
    }

    @Test
    fun `cancel for unknown request returns false`() {
        val handler = newHandler(DefaultSourceEngine())
        val result = RecordingResult()

        handler.onMethodCall(MethodCall("cancel", mapOf("requestId" to "missing")), result)
        assertEquals(listOf<Any?>(false), result.successes)
        handler.detach()
    }

    @Test
    fun `detach cancels all in-flight requests and settles each once`() {
        val startedLatch = CountDownLatch(1)
        val releaseLatch = CountDownLatch(1)
        val engine = object : SourceEngine {
            override fun configureSource(snapshot: SourceConfigSnapshot): Boolean = true

            override fun execute(
                request: SourceEngineRequest,
                configuredSnapshot: SourceConfigSnapshot?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceEngineReply {
                startedLatch.countDown()
                releaseLatch.await(2, TimeUnit.SECONDS)
                return SourceEngineReply.ok(request.requestId, emptyMap())
            }
        }
        val handler = newHandler(engine)
        val execResult = RecordingResult()

        handler.onMethodCall(
            MethodCall(
                "execute",
                mapOf(
                    "version" to 1,
                    "requestId" to "req-detach-1",
                    "sourceId" to "src-1",
                    "configRevision" to "rev-1",
                    "operation" to "home",
                ),
            ),
            execResult,
        )

        assertTrue(startedLatch.await(2, TimeUnit.SECONDS))
        handler.detach()
        releaseLatch.countDown()
        Thread.sleep(100)

        assertTrue(execResult.await())
        assertEquals(1, execResult.totalSettlements())
        @Suppress("UNCHECKED_CAST")
        val reply = execResult.successes[0] as Map<String, Any?>
        assertEquals("error", reply["status"])
        @Suppress("UNCHECKED_CAST")
        val error = reply["error"] as Map<String, Any?>
        assertEquals(SourceEngineErrorCode.CANCELLED, error["code"])

        // Post-detach execute also settles once as cancelled
        val postDetachResult = RecordingResult()
        handler.onMethodCall(
            MethodCall(
                "execute",
                mapOf(
                    "version" to 1,
                    "requestId" to "req-post-detach",
                    "sourceId" to "src-1",
                    "configRevision" to "rev-1",
                    "operation" to "home",
                ),
            ),
            postDetachResult,
        )
        assertTrue(postDetachResult.await())
        assertEquals(1, postDetachResult.totalSettlements())
    }

    @Test
    fun `saturated bounded executor settles with retryable error without crashing`() {
        val blocker = CountDownLatch(1)
        val started = CountDownLatch(1)
        val engine = object : SourceEngine {
            override fun configureSource(snapshot: SourceConfigSnapshot): Boolean = true

            override fun execute(
                request: SourceEngineRequest,
                configuredSnapshot: SourceConfigSnapshot?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceEngineReply {
                started.countDown()
                blocker.await(2, TimeUnit.SECONDS)
                return SourceEngineReply.ok(request.requestId, emptyMap())
            }
        }
        // 1 thread, queue capacity 1 -> 1st runs, 2nd queues, 3rd is rejected
        val handler = newHandler(engine, maxPoolSize = 1, queueCapacity = 1)
        val r1 = RecordingResult()
        val r2 = RecordingResult()
        val r3 = RecordingResult()

        fun req(id: String) = MethodCall(
            "execute",
            mapOf(
                "version" to 1,
                "requestId" to id,
                "sourceId" to "src-1",
                "configRevision" to "rev-1",
                "operation" to "home",
            ),
        )

        handler.onMethodCall(req("r1"), r1)
        assertTrue(started.await(2, TimeUnit.SECONDS))
        handler.onMethodCall(req("r2"), r2)
        handler.onMethodCall(req("r3"), r3)

        assertTrue(r3.await())
        assertEquals(1, r3.totalSettlements())
        @Suppress("UNCHECKED_CAST")
        val reply3 = r3.successes[0] as Map<String, Any?>
        assertEquals("error", reply3["status"])
        @Suppress("UNCHECKED_CAST")
        val err3 = reply3["error"] as Map<String, Any?>
        assertEquals(true, err3["retryable"])

        blocker.countDown()
        assertTrue(r1.await())
        assertTrue(r2.await())
        handler.detach()
    }

    @Test
    fun `engine exception settles once with safe diagnostics without raw payload`() {
        val engine = object : SourceEngine {
            override fun configureSource(snapshot: SourceConfigSnapshot): Boolean = true

            override fun execute(
                request: SourceEngineRequest,
                configuredSnapshot: SourceConfigSnapshot?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceEngineReply {
                throw IllegalStateException("<html>secret raw body token=abc</html>")
            }
        }
        val handler = newHandler(engine)
        val result = RecordingResult()

        handler.onMethodCall(
            MethodCall(
                "execute",
                mapOf(
                    "version" to 1,
                    "requestId" to "req-throw",
                    "sourceId" to "src-1",
                    "configRevision" to "rev-1",
                    "operation" to "home",
                ),
            ),
            result,
        )

        assertTrue(result.await())
        assertEquals(1, result.totalSettlements())
        @Suppress("UNCHECKED_CAST")
        val reply = result.successes[0] as Map<String, Any?>
        assertEquals("error", reply["status"])
        @Suppress("UNCHECKED_CAST")
        val error = reply["error"] as Map<String, Any?>
        val diag = error["diagnostics"] as? String ?: ""
        assertFalse(diag.contains("secret raw body"))
        assertFalse(diag.contains("token=abc"))
        handler.detach()
    }

    @Test
    fun `duplicate active requestId is rejected without disrupting first request`() {
        val startedLatch = CountDownLatch(1)
        val releaseLatch = CountDownLatch(1)
        val engine = object : SourceEngine {
            override fun configureSource(snapshot: SourceConfigSnapshot): Boolean = true

            override fun execute(
                request: SourceEngineRequest,
                configuredSnapshot: SourceConfigSnapshot?,
                cancellationSignal: EngineCancellationSignal,
            ): SourceEngineReply {
                startedLatch.countDown()
                releaseLatch.await(2, TimeUnit.SECONDS)
                return SourceEngineReply.ok(request.requestId, mapOf("ok" to true))
            }
        }
        val handler = newHandler(engine)
        val firstResult = RecordingResult()
        val duplicateResult = RecordingResult()

        val call = MethodCall(
            "execute",
            mapOf(
                "version" to 1,
                "requestId" to "req-dup",
                "sourceId" to "src-1",
                "configRevision" to "rev-1",
                "operation" to "home",
            ),
        )

        handler.onMethodCall(call, firstResult)
        assertTrue(startedLatch.await(2, TimeUnit.SECONDS))

        handler.onMethodCall(call, duplicateResult)
        assertTrue(duplicateResult.await())
        assertEquals(1, duplicateResult.totalSettlements())
        @Suppress("UNCHECKED_CAST")
        val dupReply = duplicateResult.successes[0] as Map<String, Any?>
        assertEquals("error", dupReply["status"])
        @Suppress("UNCHECKED_CAST")
        val dupErr = dupReply["error"] as Map<String, Any?>
        assertEquals(SourceEngineErrorCode.INVALID_REQUEST, dupErr["code"])

        releaseLatch.countDown()
        assertTrue(firstResult.await())
        assertEquals(1, firstResult.totalSettlements())
        @Suppress("UNCHECKED_CAST")
        val firstReply = firstResult.successes[0] as Map<String, Any?>
        assertEquals("ok", firstReply["status"])
        handler.detach()
    }

    @Test
    fun `DefaultSourceEngine configures snapshot and returns unsupported for execute`() {
        val engine = DefaultSourceEngine()
        val configured = engine.configureSource(
            SourceConfigSnapshot(
                sourceId = "src-1",
                configRevision = "rev-1",
                config = mapOf("baseUrl" to "https://example.com"),
            ),
        )
        assertTrue(configured)

        val reply = engine.execute(
            SourceEngineRequest(
                version = 1,
                requestId = "req-default",
                sourceId = "src-1",
                configRevision = "rev-1",
                operation = "home",
                params = emptyMap(),
            ),
            configuredSnapshot = engine.getConfiguredSource("src-1"),
            cancellationSignal = EngineCancellationSignal(),
        )
        assertEquals(SourceEngineStatus.ERROR, reply.status)
        assertEquals(SourceEngineErrorCode.UNSUPPORTED, reply.error?.code)
        assertFalse(reply.error!!.retryable)
    }
}
