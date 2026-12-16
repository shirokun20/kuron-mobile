package id.nhasix.kuron_native.kuron_native.download

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import okhttp3.ConnectionPool
import okhttp3.Dns
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.dnsoverhttps.DnsOverHttps
import java.net.InetAddress
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Shared OkHttp client for video streaming and progressive MP4 downloads.
 *
 * Uses Cloudflare DoH + a warm connection pool to bypass slow ISP DNS
 * resolution and reuse TLS/HTTP2 sockets across seeks and chunk reads.
 */
internal object VideoHttpClient {
    private val pool = ConnectionPool(8, 5, TimeUnit.MINUTES)

    private val warmupScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val warmedUp = AtomicBoolean(false)

    private val bootstrapClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectionPool(pool)
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(25, TimeUnit.SECONDS)
            .build()
    }

    /**
     * DoH with a system-resolver safety net: a throwing or empty DoH answer
     * (captive portal, UDP-blocked bootstrap, expired bootstrap IP) falls
     * back to `Dns.SYSTEM` instead of failing the lookup outright.
     */
    private val fallbackDns: Dns by lazy {
        object : Dns {
            override fun lookup(hostname: String): List<InetAddress> {
                val doh = dohDns
                if (doh != null) {
                    try {
                        val result = doh.lookup(hostname)
                        if (result.isNotEmpty()) return result
                    } catch (_: Exception) {
                        // Fall through to the system resolver below.
                    }
                }
                return Dns.SYSTEM.lookup(hostname)
            }
        }
    }

    private val dohDns: DnsOverHttps? by lazy {
        runCatching {
            DnsOverHttps.Builder()
                .client(bootstrapClient)
                .url("https://cloudflare-dns.com/dns-query".toHttpUrl())
                .bootstrapDnsHosts(
                    InetAddress.getByName("1.1.1.1"),
                    InetAddress.getByName("1.0.0.1"),
                )
                .includeIPv6(false)
                .build()
        }.getOrNull()
    }

    /**
     * Non-blocking DoH warm-up. Touches the lazy [dohDns] (1.1.1.1 bootstrap)
     * and pre-resolves a probe host off the UI thread so the first
     * [VideoPlayerActivity] open pays no DoH handshake. Idempotent; safe to
     * call from plugin init. Failures are swallowed — playback falls back to
     * the system resolver.
     */
    fun warmUpAsync() {
        if (!warmedUp.compareAndSet(false, true)) return
        warmupScope.launch {
            runCatching {
                // Force lazy init on this IO thread, never on the caller.
                bootstrapClient
                val dns = dohDns ?: return@runCatching
                dns.lookup("cloudflare-dns.com")
            }
            runCatching {
                // Prime one pooled TLS/HTTP2 socket without blocking the caller.
                val probe = Request.Builder()
                    .url("https://cloudflare-dns.com/dns-query")
                    .head()
                    .build()
                bootstrapClient.newCall(probe).execute().close()
            }
        }
    }

    fun create(
        connectTimeoutSeconds: Long = 15,
        readTimeoutSeconds: Long = 30,
    ): OkHttpClient {
        return OkHttpClient.Builder()
            .connectionPool(pool)
            .connectTimeout(connectTimeoutSeconds, TimeUnit.SECONDS)
            .readTimeout(readTimeoutSeconds, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(true)
            .retryOnConnectionFailure(true)
            .apply {
                dns(fallbackDns)
            }
            .build()
    }
}
