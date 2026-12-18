package id.nhasix.kuron_native.kuron_native.download

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import okhttp3.ConnectionPool
import okhttp3.Dns
import okhttp3.Interceptor
import okhttp3.Protocol
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.dnsoverhttps.DnsOverHttps
import java.net.InetAddress
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Shared OkHttp client for video streaming and progressive MP4 downloads.
 *
 * Uses Cloudflare DoH + a warm connection pool to bypass slow ISP DNS
 * resolution and reuse TLS sockets across seeks and chunk reads.
 *
 * Streaming pins HTTP/1.1: Cloudflare Worker relays (`ss.ixq.pp.ua`)
 * reset multiplexed HTTP/2 Range GETs with
 * `StreamResetException: stream was reset: INTERNAL_ERROR`.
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

    /**
     * Original request origin for credentialed requests, attached by
     * [CredentialScopeTaggingInterceptor] and read on every redirect hop by
     * [CredentialScopeStrippingInterceptor]. OkHttp copies tags to
     * follow-up requests, so each hop can be checked against the origin
     * that authorized the credentials.
     */
    internal class CredentialScopeTag(
        val original: RangeChunkedDataSource.Companion.Origin,
    )

    /**
     * Application interceptor: tags every request with its own origin.
     * Constant work per request (one URL parse); never blocks, retries, or
     * loops. Runs once per call — redirect hops are handled by
     * [CredentialScopeStrippingInterceptor].
     */
    internal object CredentialScopeTaggingInterceptor : Interceptor {
        override fun intercept(chain: Interceptor.Chain): Response {
            val request = chain.request()
            val origin = RangeChunkedDataSource.originOf(request.url.toString())
                ?: return chain.proceed(request)
            return chain.proceed(
                request.newBuilder()
                    .tag(CredentialScopeTag::class.java, CredentialScopeTag(origin))
                    .build(),
            )
        }
    }

    /**
     * Network interceptor: runs on the initial request AND every redirect
     * hop. When the request carries credentials, they survive only to a
     * permitted destination under the shared
     * [RangeChunkedDataSource.originsAllowCredentials] policy (same origin,
     * or the same-scheme Iwara CDN family); any other hop — cross-host,
     * scheme downgrade, port change, or an unparseable URL (fail-closed) —
     * is stripped of `Cookie`/`Authorization`-class headers before it hits
     * the wire. Requests without credentials or without a tag pass through
     * untouched, so normal redirects and non-sensitive headers are
     * preserved. Constant work per hop; no retries or loops of its own.
     */
    internal object CredentialScopeStrippingInterceptor : Interceptor {
        override fun intercept(chain: Interceptor.Chain): Response {
            val request = chain.request()
            val scope = request.tag(CredentialScopeTag::class.java)
                ?: return chain.proceed(request)
            if (request.headers.names().none { RangeChunkedDataSource.isCredentialHeader(it) }) {
                return chain.proceed(request)
            }
            val current = RangeChunkedDataSource.originOf(request.url.toString())
            if (current != null &&
                RangeChunkedDataSource.originsAllowCredentials(scope.original, current)
            ) {
                return chain.proceed(request)
            }
            val stripped = request.newBuilder()
            for (name in request.headers.names()) {
                if (RangeChunkedDataSource.isCredentialHeader(name)) {
                    stripped.removeHeader(name)
                }
            }
            return chain.proceed(stripped.build())
        }
    }

    fun create(
        connectTimeoutSeconds: Long = 15,
        readTimeoutSeconds: Long = 30,
        // Minutes for the whole call (connect + redirects + body). Zero
        // disables the timeout and preserves the historical default; the
        // resumable video downloader passes 10 so a dead mid-stream socket
        // surfaces as a retryable timeout instead of hanging forever.
        callTimeoutMinutes: Long = 0,
    ): OkHttpClient {
        return OkHttpClient.Builder()
            .connectionPool(pool)
            .protocols(listOf(Protocol.HTTP_1_1))
            .connectTimeout(connectTimeoutSeconds, TimeUnit.SECONDS)
            .readTimeout(readTimeoutSeconds, TimeUnit.SECONDS)
            .callTimeout(callTimeoutMinutes, TimeUnit.MINUTES)
            .followRedirects(true)
            .followSslRedirects(true)
            .retryOnConnectionFailure(true)
            .addInterceptor(CredentialScopeTaggingInterceptor)
            .addNetworkInterceptor(CredentialScopeStrippingInterceptor)
            .apply {
                dns(fallbackDns)
            }
            .build()
    }
}
