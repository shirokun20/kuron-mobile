package id.nhasix.kuron_native.kuron_native.sourceengine

import java.io.IOException
import java.io.InterruptedIOException
import java.net.SocketTimeoutException
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

data class SourceHttpRequest(
    val url: String,
    val headers: Map<String, String> = emptyMap(),
    val body: String? = null,
    val contentType: String? = null,
)

data class SourceHttpResponse(
    val statusCode: Int,
    val finalUrl: String,
    val headers: Map<String, String> = emptyMap(),
    val body: String,
)

class SourceHttpException(
    val errorCode: String,
    val retryable: Boolean,
    val safeDiagnostics: String,
) : IOException(safeDiagnostics)

interface SourceHttpTransport {
    @Throws(SourceHttpException::class)
    fun get(
        request: SourceHttpRequest,
        cancellationSignal: EngineCancellationSignal,
    ): SourceHttpResponse

    @Throws(SourceHttpException::class)
    fun post(
        request: SourceHttpRequest,
        cancellationSignal: EngineCancellationSignal,
    ): SourceHttpResponse {
        throw SourceHttpException(
            errorCode = SourceEngineErrorCode.UNSUPPORTED,
            retryable = false,
            safeDiagnostics = "HTTP POST not supported by transport",
        )
    }
}

/**
 * OkHttp-backed transport reusing the plugin's [OkHttpClient] (DoH, timeouts,
 * redirects) and Android session cookies via [cookieProvider] / [cookieSaver].
 */
class OkHttpSourceHttpTransport(
    private val clientProvider: () -> OkHttpClient,
    private val cookieProvider: (String) -> String? = { null },
    private val cookieSaver: (String, List<String>) -> Unit = { _, _ -> },
) : SourceHttpTransport {

    override fun get(
        request: SourceHttpRequest,
        cancellationSignal: EngineCancellationSignal,
    ): SourceHttpResponse = execute("GET", request, cancellationSignal)

    override fun post(
        request: SourceHttpRequest,
        cancellationSignal: EngineCancellationSignal,
    ): SourceHttpResponse = execute("POST", request, cancellationSignal)

    private fun execute(
        method: String,
        request: SourceHttpRequest,
        cancellationSignal: EngineCancellationSignal,
    ): SourceHttpResponse {
        if (cancellationSignal.isCancelled) {
            throw SourceHttpException(
                errorCode = SourceEngineErrorCode.CANCELLED,
                retryable = false,
                safeDiagnostics = "Request cancelled",
            )
        }

        val reqBuilder = Request.Builder().url(request.url)
        if (method == "POST") {
            val mediaType = request.contentType?.toMediaTypeOrNull()
            val bodyBytes = request.body?.toByteArray(Charsets.UTF_8) ?: ByteArray(0)
            reqBuilder.post(bodyBytes.toRequestBody(mediaType))
        } else {
            reqBuilder.get()
        }
        var hasCookieHeader = false
        for ((name, value) in request.headers) {
            if (name.equals("Cookie", ignoreCase = true)) {
                hasCookieHeader = true
            }
            reqBuilder.header(name, value)
        }
        if (!hasCookieHeader) {
            val cookie = runCatching { cookieProvider(request.url) }.getOrNull()
            if (!cookie.isNullOrBlank()) {
                reqBuilder.header("Cookie", cookie)
            }
        }

        val call = clientProvider().newCall(reqBuilder.build())
        cancellationSignal.onCancel { call.cancel() }

        val response = try {
            call.execute()
        } catch (e: SocketTimeoutException) {
            throw SourceHttpException(
                errorCode = SourceEngineErrorCode.TIMEOUT,
                retryable = true,
                safeDiagnostics = "HTTP request timed out",
            )
        } catch (e: InterruptedIOException) {
            if (cancellationSignal.isCancelled || call.isCanceled()) {
                throw SourceHttpException(
                    errorCode = SourceEngineErrorCode.CANCELLED,
                    retryable = false,
                    safeDiagnostics = "Request cancelled",
                )
            }
            throw SourceHttpException(
                errorCode = SourceEngineErrorCode.TIMEOUT,
                retryable = true,
                safeDiagnostics = "HTTP request interrupted",
            )
        } catch (e: IOException) {
            if (cancellationSignal.isCancelled || call.isCanceled()) {
                throw SourceHttpException(
                    errorCode = SourceEngineErrorCode.CANCELLED,
                    retryable = false,
                    safeDiagnostics = "Request cancelled",
                )
            }
            throw SourceHttpException(
                errorCode = SourceEngineErrorCode.NETWORK,
                retryable = true,
                safeDiagnostics = "Network error: ${e::class.java.simpleName}",
            )
        }

        response.use { res ->
            val finalUrl = res.request.url.toString()
            val setCookies = res.headers("Set-Cookie")
            if (setCookies.isNotEmpty()) {
                runCatching { cookieSaver(finalUrl, setCookies) }
            }

            val code = res.code
            val body = res.body.string()
            val lowerBody = body.lowercase()
            val cloudflareChallenge =
                res.header("cf-mitigated")?.contains("challenge", ignoreCase = true) == true ||
                    lowerBody.contains("cf-chl-") ||
                    lowerBody.contains("challenge-platform") ||
                    lowerBody.contains("just a moment") ||
                    lowerBody.contains("attention required") ||
                    lowerBody.contains("verify you are human")
            if (code == 401 || code == 403 || cloudflareChallenge) {
                throw SourceHttpException(
                    errorCode = SourceEngineErrorCode.AUTH_REQUIRED,
                    retryable = false,
                    safeDiagnostics = if (cloudflareChallenge) {
                        "Cloudflare challenge requires WebView recovery"
                    } else {
                        "HTTP $code authentication or clearance required"
                    },
                )
            }
            if (code == 429 || code >= 500) {
                throw SourceHttpException(
                    errorCode = SourceEngineErrorCode.NETWORK,
                    retryable = true,
                    safeDiagnostics = "HTTP $code upstream error",
                )
            }
            if (code < 200 || code >= 300) {
                throw SourceHttpException(
                    errorCode = SourceEngineErrorCode.NETWORK,
                    retryable = false,
                    safeDiagnostics = "HTTP $code error",
                )
            }

            val responseHeaders = LinkedHashMap<String, String>()
            for (name in res.headers.names()) {
                res.headers[name]?.let { responseHeaders[name] = it }
            }
            return SourceHttpResponse(
                statusCode = code,
                finalUrl = finalUrl,
                headers = responseHeaders,
                body = body,
            )
        }
    }
}
