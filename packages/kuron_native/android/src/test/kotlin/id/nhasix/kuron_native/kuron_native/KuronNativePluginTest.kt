package id.nhasix.kuron_native.kuron_native

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.mockito.Mockito
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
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
}
