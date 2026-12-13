package id.nhasix.kuron_native.kuron_native.download

import okhttp3.ConnectionPool
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.dnsoverhttps.DnsOverHttps
import java.net.InetAddress
import java.util.concurrent.TimeUnit

/**
 * Shared OkHttp client for video streaming and progressive MP4 downloads.
 *
 * Uses Cloudflare DoH + a warm connection pool to bypass slow ISP DNS
 * resolution and reuse TLS/HTTP2 sockets across seeks and chunk reads.
 */
internal object VideoHttpClient {
    private val pool = ConnectionPool(8, 5, TimeUnit.MINUTES)

    private val bootstrapClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectionPool(pool)
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(25, TimeUnit.SECONDS)
            .build()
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
                dohDns?.let { dns(it) }
            }
            .build()
    }
}
