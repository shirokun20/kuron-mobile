package id.nhasix.kuron_native.kuron_native

// Bounded, thread-safe holder for URLs captured on the WebView Binder
// thread (`shouldInterceptRequest`) and read on the UI thread when the
// session finishes. `shouldInterceptRequest` runs off the UI thread, so
// every mutation is synchronized and the finished flag is volatile — a
// burst of matching requests can otherwise grow the list without bound
// or race the single-shot `finishWithSuccess` guard.
internal class WebViewCaptureCollector(
    val maxUrls: Int = WebViewActivity.MAX_CAPTURED_IMAGE_URLS,
) {
    private val lock = Any()
    private val urls = ArrayList<String>(minOf(maxUrls, 64))

    @Volatile
    var finished: Boolean = false

    /**
     * Records [url] unless the session already finished or the cap is
     * reached. Returns true when the URL was kept.
     */
    fun tryAdd(url: String): Boolean {
        if (finished) return false
        if (url.isBlank()) return false
        synchronized(lock) {
            if (finished) return false
            if (urls.size >= maxUrls) return false
            urls.add(url)
            return true
        }
    }

    /** Snapshot for the result Intent (UI thread). Never exposes the live list. */
    fun snapshot(): List<String> = synchronized(lock) { urls.toList() }

    fun size(): Int = synchronized(lock) { urls.size }

    /** Drops collected URLs (Binder thread may race; synchronized). */
    fun clear() {
        synchronized(lock) { urls.clear() }
    }
}
