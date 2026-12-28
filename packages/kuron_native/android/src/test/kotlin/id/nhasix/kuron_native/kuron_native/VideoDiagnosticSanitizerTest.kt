package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

// Note: VideoDiagnosticDispatcher itself is not touched here — its
// object init builds an Android Handler, unavailable in plain JVM
// tests. The pure pieces it delegates to (sanitizer, sink guard,
// counter, limiter) carry the regression coverage Codex asked for.
class VideoDiagnosticSanitizerTest {
    @Test
    fun hostOfIsStrictHttpHostOnly() {
        assertEquals(
            "cdn.example.com",
            VideoDiagnosticSanitizer.hostOf(
                "https://user:pass@cdn.example.com:8443/embed/x?token=abc#frag",
            ),
        )
        assertEquals("example.com", VideoDiagnosticSanitizer.hostOf("https://EXAMPLE.com/a"))
        // `%` in a userinfo password is not an encoded host: accepted.
        assertEquals(
            "cdn.example.com",
            VideoDiagnosticSanitizer.hostOf("https://user:p%40ss@cdn.example.com/x"),
        )
        // Non-HTTP(S) schemes reject cleanly (label handled separately).
        assertNull(VideoDiagnosticSanitizer.hostOf("ftp://example.com/a"))
        assertNull(VideoDiagnosticSanitizer.hostOf("intent://example.com/#Intent;end"))
        assertNull(VideoDiagnosticSanitizer.hostOf("javascript:alert(1)"))
        assertNull(VideoDiagnosticSanitizer.hostOf(null))
        assertNull(VideoDiagnosticSanitizer.hostOf(""))
    }

    @Test
    fun queryNeverRecoveredAsHost() {
        // Codex JVM probe: query data must not surface as a host.
        assertNull(VideoDiagnosticSanitizer.hostOf("?token=secret"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("example.com?token=secret"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("?token=secret"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("example.com/path?x=1"))
        assertNull(VideoDiagnosticSanitizer.hostOf("example.com/path"))
    }

    @Test
    fun encodedAndControlCharsRejectedNeverDecoded() {
        // %0d / %0a encoded line breaks must never decode into logs.
        assertNull(VideoDiagnosticSanitizer.configHostOf("example.com%0a.evil.test"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("example.com%0d%0a.evil.test"))
        assertNull(VideoDiagnosticSanitizer.hostOf("https://example.com%0a.evil.test/x"))
        assertNull(VideoDiagnosticSanitizer.hostOf("https://exa%0dmple.com/x"))
        // Raw control characters reject anywhere.
        assertNull(VideoDiagnosticSanitizer.hostOf("https://example.com/\r\nSet-Cookie: x"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("exa\r\nmple.com"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("exam ple.com"))
    }

    @Test
    fun configHostAcceptsBareHostnamesAndHttpUrls() {
        assertEquals("voe.sx", VideoDiagnosticSanitizer.configHostOf("voe.sx"))
        assertEquals("edge.cdn.test", VideoDiagnosticSanitizer.configHostOf("https://Edge.CDN.test/p?q=1"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("ftp://voe.sx/"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("user@voe.sx"))
        assertNull(VideoDiagnosticSanitizer.configHostOf("-bad-.test"))
    }

    @Test
    fun originOfIsStrict() {
        assertEquals(
            "https://example.com:8443",
            VideoDiagnosticSanitizer.originOf("https://user@example.com:8443/p?q=1"),
        )
        assertEquals("http://example.com", VideoDiagnosticSanitizer.originOf("http://example.com/x"))
        assertNull(VideoDiagnosticSanitizer.originOf("ftp://x.test/"))
        assertNull(VideoDiagnosticSanitizer.originOf("file:///etc/passwd"))
        assertNull(VideoDiagnosticSanitizer.originOf("https://example.com%0a.evil.test/"))
    }

    @Test
    fun tokenAndSchemeLabelAreAllowlisted() {
        assertEquals("src-1", VideoDiagnosticSanitizer.tokenOf("Src-1"))
        assertNull(VideoDiagnosticSanitizer.tokenOf("a b"))
        assertNull(VideoDiagnosticSanitizer.tokenOf("<script>alert(1)</script>"))
        assertNull(VideoDiagnosticSanitizer.tokenOf("tok?en=1"))
        assertNull(VideoDiagnosticSanitizer.tokenOf("a".repeat(65)))
        assertEquals("intent", VideoDiagnosticSanitizer.schemeLabelOf("Intent"))
        assertEquals("other", VideoDiagnosticSanitizer.schemeLabelOf("<script>"))
        assertEquals("other", VideoDiagnosticSanitizer.schemeLabelOf(null))
        assertEquals("other", VideoDiagnosticSanitizer.schemeLabelOf("a".repeat(40)))
    }

    @Test
    fun headerKeysDropSensitiveAndSort() {
        assertEquals(
            listOf("referer", "x-custom"),
            VideoDiagnosticSanitizer.headerKeys(
                listOf("Referer", "Cookie", "Authorization", "X-Custom", "Proxy-Authorization"),
            ),
        )
        assertEquals(
            3,
            VideoDiagnosticSanitizer.sensitiveHeaderKeyCount(
                listOf("Cookie", "Authorization", "Referer", "Set-Cookie"),
            ),
        )
    }

    @Test
    fun consoleClassifiersExtractStatusClassAndNetErrorOnly() {
        // Structured-only (Codex rounds 1-3): no free text persists —
        // only allow-listed classifier tokens are ever emitted.
        var c = VideoDiagnosticSanitizer.consoleClassifiersOf(
            "Failed to load resource: https://www.nhplayer.com/v/abc123?token=SECRET&sig=xyz (403)",
        )
        assertEquals(403, c.httpStatus)
        assertNull(c.errorClass)
        assertNull(c.netError)
        assertFalse(c.toString().contains("SECRET"))

        c = VideoDiagnosticSanitizer.consoleClassifiersOf(
            "Uncaught TypeError: x is not a function",
        )
        assertEquals("typeerror", c.errorClass)

        c = VideoDiagnosticSanitizer.consoleClassifiersOf(
            "Uncaught ReferenceError: Plyr is not defined",
        )
        assertEquals("referenceerror", c.errorClass)

        c = VideoDiagnosticSanitizer.consoleClassifiersOf(
            "net::ERR_NAME_NOT_RESOLVED",
        )
        assertEquals("err_name_not_resolved", c.netError)
    }

    @Test
    fun consoleClassifiersNeverEmitCredentialMaterial() {
        // Bare Basic/Bearer values, cookie strings and JSON dumps
        // contribute NO persisted field at all.
        val payloads = listOf(
            "Request rejected Basic ZGVtbzpsZXRtZWlu",
            "Authorization: Bearer short-secret failed",
            "boom cookie: a=1; cf_clearance=TOPSECRET; other=LEAKME end",
            """{"headers":{"Authorization":"Bearer abc123","Cookie":"cf_clearance=TOPSECRET"}}""",
            "header Bearer abcdef123456 rejected",
            "done cookie=cf_clearance=SECRETVALUE session: abc123",
        )
        for (payload in payloads) {
            val c = VideoDiagnosticSanitizer.consoleClassifiersOf(payload)
            val blob = "${c.errorClass}|${c.netError}|${c.httpStatus}"
            assertFalse(blob.contains("ZGVtbzpsZXRtZWlu"), payload)
            assertFalse(blob.contains("short-secret"), payload)
            assertFalse(blob.contains("TOPSECRET"), payload)
            assertFalse(blob.contains("LEAKME"), payload)
            assertFalse(blob.contains("SECRETVALUE"), payload)
            assertFalse(blob.contains("abcdef123456"), payload)
        }
        // The Codex round-3 repro carries no classifier signal at all.
        val bare = VideoDiagnosticSanitizer.consoleClassifiersOf(
            "Request rejected Basic ZGVtbzpsZXRtZWlu",
        )
        assertEquals(VideoDiagnosticSanitizer.ConsoleClassifiers(null, null, 0), bare)
    }

    @Test
    fun consoleClassifiersRejectSyntheticErrTokens() {
        // Codex round 4: ERR_ shape alone is caller-controlled.
        val synthetic = VideoDiagnosticSanitizer.consoleClassifiersOf(
            "Authorization: Bearer ERR_ZGVTDZPSZXRZZWLU",
        )
        assertNull(synthetic.netError)
        assertFalse(synthetic.toString().contains("ZGVTDZP"))
        // Real codes in the fixed allowlist still pass.
        assertEquals(
            "err_connection_reset",
            VideoDiagnosticSanitizer.consoleClassifiersOf(
                "net::ERR_CONNECTION_RESET",
            ).netError,
        )
        assertEquals(
            "err_name_not_resolved",
            VideoDiagnosticSanitizer.consoleClassifiersOf(
                "net::ERR_NAME_NOT_RESOLVED",
            ).netError,
        )
    }

    @Test
    fun consoleClassifiersBlankInputsAreEmpty() {
        val empty = VideoDiagnosticSanitizer.ConsoleClassifiers(null, null, 0)
        assertEquals(empty, VideoDiagnosticSanitizer.consoleClassifiersOf(null))
        assertEquals(empty, VideoDiagnosticSanitizer.consoleClassifiersOf("   "))
        assertEquals(empty, VideoDiagnosticSanitizer.consoleClassifiersOf("\n\t "))
        // Out-of-range 3-digit numbers never become an HTTP status.
        assertEquals(
            0,
            VideoDiagnosticSanitizer.consoleClassifiersOf("error 999 and 12").httpStatus,
        )
        assertEquals(
            404,
            VideoDiagnosticSanitizer.consoleClassifiersOf("GET x 404 (Not Found)").httpStatus,
        )
    }

    @Test
    fun sinkGuardDropsStaleCapturesAfterReplaceAndDetach() {
        val guard = VideoDiagnosticSinkGuard<Any>()
        val sinkA = Any()
        val sinkB = Any()

        val genA = guard.attach(sinkA)
        assertTrue(guard.isCurrent(sinkA, genA))

        // Replacement sink: captures taken under A are stale.
        val genB = guard.attach(sinkB)
        assertFalse(guard.isCurrent(sinkA, genA))
        assertTrue(guard.isCurrent(sinkB, genB))

        // Detach (EventChannel cancel): queued deliveries drop.
        guard.detach()
        assertFalse(guard.isCurrent(sinkB, genB))
        assertNull(guard.current())

        // Re-listen: new generation, old captures still stale.
        val genC = guard.attach(sinkB)
        assertFalse(guard.isCurrent(sinkB, genB))
        assertTrue(guard.isCurrent(sinkB, genC))
    }

    @Test
    fun adBlockCounterIsExactUnderConcurrency() {
        val counter = AdBlockCounter()
        val threads = 8
        val perThread = 1000
        val pool = Executors.newFixedThreadPool(threads)
        val done = CountDownLatch(threads)
        repeat(threads) {
            pool.submit {
                repeat(perThread) { counter.increment() }
                done.countDown()
            }
        }
        assertTrue(done.await(30, TimeUnit.SECONDS))
        pool.shutdown()
        assertEquals(threads * perThread, counter.get())
        counter.reset()
        assertEquals(0, counter.get())
    }

    @Test
    fun schemeAndKindEnumsAreFixedAllowlists() {
        assertEquals(DiagnosticScheme.INTENT, DiagnosticScheme.fromScheme("Intent"))
        assertEquals(DiagnosticScheme.HTTPS, DiagnosticScheme.fromScheme("HTTPS"))
        assertEquals(DiagnosticScheme.OTHER, DiagnosticScheme.fromScheme("ftp"))
        assertEquals(DiagnosticScheme.OTHER, DiagnosticScheme.fromScheme("<script>"))
        assertEquals(DiagnosticScheme.OTHER, DiagnosticScheme.fromScheme(null))
        assertEquals("other", VideoDiagnosticSanitizer.schemeLabelOf("ftp"))
        assertEquals(DiagnosticKind.HLS, DiagnosticKind.fromKind("HLS"))
        assertEquals(DiagnosticKind.WEB, DiagnosticKind.fromKind("page"))
        assertEquals(DiagnosticKind.WEB, DiagnosticKind.fromKind("web"))
        assertEquals(DiagnosticKind.NATIVE, DiagnosticKind.fromKind("native"))
        assertEquals(DiagnosticKind.MP4, DiagnosticKind.fromKind("mp4"))
        assertEquals(DiagnosticKind.OTHER, DiagnosticKind.fromKind("webm"))
        assertEquals(DiagnosticKind.OTHER, DiagnosticKind.fromKind("<b>hls</b>"))
        assertEquals(DiagnosticKind.OTHER, DiagnosticKind.fromKind(null))
    }

    @Test
    fun adCounterStaysZeroWhileOptedOut() {
        val counter = AdBlockCounter()
        assertNull(counter.noteBlocked(collectionEnabled = false))
        assertNull(counter.noteBlocked(collectionEnabled = false))
        assertEquals(0, counter.get())
        assertEquals(1, counter.noteBlocked(collectionEnabled = true))
        assertEquals(1, counter.get())
    }

    @Test
    fun ownerMismatchDetachDoesNotClearCurrentOwner() {
        val state = OwnerScopedDiagnosticState<Any>()
        val ownerA = "engine-a"
        val ownerB = "engine-b"
        val sinkA = Any()
        val sinkB = Any()

        // Opt-in claim before any listen (bridge disabled path).
        assertTrue(state.setEnabled(ownerA, true))
        assertTrue(state.isEnabled())

        // B opt-out BEFORE B attaches: A is still the active owner,
        // so stale B cannot change A's opt-in yet — but the attach
        // handoff below fails closed, so B still ends up disabled
        // (round-4 repro), and once B owns the sink its own opt-out
        // applies. Stale-owner calls never touch the active owner.
        assertFalse(state.setEnabled(ownerB, false))
        assertTrue(state.isEnabled())

        val genA = state.attach(ownerA, sinkA)
        assertTrue(state.isCurrent(sinkA, genA))
        assertTrue(state.setEnabled(ownerA, true))

        // Handoff A -> B attach fails closed: B starts opted out and
        // B's own opt-out stays disabled (never inherits A's opt-in).
        val genB = state.attach(ownerB, sinkB)
        assertFalse(state.isEnabled())
        assertTrue(state.setEnabled(ownerB, false))
        assertFalse(state.isEnabled())
        assertTrue(state.setEnabled(ownerB, true))
        assertTrue(state.isEnabled())

        // Stale owner A can neither clear the sink nor opt in.
        assertFalse(state.detachIfOwner(ownerA))
        assertFalse(state.setEnabled(ownerA, true))
        assertTrue(state.isEnabled())
        assertTrue(state.isCurrent(sinkB, genB))
        assertFalse(state.isCurrent(sinkA, genA))

        // Current owner B detaches cleanly (opt-in cleared too).
        assertTrue(state.detachIfOwner(ownerB))
        assertFalse(state.isEnabled())
        assertNull(state.current())
    }

    @Test
    fun sinkReleaseKeepsPlayerSessionTokenValid() {
        // Dispatcher composition (pure pieces): releaseOwner only
        // invalidates the sink/opt-in via detachIfOwner; it must NOT
        // bump the session gate, else the active player's token is
        // permanently stale after opt-out -> re-enable.
        val gate = DiagnosticSessionGate()
        val state = OwnerScopedDiagnosticState<Any>()
        val owner = "engine-a"
        val token = gate.beginSession(owner)

        state.attach(owner, Any())
        assertTrue(state.setEnabled(owner, true))
        assertTrue(gate.admit(token, owner, "page-finished", "a.test"))

        // Opt-out: sink released (setSink(null) -> releaseOwner).
        assertTrue(state.detachIfOwner(owner))
        assertFalse(state.isEnabled())
        assertTrue(gate.isCurrent(token, owner))

        // Re-enable with a fresh sink: same owner reclaims (ownerRef
        // was cleared) and the SAME player token admits again.
        val sink2 = Any()
        state.attach(owner, sink2)
        assertFalse(state.isEnabled())
        assertTrue(state.setEnabled(owner, true))
        assertTrue(gate.admit(token, owner, "page-finished", "b.test"))
        assertTrue(gate.isCurrent(token, owner))
    }

    @Test
    fun disabledEnginePlayerTokenRejectedActiveOwnerSucceeds() {
        // Codex round-6 scenario, dispatcher-composed from the pure
        // pieces: engine A owns the enabled sink; disabled engine B
        // launches a player (its own beginSession token). B's token
        // must be rejected for collection/ad-counting/delivery
        // (isEnabledForOwner gate) while A's token still succeeds —
        // B's beginSession must not invalidate A's session.
        val gate = DiagnosticSessionGate()
        val state = OwnerScopedDiagnosticState<Any>()
        val counter = AdBlockCounter()
        val sinkA = Any()

        state.attach("engine-a", sinkA)
        assertTrue(state.setEnabled("engine-a", true))
        val tokenA = gate.beginSession("engine-a")

        // Disabled engine B launches its player.
        val tokenB = gate.beginSession("engine-b")
        assertFalse(state.isEnabledForOwner("engine-b"))
        assertNull(counter.noteBlocked(state.isEnabledForOwner("engine-b")))
        assertEquals(0, counter.get())

        // A remains the active opted-in owner and still succeeds.
        assertTrue(state.isEnabledForOwner("engine-a"))
        assertTrue(gate.isCurrent(tokenA, "engine-a"))
        assertTrue(gate.admit(tokenA, "engine-a", "page-finished", "a.test"))
        assertEquals(1, counter.noteBlocked(state.isEnabledForOwner("engine-a")))

        // Cross-owner misuse also fails closed at the gate.
        assertFalse(gate.isCurrent(tokenB, "engine-a"))
        assertFalse(gate.admit(tokenB, "engine-a", "page-finished", "x.test"))
        assertFalse(state.isEnabledForOwner(null))
        assertFalse(gate.admit(tokenA, null, "page-finished", "y.test"))
    }

    @Test
    fun oldSessionTokenRejectedAfterNewSessionBegins() {
        val gate = DiagnosticSessionGate {
            VideoDiagnosticRateLimiter(maxEventsPerSession = 2)
        }
        val oldToken = gate.beginSession("engine-a")
        assertTrue(gate.admit(oldToken, "engine-a", "page-finished", "a.test"))
        assertTrue(gate.isCurrent(oldToken, "engine-a"))

        // New player session for the same owner begins: budget
        // resets atomically and the old token dies.
        val newToken = gate.beginSession("engine-a")
        assertFalse(gate.isCurrent(oldToken, "engine-a"))
        assertFalse(gate.admit(oldToken, "engine-a", "page-finished", "a.test"))
        assertTrue(gate.admit(newToken, "engine-a", "page-finished", "a.test"))
        assertTrue(gate.admit(newToken, "engine-a", "page-finished", "b.test"))
        // New session budget is exactly the fresh cap.
        assertFalse(gate.admit(newToken, "engine-a", "page-finished", "c.test"))
        // Missing/unknown owner fails closed, even with a token.
        val gate2 = DiagnosticSessionGate()
        val unbound = gate2.beginSession(null)
        assertFalse(gate2.admit(unbound, null, "page-finished", "x.test"))
        assertFalse(gate2.admit(null, null, "page-finished", "x.test"))
        assertFalse(gate2.isCurrent(unbound, null))
    }

    @Test
    fun sessionGateAdmitsNeverRaceReset() {
        val gate = DiagnosticSessionGate {
            VideoDiagnosticRateLimiter(maxEventsPerSession = 100000)
        }
        val oldToken = gate.beginSession("engine-a")
        val threads = 4
        val pool = Executors.newFixedThreadPool(threads)
        val done = CountDownLatch(threads)
        val violations = java.util.concurrent.atomic.AtomicInteger(0)
        val resetDone = java.util.concurrent.atomic.AtomicBoolean(false)
        repeat(threads) { t ->
            pool.submit {
                repeat(500) { i ->
                    // Flag sampled BEFORE admit: if true, beginSession
                    // already returned, so an old-token admission
                    // succeeding would be a real race violation.
                    val afterReset = resetDone.get()
                    if (gate.admit(oldToken, "engine-a", "page-finished", "h$t-$i.test") && afterReset) {
                        violations.incrementAndGet()
                    }
                }
                done.countDown()
            }
        }
        Thread.sleep(50)
        val newToken = gate.beginSession("engine-a")
        resetDone.set(true)
        assertTrue(done.await(30, TimeUnit.SECONDS))
        pool.shutdown()
        assertEquals(0, violations.get())
        assertFalse(gate.admit(oldToken, "engine-a", "page-finished", "late.test"))
        assertTrue(gate.admit(newToken, "engine-a", "page-finished", "late.test"))
    }

    @Test
    fun perOwnerSessionsSupersededTokenBudgetAndRetire() {
        // Round 7 (a)+(b)+(c), composed from the pure pieces exactly
        // as VideoDiagnosticDispatcher.isCollectionActiveFor does:
        // state.isEnabledForOwner(owner) && gate.isCurrent(token, owner).
        val gate = DiagnosticSessionGate {
            VideoDiagnosticRateLimiter(maxEventsPerSession = 2)
        }
        val state = OwnerScopedDiagnosticState<Any>()
        state.attach("engine-a", Any())
        assertTrue(state.setEnabled("engine-a", true))

        // (a) Superseded player of the SAME owner fails the
        // pre-collection gate immediately.
        val superseded = gate.beginSession("engine-a")
        val current = gate.beginSession("engine-a")
        fun collectionActive(token: Long, owner: String?) =
            state.isEnabledForOwner(owner) && gate.isCurrent(token, owner)
        assertFalse(collectionActive(superseded, "engine-a"))
        assertTrue(collectionActive(current, "engine-a"))

        // (b) A's budget exhausted by the current session; B's
        // beginSession must NOT refill it (per-owner entries).
        assertTrue(gate.admit(current, "engine-a", "page-finished", "a.test"))
        assertTrue(gate.admit(current, "engine-a", "page-finished", "b.test"))
        assertFalse(gate.admit(current, "engine-a", "page-finished", "c.test"))
        val tokenB = gate.beginSession("engine-b")
        assertFalse(gate.admit(current, "engine-a", "page-finished", "d.test"))
        assertTrue(gate.admit(tokenB, "engine-b", "page-finished", "a.test"))

        // (c) retireOwner(A) (engine detach) removes A's entry
        // without breaking B's session.
        gate.retireOwner("engine-a")
        assertFalse(gate.isCurrent(current, "engine-a"))
        assertFalse(gate.admit(current, "engine-a", "page-finished", "e.test"))
        assertTrue(gate.isCurrent(tokenB, "engine-b"))
        assertTrue(gate.admit(tokenB, "engine-b", "page-finished", "b.test"))
    }

    @Test
    fun rateLimiterDedupesCapsAndResets() {
        val limiter = VideoDiagnosticRateLimiter(maxEventsPerSession = 3)
        assertTrue(limiter.admit("blocked-nav", "a.com"))
        assertFalse(limiter.admit("blocked-nav", "a.com"))
        assertTrue(limiter.admit("blocked-nav", "b.com"))
        assertTrue(limiter.admit("ssl-error", "c.com"))
        assertFalse(limiter.admit("page-finished", "d.com"))
        assertEquals(3, limiter.admitted())
        limiter.reset()
        assertTrue(limiter.admit("page-finished", "d.com"))
    }

    @Test
    fun nhPlayerEndpointBasenameOfExtractsKnownEndpointsOnly() {
        // Query/fragment/userinfo never ride along.
        assertEquals(
            "player.php",
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://nhplayer.com/player.php?token=SECRET&id=1",
            ),
        )
        assertEquals(
            "player-core-v2.php",
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://www.nhplayer.com/a/b/player-core-v2.php?x=1#frag",
            ),
        )
        assertEquals(
            "track-play.php",
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://nhplayer.com/track-play.php",
            ),
        )
        assertEquals(
            "player.php",
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://user:pass@nhplayer.com/PLAYER.PHP?x=1",
            ),
        )
    }

    @Test
    fun nhPlayerEndpointBasenameOfRejectsUnsafeShapes() {
        // Host gate: known endpoint name on any other host is a
        // potential path token — never echoed.
        assertNull(
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://example.com/player.php",
            ),
        )
        assertNull(
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://evil-nhplayer.com/player.php",
            ),
        )
        assertNull(
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://nhplayer.com.evil.com/player.php",
            ),
        )
        assertNull(
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://sub.nhplayer.com/player.php",
            ),
        )
        // Endpoint gate: unknown path on nhplayer is not echoed.
        assertNull(
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://nhplayer.com/unknown-endpoint.php",
            ),
        )
        assertNull(
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://nhplayer.com/v/abc123/",
            ),
        )
        // Root / trailing slash / dot segments.
        assertNull(VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf("https://nhplayer.com/"))
        assertNull(VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf("https://nhplayer.com"))
        assertNull(VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf("https://nhplayer.com/.."))
        // Encoded segments are rejected, never decoded into logs.
        assertNull(
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://nhplayer.com/player%2ephp?x=1",
            ),
        )
        // Encoded parent segments are discarded unlogged; the
        // allowlisted basename itself is still safe to name.
        assertEquals(
            "player.php",
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://nhplayer.com/%2e%2e/player.php",
            ),
        )
        // Non-http(s), hostless, blank and control-char inputs.
        assertNull(VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf("ftp://nhplayer.com/player.php"))
        assertNull(VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf("player.php?x=1"))
        assertNull(VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(""))
        assertNull(VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(null))
        assertNull(
            VideoDiagnosticSanitizer.nhPlayerEndpointBasenameOf(
                "https://nhplayer.com/player.php\r\nX: y",
            ),
        )
    }

    @Test
    fun rateLimiterDedupeSetIsBounded() {
        val limiter = VideoDiagnosticRateLimiter(
            maxEventsPerSession = 1000,
            maxDedupeKeys = 4,
        )
        for (i in 0 until 50) {
            assertTrue(limiter.admit("blocked-nav", "h$i.test"))
        }
        assertEquals(50, limiter.admitted())
    }
}
