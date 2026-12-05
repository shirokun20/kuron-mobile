package id.nhasix.kuron_native.kuron_native.sourceengine

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Future
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * MethodChannel handler for `kuron_native/source_engine`.
 *
 * Guarantees:
 * - Bounded background execution off the Android UI thread
 * - Per-request correlation and cooperative cancellation
 * - At-most-once settlement for every accepted request
 * - Clean resource teardown and in-flight cancellation on detach
 */
class SourceEngineChannelHandler(
    private val engine: SourceEngine = DefaultSourceEngine(),
    private val executor: ExecutorService = defaultExecutor(),
    private val mainDispatcher: (Runnable) -> Unit = { it.run() },
) : MethodCallHandler {

    private val detached = AtomicBoolean(false)
    private val configuredSnapshots = ConcurrentHashMap<String, SourceConfigSnapshot>()
    private val activeRequests = ConcurrentHashMap<String, InFlightRequest>()

    private class InFlightRequest(
        val requestId: String,
        val result: Result,
        val cancellationSignal: EngineCancellationSignal,
        private val activeRequests: ConcurrentHashMap<String, InFlightRequest>,
        private val mainDispatcher: (Runnable) -> Unit,
    ) {
        private val settled = AtomicBoolean(false)
        @Volatile
        var future: Future<*>? = null

        val isSettled: Boolean
            get() = settled.get()

        fun settleOnce(reply: SourceEngineReply): Boolean {
            if (!settled.compareAndSet(false, true)) return false
            activeRequests.remove(requestId, this)
            val wire = reply.toWireMap()
            mainDispatcher(
                Runnable {
                    runCatching { result.success(wire) }
                },
            )
            return true
        }
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "configureSource" -> handleConfigureSource(call, result)
            "cancel" -> handleCancel(call, result)
            "execute" -> handleExecute(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleConfigureSource(call: MethodCall, result: Result) {
        if (detached.get()) {
            result.error("detached", "Source engine is detached", null)
            return
        }
        val snapshot = try {
            SourceEngineCodec.parseConfigureArgs(call.arguments)
        } catch (e: InvalidTransportArgsException) {
            result.error(e.code, e.message, null)
            return
        }
        val accepted = try {
            engine.configureSource(snapshot)
        } catch (e: Exception) {
            result.error("configureFailed", "Failed to configure source", null)
            return
        }
        if (accepted) {
            configuredSnapshots[snapshot.sourceId] = snapshot
        }
        result.success(accepted)
    }

    private fun handleCancel(call: MethodCall, result: Result) {
        if (detached.get()) {
            result.success(false)
            return
        }
        val requestId = try {
            SourceEngineCodec.parseCancelArgs(call.arguments)
        } catch (e: InvalidTransportArgsException) {
            result.error(e.code, e.message, null)
            return
        }
        val inFlight = activeRequests[requestId]
        if (inFlight == null) {
            result.success(false)
            return
        }
        inFlight.cancellationSignal.cancel()
        inFlight.future?.cancel(true)
        val cancelled = inFlight.settleOnce(
            SourceEngineReply.error(
                requestId = requestId,
                code = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                diagnostics = "Request cancelled",
            ),
        )
        result.success(cancelled)
    }

    private fun handleExecute(call: MethodCall, result: Result) {
        val parsed = try {
            SourceEngineCodec.parseExecuteArgs(call.arguments)
        } catch (e: InvalidTransportArgsException) {
            result.error(e.code, e.message, null)
            return
        }

        val request = when (parsed) {
            is ExecuteParseResult.InvalidReply -> {
                result.success(parsed.reply.toWireMap())
                return
            }
            is ExecuteParseResult.Valid -> parsed.request
        }

        if (detached.get()) {
            result.success(
                SourceEngineReply.error(
                    requestId = request.requestId,
                    code = SourceEngineErrorCode.CANCELLED,
                    retryable = false,
                    diagnostics = "Engine detached",
                ).toWireMap(),
            )
            return
        }

        val signal = EngineCancellationSignal()
        val inFlight = InFlightRequest(
            requestId = request.requestId,
            result = result,
            cancellationSignal = signal,
            activeRequests = activeRequests,
            mainDispatcher = mainDispatcher,
        )

        val previous = activeRequests.putIfAbsent(request.requestId, inFlight)
        if (previous != null) {
            result.success(
                SourceEngineReply.error(
                    requestId = request.requestId,
                    code = SourceEngineErrorCode.INVALID_REQUEST,
                    retryable = false,
                    diagnostics = "Duplicate active requestId",
                ).toWireMap(),
            )
            return
        }

        val snapshot = configuredSnapshots[request.sourceId]
        try {
            inFlight.future = executor.submit {
                if (detached.get() || signal.isCancelled || inFlight.isSettled) {
                    inFlight.settleOnce(
                        SourceEngineReply.error(
                            requestId = request.requestId,
                            code = SourceEngineErrorCode.CANCELLED,
                            retryable = false,
                            diagnostics = "Request cancelled",
                        ),
                    )
                    return@submit
                }
                val reply = try {
                    engine.execute(request, snapshot, signal)
                } catch (t: Throwable) {
                    SourceEngineReply.error(
                        requestId = request.requestId,
                        code = SourceEngineErrorCode.PARSE_FAILURE,
                        retryable = false,
                        diagnostics = "Engine execution error: ${t::class.java.simpleName}",
                    )
                }
                val normalizedReply = if (reply.requestId == request.requestId) {
                    reply
                } else {
                    reply.copy(requestId = request.requestId)
                }
                inFlight.settleOnce(normalizedReply)
            }
        } catch (_: RejectedExecutionException) {
            inFlight.settleOnce(
                SourceEngineReply.error(
                    requestId = request.requestId,
                    code = SourceEngineErrorCode.NETWORK,
                    retryable = true,
                    diagnostics = "Source engine queue is full",
                ),
            )
        }
    }

    fun detach() {
        if (!detached.compareAndSet(false, true)) return
        val pending = activeRequests.values.toList()
        for (inFlight in pending) {
            inFlight.cancellationSignal.cancel()
            inFlight.future?.cancel(true)
            inFlight.settleOnce(
                SourceEngineReply.error(
                    requestId = inFlight.requestId,
                    code = SourceEngineErrorCode.CANCELLED,
                    retryable = false,
                    diagnostics = "Engine detached",
                ),
            )
        }
        executor.shutdownNow()
    }

    companion object {
        private const val CORE_POOL_SIZE = 2
        private const val MAX_POOL_SIZE = 4
        private const val QUEUE_CAPACITY = 32

        fun defaultExecutor(): ExecutorService {
            val counter = AtomicInteger(1)
            val threadFactory = ThreadFactory { runnable ->
                Thread(runnable, "kuron-source-engine-${counter.getAndIncrement()}").apply {
                    isDaemon = true
                }
            }
            return ThreadPoolExecutor(
                CORE_POOL_SIZE,
                MAX_POOL_SIZE,
                30L,
                TimeUnit.SECONDS,
                LinkedBlockingQueue(QUEUE_CAPACITY),
                threadFactory,
            )
        }
    }
}
