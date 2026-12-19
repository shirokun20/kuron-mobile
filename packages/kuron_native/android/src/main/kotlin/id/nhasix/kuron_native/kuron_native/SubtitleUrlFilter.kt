package id.nhasix.kuron_native.kuron_native

/**
 * Item 154 — WebVTT sprite/thumbnail/storyboard sheets are preview art, not
 * dialogue subtitles. Sites attach a `*.vtt` sprite sheet (whose cues contain
 * `thumbnail.jpg#xywh=...`) to every stream; feeding those to Media3 makes it
 * render the sheet metadata as caption text on screen.
 *
 * Pure and Android-free so it can be shared by the WebView subtitle sniffer
 * ([ProxyWebViewHandler]) and the native Media3 subtitle path
 * ([VideoPlayerActivity]) and verified with plain JVM tests.
 */
internal object SubtitleUrlFilter {
    /**
     * Segment/filename tokens for non-dialogue preview tracks. Boundaries keep
     * legitimate subtitle paths (`/subs/en.vtt`, `/captions/id.srt`) and anime
     * titles containing "preview" untouched — only a `preview.vtt` filename,
     * a sprite/thumbnail/storyboard/poster token, or an `#xywh=`/`?xywh=`
     * sprite-sheet fragment is rejected.
     */
    private val NON_DIALOGUE_TOKEN = Regex(
        "(?:^|[/_.?&=-])(?:sprites?|thumbnails?|thumb|storyboards?|posters?)(?:[/_.?&=-]|$)" +
            "|(?:^|[/_.?&=-])preview\\.vtt(?:\\?|$)" +
            "|(?:[#?&])xywh=",
        RegexOption.IGNORE_CASE,
    )

    /** True when [url] points at a preview sheet rather than a dialogue track. */
    fun isThumbnailSpriteSubtitleUrl(url: String): Boolean =
        NON_DIALOGUE_TOKEN.containsMatchIn(url)
}
