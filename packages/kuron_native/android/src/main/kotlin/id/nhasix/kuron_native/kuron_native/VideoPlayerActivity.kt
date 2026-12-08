package id.nhasix.kuron_native.kuron_native

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Menu
import android.view.MenuItem
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.Toast
import androidx.annotation.OptIn
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.appcompat.widget.Toolbar
import androidx.browser.customtabs.CustomTabsIntent
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

/**
 * Plays a chapter's video streams natively via Media3 [ExoPlayer] (with
 * in-player source/quality switching) or falls back to an isolated [WebView]
 * when a source requires full web-page playback.
 */
@OptIn(UnstableApi::class)
class VideoPlayerActivity : AppCompatActivity() {

    companion object {
        const val EXTRA_URL = "extra_url"
        const val EXTRA_REFERER = "extra_referer"
        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_OPEN_IN_BROWSER_LABEL = "extra_open_in_browser_label"
        const val EXTRA_COPY_LINK_LABEL = "extra_copy_link_label"
        const val EXTRA_SUBTITLES = "extra_subtitles"
        const val EXTRA_PLAYLIST_SESSION_TOKEN = "extra_playlist_session_token"
        const val EXTRA_SOURCES_LABEL = "extra_sources_label"

        const val RESULT_SESSION_ID = "result_session_id"
        const val RESULT_SEQUENCE = "result_sequence"
        const val RESULT_POSITION_MS = "result_position_ms"
        const val RESULT_DURATION_MS = "result_duration_ms"
        const val RESULT_COMPLETED = "result_completed"

        private const val STATE_SESSION_ID = "state_tracking_session_id"
        private const val STATE_INITIAL_SEEK_MS = "state_initial_seek_ms"
        private const val STATE_INITIAL_SEEK_APPLIED = "state_initial_seek_applied"
        private const val STATE_HAS_STARTED = "state_has_started"
        private const val STATE_LAST_POS_MS = "state_last_pos_ms"
        private const val STATE_LAST_DUR_MS = "state_last_dur_ms"
        private const val STATE_LAST_COMPLETED = "state_last_completed"
        private const val STATE_NEXT_SEQ = "state_next_seq"
        private const val PROGRESS_INTERVAL_MS = 15_000L

        const val MENU_SOURCES = 1
        const val MENU_QUALITY = 4
        const val MENU_OPEN_IN_BROWSER = 2
        const val MENU_COPY_LINK = 3
    }

    private lateinit var root: FrameLayout
    private lateinit var toolbar: Toolbar
    private var playerView: PlayerView? = null
    private var sourcesChip: android.widget.TextView? = null
    private var exoPlayer: ExoPlayer? = null
    private var webView: WebView? = null
    private var webProgressBar: android.widget.ProgressBar? = null
    private var customView: View? = null
    private var customViewCallback: WebChromeClient.CustomViewCallback? = null
    private var isNativeFullscreen = false

    private val barPadding = intArrayOf(0, 0, 0, 0)

    private val sessionToken: String? by lazy {
        intent.getStringExtra(EXTRA_PLAYLIST_SESSION_TOKEN)
    }
    private val legacyUrl: String by lazy { intent.getStringExtra(EXTRA_URL).orEmpty() }
    private val legacyReferer: String? by lazy { intent.getStringExtra(EXTRA_REFERER) }
    private val legacySubtitles: List<String> by lazy {
        intent.getStringArrayListExtra(EXTRA_SUBTITLES)?.filter { it.isNotBlank() }.orEmpty()
    }

    private var sources: List<VideoStreamEntry> = emptyList()
    private var fallbackPageUrl: String? = null
    private var currentSource: VideoStreamEntry? = null
    private var confirmedSource: VideoStreamEntry? = null
    private var confirmedPositionMs: Long = 0L
    private var switchGeneration: Int = 0
    private var pendingRollback: Boolean = false
    private var activeWebPageUrl: String? = null
    private var qualityLevels: List<VideoQualityLevel> = emptyList()
    private var selectedQualityHeight: Int? = null

    private var trackingSessionId: String? = null
    private var pendingInitialSeekMs: Long = 0L
    private var initialSeekApplied: Boolean = false
    private var hasStartedNativePlayback: Boolean = false
    private var lastValidPositionMs: Long = 0L
    private var lastValidDurationMs: Long? = null
    private var lastValidCompleted: Boolean = false
    private var nextSequence: Long = 1L
    private var terminalResultDelivered: Boolean = false

    private val progressHandler = Handler(Looper.getMainLooper())
    private val progressRunnable = object : Runnable {
        override fun run() {
            val player = exoPlayer
            if (player != null && player.isPlaying && !pendingRollback) {
                captureAndEmitProgress(completedOverride = null)
                progressHandler.postDelayed(this, PROGRESS_INTERVAL_MS)
            }
        }
    }

    private val okHttpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(25, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(true)
            .build()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR

        val session = VideoPlaylistSessionStore.get(sessionToken)
        if (session != null) {
            sources = session.sources
            fallbackPageUrl = session.fallbackPageUrl
            currentSource = sources.firstOrNull { it.id == session.selectedSourceId }
                ?: sources.firstOrNull()
            trackingSessionId = session.trackingSessionId
            pendingInitialSeekMs = session.initialPositionMs.coerceAtLeast(0L)
        } else if (legacyUrl.isNotBlank()) {
            val inferredKind = inferKind(legacyUrl)
            val entry = VideoStreamEntry(
                id = "legacy-0",
                label = "Server 1",
                url = legacyUrl,
                kind = inferredKind,
                referer = legacyReferer,
                subtitles = legacySubtitles.map { VideoSubtitleEntry(url = it) },
            )
            sources = listOf(entry)
            currentSource = entry
        }

        if (currentSource == null && fallbackPageUrl.isNullOrBlank()) {
            finish()
            return
        }

        root = FrameLayout(this).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            barPadding[0] = bars.left
            barPadding[1] = bars.top
            barPadding[2] = bars.right
            barPadding[3] = bars.bottom
            if (!isNativeFullscreen && customView == null) {
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            }
            WindowInsetsCompat.CONSUMED
        }

        toolbar = Toolbar(this).apply {
            setBackgroundColor(Color.argb(180, 0, 0, 0))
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
        setSupportActionBar(toolbar)
        supportActionBar?.setDisplayHomeAsUpEnabled(true)

        if (savedInstanceState != null) {
            trackingSessionId = savedInstanceState.getString(STATE_SESSION_ID) ?: trackingSessionId
            pendingInitialSeekMs = savedInstanceState.getLong(STATE_INITIAL_SEEK_MS, pendingInitialSeekMs)
            initialSeekApplied = savedInstanceState.getBoolean(STATE_INITIAL_SEEK_APPLIED, false)
            hasStartedNativePlayback = savedInstanceState.getBoolean(STATE_HAS_STARTED, false)
            lastValidPositionMs = savedInstanceState.getLong(STATE_LAST_POS_MS, 0L)
            val savedDur = savedInstanceState.getLong(STATE_LAST_DUR_MS, -1L)
            lastValidDurationMs = if (savedDur > 0L) savedDur else null
            lastValidCompleted = savedInstanceState.getBoolean(STATE_LAST_COMPLETED, false)
            nextSequence = savedInstanceState.getLong(STATE_NEXT_SEQ, 1L)
        }

        val initial = currentSource
        if (initial != null && initial.isNativePlayable) {
            val resumeMs = if (hasStartedNativePlayback) lastValidPositionMs else 0L
            playNativeSource(initial, resumePositionMs = resumeMs, playWhenReady = true)
        } else {
            val targetUrl = initial?.url ?: fallbackPageUrl.orEmpty()
            openWebFallback(targetUrl, initial?.referer ?: legacyReferer)
        }
    }

    private fun ensureNativePlayer(): ExoPlayer {
        val existing = exoPlayer
        if (existing != null) return existing

        val player = ExoPlayer.Builder(this).build().apply {
            addListener(object : Player.Listener {
                override fun onTracksChanged(tracks: Tracks) {
                    refreshQualityMenu()
                }

                override fun onPlaybackStateChanged(playbackState: Int) {
                    val player = exoPlayer ?: return
                    if (playbackState == Player.STATE_READY) {
                        confirmedSource = currentSource
                        pendingRollback = false
                        if (!initialSeekApplied && pendingInitialSeekMs > 0L) {
                            val dur = VideoProgressSanitizer.normalizeDuration(player.duration)
                            val seekMs = VideoProgressSanitizer.resolveInitialSeekMs(
                                requestedMs = pendingInitialSeekMs,
                                durationMs = dur,
                                isSeekable = player.isCurrentMediaItemSeekable,
                                isLive = player.isCurrentMediaItemLive,
                            )
                            if (seekMs != null) {
                                player.seekTo(seekMs)
                            }
                            initialSeekApplied = true
                        }
                        if (player.isPlaying) {
                            hasStartedNativePlayback = true
                            captureAndEmitProgress(completedOverride = false)
                            startProgressTicker()
                        }
                    } else if (playbackState == Player.STATE_ENDED && !pendingRollback) {
                        stopProgressTicker()
                        hasStartedNativePlayback = true
                        captureAndEmitProgress(completedOverride = true)
                    }
                }

                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (isPlaying) {
                        if (!pendingRollback && exoPlayer?.playbackState == Player.STATE_READY) {
                            hasStartedNativePlayback = true
                            captureAndEmitProgress(completedOverride = false)
                        }
                        startProgressTicker()
                    } else {
                        stopProgressTicker()
                        val state = exoPlayer?.playbackState ?: Player.STATE_IDLE
                        if (hasStartedNativePlayback &&
                            !pendingRollback &&
                            state != Player.STATE_IDLE &&
                            state != Player.STATE_ENDED
                        ) {
                            captureAndEmitProgress(completedOverride = null)
                        }
                    }
                }

                override fun onPlayerError(error: PlaybackException) {
                    val rollback = confirmedSource
                    if (pendingRollback && rollback != null && rollback.id != currentSource?.id) {
                        pendingRollback = false
                        Toast.makeText(
                            this@VideoPlayerActivity,
                            "Source failed, restoring ${rollback.label}",
                            Toast.LENGTH_SHORT,
                        ).show()
                        playNativeSource(rollback, confirmedPositionMs, playWhenReady = true)
                        return
                    }
                    val nextFallback = fallbackPageUrl
                    if (!nextFallback.isNullOrBlank()) {
                        Toast.makeText(
                            this@VideoPlayerActivity,
                            "Stream unavailable, opening web player",
                            Toast.LENGTH_SHORT,
                        ).show()
                        openWebFallback(nextFallback, currentSource?.referer ?: nextFallback)
                    } else {
                        Toast.makeText(
                            this@VideoPlayerActivity,
                            error.message ?: "Playback error",
                            Toast.LENGTH_SHORT,
                        ).show()
                    }
                }
            })
        }

        val pv = PlayerView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
            this.player = player
            setShowSubtitleButton(true)
            setFullscreenButtonClickListener { enterFullscreen ->
                toggleNativeFullscreen(enterFullscreen)
            }
            setControllerVisibilityListener(
                PlayerView.ControllerVisibilityListener { visibility ->
                    sourcesChip?.visibility =
                        if (visibility == View.VISIBLE &&
                            (sources.size > 1 || !fallbackPageUrl.isNullOrBlank())
                        ) {
                            View.VISIBLE
                        } else {
                            View.GONE
                        }
                }
            )
        }
        // Keep PlayerView underneath toolbar.
        root.addView(pv, 0)
        if (sources.size > 1 || !fallbackPageUrl.isNullOrBlank()) {
            val chip = android.widget.TextView(this).apply {
                text = intent.getStringExtra(EXTRA_SOURCES_LABEL) ?: "Sources"
                setTextColor(Color.WHITE)
                setBackgroundColor(Color.argb(170, 20, 20, 20))
                setPadding(28, 14, 28, 14)
                textSize = 13f
                setOnClickListener { showSourcesDialog() }
            }
            val lp = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                android.view.Gravity.TOP or android.view.Gravity.END,
            ).apply {
                topMargin = 140
                marginEnd = 24
            }
            root.addView(chip, lp)
            sourcesChip = chip
        }
        playerView = pv
        exoPlayer = player
        return player
    }

    private fun playNativeSource(
        entry: VideoStreamEntry,
        resumePositionMs: Long,
        playWhenReady: Boolean,
    ) {
        teardownWebView()
        val player = ensureNativePlayer()
        playerView?.visibility = View.VISIBLE
        currentSource = entry
        activeWebPageUrl = null
        // A new URL starts from Auto: drop any stale manual height override.
        selectedQualityHeight = null
        clearVideoOverride(player)

        val headers = buildMap {
            putAll(entry.headers)
            if (!entry.referer.isNullOrBlank() && !containsKey("Referer")) {
                put("Referer", entry.referer)
            }
            if (!containsKey("User-Agent")) {
                put(
                    "User-Agent",
                    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36",
                )
            }
            if (!containsKey("Cookie")) {
                CookieManager.getInstance().getCookie(entry.url)
                    ?.takeIf { it.isNotBlank() }
                    ?.let { put("Cookie", it) }
            }
        }
        val dataSourceFactory = OkHttpDataSource.Factory(okHttpClient).apply {
            if (headers.isNotEmpty()) {
                setDefaultRequestProperties(headers)
            }
        }

        val mediaItemBuilder = MediaItem.Builder()
            .setUri(entry.url)
            .apply {
                resolveMimeType(entry)?.let { setMimeType(it) }
                if (entry.subtitles.isNotEmpty()) {
                    setSubtitleConfigurations(
                        entry.subtitles.map { sub ->
                            MediaItem.SubtitleConfiguration.Builder(Uri.parse(sub.url))
                                .setMimeType(sub.mimeType ?: inferSubtitleMime(sub.url))
                                .apply {
                                    sub.language?.let { setLanguage(it) }
                                    sub.label?.let { setLabel(it) }
                                }
                                .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                                .build()
                        }
                    )
                }
            }

        val mediaSource = DefaultMediaSourceFactory(dataSourceFactory)
            .createMediaSource(mediaItemBuilder.build())
        player.setMediaSource(mediaSource, resumePositionMs.coerceAtLeast(0L))
        player.playWhenReady = playWhenReady
        player.prepare()
        refreshQualityMenu()
    }

    /** Re-reads the video heights on offer and updates Quality visibility. */
    private fun updateQualityLevels() {
        val player = exoPlayer
        qualityLevels = if (player != null && activeWebPageUrl == null) {
            VideoQualitySelector.collectLevels(player.currentTracks)
        } else {
            emptyList()
        }
    }

    private fun refreshQualityMenu() {
        updateQualityLevels()
        invalidateOptionsMenu()
    }

    private fun clearVideoOverride(player: ExoPlayer) {
        player.trackSelectionParameters =
            player.trackSelectionParameters.buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                .build()
    }

    private fun switchToSource(target: VideoStreamEntry) {
        if (target.id == currentSource?.id && activeWebPageUrl == null) return
        if (hasStartedNativePlayback && !pendingRollback) {
            captureAndEmitProgress(completedOverride = null)
        }
        confirmedPositionMs = exoPlayer?.currentPosition?.coerceAtLeast(0L) ?: 0L
        val wasPlaying = exoPlayer?.playWhenReady ?: true
        switchGeneration++
        pendingRollback = confirmedSource != null && target.isNativePlayable

        if (target.isNativePlayable) {
            playNativeSource(target, confirmedPositionMs, wasPlaying)
        } else {
            openWebFallback(target.url, target.referer ?: target.url)
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun openWebFallback(url: String, ref: String?) {
        stopProgressTicker()
        if (hasStartedNativePlayback && !pendingRollback) {
            captureAndEmitProgress(completedOverride = null)
        }
        exoPlayer?.pause()
        exoPlayer?.let { clearVideoOverride(it) }
        selectedQualityHeight = null
        playerView?.visibility = View.GONE
        sourcesChip?.visibility = View.GONE
        activeWebPageUrl = url
        refreshQualityMenu()

        val wv = webView ?: WebView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.BLACK)
            CookieManager.getInstance().setAcceptCookie(true)
            CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
            with(settings) {
                javaScriptEnabled = true
                domStorageEnabled = true
                mediaPlaybackRequiresUserGesture = false
                setSupportMultipleWindows(true)
                javaScriptCanOpenWindowsAutomatically = false
                userAgentString = userAgentString.replace("; wv", "")
            }
        }.also {
            root.addView(it, 0)
            webView = it
        }
        wv.visibility = View.VISIBLE
        val spinner = webProgressBar ?: android.widget.ProgressBar(this).apply {
            isIndeterminate = true
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                android.view.Gravity.CENTER,
            )
        }.also {
            root.addView(it)
            webProgressBar = it
        }
        spinner.visibility = View.VISIBLE
        toolbar.bringToFront()
        spinner.bringToFront()

        val allowedHosts = buildSet {
            Uri.parse(url).host?.lowercase()?.let { add(it) }
            ref?.let { Uri.parse(it).host?.lowercase()?.let { host -> add(host) } }
        }
        wv.webViewClient = object : WebViewClient() {
            override fun onPageStarted(view: WebView?, pageUrl: String?, favicon: android.graphics.Bitmap?) {
                super.onPageStarted(view, pageUrl, favicon)
                webProgressBar?.visibility = View.VISIBLE
            }

            override fun onPageFinished(view: WebView?, pageUrl: String?) {
                super.onPageFinished(view, pageUrl)
                webProgressBar?.visibility = View.GONE
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: android.webkit.WebResourceError?,
            ) {
                super.onReceivedError(view, request, error)
                if (request?.isForMainFrame == true) {
                    webProgressBar?.visibility = View.GONE
                    Toast.makeText(
                        this@VideoPlayerActivity,
                        error?.description ?: "Failed to load web page",
                        Toast.LENGTH_SHORT,
                    ).show()
                }
            }

            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): WebResourceResponse? {
                if (AdBlocker.isStreamAd(request?.url?.toString(), allowedHosts)) {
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
                if (scheme != "http" && scheme != "https") return true
                if (AdBlocker.isStreamAd(target.toString(), allowedHosts)) return true
                return false
            }
        }
        wv.webChromeClient = object : WebChromeClient() {
            override fun onCreateWindow(
                view: WebView?,
                isDialog: Boolean,
                isUserGesture: Boolean,
                resultMsg: android.os.Message?,
            ): Boolean = false

            override fun onShowCustomView(view: View?, callback: CustomViewCallback?) {
                if (customView != null) {
                    callback?.onCustomViewHidden()
                    return
                }
                customView = view
                customViewCallback = callback
                wv.visibility = View.GONE
                toolbar.visibility = View.GONE
                root.setPadding(0, 0, 0, 0)
                requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                if (view != null) {
                    root.addView(
                        view,
                        FrameLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT,
                        ),
                    )
                    @Suppress("DEPRECATION")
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
                customView = null
                toolbar.visibility = View.VISIBLE
                root.setPadding(barPadding[0], barPadding[1], barPadding[2], barPadding[3])
                wv.visibility = View.VISIBLE
                requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR
            }
        }

        if (ref.isNullOrBlank()) {
            wv.loadUrl(url)
        } else {
            wv.loadUrl(url, mapOf("Referer" to ref))
        }
    }

    private fun toggleNativeFullscreen(enter: Boolean) {
        isNativeFullscreen = enter
        if (enter) {
            toolbar.visibility = View.GONE
            root.setPadding(0, 0, 0, 0)
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = (
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                )
        } else {
            toolbar.visibility = View.VISIBLE
            root.setPadding(barPadding[0], barPadding[1], barPadding[2], barPadding[3])
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_VISIBLE
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (customView != null) return
        val isLandscape = newConfig.orientation == Configuration.ORIENTATION_LANDSCAPE
        if (isLandscape) {
            toolbar.visibility = View.GONE
            root.setPadding(0, 0, 0, 0)
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = (
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                )
        } else if (!isNativeFullscreen) {
            toolbar.visibility = View.VISIBLE
            root.setPadding(barPadding[0], barPadding[1], barPadding[2], barPadding[3])
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_VISIBLE
        }
    }

    private fun showSourcesDialog() {
        val options = mutableListOf<Pair<String, () -> Unit>>()
        for (entry in sources) {
            val label = VideoQualitySelector.formatSourceLabel(entry.label, entry.qualityHeight)
            options.add(label to { switchToSource(entry) })
        }
        val fb = fallbackPageUrl
        if (!fb.isNullOrBlank() && sources.none { it.kind == "page" && it.url == fb }) {
            options.add("Web Page" to { openWebFallback(fb, fb) })
        }
        if (options.isEmpty()) return

        val labels = options.map { it.first }.toTypedArray()
        val checkedIndex = if (activeWebPageUrl != null && activeWebPageUrl == fb) {
            options.indexOfLast { it.first == "Web Page" }
        } else {
            sources.indexOfFirst { it.id == currentSource?.id }
        }.coerceAtLeast(0)

        AlertDialog.Builder(this)
            .setTitle(intent.getStringExtra(EXTRA_SOURCES_LABEL) ?: "Sources")
            .setSingleChoiceItems(labels, checkedIndex) { dialog, which ->
                dialog.dismiss()
                options[which].second.invoke()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun showQualityDialog() {
        val player = exoPlayer ?: return
        // Snapshot for labels; the tracks are re-read on submit so a stale
        // dialog cannot apply an override that no longer exists.
        val levels = VideoQualitySelector.collectLevels(player.currentTracks)
        if (!VideoQualitySelector.hasMultipleHeights(levels)) return

        val labels = ArrayList<String>(levels.size + 1)
        labels.add(getString(R.string.video_quality_auto))
        for (level in levels) {
            labels.add(getString(R.string.video_quality_height_format, level.height))
        }
        val manualHeight = selectedQualityHeight
        val checkedIndex = if (manualHeight != null) {
            levels.indexOfFirst { it.height == manualHeight }.takeIf { it >= 0 }?.plus(1) ?: 0
        } else {
            0
        }

        AlertDialog.Builder(this)
            .setTitle(getString(R.string.video_quality))
            .setSingleChoiceItems(labels.toTypedArray(), checkedIndex) { dialog, which ->
                dialog.dismiss()
                if (which == 0) {
                    player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                        .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                        .build()
                    selectedQualityHeight = null
                } else {
                    val target = levels.getOrNull(which - 1) ?: return@setSingleChoiceItems
                    val live = VideoQualitySelector.collectLevels(player.currentTracks)
                        .firstOrNull { it.height == target.height } ?: return@setSingleChoiceItems
                    // Video-only override: audio/subtitle selection is untouched,
                    // and no MediaItem change or seek happens here.
                    player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                        .setOverrideForType(live.override)
                        .build()
                    selectedQualityHeight = target.height
                }
                invalidateOptionsMenu()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun resolveMimeType(entry: VideoStreamEntry): String? {
        if (!entry.mimeType.isNullOrBlank()) {
            return when (entry.mimeType.lowercase()) {
                "application/x-mpegurl", "application/vnd.apple.mpegurl" -> MimeTypes.APPLICATION_M3U8
                "application/dash+xml" -> MimeTypes.APPLICATION_MPD
                else -> entry.mimeType
            }
        }
        return when (entry.kind) {
            "hls" -> MimeTypes.APPLICATION_M3U8
            "dash" -> MimeTypes.APPLICATION_MPD
            else -> null
        }
    }

    private fun inferSubtitleMime(url: String): String {
        val path = url.substringBefore('?').lowercase()
        return when {
            path.endsWith(".srt") -> MimeTypes.APPLICATION_SUBRIP
            path.endsWith(".ass") || path.endsWith(".ssa") -> MimeTypes.TEXT_SSA
            else -> MimeTypes.TEXT_VTT
        }
    }

    private fun inferKind(url: String): String {
        val path = url.substringBefore('?').substringBefore('#').trimEnd('/').lowercase()
        return when {
            path.endsWith(".m3u8") -> "hls"
            path.endsWith(".mpd") -> "dash"
            path.endsWith(".mp4") || path.endsWith(".webm") || path.endsWith(".mov") ||
                path.endsWith(".m4v") || path.endsWith(".mkv") -> "progressive"
            else -> "page"
        }
    }

    private fun teardownWebView() {
        webProgressBar?.let {
            root.removeView(it)
            webProgressBar = null
        }
        val wv = webView ?: return
        wv.stopLoading()
        root.removeView(wv)
        wv.destroy()
        webView = null
    }

    override fun onCreateOptionsMenu(menu: Menu): Boolean {
        if (sources.size > 1 || !fallbackPageUrl.isNullOrBlank()) {
            val label = intent.getStringExtra(EXTRA_SOURCES_LABEL) ?: "Sources"
            menu.add(0, MENU_SOURCES, 0, label)
                .setShowAsAction(MenuItem.SHOW_AS_ACTION_IF_ROOM)
        }
        // Always created; visibility follows the tracks on offer.
        menu.add(0, MENU_QUALITY, 1, getString(R.string.video_quality))
            .setShowAsAction(MenuItem.SHOW_AS_ACTION_IF_ROOM)
        intent.getStringExtra(EXTRA_OPEN_IN_BROWSER_LABEL)?.let {
            menu.add(0, MENU_OPEN_IN_BROWSER, 2, it)
        }
        intent.getStringExtra(EXTRA_COPY_LINK_LABEL)?.let {
            menu.add(0, MENU_COPY_LINK, 3, it)
        }
        return true
    }

    override fun onPrepareOptionsMenu(menu: Menu): Boolean {
        updateQualityLevels()
        menu.findItem(MENU_QUALITY)?.isVisible =
            VideoQualitySelector.hasMultipleHeights(qualityLevels)
        return super.onPrepareOptionsMenu(menu)
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        return when (item.itemId) {
            android.R.id.home -> {
                finish()
                true
            }
            MENU_SOURCES -> {
                showSourcesDialog()
                true
            }
            MENU_QUALITY -> {
                showQualityDialog()
                true
            }
            MENU_COPY_LINK -> {
                val target = fallbackPageUrl ?: activeWebPageUrl ?: currentSource?.url ?: legacyUrl
                val clip = ClipData.newPlainText("link", target)
                (getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                    .setPrimaryClip(clip)
                true
            }
            MENU_OPEN_IN_BROWSER -> {
                val target = fallbackPageUrl ?: activeWebPageUrl ?: currentSource?.url ?: legacyUrl
                try {
                    val customTabs = CustomTabsIntent.Builder().build()
                    customTabs.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    customTabs.launchUrl(this, Uri.parse(target))
                } catch (_: Exception) {
                }
                true
            }
            else -> super.onOptionsItemSelected(item)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (isNativeFullscreen) {
            toggleNativeFullscreen(false)
            return
        }
        if (customView != null) {
            webView?.webChromeClient?.onHideCustomView()
            return
        }
        if (webView?.canGoBack() == true) {
            webView?.goBack()
            return
        }
        @Suppress("DEPRECATION")
        super.onBackPressed()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString(STATE_SESSION_ID, trackingSessionId)
        outState.putLong(STATE_INITIAL_SEEK_MS, pendingInitialSeekMs)
        outState.putBoolean(STATE_INITIAL_SEEK_APPLIED, initialSeekApplied)
        outState.putBoolean(STATE_HAS_STARTED, hasStartedNativePlayback)
        outState.putLong(STATE_LAST_POS_MS, lastValidPositionMs)
        outState.putLong(STATE_LAST_DUR_MS, lastValidDurationMs ?: -1L)
        outState.putBoolean(STATE_LAST_COMPLETED, lastValidCompleted)
        outState.putLong(STATE_NEXT_SEQ, nextSequence)
    }

    override fun onPause() {
        super.onPause()
        stopProgressTicker()
        if (!isChangingConfigurations && hasStartedNativePlayback && !pendingRollback) {
            captureAndEmitProgress(completedOverride = null)
        }
        exoPlayer?.pause()
    }

    override fun finish() {
        stopProgressTicker()
        deliverTerminalResultIfNeeded()
        super.finish()
    }

    override fun onDestroy() {
        stopProgressTicker()
        if (customView != null) {
            webView?.webChromeClient?.onHideCustomView()
        }
        teardownWebView()
        exoPlayer?.release()
        exoPlayer = null
        if (!isChangingConfigurations) {
            VideoPlaylistSessionStore.remove(sessionToken)
        }
        super.onDestroy()
    }

    private fun startProgressTicker() {
        progressHandler.removeCallbacks(progressRunnable)
        if (trackingSessionId != null) {
            progressHandler.postDelayed(progressRunnable, PROGRESS_INTERVAL_MS)
        }
    }

    private fun stopProgressTicker() {
        progressHandler.removeCallbacks(progressRunnable)
    }

    private fun captureAndEmitProgress(completedOverride: Boolean?): VideoProgressSnapshot? {
        val sessionId = trackingSessionId ?: return null
        if (!hasStartedNativePlayback) return null

        val player = exoPlayer
        if (player != null && !pendingRollback && activeWebPageUrl == null) {
            val dur = VideoProgressSanitizer.normalizeDuration(player.duration)
            if (dur != null) {
                lastValidDurationMs = dur
            }
            val rawPos = if (completedOverride == true && lastValidDurationMs != null) {
                lastValidDurationMs!!
            } else {
                player.currentPosition
            }
            lastValidPositionMs = VideoProgressSanitizer.clampPosition(rawPos, lastValidDurationMs)
        }
        if (completedOverride != null) {
            lastValidCompleted = completedOverride
        }

        val snapshot = VideoProgressSnapshot(
            sessionId = sessionId,
            sequence = nextSequence++,
            positionMs = lastValidPositionMs,
            durationMs = lastValidDurationMs,
            completed = lastValidCompleted,
        )
        VideoProgressDispatcher.emit(snapshot)
        return snapshot
    }

    private fun deliverTerminalResultIfNeeded() {
        if (terminalResultDelivered) return
        terminalResultDelivered = true
        val sessionId = trackingSessionId ?: return
        if (!hasStartedNativePlayback) {
            setResult(RESULT_CANCELED)
            return
        }
        val snapshot = captureAndEmitProgress(completedOverride = null) ?: VideoProgressSnapshot(
            sessionId = sessionId,
            sequence = nextSequence++,
            positionMs = lastValidPositionMs,
            durationMs = lastValidDurationMs,
            completed = lastValidCompleted,
        )
        val data = Intent().apply {
            putExtra(RESULT_SESSION_ID, snapshot.sessionId)
            putExtra(RESULT_SEQUENCE, snapshot.sequence)
            putExtra(RESULT_POSITION_MS, snapshot.positionMs)
            snapshot.durationMs?.let { putExtra(RESULT_DURATION_MS, it) }
            putExtra(RESULT_COMPLETED, snapshot.completed)
        }
        setResult(RESULT_OK, data)
    }
}
