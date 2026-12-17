package id.nhasix.kuron_native.kuron_native

import org.junit.jupiter.api.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class VideoPlayerHostAllowlistTest {

    private val allowed = setOf("owphbf24.com", "tiktokcdn.com", "voe.sx")

    @Test
    fun `exact host matches`() {
        assertTrue(VideoPlayerActivity.isHostAllowed("voe.sx", allowed))
    }

    @Test
    fun `cdn subdomains match`() {
        assertTrue(
            VideoPlayerActivity.isHostAllowed(
                "edge1-frankfurt-sprintcdn.owphbf24.com",
                allowed,
            ),
        )
        assertTrue(
            VideoPlayerActivity.isHostAllowed(
                "p19-ad-site-sign-sg.tiktokcdn.com",
                allowed,
            ),
        )
    }

    @Test
    fun `matching is case-insensitive`() {
        assertTrue(
            VideoPlayerActivity.isHostAllowed("EDGE1.OWPHBF24.COM", allowed),
        )
    }

    @Test
    fun `unrelated hosts do not match`() {
        assertFalse(VideoPlayerActivity.isHostAllowed("evil-ads.com", allowed))
        // Suffix coincidence without a dot boundary is not a subdomain.
        assertFalse(VideoPlayerActivity.isHostAllowed("eviltiktokcdn.com", allowed))
        assertFalse(
            VideoPlayerActivity.isHostAllowed("tiktokcdn.com.evil.com", allowed),
        )
    }

    @Test
    fun `null blank and empty allow-lists never match`() {
        assertFalse(VideoPlayerActivity.isHostAllowed(null, allowed))
        assertFalse(VideoPlayerActivity.isHostAllowed("  ", allowed))
        assertFalse(VideoPlayerActivity.isHostAllowed("voe.sx", emptySet()))
    }
}
