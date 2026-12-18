package id.nhasix.kuron_native.kuron_native

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.mockito.Mockito
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import id.nhasix.kuron_native.kuron_native.network.DnsResolver

/*
 * This demonstrates a simple unit test of the Kotlin portion of this plugin's implementation.
 *
 * Once you have built the plugin's example app, you can run these tests from the command
 * line by running `./gradlew testDebugUnitTest` in the `example/android/` directory, or
 * you can run them directly from IDEs that support JUnit such as Android Studio.
 */

internal class KuronNativePluginTest {
    @Test
    fun onMethodCall_getPlatformVersion_returnsExpectedValue() {
        val plugin = KuronNativePlugin()

        val call = MethodCall("getPlatformVersion", null)
        val mockResult: MethodChannel.Result = Mockito.mock(MethodChannel.Result::class.java)
        plugin.onMethodCall(call, mockResult)

        Mockito.verify(mockResult).success("Android " + android.os.Build.VERSION.RELEASE)
    }

    @Test
    fun onMethodCall_setDohProvider_invokesResolverAndReturnsTrue() {
        val plugin = KuronNativePlugin()
        val mockResolver = Mockito.mock(DnsResolver::class.java)

        // Inject mock resolver via reflection (avoids Robolectric/Context dependency)
        val resolverField = KuronNativePlugin::class.java.getDeclaredField("dnsResolver")
        resolverField.isAccessible = true
        resolverField.set(plugin, mockResolver)

        val call = MethodCall("setDohProvider", mapOf("provider" to 1))
        val mockResult: MethodChannel.Result = Mockito.mock(MethodChannel.Result::class.java)
        plugin.onMethodCall(call, mockResult)

        Mockito.verify(mockResolver).setDohProvider(1)
        Mockito.verify(mockResult).success(true)
    }

    @Test
    fun onMethodCall_getDohProvider_invokesResolverAndReturnsInt() {
        val plugin = KuronNativePlugin()
        val mockResolver = Mockito.mock(DnsResolver::class.java)

        val resolverField = KuronNativePlugin::class.java.getDeclaredField("dnsResolver")
        resolverField.isAccessible = true
        resolverField.set(plugin, mockResolver)
        Mockito.`when`(mockResolver.getDohProvider()).thenReturn(2)

        val call = MethodCall("getDohProvider", null)
        val mockResult: MethodChannel.Result = Mockito.mock(MethodChannel.Result::class.java)
        plugin.onMethodCall(call, mockResult)

        Mockito.verify(mockResolver).getDohProvider()
        Mockito.verify(mockResult).success(2)
    }

    @Test
    fun onMethodCall_openTrackedVideoPlaylist_requiresSessionId() {
        val plugin = KuronNativePlugin()
        val call = MethodCall(
            "openTrackedVideoPlaylist",
            mapOf(
                "sources" to listOf(mapOf("url" to "https://cdn.example/a.m3u8")),
            ),
        )
        val mockResult: MethodChannel.Result = Mockito.mock(MethodChannel.Result::class.java)
        plugin.onMethodCall(call, mockResult)

        Mockito.verify(mockResult).error("INVALID_ARGS", "sessionId is required", null)
    }

    @Test
    fun onMethodCall_openTrackedVideoPlaylist_requiresActivityBinding() {
        val plugin = KuronNativePlugin()
        val call = MethodCall(
            "openTrackedVideoPlaylist",
            mapOf(
                "sessionId" to "sess-1",
                "sources" to listOf(mapOf("url" to "https://cdn.example/a.m3u8")),
            ),
        )
        val mockResult: MethodChannel.Result = Mockito.mock(MethodChannel.Result::class.java)
        plugin.onMethodCall(call, mockResult)

        Mockito.verify(mockResult).error("NO_ACTIVITY", "No foreground activity available", null)
    }

    @Test
    fun onDetachedFromActivity_completesPendingTrackedVideoResultAndCleansSession() {
        val plugin = KuronNativePlugin()
        val mockResult: MethodChannel.Result = Mockito.mock(MethodChannel.Result::class.java)
        val token = VideoPlaylistSessionStore.put(
            VideoPlaylistSession(
                sources = emptyList(),
                selectedSourceId = null,
                fallbackPageUrl = "https://example.com",
                trackingSessionId = "sess-detach",
            )
        )

        val resField = KuronNativePlugin::class.java.getDeclaredField("pendingVideoResult")
        resField.isAccessible = true
        resField.set(plugin, mockResult)

        val tokenField = KuronNativePlugin::class.java.getDeclaredField("pendingVideoSessionToken")
        tokenField.isAccessible = true
        tokenField.set(plugin, token)

        // Config change detach must NOT clear pendingVideoResult
        plugin.onDetachedFromActivityForConfigChanges()
        Mockito.verify(mockResult, Mockito.never()).success(Mockito.any())

        // Permanent detach MUST complete with null and remove session
        plugin.onDetachedFromActivity()
        Mockito.verify(mockResult).success(null)
        assertNull(VideoPlaylistSessionStore.get(token))
    }


    /**
     * Full-file download response validation: the OkHttp downloader never
     * sends `Range` (no resume support), so an unsolicited `206` is a
     * truncated partial that must throw instead of being saved as complete.
     */
    @Test
    fun unsolicited206OnFullDownloadThrows() {
        try {
            KuronNativePlugin.validateFullDownloadResponseCode(206, resuming = false)
            throw AssertionError("expected IOException")
        } catch (_: java.io.IOException) {
        }
    }

    @Test
    fun resume206RequiresStrictContentRangeStart() {
        // No Content-Range at all.
        try {
            KuronNativePlugin.validateFullDownloadResponseCode(206, resuming = true)
            throw AssertionError("expected IOException")
        } catch (_: java.io.IOException) {
        }
        // Malformed / blank values never validate.
        for (bad in listOf("  ", "bytes ", "bytes abc-def/1000", "0-99/1000")) {
            try {
                KuronNativePlugin.validateFullDownloadResponseCode(
                    206, resuming = true, expectedStart = 0L, contentRange = bad,
                )
                throw AssertionError("expected IOException for $bad")
            } catch (_: java.io.IOException) {
            }
        }
        // Wrong start offset never validates, even when well-formed.
        try {
            KuronNativePlugin.validateFullDownloadResponseCode(
                206, resuming = true, expectedStart = 0L,
                contentRange = "bytes 100-199/1000",
            )
            throw AssertionError("expected IOException")
        } catch (_: java.io.IOException) {
        }
        // Only a matching start validates.
        KuronNativePlugin.validateFullDownloadResponseCode(
            206, resuming = true, expectedStart = 100L,
            contentRange = "bytes 100-199/1000",
        )
    }

    @Test
    fun resume206ValidatesEndAndTotal() {
        // End before start, end past the total, an unknown (`*`) total, and
        // a total mismatch against the expected file length all throw — only
        // a fully consistent triple validates.
        for (bad in listOf(
            "bytes 199-100/1000",
            "bytes 100-1000/1000",
            "bytes 100-199/*",
        )) {
            try {
                KuronNativePlugin.validateFullDownloadResponseCode(
                    206, resuming = true, expectedStart = 100L,
                    contentRange = bad, expectedTotal = 1000L,
                )
                throw AssertionError("expected IOException for $bad")
            } catch (_: java.io.IOException) {
            }
        }
        // Total mismatch against the expected file length throws even when
        // start/end are self-consistent.
        try {
            KuronNativePlugin.validateFullDownloadResponseCode(
                206, resuming = true, expectedStart = 100L,
                contentRange = "bytes 100-199/1000", expectedTotal = 900L,
            )
            throw AssertionError("expected IOException for total mismatch")
        } catch (_: java.io.IOException) {
        }
        // A fully consistent triple validates, with or without expectedTotal.
        KuronNativePlugin.validateFullDownloadResponseCode(
            206, resuming = true, expectedStart = 100L,
            contentRange = "bytes 100-199/1000", expectedTotal = 1000L,
        )
        KuronNativePlugin.validateFullDownloadResponseCode(
            206, resuming = true, expectedStart = 100L,
            contentRange = "bytes 100-199/1000",
        )
    }

    @Test
    fun cookieScopedToOrigin() {
        // Same origin keeps the relay cookie; a scheme downgrade, a port
        // change, and relay -> direct hops drop it. Same-scheme Iwara CDN
        // hops share the signed-URL session; garbage fails closed.
        assertEquals(
            true,
            KuronNativePlugin.shouldSendCookieToUrl(
                "https://ss.ixq.pp.ua/v/1",
                "https://ss.ixq.pp.ua/v/2",
            ),
        )
        assertEquals(
            false,
            KuronNativePlugin.shouldSendCookieToUrl(
                "http://ss.ixq.pp.ua/v/1",
                "https://ss.ixq.pp.ua/v/2",
            ),
        )
        assertEquals(
            false,
            KuronNativePlugin.shouldSendCookieToUrl(
                "https://ss.ixq.pp.ua:8443/v/1",
                "https://ss.ixq.pp.ua/v/2",
            ),
        )
        assertEquals(
            false,
            KuronNativePlugin.shouldSendCookieToUrl(
                "https://asta.iwara.tv/view?x=1",
                "https://ss.ixq.pp.ua/v/2",
            ),
        )
        assertEquals(
            true,
            KuronNativePlugin.shouldSendCookieToUrl(
                "https://mikoto.iwara.tv/view?x=1",
                "https://asta.iwara.tv/view?x=1",
            ),
        )
        assertEquals(
            false,
            KuronNativePlugin.shouldSendCookieToUrl(
                "not a url",
                "https://ss.ixq.pp.ua/v/2",
            ),
        )
        assertEquals(
            false,
            KuronNativePlugin.shouldSendCookieToUrl(null, "https://ss.ixq.pp.ua/v/2"),
        )
    }

    @Test
    fun resumableFailureMatrixCoversMidStreamDropsAndCancel() {
        assertTrue(
            KuronNativePlugin.isResumableDownloadFailure(
                java.net.SocketException("Software caused connection abort"),
            ),
        )
        assertTrue(
            KuronNativePlugin.isResumableDownloadFailure(java.io.EOFException("closed")),
        )
        assertTrue(
            KuronNativePlugin.isResumableDownloadFailure(java.net.ProtocolException("unexpected end")),
        )
        assertTrue(
            KuronNativePlugin.isResumableDownloadFailure(java.net.SocketTimeoutException("Read timed out")),
        )
        assertTrue(
            KuronNativePlugin.isResumableDownloadFailure(java.io.IOException("empty response body")),
        )
        // Plain interrupt = user cancel / engine detach: terminal, never resumed.
        assertFalse(
            KuronNativePlugin.isResumableDownloadFailure(java.io.InterruptedIOException("interrupted")),
        )
        // Programming errors are terminal too.
        assertFalse(
            KuronNativePlugin.isResumableDownloadFailure(IllegalStateException("bug")),
        )
    }

    @Test
    fun contentRangeTotalParsesStrictly() {
        assertEquals(1000L, KuronNativePlugin.parseContentRangeTotal("bytes 100-199/1000"))
        assertNull(KuronNativePlugin.parseContentRangeTotal("bytes 0-99/*"))
        assertNull(KuronNativePlugin.parseContentRangeTotal("garbage"))
        assertNull(KuronNativePlugin.parseContentRangeTotal(null))
    }

    @Test
    fun downloadRoutesRelayDirectThenCdnBounded() {
        val direct = "https://mikoto.iwara.tv/abc/view"
        val relay = "https://relay.example/r?v=1&url=" +
            java.net.URLEncoder.encode(direct, "UTF-8")
        val routes = KuronNativePlugin.buildVideoDownloadRoutes(relay)
        assertEquals(
            listOf(relay, direct, "https://hime.iwara.tv/abc/view"),
            routes,
        )
        assertTrue(routes.size <= KuronNativePlugin.MAX_VIDEO_DOWNLOAD_ATTEMPTS)
    }

    @Test
    fun downloadRoutesExpandCdnForDirectIwaraWithoutRelay() {
        val direct = "https://asta.iwara.tv/xyz/view?token=signed"
        val routes = KuronNativePlugin.buildVideoDownloadRoutes(direct)
        assertEquals(3, routes.size)
        assertEquals(direct, routes[0])
        assertEquals("https://mikoto.iwara.tv/xyz/view?token=signed", routes[1])
        assertEquals("https://hime.iwara.tv/xyz/view?token=signed", routes[2])
    }

    @Test
    fun downloadRoutesStaySingleForNonIwara() {
        val url = "https://cdn.example.com/v.mp4"
        assertEquals(listOf(url), KuronNativePlugin.buildVideoDownloadRoutes(url))
    }

    @Test
    fun downloadRoutesNeverDuplicateCurrentHost() {
        val url = "https://mikoto.iwara.tv/a/view"
        val routes = KuronNativePlugin.buildVideoDownloadRoutes(url)
        assertEquals(listOf(url, "https://hime.iwara.tv/a/view"), routes)
    }

    @Test
    fun cookieNeverSentToDirectOrCdnButSharedInsideIwaraFamily() {
        val direct = "https://asta.iwara.tv/f/view"
        val relay = "https://ss.ixq.pp.ua/v/2?url=" +
            java.net.URLEncoder.encode(direct, "UTF-8")
        assertFalse(KuronNativePlugin.shouldSendCookieToUrl(direct, relay))
        assertFalse(
            KuronNativePlugin.shouldSendCookieToUrl("https://mikoto.iwara.tv/f/view", relay),
        )
        assertTrue(
            KuronNativePlugin.shouldSendCookieToUrl(
                "https://hime.iwara.tv/f/view",
                "https://mikoto.iwara.tv/f/view",
            ),
        )
        assertTrue(KuronNativePlugin.shouldSendCookieToUrl(relay, relay))
    }

    @Test
    fun okAndErrorCodesPassValidationThrough() {
        // 200 flows to the body path; non-2xx flows to status handling —
        // neither is the validator's rejection.
        KuronNativePlugin.validateFullDownloadResponseCode(200, resuming = false)
        KuronNativePlugin.validateFullDownloadResponseCode(404, resuming = false)
        KuronNativePlugin.validateFullDownloadResponseCode(500, resuming = false)
    }

    @Test
    fun videoTotalBytesResolvesLikeHeaderArrival() {
        // Fresh 200 reads Content-Length; unknown length keeps a null total
        // (pollers see -1) instead of a fake length.
        assertEquals(
            1000L,
            KuronNativePlugin.resolveVideoTotalBytes(
                bytesWritten = 0L,
                contentLength = 1000L,
                contentRange = null,
                carriedTotal = null,
            ),
        )
        assertNull(
            KuronNativePlugin.resolveVideoTotalBytes(
                bytesWritten = 0L,
                contentLength = -1L,
                contentRange = null,
                carriedTotal = null,
            ),
        )
        // Resume 206 parses Content-Range unless a total was already carried.
        assertEquals(
            1000L,
            KuronNativePlugin.resolveVideoTotalBytes(
                bytesWritten = 100L,
                contentLength = -1L,
                contentRange = "bytes 100-199/1000",
                carriedTotal = null,
            ),
        )
        assertEquals(
            900L,
            KuronNativePlugin.resolveVideoTotalBytes(
                bytesWritten = 100L,
                contentLength = -1L,
                contentRange = "bytes 100-199/1000",
                carriedTotal = 900L,
            ),
        )
        // Unknown resume range with no carried total stays unknown.
        assertNull(
            KuronNativePlugin.resolveVideoTotalBytes(
                bytesWritten = 100L,
                contentLength = -1L,
                contentRange = "bytes 100-199/*",
                carriedTotal = null,
            ),
        )
    }

    @Test
    fun relayCookieNeverSentToDirectHost() {
        // Relay/page-scoped cookies stay on the original host; cross-host
        // fallback (relay -> direct CDN) drops them.
        assertEquals(
            true,
            KuronNativePlugin.shouldSendCookieToHost("ss.ixq.pp.ua", "ss.ixq.pp.ua"),
        )
        assertEquals(
            false,
            KuronNativePlugin.shouldSendCookieToHost("asta.iwara.tv", "ss.ixq.pp.ua"),
        )
        assertEquals(false, KuronNativePlugin.shouldSendCookieToHost(null, "ss.ixq.pp.ua"))
    }
}
