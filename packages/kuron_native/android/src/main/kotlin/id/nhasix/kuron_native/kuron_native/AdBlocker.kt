package id.nhasix.kuron_native.kuron_native

import android.net.Uri
import android.webkit.WebResourceResponse
import java.io.ByteArrayInputStream

object AdBlocker {
    // A small subset of common ad/tracking domains for demonstration.
    // In a real production app, this should be loaded from a file or API.
    private val AD_HOSTS = setOf(
        "doubleclick.net",
        "googleadservices.com",
        "googlesyndication.com",
        "adservice.google.com",
        "adnxs.com",
        "criteo.com",
        "rubiconproject.com",
        "taboola.com",
        "outbrain.com",
        "popads.net",
        "propellerads.com",
        "jads.co",
        "adroll.com",
        "adcolony.com",
        "unityads.unity3d.com",
        "applovin.com",
        "vungle.com",
        "chartboost.com",
        "flurry.com",
        "mopub.com",
        "tapjoy.com",
        "ironsrc.com",
        // Analytics
        "google-analytics.com",
        "analytics.google.com",
        "googletagmanager.com",
        "facebook.com/tr",
        "connect.facebook.net",
        // Adult / Gambling keywords in host (simplified check)
        "bet365", "poker", "casino", "slot",
        "porn", "xxx", "sex", "adult"
    )

    fun isAd(url: String?): Boolean {
        if (url == null) return false
        
        val host = Uri.parse(url).host?.lowercase() ?: return false
        
        // 1. Direct Host Match
        if (AD_HOSTS.contains(host)) return true
        
        // 2. Contains Keyword (Naive but effective for some)
        for (keyword in AD_HOSTS) {
            if (host.contains(keyword)) return true
        }

        return false
    }

    private val STREAM_AD_HOSTS = setOf(
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "google-analytics.com",
        "analytics.google.com",
        "googletagmanager.com",
        "connect.facebook.net",
        "adnxs.com",
        "criteo.com",
        "rubiconproject.com",
        "taboola.com",
        "outbrain.com",
        "popads.net",
        "popcash.net",
        "propellerads.com",
        "exoclick.com",
        "realsrv.com",
        "juicyads.com",
        "trafficjunky.net",
        "adsterra.com",
        "highperformanceformat.com",
        "hilltopads.net",
        "clickadu.com",
        "monetag.com",
        "acscdn.com",
        "tsyndicate.com",
        "betterbanner.com",
        "pubfuture.com",
        "a-ads.com",
        "adroll.com",
        "adcolony.com",
        "applovin.com",
        "vungle.com",
        "chartboost.com",
        "mopub.com",
        "tapjoy.com",
        "ironsrc.com",
        "histats.com",
        "amung.us",
        "mc.yandex.ru",
        "adskeeper.com",
        "mgid.com",
        "revcontent.com",
        "bidvertiser.com",
        "onclickalgo.com",
        "onclkds.com",
        "alwingulla.com",
        "dolohen.com",
        "magsrv.com",
        "pemsrv.com",
        "dtscout.com",
        "bidgear.com",
        "trafficstars.com",
        "admaven.com",
        "ad-maven.com",
        "shorte.st",
        "ouo.io",
        "ouo.press",
    )

    fun isStreamAd(
        url: String?,
        allowedHosts: Set<String> = emptySet(),
        extraAdHosts: Set<String> = emptySet(),
        excludeMediaPatterns: Collection<String> = emptyList(),
    ): Boolean {
        if (url.isNullOrBlank()) return false

        val uri = runCatching { Uri.parse(url) }.getOrNull() ?: return false
        val host = uri.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return false

        // Explicitly excluded ad hosts win over the allowedHosts bypass:
        // an ad subdomain of an allowed CDN must still be blocked.
        if (extraAdHosts.any { raw ->
                val domain = raw.trim().lowercase().removePrefix(".")
                domain.isNotEmpty() && (host == domain || host.endsWith(".$domain"))
            }
        ) {
            return true
        }

        // Built-in ad hosts are never bypassed by allowedHosts: expanding
        // the allow-list (e.g. with `network.allowedHosts`) must not
        // resurrect a known ad domain that also happens to be listed.
        if (STREAM_AD_HOSTS.any { d -> host == d || host.endsWith(".$d") }) {
            return true
        }

        // Path-based ad / judol pre-roll checks run BEFORE allowedHosts so
        // same-origin pre-rolls (e.g. /assets/kw-mid-ag-v1.mp4, /kw-pr*,
        // /preroll, /vast) are never bypassed by an allowed host. Media-only
        // patterns (/promo/, /banner/, /ads/) run on media-like paths so
        // unrelated HTML navigation pages are not false-blocked.
        if (StreamCandidateScorer.isBlockedPath(
                rawPath = uri.path,
                excludeMediaPatterns = excludeMediaPatterns,
                includeMediaOnlyPatterns = false,
            )
        ) {
            return true
        }

        // Honor allowedHosts bypass so the source's own domain/CDN is never blocked.
        val isAllowed = allowedHosts.any { raw ->
            val domain = raw.trim().lowercase().removePrefix(".")
            domain.isNotEmpty() && (host == domain || host.endsWith(".$domain"))
        }
        if (isAllowed) return false

        return false
    }

    fun createEmptyResponse(): WebResourceResponse {
        return WebResourceResponse(
            "text/plain",
            "utf-8",
            200,
            "OK",
            emptyMap(),
            ByteArrayInputStream(ByteArray(0)),
        )
    }
}
