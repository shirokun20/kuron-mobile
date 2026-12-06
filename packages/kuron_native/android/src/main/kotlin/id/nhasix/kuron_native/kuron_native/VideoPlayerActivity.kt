package id.nhasix.kuron_native.kuron_native
import android.widget.FrameLayout

import android.content.pm.ActivityInfo
import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import org.json.JSONObject
import androidx.appcompat.app.AppCompatActivity
import androidx.appcompat.widget.Toolbar
import androidx.browser.customtabs.CustomTabsIntent
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat

/**
 * Plays a chapter's video page inside the app.
 *
 * Two reasons this exists instead of a Custom Tab: Custom Tabs carry no request
 * headers, and hotlink-protected players (cossora.stream) answer
 * `{"error":true}` unless the request carries the embedder's origin as
 * `Referer`; and a Custom Tab hands the user a browser chrome with the page's
 * own URL as the title, for a page the app already knows the name of.
 *
 * Deliberately NOT [WebViewActivity]: that one drives login and CAPTCHA flows —
 * it gives the loaded page a JavaScript bridge, harvests cookies into a result
 * intent, and watches for success filters and auto-close cookies. None of that
 * belongs around a third-party video page.
 *
 * The chrome stays plain on purpose: black, one stock toolbar, the chapter title
 * pinned (an embed page titles itself with its own URL), and a two-item menu.
 */
class VideoPlayerActivity : AppCompatActivity() {

    companion object {
        const val EXTRA_URL = "extra_url"
        const val EXTRA_REFERER = "extra_referer"

        /** Title to show. Pinned: the page's own `<title>` never replaces it. */
        const val EXTRA_TITLE = "extra_title"

        /**
         * Menu labels, passed in already localized. The plugin ships no
         * per-locale strings resources for the app's three locales, so the
         * caller owns the wording.
         *
         * "Open in browser" is only offered when the caller sends this label,
         * because a browser cannot send `Referer` either: for a protected host
         * the button would reproduce the error the player activity exists to
         * avoid.
         */
        const val EXTRA_OPEN_IN_BROWSER_LABEL = "extra_open_in_browser_label"
        const val EXTRA_COPY_LINK_LABEL = "extra_copy_link_label"
        const val EXTRA_SUBTITLES = "extra_subtitles"

        const val MENU_OPEN_IN_BROWSER = 1
        const val MENU_COPY_LINK = 2
    }

    private lateinit var webView: WebView
    private var customView: View? = null
    private var customViewCallback: WebChromeClient.CustomViewCallback? = null
    // System-bar padding, remembered so fullscreen can drop it and leaving
    // fullscreen can put it back without waiting for another inset pass.
    private val barPadding = intArrayOf(0, 0, 0, 0)

    private val pageUrl: String by lazy { intent.getStringExtra(EXTRA_URL).orEmpty() }
    private val referer: String? by lazy { intent.getStringExtra(EXTRA_REFERER) }
    private val subtitles: List<String> by lazy {
        intent.getStringArrayListExtra(EXTRA_SUBTITLES)?.filter { it.isNotBlank() }.orEmpty()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)

        if (pageUrl.isBlank()) {
            finish()
            return
        }

        val root = android.widget.FrameLayout(this).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            barPadding[0] = bars.left; barPadding[1] = bars.top
            barPadding[2] = bars.right; barPadding[3] = bars.bottom
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            WindowInsetsCompat.CONSUMED
        }

        // Order matters: a FrameLayout draws children in the order they were
        // added, and the WebView is opaque and full-screen, so the toolbar has
        // to be added last or it sits underneath and is never seen.
        webView = WebView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
        }
        root.addView(webView)

        val toolbar = Toolbar(this).apply {
            setBackgroundColor(Color.BLACK)
            setTitleTextColor(Color.WHITE)
            title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        }
        root.addView(
            toolbar,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )
        setContentView(root)
        // After setContentView: AppCompat binds the action bar to the toolbar
        // once it is in the hierarchy, which is the order it documents.
        setSupportActionBar(toolbar)
        supportActionBar?.setDisplayHomeAsUpEnabled(true)

        // Third-party cookies stay on: hosts that gate the media segments behind
        // the embed's own cookies would otherwise stall on a blank player.
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)

        @SuppressLint("SetJavaScriptEnabled")
        with(webView.settings) {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = false
            userAgentString = userAgentString.replace("; wv", "")
        }
        val allowedHosts = buildSet {
            Uri.parse(pageUrl).host?.lowercase()?.let { add(it) }
            referer?.let { Uri.parse(it).host?.lowercase()?.let { host -> add(host) } }
        }
        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): WebResourceResponse? {
                val url = request?.url?.toString()
                if (AdBlocker.isStreamAd(url, allowedHosts)) {
                    return AdBlocker.createEmptyResponse()
                }
                return super.shouldInterceptRequest(view, request)
            }

            override fun shouldOverrideUrlLoading(
                view: WebView?,
                request: WebResourceRequest?,
            ): Boolean {
                val target = request?.url ?: return true
                val scheme = target.scheme?.lowercase()
                // Block intent://, market://, tel:, mailto: ad hijacks from player.
                if (scheme != "http" && scheme != "https") {
                    return true
                }
                if (AdBlocker.isStreamAd(target.toString(), allowedHosts)) {
                    return true
                }
                // Block third-party main-frame click-redirects (popunder / ad landing pages)
                // while still allowing same-host navigation and direct stream URLs.
                if (request.isForMainFrame && !isDirectStreamUrl(pageUrl)) {
                    val targetHost = target.host?.lowercase().orEmpty()
                    val isSameSite = allowedHosts.any { allowed ->
                        targetHost == allowed || targetHost.endsWith(".$allowed")
                    }
                    if (!isSameSite && !isDirectStreamUrl(target.toString())) {
                        return true
                    }
                }
                return false
            }
        }
        webView.webChromeClient = object : WebChromeClient() {
            override fun onCreateWindow(
                view: WebView?,
                isDialog: Boolean,
                isUserGesture: Boolean,
                resultMsg: android.os.Message?,
            ): Boolean = false

            // HTML5 fullscreen arrives here rather than through the layout.
            override fun onShowCustomView(view: View?, callback: CustomViewCallback?) {
                if (customView != null) {
                    callback?.onCustomViewHidden()
                    return
                }
                customView = view
                customViewCallback = callback
                webView.visibility = View.GONE
                // The inset padding belongs to the chrome, not to the video:
                // keeping it would letterbox fullscreen against the status bar.
                root.setPadding(0, 0, 0, 0)
                // Android WebView does not implement the Screen Orientation
                // Lock API, so the page's own <video> can never ask for a
                // rotation. Native has to request it, and this overrides the
                // system auto-rotate switch — which is usually off. Landscape
                // rather than free rotation: the reader itself is portrait, so
                // fullscreen is the one moment landscape is what the user wants.
                requestedOrientation =
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                if (view != null) {
                    root.addView(
                        view,
                        FrameLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT,
                        ),
                    )
                    view.systemUiVisibility = (
                        View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                            or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                            or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                            or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                            or View.SYSTEM_UI_FLAG_FULLSCREEN
                            or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                        )
                }
            }

            override fun onHideCustomView() {
                customViewCallback?.onCustomViewHidden()
                customViewCallback = null
                customView?.let { root.removeView(it) }
                root.setPadding(barPadding[0], barPadding[1], barPadding[2], barPadding[3])
                customView = null
                webView.visibility = View.VISIBLE
                webView.systemUiVisibility = View.SYSTEM_UI_FLAG_VISIBLE
                requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            }
        }

        if (isDirectStreamUrl(pageUrl)) {
            val baseUrl = referer?.takeIf { it.isNotBlank() } ?: pageUrl
            webView.loadDataWithBaseURL(
                baseUrl,
                buildStreamPlayerHtml(pageUrl, subtitles),
                "text/html",
                "utf-8",
                null,
            )
        } else if (referer.isNullOrBlank()) {
            webView.loadUrl(pageUrl)
        } else {
            webView.loadUrl(pageUrl, mapOf("Referer" to referer!!))
        }
    }

    private fun isDirectStreamUrl(url: String): Boolean {
        val path = Uri.parse(url).path?.lowercase().orEmpty()
        return listOf(".m3u8", ".mpd", ".mp4", ".webm", ".mov", ".m4v", ".mkv")
            .any { path.endsWith(it) }
    }

    private fun buildStreamPlayerHtml(streamUrl: String, subtitleUrls: List<String>): String {
        val path = Uri.parse(streamUrl).path?.lowercase().orEmpty()
        val quotedUrl = JSONObject.quote(streamUrl)
        val subtitlesJson = org.json.JSONArray(subtitleUrls).toString()
        val scriptBody = when {
            path.endsWith(".mpd") -> """
                <script src="https://cdn.jsdelivr.net/npm/dashjs@4.7.4/dist/dash.all.min.js"></script>
                <script>
                  (function () {
                    var v = document.getElementById('v');
                    var url = $quotedUrl;
                    if (window.dashjs) {
                      var player = dashjs.MediaPlayer().create();
                      player.initialize(v, url, true);
                    } else {
                      v.src = url;
                    }
                  })();
                </script>
            """.trimIndent()
            path.endsWith(".m3u8") -> """
                <script>
                  (function () {
                    var v = document.getElementById('v');
                    var url = $quotedUrl;
                    if (v.canPlayType('application/vnd.apple.mpegurl')) {
                      v.src = url;
                    } else {
                      var s = document.createElement('script');
                      s.src = 'https://cdn.jsdelivr.net/npm/hls.js@1.5.17/dist/hls.min.js';
                      s.onload = function () {
                        if (window.Hls && Hls.isSupported()) {
                          var hls = new Hls();
                          hls.loadSource(url);
                          hls.attachMedia(v);
                        } else {
                          v.src = url;
                        }
                      };
                      document.head.appendChild(s);
                    }
                  })();
                </script>
            """.trimIndent()
            else -> """
                <script>
                  document.getElementById('v').src = $quotedUrl;
                </script>
            """.trimIndent()
        }
        return """
            <!DOCTYPE html>
            <html>
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
              <style>
                html, body {
                  margin: 0;
                  padding: 0;
                  width: 100%;
                  height: 100%;
                  background: #000;
                  display: flex;
                  align-items: center;
                  justify-content: center;
                  overflow: hidden;
                }
                video {
                  width: 100%;
                  height: 100%;
                  max-height: 100vh;
                  background: #000;
                }
              </style>
            </head>
            <body>
              <video id="v" controls autoplay playsinline></video>
              $scriptBody
              <script>
                (function () {
                  var subs = $subtitlesJson;
                  if (!subs || !subs.length) return;
                  var v = document.getElementById('v');
                  function assTimeToVtt(t) {
                    var m = /^(\d+):(\d{2}):(\d{2})[.,](\d{2,3})$/.exec(t.trim());
                    if (!m) return t.trim();
                    var h = m[1].padStart(2, '0');
                    var ms = m[4].length === 2 ? m[4] + '0' : m[4];
                    return h + ':' + m[2] + ':' + m[3] + '.' + ms;
                  }
                  function assToVtt(text) {
                    var out = ['WEBVTT', ''];
                    var lines = text.split(/\r?\n/);
                    var format = ['Layer','Start','End','Style','Name','MarginL','MarginR','MarginV','Effect','Text'];
                    for (var i = 0; i < lines.length; i++) {
                      var line = lines[i];
                      if (line.indexOf('Format:') === 0) {
                        format = line.slice(7).split(',').map(function (s) { return s.trim(); });
                        continue;
                      }
                      if (line.indexOf('Dialogue:') !== 0) continue;
                      var parts = line.slice(9).split(',');
                      var si = format.indexOf('Start');
                      var ei = format.indexOf('End');
                      var ti = format.indexOf('Text');
                      if (si < 0 || ei < 0 || ti < 0 || parts.length <= ti) continue;
                      var start = assTimeToVtt(parts[si]);
                      var end = assTimeToVtt(parts[ei]);
                      var rawBody = parts.slice(ti).join(',');
                      if (/\\p[1-9]/.test(rawBody)) continue;
                      var body = rawBody
                        .replace(/\{[^}]*\}/g, '')
                        .replace(/\\N/g, '\n')
                        .replace(/\\n/g, '\n')
                        .trim();
                      if (!body) continue;
                      out.push(start + ' --> ' + end);
                      out.push(body);
                      out.push('');
                    }
                    return out.join('\n');
                  }
                  function srtToVtt(text) {
                    return 'WEBVTT\n\n' + text.replace(/\r\n/g, '\n')
                      .replace(/(\d{2}:\d{2}:\d{2}),(\d{3})/g, '$1.$2');
                  }
                  subs.forEach(function (subUrl, idx) {
                    fetch(subUrl).then(function (r) { return r.text(); }).then(function (raw) {
                      var lower = subUrl.split('?')[0].toLowerCase();
                      var vtt = lower.endsWith('.ass') ? assToVtt(raw)
                        : lower.endsWith('.srt') ? srtToVtt(raw)
                        : raw;
                      var blob = new Blob([vtt], { type: 'text/vtt' });
                      var track = document.createElement('track');
                      track.kind = 'subtitles';
                      track.label = 'Subtitle ' + (idx + 1);
                      track.srclang = 'en';
                      track.src = URL.createObjectURL(blob);
                      if (idx === 0) {
                        track.default = true;
                        var show = function () {
                          if (v.textTracks && v.textTracks[0]) {
                            v.textTracks[0].mode = 'showing';
                          }
                        };
                        track.addEventListener('load', show);
                        v.addEventListener('loadedmetadata', show);
                        show();
                      }
                      v.appendChild(track);
                    }).catch(function () {});
                  });
                })();
              </script>
            </body>
            </html>
        """.trimIndent()
    }

    override fun onCreateOptionsMenu(menu: android.view.Menu): Boolean {
        // No label, no item: an unlabelled row in the overflow is worse than
        // the action being absent. The app passes both labels from l10n.
        intent.getStringExtra(EXTRA_OPEN_IN_BROWSER_LABEL)?.let {
            menu.add(0, MENU_OPEN_IN_BROWSER, 0, it)
        }
        intent.getStringExtra(EXTRA_COPY_LINK_LABEL)?.let {
            menu.add(0, MENU_COPY_LINK, 1, it)
        }
        return true
    }

    override fun onOptionsItemSelected(item: android.view.MenuItem): Boolean {
        return when (item.itemId) {
            android.R.id.home -> {
                finish()
                true
            }
            MENU_COPY_LINK -> {
                val clip = ClipData.newPlainText("link", webView.url ?: pageUrl)
                (getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                    .setPrimaryClip(clip)
                true
            }
            MENU_OPEN_IN_BROWSER -> {
                val target = webView.url ?: pageUrl
                try {
                    val customTabs = CustomTabsIntent.Builder().build()
                    customTabs.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    customTabs.launchUrl(this, Uri.parse(target))
                } catch (_: Exception) {
                    // No browser to hand it to; staying put beats crashing.
                }
                true
            }
            else -> super.onOptionsItemSelected(item)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (customView != null) {
            webView.webChromeClient?.onHideCustomView()
            return
        }
        if (webView.canGoBack()) {
            webView.goBack()
            return
        }
        @Suppress("DEPRECATION")
        super.onBackPressed()
    }

    override fun onDestroy() {
        if (customView != null) {
            webView.webChromeClient?.onHideCustomView()
        }
        webView.stopLoading()
        webView.destroy()
        super.onDestroy()
    }
}
