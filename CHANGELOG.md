# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

---

## [Unreleased]
 - 🔧 (video): add sanitized native playback failure details to Error Log exports: one opt-in playback reference now correlates the handoff, source selection, typed load stage/status (playlist/init/segment/other), and the recovery decision actually taken (retry, next source, web fallback, or terminal), with only allowlisted public hosts logged and playback-path logcat URL/throwable logging removed, so a native 403 can be told apart from a manifest failure without leaking paths, queries, headers, or secrets.
 - 🐛 (kuron_native,video): fix a fatal `IllegalAccessError` crash in the native player toolbar when the Media3 controller toggled visibility; the show/hide animation now uses the public platform `PathInterpolator` with the same easing curves instead of the androidx interpolator classes, whose package-private superclass becomes inaccessible after release processing, so toolbar show/hide no longer crashes the player.
 - 🆕 (reader,detail): add declarative per-chapter `scraper.selectors.reader.textChapter` opt-in (`selector` / `tsReaderFlag`) so verified empty-image/empty-video text-only chapters (e.g., mixed comic/novel sources) open their exact same-origin URL directly in the ordinary visible WebView (`readerSession: true` + `contentFilter.hideSelectors`) without touching comic/video chapters or recording fake progress, and distinguish empty chapter loads (`failedLoadChapterImages`) and browser launch failures (`failedToOpenBrowser`) from real errors in `DetailScreen`.
 - 🐛 (reader,detail): open webviewDom chapters with explicit `visibleOnly` opt-in directly in the ordinary visible WebView (no fetch job, no native reader route) so Back or dismiss closes silently back to detail with the exact chapter URL preserved; genuine launch failures stay distinguishable, offline copies and legacy webviewDom configs without the flag keep their original behavior, and a fetch Back-cancel stays silent for all sources.
 - 🆕 (reader,detail): declarative `contentFilter.hideSelectors` opt-in for the visible route only (bounded exact-slot grammar, fail closed): hides only the listed ad slots (e.g. `.chapter_top_adv`, `ins.pubadx-slot`) on the session origin and denies foreign popup/redirect hops in place instead of opening an external browser; unconfigured sources and login/repair/challenge flows unchanged.
 - 🐛 (reader): drop late settles from a superseded chapter load via a generation fence, so a Back-cancel or error arriving after a newer request can no longer clobber the current chapter or pop the reader; fresh errors still report and the loaded chapter is preserved.
 - 🐛 (reader,repair): treat an explicit Back out of the manual-repair browser (`cancelled`, no error) as a quiet dismiss instead of showing the `failedToOpenBrowser` toast; real launch failures still toast.
 - ⚙️ (kuron_native): add an opt-in `readerSession` flag to `extractDomImages` (default off) so future single-session native pagination can report Back/Up as out-of-band cancellation like the interactive fallback; login/repair flows unchanged.
 - 🐛 (reader,mangago): report user Back out of the visible interactive fallback as an out-of-band cancellation through a default-off reader session flag so the reader returns quietly with the loaded chapter preserved instead of a generic load error, keeping login/challenge Back behavior and SSL/network/empty/timeout semantics unchanged.
 - 🐛 (reader,decadencescans/lhtranslation): fall back to the `chapter_preloaded_images` JS variable when the matching script element holds an assignment instead of plain JSON so chapter pages resolve in document order with duplicates removed, keeping the plain-JSON fast path and empty/missing handling unchanged.
 - 🐛 (reader,hdoujin/schale): resolve `schaleData` quality blocks served as JSON arrays so selectors like `$.data.0` index into the list (reader now loads pages instead of resolving to null), keeping map-shaped quality blocks, out-of-range/empty handling, and fallback-URL piping unchanged.
 - 🐛 (reader,hdoujin/schale): keep the full composite id in bare-`{id}` REST templates so detail GET requests `/books/detail/<id>/<key>` (live 200 with title, tags, cover) instead of the key-only URL (live 404); split placeholders (`{service}`/`{user}`/`{id0…}`) keep their legacy trailing-part binding and single IDs are unchanged.
 - 🔧 (reader,nhentai): rotate gallery page image URLs across `i`/`i2`/`i3`/`i5`/`i7` CDN mirrors per page to relieve single-host throttling, retry failed page loads on the next untried mirror (bounded origin-anchored chain preserving explicit fallbacks), collapse all `i*` hosts to one disk cache key so pre-warm and render share entries, and declare `assetHosts.imageMirrors` in `nhentai-config.json` (1.0.13) with a config↔builder parity test.
 - 🐛 (kuron_native): recover stalled native playback automatically once buffering shows no meaningful buffered progress (single-flight watchdog with startup/seek grace, pause/background reset, cooldown and a 3-recovery session budget with manual Sources-dialog retry when exhausted), failing over immediately by unpinning and excluding the slow mirror for the session, cancelling the blocked load and resuming at the anchored position on an eligible replacement with intent and quality preserved, refreshing once per route then hopping to the next native source, the web fallback (which now cancels blocked native chunk calls first), or manual retry; the derived direct URL and every other candidate are filtered against the same per-session exclusion set, and an all-excluded route list throws instead of looping the abandoned mirror.
 - 🐛 (kuron_native): strip `Cookie`/`Authorization`-class headers on cross-origin redirect hops via tag + network interceptors in `VideoHttpClient` under the shared same-scheme Iwara-family origin policy, and scope pre-race probe and remainder-fetch headers per candidate origin in `RangeChunkedDataSource`.
 - 🐛 (kuron_native): scope video credential forwarding to `scheme://host:effective-port` origin in `RangeChunkedDataSource.headersForUrl` and `KuronNativePlugin.shouldSendCookieToUrl` so relay cookies never cross origins on Iwara fallback, with same-scheme CDN family sharing preserved.
 - 🐛 (kuron_native): guard chunked fallback delegate install and call registration against close/reopen races via entry-window generation (`openFallback`, `trackCall` origin gen) and block winner pins after interruption, closure, or stale generation (fallback + pre-race).
 - 🐛 (kuron_native): validate resumed `Content-Range` start, end, and total against the expected offset and file length, and show the player buffering spinner only during `STATE_BUFFERING` with hide on error, WebView fallback, and release plus listener detachment.

## [0.11.0+41] - 2026-12-13

 - 🆕 (kuron_generic): add `aihuangdou.com` `/api/videos/{id}/episodes/{ep}/playback` HLS extraction to `JavPhase4Extractor` so episodes play natively with CDN auth headers instead of falling back to the web player.
 - 🔧 (kuron_native,kuron_generic): add shared Cloudflare DoH + `ConnectionPool` (`VideoHttpClient`) and `DefaultLoadControl` buffering in `VideoPlayerActivity` and `KuronNativePlugin` for faster video streaming/downloads, and sort `fileUrl` streams to prefer `540`/`720`/`360` before `Source`.
 - 🆕 (kuron_generic): extend `GenericRestAdapter` `fileUrl` mode with dynamic `idPrefixFromType` (`video/{id}` vs `image/{id}`), `imageItemsPath`/`imageTemplate` gallery fallback, and `coverBuilder.fallbackSelectors` for Iwara Videos + Images support.
 - 🔧 (kuron_generic,ui): parse text-fraction pagination totals (`1 / 86`) in `html_field_extract.dart` and polish the Watch Hub wide hero spotlight card in `VideoHomeSlivers`.
 - 🆕 (video,downloads,notifications): record completed MP4/HLS video downloads via `VideoDownloadCoordinator` into `DownloadsScreen`, support local `file://`/`content://` playback in `VideoPlaylistSessionStore` and `VideoPlayerActivity`, enable URI-aware deletion, and launch local video playback directly from notification taps (foreground, background, and cold-start).
 - 🐛 (kuron_generic,kuron_native): fix pagination total parsing (`1,327`, relative/query/trailing paths, REST `$.pages`, duplicate-page loop guard, Livewire `wire:click`), structured tag routing and `splitDelimiter`/`tagsFromSeries` extraction, synthetic `/tv/...` chapter guards, `javtiful`/`hstream` `JavPhase4Extractor` resolution, `xduanju` `directChapterUrl` mode, `iwara` `fileUrl` 2-hop seam, and `VideoPlayerActivity` WebView repeated-redirect loop guard.

 - 🆕 (kuron_generic): add 0-WebView `EmbedHostExtractor` support for `hentaimo.com` / `v.aidorama.org` embeds so Erodrama and Aidorama play HLS streams directly in Media3 without VAST ads and support HLS download.

 - 🔧 (reader/video): compact `ReaderVideoStrip` server chips into a `Sources` picker sheet, replace native `AlertDialog` pickers in `VideoPlayerActivity` with a dark bottom-sheet, auto-hide the WebView fallback toolbar + `Sources` chip after 3.5s, and move WebView HTML server/resolution strips into Kuron's `Sources` sheet.
 - 🆕 (detail/mangadex): forward `availableTranslatedLanguage[]` from MangaDex search filters into `DetailCubit` and `DetailChapterSection`, with multi-language chapter lane fetching and race-safe lane switching.
 - 🆕 (kuron_generic): add `base64HtmlShell` HTML shell decoding (supporting comma/semicolon delimiters), creator-archive REST `attachments` video mapping + composite IDs + offset pagination, hybrid REST-list/Scraper-detail routing, REST `genreSearch`/`tagSearch` tag-filter routing, and `reader.video` script regex extraction with direct source promotion.
 - 🐛 (hanime): block third-party ad stream servers and extract `videos_manifest` multi-resolution streams so quality options appear without ads.
 - 🆕 (video-hub/sidebar): add Watch Hub Netflix-style rails, `watchRole`/`exposure` RBAC gates, installer category/safety badges, active movie genres/tags in the sidebar, and `nontonanimeid` inline `allEpisodes` extraction, while fixing Watch Hub genre/"See All" navigation, empty-query tag search, and stale rail cancellation.
 - 🆕 (reader/video): save supported HLS videos as MP4 with H.264 and AV1 quality options, a cellular data warning for large files, and support for a custom download folder.
 - 🆕 (reader/video): support `reader.video.mode: "page"` in `GenericScraperAdapter` so sources with custom in-page ASS/WASM players (such as Oppai.Stream) open their canonical watch page directly in `VideoPlayerActivity` with `AdBlocker` (including `jads.co`) active.
 - 🐛 (reader/video): keep `preloadedContent` for video chapters (`chapterData.videoUrls.isNotEmpty`) in `ReaderCubit.initializeReader` instead of re-fetching detail by chapter ID (fixes `Unknown` title in AppBar, poster card, and saved filenames), and report MB-based progress to `NotificationService` when `Content-Length` is absent.
 - 🐛 (hanime): unwrap `raw:` query parameters (`q`, `sort`) emitted by `DynamicFormSearchUI` in `HanimeAdapter.search` so search submissions filter the catalog instead of matching the literal `raw:...` prefix.
 - 🔧 (hanime): populate `HanimeAdapter.fetchRelated` with up to 12 related items scored from the cached catalog by shared brand, overlapping tags, and favorites.
 - 🔧 (reader/video): forward `Referer` and WebView `Cookie` headers in `KuronNative.startDownload`, add `getDownloadStatus` (`DownloadManager.Query`) polling, save chapter videos to `Download/Kuron/<fileName>` with inline progress, and emit progress/completion/error updates via `NotificationService`.
 - 🆕 (hanime): add `HanimeCatalogCache`, `HanimeAdapter`, and `HanimeSourceFactory` wired in `service_locator.dart` using `search_hvs` catalog caching (TTL + ETag + `Isolate.run` filtering) and canonical `hanime.tv` WebView playback.
 - 🐛 (search/tags): fall back to raw `q` query param in `GenericScraperAdapter._searchRaw` when a source has no `searchForm` and uses path `{query}` templates, and preserve raw tag case/spaces in `DetailTagQueryResolver` and `ContentRepositoryImpl` when `tagTransform` is `urlEncode` or `base64` (fixes MissAV search and artist/genre 404s).
 - 🔧 (reader/video,cli): extend `ProxyWebViewHandler.sniffVideoStreams` settle delay to 2500ms so late `.ass` subtitles are captured, skip ASS vector drawings and `crossorigin` blocking in `VideoPlayerActivity`, and add `--no-clean` to `./kuron build`.
 - 🆕 (reader/video): sniff `.ass`, `.vtt`, and `.srt` subtitle URLs in `ProxyWebViewHandler.sniffVideoStreams`, convert external subtitles to WebVTT `<track>` elements in `VideoPlayerActivity`, and use `chapters.defaultTitle` or detail `fields['title']` instead of `'1'` for sole-chapter `addCurrentPageAsChapter` entries.
 - 🐛 (reader/video): forward `videoStreamSniffer` through `GenericBypassSourceFactory` so `requiresBypass` video sources (such as MissAV) run `webviewSniff`, and let `addCurrentPageAsChapter` populate the current page as chapter `1` when a single-episode detail page yields zero chapters.
 - 🆕 (reader/torrent): extract `magnet:?` URIs in `ReaderImageResolver`, declare the `magnet` `ACTION_VIEW` `<queries>` intent in `AndroidManifest.xml`, and show `Open in torrent app` plus `Copy magnet` actions in `ReaderVideoChapter` and `ReaderVideoStrip`.
 - 🆕 (reader/video): add `followIframe` fallback, offscreen `ProxyWebViewHandler.sniffVideoStreams` with `AdBlocker.isStreamAd` filtering, `.mpd` DASH/HLS HTML5 player wrapper in `VideoPlayerActivity`, `Server 1..N` stream selector chips in `ReaderVideoStrip` and `ReaderVideoChapter`, and download confirmation snackbar in `saveChapterVideo`.
 - 🐛 (security/app-lock): make `AppLockGate` fail closed on `AppLockError` with a recovery screen, wrap all router destinations globally, recheck session expiry on `AppLifecycleState.resumed` and cold-start active sessions, and enforce a 5-attempt / 30s PIN verification cooldown.
 - 🐛 (security/webview): fail closed on `WebViewActivity.onReceivedSslError` without remembering host SSL consent, redact raw `evaluateJavascript` polling output from logs, and reject untrusted SSL-fallback captures in `WebViewSessionAdapter`.
 - ⚙️ (ci/build): restore `.github/workflows/verify.yml` for push/PR analysis and package/root tests, and align the `scripts/build_optimized.sh` ABI summary with `android-arm,android-arm64`.
 - 🆕 (kuron_native/ai): offload `FallbackImageHandler.compressPageFile`, `MosaicBuilder.buildMosaicFromFile`, and `ImageCacheService` static preview decoding on Android to native `ImageOpsHandler` (`BitmapFactory`/`BitmapRegionDecoder`) via file paths with pure-Dart fallback.
 - ⚙️ (architecture/di): split `generic_scraper_adapter`, `generic_rest_adapter`, `DownloadBloc`, and `ReaderCubit` into cohesive `part` files under 1,500 lines, and inject `TagDetailCubit`, `HomeBloc`, and `DownloadBloc` dependencies via `service_locator.dart`.
 - 🐛 (reader/avif): recognize `msf1` sequence brand and `moov`/`mvex` boxes in `inspectAvifBytesForRouting`, expand header inspection reads to 32 KB, and inspect extensionless image URLs before decode so animated AVIFs route to WebP conversion reliably.
 - 🐛 (downloads): pass each item's resolved `dirPath` in `DownloadBloc._onBulkDelete` (matching single delete), cancel per-item notifications, and refresh the group notification after bulk deletion.
 - 🆕 (downloads/notifications): show Kuron mascot task notifications (progress, completion, and error) for single and bulk download deletion, and propagate storage delete failures from `DownloadContentUseCase.deleteCall`.
 - 🐛 (kuron_generic): fix `GenericContentMapper._resolveTags` dropping `category` keys and collapsing `genre` into `tag`, and add global JSON-LD plus main-content scoped `href` detail tag/genre fallback covering multi-theme prefixes and containers.
 - ⚙️ (kuron_special): split `webview_proxy_engine.dart` inline JS script builders into `webview_proxy_scripts_browse.dart` and `webview_proxy_scripts_reader.dart` `part` files.
 - ⚙️ (presentation/downloads): organize `detail`, `downloads`, `reader`, and `search` screens, state Blocs/Cubits, and tests into feature-grouped folders, replace synchronous `existsSync()` calls in `DownloadBloc` with async `exists()`, and remove direct `getIt` lookups from `DownloadsScreen` and `download_bloc_helpers`.
 - ⚙️ (downloads): extract pure-Dart `DownloadQueuePolicy` (`canPause`, `canResume`, `canCancel`) into Domain, wire it into live bulk actions and cold-start replay, and drop late progress updates for paused rows.
 - 🐛 (detail/cache): preserve route/card source identity across initial load, retry, and refresh, isolate in-flight detail requests and cache keys by source and content ID, and reject ambiguous legacy cache entries without matching source metadata.
 - 🔧 (downloads/notifications): retain Pause All, Resume All, and Cancel All bulk actions across cold-start replay with FIFO ordering and token acknowledgement, report per-image byte progress without inflating completed page counts, and preserve distinct genre/tag colors on Detail.
 - 🆕 (mangafire/mangago): add MangaFire v2 rendered WebView fallbacks, volume/chapter pagination, and paged reader support, plus `scriptArrayRegex` extraction, synopsis caching, and paginated WebView chapters for MangaGo.

## [0.10.0+40] - 2026-11-30

 - 🐛 (download/notifications): keep batch download completion summary notification visible by guarding `cancelDownloadGroup()` in `DownloadBloc._updateDownloadGroupNotification()` with `_sessionCompletedCount == 0`.

 - 🔧 (kuron_fx/toggle): match gallery toggle.js frame-for-frame — ON steps discrete frames 0→42 at 30 fps (1433 ms) with knob smear/slam, 7-tongue/7-drop splash crown (34×26, gravity 520), flood/slosh wash and a late glint, while OFF replays only frames 11→0 backward (400 ms) so it never shows the crown/flood/glint; reduced motion jumps to the end state, with no words, assets or per-frame allocation.
 - 📤 (settings/kuron_fx): remove sticker options from the Visual Effects setting entirely (on/off only) and null every burst's default sticker so no die-cut asset is rendered on any trigger path, including satire; the burst is procedural/baked-word only.
 - 🐛 (kuron_fx/slider): make the fast-release CAIR! beat reachable with one line on every slider via `Widget.withKuronSliderFx()` — a transparent pointer wrapper samples velocity in range fractions/s and fires the katalog `|peak| > 1.3` release beat without a cooldown, anchored through `thumbRectOf` on the slider box; applied to all settings sliders while the reader slider uses `isReader: true` to stay hard-off.
 - 🐛 (kuron_fx/toast): lift the toast burst above the snack bar — `KuronSnackBarContent.anchorRectOf` now uses the snack bar's rendered box plus view/safe-area bounds so BYAR! and its burst stay fully on-screen instead of sinking into the bottom bar.
 - 🆕 (kuron_toast): replace the two plain "download started" snack bars with Kuron's own toast — streak-in (`Spring 280/18`, v0 1000), land with ground puffs/shards/ticks and the baked dotted BYAR! burst, 2.6 s hold and a spring shrink-out (≈3.7 s total); one bounded overlay/timer/controller reused from the shared FX host, with quiet/reduced-motion/note/reader falling back to a plain message and state intact.
 - 🆕 (kuron_fx/P2/MR1): extend `KuronFxKind` with `toggleOn`, `toggleOff`, `sliderFling`, `tabSwitch`, `toastLand`, `tooltipPop` and `progressComplete`, and add `KuronFx.triggerOn` — an explicit-rect trigger sharing one gated dispatch path with `trigger` (quiet/reduced-motion/note/reader no-op, single overlay entry, one TTL timer); wire the LOCKED word specs (JEDER! solid for the progress finish, BYAR! dotted for toast landing, KLIK! hollow for tooltips, CAIR! accent for slider fling, wordless toggle/tab) and `thumbRectOf` for thumb-fraction anchoring.
 - 🆕 (kuron_fx/P2/MR2): fire the `progressComplete` leading edge at the download 100% hook (superseding the redundant `downloadComplete` beat there) so the finish burst carries the JEDER! control×1.2/1.05 s staging; `sliderFling` accepts a caller-supplied thumb rect for CAIR! on fast release — no non-reader slider exposes a clean velocity signal yet, so the runtime caller hook stays unwired (reported, not invented).
 - 🆕 (kuron_fx/P2/MR3): add wordless procedural `toggleOn`/`toggleOff` (knob stretch + flood wash + rim splash) and `tabSwitch` (ticks/puffs) painter paths reusing existing ring/puff/shard primitives — no images and no per-frame allocations; wire toggles through the shared settings switch tile and tab switches through keyed labels captured post-frame in the downloads screen.
 - 🆕 (kuron_fx/P2/MR4): add `KuronSnackBarContent` (hit-test-transparent wrapper firing `toastLand` on a below-content anchor) and `KuronTooltip` (custom root-overlay bubble firing `tooltipPop` with a KLIK! ring, one entry/timer disposed on teardown); wire them into download feedback snack bars and the random-gallery icon; checkbox stays unwired because no clean toggle hook is exposed.
 - 🧪 (kuron_fx/P4): add quiet-parity widget tests proving all eleven `KuronFxKind` values are decoration-only no-ops through both `trigger` and `triggerOn` under quiet mode, reduced motion, note themes and `isReader` — each gate leaves zero overlay entries and zero timers while the caller's own state change still lands; a positive control confirms an ungated burst still mounts.
 - ⚙️ (kuron_fx/P4): re-sweep toast/snackbar/progress/tooltip surfaces and confirm no further clean hook exists — progress-mid MANTAP! (no kind or midpoint callback), slider velocity (no `onChangeEnd`/speed signal on non-reader sliders) and selection checkbox (not a preference toggle) stay deliberately unwired; P2 wiring is unchanged.
 - 🐛 (settings): anchor the Pengaturan header below the app bar — drop `extendBodyBehindAppBar` so the body no longer slides under the transparent bar and the status area (regression from the double-inset removal in the previous entry); the scaffold background matches the gradient top so the seam stays invisible.
 - 🔧 (settings): remove the double top inset (~84–100dp) between the global download banner and the settings list (`SafeArea(top: false)` plus a tighter lead gap — the banner already carries the status-bar/app-bar inset); localize the app-language tile subtitle with the new `selectLanguageDescription` key (`en`/`id`/`zh`); drop the fullscreen `sheetConfirm` burst from the visual-effects dropdown.
 - 🆕 (kuron_fx): anchor button bursts on the triggering button — `KuronFx.trigger` captures the button render box via `targetRectOf` and the overlay painter draws the impact ring, diagonal slash cuts, and diamond spark bursts proportionally to the button instead of the screen center; favorite/download-complete bursts no longer show the giant satire sticker (assets stay in place for mascot/gamification).
 - 🆕 (sfx words): ship the FINAL hand-inked Indonesian SFX set (Designer section 9) — `assets/sfx/sfx_paths.json` now carries the six custom `[w,h,path]` outlines instead of the interim font-derived paths; `KuronSfxBakeCache` bakes one `ui.Image` per `(word, style, fill, edge)` off the frame loop and evicts on dispose, the frame loop draws a single `drawImage` driven by the gallery spring (`0.2, 520, 17`) with jitter/roll and end-of-life shrink, honoring `KuronMotionPolicy`.
 - 🆕 (press feel): add the `KuronSquash` wrapper (gallery `squashy` port, no canvas) — squash toward `low` with volume compensation while pressed, spring overshoot with finger-side tilt on release, translucent hit testing, plain child under reduced motion; applied to the download button and content cards, covered by widget tests.
 - 🔧 (sfx palette): map the gallery `P`/VARS tones to Kuron theme tokens (`sfxInk`, `sfxPaper`, `sfxLavender`, `sfxLine`); the burst `monochrome` flag is wired to `KuronMotionPolicy.isNoteTheme` so note themes render black/white.
- 🐛 (security/webview): close F1 cookie-rebind gap (`CWE-79`) — `WebViewActivity` now harvests cookies / honors `sendToken` only on `http(s)` pages sharing the session target's `registrableDomain` (subdomains and Cloudflare challenges keep working), diverts foreign main-frame navigations to an external browser, and the Dart session adapter drops cookies whose `currentUrl` is outside the session domain instead of saving them under the source host.
- 🔧 (network/cache): isolate per-source `Dio` clients via `HttpClientManager.scopedClientForSource` + `disposeScopedClient` (wired into `GenericSourceFactory` and `nhentai` DI, automatically disposed on uninstall/reload/disable with adapter detachment so the shared Cronet engine stays open and default interceptors are not duplicated); unify the `CancelToken` bridge (`kuron_generic` `bridgeOnCancel`); retire `flutter_cache_manager` in favor of `extended_image_library` disk caching and reuse `getIt<Dio>()` in `ImageCacheService` (`#86`).
- 🔧 (reader): honor `UserPreferences.readerAutoHideDelay` for the UI auto-hide timer with remote-config fallback (`AppDurations.readerAutoHideDelay`) and Focus Mode gating; add a `readerBrightness` control to the existing `ReaderSettingsSheet` with a dim overlay, preference persistence, separate `onChanged`/`onChangeEnd` handling, and a stale-write guard in `ReaderCubit.setReaderBrightness` (`#84`).
- ⚙️ (deps/build): upgrade `kuron_native` to `compileSdk 37` + Kotlin `compilerOptions` and bump app dependencies to `okhttp 5.5.1`, `work 2.12.0`, `coroutines 1.10.1`, and `robolectric 4.18.1` (`androidComponents` migration, `v3Signing` enabled, `pubspec.yaml` lower bounds synced); add `--no-clean` and remove dead `cargo clean` in `scripts/build_optimized.sh`, tag live-network tests with `@Tags(['live'])` + `dart_test.yaml`, and add `scripts/qa_verify_release_apk.sh` for release APK verification (16KB ELF alignment, `zipalign`, v2+v3 signing, SHA-256, Obtainium, SDK/NDK auto-discovery, `--out-dir`) (`#87`, `#88`).
- 🔧 (config/nhentai): sync the `kuron-extensions` `manifest.json` contract (`bypassStatus`, `requiresBypass`, `maintenance` with `effectiveMaintenance.reason` fallback, forward-compatible `schemaVersion` `v2`/`v3`, `extensionsCompat`, bypass forwarding on install, and shared `resolveSearchFormConfig` in `kuron_generic`); update bundled `assets/configs/nhentai-config.json` (`1.0.11` → `1.0.12`) to schema `v3` and bundle the `256x256` `assets/icons/nhentai.png` icon.
- ⚙️ (hygiene): exclude generated `lib/l10n/app_localizations*.dart` (`flutter gen-l10n`) in `analysis_options.yaml` so root `flutter analyze` reports 0 issues; remove 120 copied `kuron-extensions` configs and add them to `.gitignore`, reading directly from an external checkout (`KURON_EXTENSIONS_DIR` or default) and skipping groups when unavailable; move 72 `bulk_*_live_test.dart` files to `test/integration/bulk/` with `../../support/...` imports and matching emitter output.
- ⚙️ (deps): migrate 186 imports from `package:flutter/material.dart` to `package:material_ui/material_ui.dart` via `dart fix --apply --code=migrate_design_widgets`; add `material_ui` as a direct dependency in root, `kuron_native`, and `kuron_native/example` plus `cupertino_ui` in root; hide ambiguous generic l10n delegates across 23 tests and add `GlobalMaterialLocalizations.delegates` in `relative_time_utils_test` for MaterialApp 3.50 (`id`/`zh` locales); the remaining 2 deprecation infos are in generated `lib/l10n/app_localizations.dart` (`flutter gen-l10n` has not yet switched imports).
- ⚙️ (tests): make `bulk_*_live_test.dart` strictly offline by default — replay HTML fixtures through a fail-fast `HttpClientAdapter` (unmocked URLs throw immediately with zero outbound HTTP) and `markTestSkipped` screens without fixtures, while keeping `LIVE=1` targeting real sites; update `SkeletonTestEmitter` to emit the same pattern and gate Keiyoushi live suites behind `LIVE=1`.
- 🔧 (kuron_generic): align adapters and tests with `kuron-extensions` configs — support `{slug}` substitution in `reader.cookies` (hentaikun), implement `reader.imageHostRewrite` (madarascans), honor `tagType`/`tagTypeMap`/`tagTypeRegex` while preserving `url`/slug in `extractTagObjects`, add `sortOption` mapping in the REST adapter (mangafire), and update stale mocks/tests (hentairead, komikindo, mangadex, komikcast), reducing `kuron_generic` failures from 92 to 71 (all remaining failures are live-network).
- 🧪 (kuron_generic): document all 71 live-test failures by domain and status in `docs/kuron-generic-live-test-status.md` (3 dead DNS/TLS, 1 HTTP 526, 1 HTTP 500, 2 HTTP 403, remainder reachable sites failing headless HTTP).
- ⚙️ (sdk): upgrade Flutter `3.47.9` → `3.50.1` and Dart `3.13.7` → `3.14.0` via in-place `fvm flutter upgrade` on the `stable` channel (`.fvmrc` remains `stable`); raise Dart SDK floor from `^3.13.0` to `^3.14.0` across root and all packages.
- 🔧 (deps): bump `archive` `4.6.0`→`4.7.1`, `cached_network_image` `4.0.6`→`4.0.7`, `flutter_local_notifications` `23.0.0`→`23.0.3`, `go_router` `18.1.3`→`18.1.4`, `image` `4.12.0`→`4.13.1`, and `sqflite` `2.4.5`→`2.4.6`; keep `test` at `1.32.0` because `flutter_test` `3.50.1` pins `test_api 0.7.14` (`1.33.0` remains blocked).
- ⚙️ (codegen): bump `build_runner` `2.16.1`→`2.17.1`, `build` `4.0.11`→`5.0.0`, `analyzer` `13.3.0`→`14.7.0`, and `freezed` `4.0.1`→`4.0.3` (`json_serializable 6.15.2` supports `build <6.0`); full regeneration wrote 24 outputs with zero diff on generated files.
- 🐛 (build): bump `window_manager` `0.6.0`→`0.7.0` + `nativeapi` `0.6.1` to remove `Isolate.create` (removed in Dart 3.14, previously breaking `assembleProdRelease`), restoring clean R8/ProGuard production release builds (239.5MB APK) without desktop conditional-import workarounds.
- 🧪 (verify): confirm the 92 pre-existing `kuron_generic` failures come from live-network/site-drift tests (`bulk_*_live`, mangadex/mangafire integration, adapter/config drift) rather than Flutter 3.50 regressions.
- 🆕 (notifications): Kuron mascot task notifications now cover Sync, ZIP Extraction, File Verification, PDF error/queue/batch, Backup/Restore/NClient Import, and AI-model download via generic `showTaskProgress` / `showTaskCompleted` / `showTaskError` entrypoints (plain plugin fallback when mascot is off); all mascot speech strings localized through en/id/zh ARB (`kuronNotif*Speech` keys).
- 🐛 (reader): shared pure-Dart `ChapterOrderUtils` fixes inverted Next/Previous chapter navigation on MangaDex multi-group and descending-order configs — volume is compared only when both chapters declare one, numeric chapter progression picks the adjacent chapter, and UUID digits are never parsed as chapter numbers.
- ⚙️ (cleanup): pre-Flutter-3.50 housekeeping — archive 6 completed plans, delete the unreferenced `PaginationInfo` domain entity and the unused `assets/widget/` PNG bundle (Android drawables remain the single source), and drop stray `.DS_Store` files under `assets/` (no dependency changes).
- 🐛 (pdf-reader): precompute `pageHeights` in `PdfReaderActivity`, enable stable adapter IDs, cancel stale `renderJob` & reset zoom on bind/recycle, and prefetch adjacent pages (fixes vertical scroll page jumping).
- 🐛 (pdf-notification): track `_lastCompletedPdfContentId` for single-PDF completion notifications, fall back to `onViewQueue` when `contentId` is empty, and resolve safe download paths in `DownloadBloc` (`Open PDF` / `Read Now` works reliably).
- 🐛 (reader): wrap `_buildLoadingWidget` in `FittedBox(BoxFit.scaleDown)` (eliminates 68px bottom `RenderFlex` overflow in continuous scroll).
- 🔧 (comix): switch chapter/page WebView scripts to DOM-first with configurable `webviewSelectors`, wire `CancelToken` abort to `cancelProxyWebView`, and surface interactive `/@waf/challenge` Verify + Retry flow via `openInteractiveWebView`.
- 🆕 (pdf-notification): Kuron mascot system notifications for PDF conversion (`showPdfProgress` with 500ms debounce, `showPdfCompleted` with `Open PDF` / `Close`, `showPdfCancelled`, and `ACTION_KURON_CANCEL_PDF` wired to `cancelCurrent()`).
- 🔧 (download): bulk download now streams to `.part` + atomic rename with 3-worker concurrency and true batch abort on cancel (`DownloadService` + `DownloadWorker.kt`).
- 🔧 (reader-ai): epoch gate discards cancelled isolate translation results; ONNX prefetch/translate serialized via single queue with intent + Wi-Fi + idle posture gate; webtoon detection capped at 540px width (zero-decode flat-bubble pass).
- 🔧 (sources): `CancelToken` propagates through `GenericRestAdapter`, `GenericScraperAdapter`, `kuron_special` adapters, and `WebViewSessionAdapter.requestWithBypass` (`ContentSource.getChapterImages` bridged via pure-Dart `OnCancelRegister`).
- 🔧 (pdf): `cancelCurrent()` / `cancelAll()` aborts in-flight native PDF conversion with `.part` cleanup and dedicated `pdfExecutor` isolation.
- 📤 (ONNX 40MB): `bubble_detector.onnx` out of the APK — runtime download via the "AI Model" screen (resumable + SHA256); missing model = full-image fallback.
- 🆕 (deps): floor SDK `^3.5.4` → `^3.13.0`, notifications 22→23, `window_manager` moved to `legacy.dart` (desktop-only).
- ⚙️ (build): AGP 9.1.1 + Gradle 9.3.1 (required by `androidx.core:core-ktx:1.19.0`).
- 📤 (APK diet): ARM-only + debug symbols stripped — 359.6MB → 238.2MB (−34%).
- 🐛 (reader): leading-slash chapter ids (Komikcast `/series/...`) no longer crash cache writes.
- 🐛 (download range): fix range-input jank on large galleries (ehentai) — slider divisions capped at 200 (from one-per-page) and manual-field keystrokes sync to the slider only after 400ms idle or submit, so typing no longer rebuilds the dialog every frame during the keyboard-show animation.

## [0.9.29+39] - 2026-11-06

### 🐛 Fixed

- **Reader image misrouting** (openspec: `reader-image-misrouting-native-decision`): static WebP ≥2MB no longer forced into the native animated player; page-generation guard stops late decodes landing on the wrong page; the `webp ⇒ animated` assumption removed; per-page triple-identity `ValueKey`.
- **Reader jank during active downloads** (openspec: `reader-jank-during-active-downloads`): reader open refcount (no false unpause on `pushReplacement`); in-flight prefetch cancelled on >3-page jumps; local files matched by page number instead of array index; 2s negative lookup cache for online reading; no full SQLite reload on resume; sync `existsSync` off the UI thread.
- **Concurrency & lifecycle** (openspec: `fix-kuron-packages-concurrency-and-state`): single-flight `ClearanceService.acquire()` plus hang-proof interceptors; split native executors (conversion vs network) with safe PDF streams; synchronous `RateLimiter` slot reservation; `ViHentai` Dio options clone; `ReaderCubit` migrated to `BaseCubit` with `isClosed` guards; dead Dart-side DNS stack removed (native Private DNS unchanged).

### ✨ Added

- **bulk-source-configs ship wave 2026-10-13**: +14 sources (manifest 104→118): Batch 7 (pawmanga, rackus, ravenscans, s2manga, thunderscans, toonizy), Batch 8 (topmanhua, topmanhuanet, tritinia, violetmanga, yakshacomics, zazamanga, zinmanga), revisit octopusmanga (AES protector gone). Tiap source: config+icon(192px)+bulk LIVE test green + conformance bersih. 9 SKIP baru (petrotechsociety redirect-loop, rdscans/topmanhuafan/zinmanganet search-detail struktural, rokaricomics/mangadrama reader-JS, wearehunger/kunmangaonline chapters-JS, nexcomic custom-engine). Engine lesson (tanpa ubah `lib/`): clone `--template` butuh shim `informations/configs/` + perbaikan pola (post-title-only home-id, `/porn-comics/` plural leftover, chapters `mode:dom` bila ajax kosong, `#chapterlist li` + `a[href]`).
- **Chapter continue button** (openspec: `chapter-continue-button`): draggable pill on the detail screen — resume / next-chapter / restart resolved from the chapter name (numeric, `Bab`/`Ch.`, CJK, bare numbers), `KuroMascot` mood per mode, clamped to screen insets, l10n en/id/zh.
- **KURO unified dev CLI v1.1.0** (`scripts/kuron.dart` + `./kuron` launcher, zero dependencies): `build`, `pub-get`, `feature`, `status`, `assets`, `clear-cache`, `search`; interactive arrow-key wizard with numbered fallback; per-step build counters; gradient banner; result box; smear-free running-cat animation; `build_optimized.sh` summary now counts only this run's APKs with a flavor-aware universal reference.
- **macOS desktop support**: dev/prod flavors and schemes, Swift `kuron_native` plugin (pickers, WebView login/captcha, proxy, downloads), Rust dylib bundling, download location picker, permission/entitlement fixes, desktop sidebar redesign.
- **Offline source cards + download counts**: per-source cards with rank/count/bar, "view all" sheet with search, filter chips that no longer flash-reset on refresh.
- **Source update handling**: pure-Dart semver tri-state compare, manifest picker with version diff plus update/downgrade warnings, installed update badges, update-first sorting.
- **Animated FPS throttle** (openspec: `reader-animated-fps-throttle`): animated caps tightened 900/720→720/540 with tap-to-pause badge; scroll VRAM steady ~232MB.
- **Recommendation fairness**: sourceless favorites skipped instead of guessed as nhentai, tagless candidates demoted, per-source seed/pool/result logging.
- **Komiku Cloudflare bypass**: `cf_komiku` adapter (isolated cookie jar, auto-close `cf_clearance`) registered in `GenericBypassSourceFactory`.
- **Rawkuma POST+nonce search/genre + mitaku pagination**: nonce-bootstrap POST search (1-hour cache, rotate-and-retry), WP-PageNavi `page.larger`/`page.last` selectors.

### 🔧 Changed

- **Memory & CPU Bottleneck Remediation (openspec: `memory-bottleneck-remediation`)**: cold-start deferred init (7 serial pre-`runApp` awaits → post-frame, reuse `getIt` singletons); bundled Google Fonts TTF + runtime fetching off; offline library cursor pagination (100/batch, caps); card `build()` future + `buildWhen` fixes; `ShimmerScope` shared tickers; capped static caches (`CappedMap`) + batched analytics; reader lifecycle hygiene (`ReaderPrefetchCubit` close, `_pageBytes` null, distant eviction); DB prune + `vacuum()`; comments 20-item window.

### 🧪 Tests

- `fvm flutter analyze`: 0 issues; full `fvm flutter test` suite green on the release tree; CLI runner 5/5; package suites green (`kuron_core` rate-limiter, `kuron_generic` clearance single-flight, `kuron_native` channel).


## [0.9.28+38] - 2026-10-12

### 🐛 Fixed

- **Chapter video no longer borrows the login WebView**: playback moved to a dedicated `VideoPlayerActivity` — black chrome, the chapter title pinned in the header (an embed page titles itself with its own URL, which is exactly what the old screen showed), back that walks the page history, real HTML5 fullscreen, and a two-item menu. It deliberately carries none of the login flow's machinery, which used to hand every video host a JavaScript bridge and harvest its cookies. `openWebView` is back to a plain Custom Tab for links and undecodable pages; video has its own `openVideoPlayer` call. Menu labels come from the app's l10n, and "Open in browser" appears only when a browser could actually load the URL — a browser cannot send the `Referer` a protected host needs.
- **Chapter video can be saved when it is a file** ("Save video" on the card, a download button on the mixed-chapter strip): offered only for direct media (`.mp4`, `.webm`, `.mov`, `.m4v`, `.mkv`), where a save is a real file write. An HLS `.m3u8` is a segment list and an embed page computes its stream in JavaScript, so neither gets a button that cannot deliver. The file is named after the chapter (filesystem-safe, truncated for byte limits), lands in the public Downloads folder, and the system download notification is now shown — a download the user cannot see finish looks like a dead button.
- **Hotlink-protected video players answered `{"error":true}` instead of playing** (cosplaytele): the card worked, but tapping it showed a JSON error. The player validates the `Referer` header against the site that framed it — no header and a foreign host both fail — and Android Custom Tabs cannot carry headers at all. The reader now hands the player the origin to present: a new optional `reader.video.referer` config field, defaulting to the chapter URL, the page that actually framed the player, carried on `ChapterData.videoReferer` and sent as the request header.
- **A mixed chapter's video lost its position and origin when opened from the detail screen**: `ChapterData` reached the reader through the route extra, which serialized neither `videoIndex` nor the new `videoReferer`, so the card fell back to the end of the chapter and playback lost its origin. Both fields now round-trip.
- **Reader: a video inside a mixed gallery chapter was never picked up** (cosplaytele, "110 photos and 1 video"): the config block was correct and the engine resolved it (`videoIndex 0`, embed captured), but the reader only asked the chapter endpoint when the detail payload had **zero** images. For a gallery source whose detail page *is* the chapter (`features.chapters=false`, no `detail.chapters`, `urlPatterns.chapter=/{id}`) the detail hydration fills `content.imageUrls`, so that gate never fired — 110 photos rendered, no video card, no error anywhere. The gate now also opens when the source declares a `reader.video` block and no chapter data has been loaded; sources without one still fetch nothing extra. Hydrated pages are no longer overwritten by that metadata-only refetch.
- **mangadistrict: video chapters, stalled search pagination and dead taxonomy** (openspec: `video-and-image-separation`, config 1.0.1): AI-animation chapters (ep1) rendered a lone `#image-99999` placeholder instead of a player — `reader.images` now excludes it on both arms, so the chapter resolves to `images == []` + one scoped stream and gets the play card. Search page 2+ stalled (the configured `a[rel='next']` never exists; results use `.wp-pagenavi a.page.larger`, whose href keeps `m_orderby`), and the page-2 template pointed at `.row.c-tabs-item__content` = 0 elements — it now inherits the working `search` list. Chapter URLs lost a redirect (`/series/x/chapter-34//` → 301) because the template kept the trailing slash the id already carries. Sort offered `popular`, which the site rejects — replaced with the live values. `/publication-genre/…` 404s: genre and tag are separate taxonomies, so `tagSearch`/`tagSearchPage` were added alongside `genreSearch`. `features` now declares home/search/detail/reader/contentByTag (validator: `compatible`), and the never-read `searchForm.enabled` was dropped.

- **The heavy-image auto-switch blacklist is now a config flag, not a hardcoded source list** (`ReaderScreen.shouldSkipHeavyImageAutoSwitchForSource`): the reader silently fell back to single-page mode when a page was a ≥2 MB animated WebP, which broke webtoon and dual-page chapters — but the opt-out lived in a Dart `switch` over three source ids, so nobody but a code change could fix or extend it. Sources now declare `scraper.selectors.reader.heavyImageAutoSwitch: false` (set for `manga18.club` 1.0.2, `ehentai` 1.0.7, `komiktap` 1.1.6), and the declared value wins in both directions. A deprecated source list remains only as a fallback for configs that have not declared the flag yet.

- **Video chapters could not be opened at all once they were detected correctly** (issue #68, follow-up of `video-and-image-separation`): the detail screen gated chapter launch on `images.isEmpty` alone, so a chapter that resolves to 0 pages + 1 stream was rejected with "Failed to load chapter images" and never reached the reader — the reader code for video chapters had been dead the whole time. Launch now requires an image **or** a stream (`isChapterReadable`). Six page clamps in `ReaderCubit` and the pager slider also ran `clamp(1, 0)` on a 0-page chapter, which throws `ArgumentError`; all of them clamp against a floor of 1. Locked down by a unit test that opens a stream-only chapter and drives every page entry point, plus a readable/empty gate test.

- **A chapter with a stray `<video>` no longer swallows all its pages** (issue #68 follow-up): the reader swapped the image pager for the video play card on `videoUrls.isNotEmpty` alone, but those URLs are harvested by a page-wide regex — an ad embed, a "watch the adaptation" teaser, or a single animated page tagged the whole chapter as a video chapter, and a 60-page chapter became one play card. `isVideoChapter` now also requires `images.isEmpty`, so real pages always win and only a genuinely page-less chapter gets the card. Locked down by a regression test that feeds a 60-image chapter with one stream and asserts the pager stays.
- **Author / artist chip clicks landed on garbage URLs on every scraper source** (issue #69): three separate breaks stacked. The mapper dropped the tag slug (only the display name survived, so the detail href was lost), `getContentByTag` collapsed `author` into the artist bucket so the scraper could only ever reach `artistSearch`, and the generator emitted no `authorSearch`/`artistSearch` patterns for Madara themes at all — so the click fell through to `genreSearch` with the `author:` prefix still attached, producing `/manga-genre/author:hanse/`. Slugs are now preserved verbatim (re-slugifying a display name is lossy), the tag type survives to the scraper, and Madara-family configs get `/manga-author/{tag}/` + `/manga-artist/{tag}/` defaults that each source can override (the archive root is not derivable from the genre prefix — manhwacomics is `/manhwa-author/` while its genre is `/manga-genre/`). Verified live: `manhwaden` + `author:total-genius` → `https://www.manhwaden.com/manga-author/total-genius/`.

- **Reader pagination aborted after 2 pages** (issue #66): next-page URLs discovered during aggregation were appended to the list being iterated, throwing `ConcurrentModificationError` and truncating any sequential next-link chapter (hentaikun `/read/N/` returned exactly 2 of 66 pages). The queue is now drained through an index cursor, and `visited` doubles as both the dedup set and the `maxPages` guard — a queued-but-unfetched URL used to stay eligible, which made the guard undercount.

- **POST-only search endpoints could never pass** (issue #58): `search()` only ever built GET URLs, so FoOlSlide-style sources (search field `search=…`, GET returns an empty form) were structurally unreachable even though home, detail, chapters and reader all parsed. `urlPatterns` now accept `"method": "post"` + `"form": {…}` and page through the form body. Configs without `method` take a byte-identical GET path.

- **Generator dropped the URL path when building `baseUrl`** (issue #51): `--url https://hentaikun.com/manga` emitted only the origin, so home resolved to the site landing page (0 items) instead of the manga section. `baseOrigin()` keeps a non-root path, normalized without a trailing slash, across all three call sites.

- **Template clones shipped a 404 list URL** (issue #52): a cloned `home.url` (e.g. `/new-2/`) was accepted without ever being fetched, so live smoke failed with 0 items while the real homepage had 30 cards. The candidate is now probed and must match at least 1 container; otherwise it resets to `/` with a warning.

- **Live smoke ran against `--url`, masking a wrong stored `baseUrl`** (issue #62): a cloned config could keep a parked domain or a leftover template host and still pass 5/5, then fail at runtime. A host mismatch between the stored `baseUrl` and the probed URL is now a blocking failure.

- **Smoke `detail: OK` never checked cover, tags or author** (issue #64): the gate asserted only a title plus a page count, so configs shipped green with structurally wrong detail fields — the 2026-09-27 wave had ~35 such sources. Configured detail selectors are now probed against the live page (cover additionally resolved to an `image/*` content type); a selector matching nothing, an empty cover or a non-image cover is blocking, while a selector that matches but extracts nothing is a warning. Gallery-only sources are unaffected, and a config declaring only `title` costs no extra request.

- **Oneshot sources were unreadable** (issue #60): the DOM chapter path dropped every entry titled `Read First`/`Read Last` (Madara nav-button dedup), so a source exposing *only* a "Read First" anchor returned 0 chapters. The filter now applies only when a real chapter list exists alongside those buttons.

- **Covers leaked as `data:` SVG placeholders** (issue #61): FIFU-mature cards keep an inline SVG in `src` with the real thumbnail in `data-default-src`, which was missing from the lazy-attribute fallback chain.

- **Reader missed images stashed in `<noscript>`** (issue #57) and **base64-encoded `ts_reader` payloads** (issue #59): mangareader themes hide the real `<img>` behind a `<noscript>` block the HTML parser treats as text, and some hosts base64-wrap the inline `ts_reader.run({…})` script. Both are unwrapped in the reader path only; list and detail parsing are unchanged.

- **HTML path ignored `FieldSelector` prefix/suffix** (issue #53): the JSON parser honored them but `extractString`/`extractList`, `fieldDefToSelector` and two selector reconstructions in the adapter all dropped them, and `sanitizeImageUrl` resolved leading-slash relatives but not bare-relative ones — so relative covers passed config validation and then failed the skeleton test. Bare-relative URLs now resolve against `baseUrl` (and an empty string stays empty instead of becoming a fake `https://baseUrl/` image).

- **Live smoke false-negatives on 429-prone hosts** (issue #55) and **clones kept the template's `Referer`** (issue #56): probes are now spaced with a detail retry when chapters come back empty (delays are injectable so tests do not pay 11 s of wall clock), and a clone re-points any `network.headers`/`imageHeaders` value containing the old base URL to the new one — otherwise hotlink protection answers `403 text/plain` and the reader smoke fails on image content type for no selector reason.

- **Source filter list was wiped by every offline search** (`OfflineSearchCubit`): `getAllOfflineContent` and `searchOfflineContent` read `previousBuckets` from `state` *after* emitting the loading state, so the "keep previously known buckets" branch was dead code and each filtered load cleared the source-bucket list.

- **Import from NClient failed on every backup** (`Invalid argument(s): Illegal argument in isolate message: object is unsendable`, surfaced as a snackbar): `Isolate.run(() => _parser.parseBytes(data))` captured the whole use case via the `_parser` field, dragging `ReaderRepositoryImpl` → `Logger` (which holds an unsendable internal `Future`) across the isolate boundary. The closure now receives only a hoisted field-less parser plus the file bytes. The Kuron restore path was audited and is safe (its closure constructs the parser inside the isolate). Reported on issue #50, fix shipped in v0.9.27+37.
- **NClient import had zero logs on the tap path**: `pickAndParse` now logs pick started / picked byte size / parsed row counts per table / pick + parse failures with stack trace (and still rethrows, so UI behavior is unchanged); `import` logs started, per-category completion, and the final summary; pick and progress-flow failures are logged with the error. Reproduce on device and filter `adb logcat | grep -i nclient`.
- **Recommendations blackout for multi-source readers** (openspec: `local-recommendation-engine`): `ContentRepositoryImpl.getRelatedContent` had no source parameter, so related fetches for seeds from N different sources were all answered by the single active source — ids asked to the wrong source come back empty, and the section collapsed to the "Mulai membaca" placeholder. `getRelatedContent` + `GetRelatedContentParams` now accept an optional `sourceId` (`registry.getSource(sourceId) ?? activeSource`, legacy callers unchanged) and the engine passes each seed's own source.
- **Recommendations starved themselves within 24h** (openspec: `local-recommendation-engine`): shown items were hard-blocked for 24h, so a recompute against the same small pool returned empty and the home section vanished. Shown is now a soft block (fresh first, repeats only when nothing fresh remains; read/dismissed/home-excluded stay hard), and tag-table reads are try/caught so one throw can't kill the whole recompute. A `seeds=X pool=Y explore=Z result=N` log line was added — filter `adb logcat | grep -i "recommendations:"`.
- **Ghost video card from the PWA manifest** (hentai4free): the page-wide regex matched the `.webm` prefix of `h4f-pwa-manifest.webmanifest`, producing a play card that 404s on an all-image chapter. The pattern now requires a non-alphanumeric boundary after the extension; `clip.mp4?token=` query URLs still match.
- **Reader crash + corrupt-page loop**: `loadStateChanged`/builder paths called `setState` synchronously inside the build phase (`setState() called during build`); post-processing and heavy-flag flips now go through post-frame callbacks. Disk-hit pages failing the 64B header sniff are swept via `evictCorruptPage` instead of decoding forever (`Could not decompress image` loop).
- **Tall static AVIF served as `.jpg`**: cocomic ships 720×14870 static AVIF under `.jpg` names — Flutter answers `getPixels invalid input`. The convert predicate is now `isAvif && (avis || height > 4096)`; tall statics convert to WebP but render as plain files (marking them heavy flipped webtoon → single-page); scroll-back reconverts are fixed by writing the `.webp` in place + metadata sync, so the next resolve disk-hits `.webp`.
- **Chapter nav leaked the series slug** (WordPress-Manga): `/manga/<slug>/<chapter>/` nav hrefs resolved to the 1-segment series slug, so next/prev pointed at the series. A 2-segment chapter pattern now runs before the 1-segment one; list URLs unaffected. Date parsing adds `11 Sep 2026` + `06 Oct 26` (2-digit year) — manga18fx chapter dates were null.
- **Wi-Fi-only gate spammed the platform channel**: `DownloadBloc` reads `NetworkCubit.isSuitableForHeavyOperations` once per queue pass (DI-injected, nullable with a `Connectivity` fallback) instead of per-event `checkConnectivity()`.
- **Search form emitted `=value` pairs**: fields with an empty `queryParam` are now skipped (`_collectEncodedQueryParts`); tag/genre archives split on dual-taxonomy sources (hentai4free `/hentai-tag/` vs `/hentai-genre/`); dead image hosts rewrite via `reader.imageHostRewrite` (madarascans); creator taps resolve the numeric tag id instead of re-guessing from the display name, with slug fallback for legacy corrupted tags.
- **Detail creator rows**: artist/author leave the tag block and render as tappable metadata rows opening the same internal by-tag search (nhentai `tagQueryMapping.artist/author` → `tag_id` endpoint); both rows show when both types exist.

### ✨ Added

- **Video and image signal are now separate** (openspec: `video-and-image-separation`): configs can declare a `reader.video` block (`container` / `selector` / `attribute` / `dataAttribute` / `requireChapterType`) so the engine harvests streams from the chapter's own video element instead of a page-wide regex — ep1's 1 real `master.m3u8` no longer competes with 28 promo `.mp4`s, and ad embeds outside the container are invisible. Dedupe moved to after URL normalisation, so `//host/x.m3u8` and `https://host/x.m3u8` collapse to one entry. A chapter that has pages **and** a stream keeps its pager and gets a full-width play card sitting in the content flow right after the last image (shaped like the image-loading card, no edge pinning); a page-less video chapter still gets the full play card, and playback stays Custom Tabs (`openChapterStream`) — no in-app WebView. A config without the block behaves exactly as before.

- **Video chapters now play instead of looking broken** (issue #68): AI-animation chapters (e.g. mangadistrict ep1) serve `<video>` / HLS `master.m3u8`, and the reader returned only the poster — 0 images, no player, so the whole source read as broken. `ChapterData` gained a `videoUrls` field and `fetchChapterImages` fills it from the chapter HTML. The reader now shows a theme-matched **play card** (with the stream count when there is more than one); tapping it hands the stream to the platform WebView (Custom Tabs via `KuronNative.openWebView`, the same path the reader already uses for undecodable AVIF pages) with a system-browser fallback. The reader screen is left untouched underneath — no in-app player, no live platform view sitting in the reader while the chapter is open, and no autoplay the moment a chapter loads. Prev/next chapter navigation gets its own row since there is no pager to carry it; the page slider and bottom bar are suppressed for a 0-page chapter (`(1).clamp(1, 0)` throws). No new dependency.

- **Video play card redesigned, and its copy is localized** (issue #68 follow-up): the first card was a grey slab with a flat circle and hardcoded English strings. It is now a proper hero card — soft primary→secondary gradient wash, a gradient play disc with a coloured glow, an "eyebrow" label, the chapter title so a chapter with no page indicator still identifies itself, and the stream count as a pill rather than a bare sentence. Prev/next moved from small `TextButton.icon`s to a matched `OutlinedButton` / `FilledButton` pair at equal width, so the row reads as navigation instead of two stray labels. Strings moved into the ARB files (`readerVideoEyebrow`, `readerVideoPlay`, `readerVideoStreamCount`) with English, Indonesian and Chinese translations, replacing three hardcoded literals.

- **AES-encrypted Madara chapter-protector reader** (issue #63): the `wp-manga-chapter-images-protection` plugin renders `.theimage > .loader` placeholders and keeps the real image list AES-encrypted in `<script id="chapter-protector-data">`, so a static fetch yielded 0 images on octopusmanga and cucumbermanga. `ChapterProtectorDecoder` now replicates the plugin's key derivation (3-round MD5 `EVP_BytesToKey` over the per-chapter nonce + salt, AES-256-CBC + PKCS7) and decrypts the payload; the URLs re-enter the existing normalizer, so no new reader mode and no duplicated image-list parser. The guard is content-based (the protector script has to be present), so every other source is untouched, and only ~1 in 10 chapters on those sites uses it — the rest fall through to normal scraping. Verified against 7 real captured payloads and cross-checked byte-identical against the plugin's own bundled `crypto-js.js`; the same MD5 chain ships in Keiyoushi, Aidoku, Paperback and Gekkoushi. Adds `pointycastle` (AES-CBC) and `crypto` (MD5) to `kuron_generic`.

- **Bulk source configs Batch 1–2** (openspec: `bulk-source-configs`): 15 new installable extensions (manifest 61 entries): Batch 1 hentaifox twins `hentai3, hentairox, hentailoop, hentairead, hentaikun` (4 skipped 🌐 JS-only); Batch 2 `akazascans` (tsukimangas, adminAjax chapters), `allporncomicio, anisascansin, apcomicsorg, cocomicco, comicasuranet` (custom Next.js/Asura), `arenascancom, athreascanscom, culturedworkscom` (mangareader), `bunmangacom` (madara, newest-chapter mhcl lock → reader samples 3 newest), `readerdecadencescanscom` (madara oneshot). Skipped: 🌐 `silentquill` (Next.js SPA), `cucumbermanga` (JS-decrypted reader), ⏭️ `deatte5` (single-manga), ❎ `comicsvalley, crowscans` (origin 522/523), `deathtollscans` (POST-only search). Engine fixes (local, issues #54–#58 filed): adminAjax chapters mode, smoke settle+retry, template-clone Referer re-point, noscript reader unwrap, locked-chapter reader sampling. 12 bulk live-test files green, analyze clean.

- **Bulk source configs Batch 3–6** (openspec: `bulk-source-configs`): 53 new source configs shipped, manifest 61 → 105 entries. Batch 3 (11): `akazascans, allporncomicio, anisascansin, apcomicsorg, arenascans, athreascans, bunmanga, cocomicco, comicasuranet` (custom Next.js/Asura), `culturedworkscom, readerdecadencescanscom` (oneshot). Batch 4 (13): `elftooncom, scythescanscom` (base64 ts_reader), `evascansnet, gakamangascom, gdscanscom, galaxymangaio, gedecomixcom, grabberzone, hentai4freenet, hentaixcomic, hentaixdickgirl, hentaixyuri, hm2d`. Batch 5 (11): `hunlightcomics, kingofshojo, kmansin09, ksgroupscans, lagoonscans, lhtranslation, likemangain, lilymanga, madarascans, manga18free, manga18fx`. Batch 6 (18: 11 grup 6.x + 7 grup 7.x): `manga18x, mangacrazy, mangadass, mangadistrict, mangaforfreecom, mangafree, mangamaniacs, mangaowlio, mangareadorg, mangasushi, manhuanext` + `manhwaden, manhwanex, manhwatoon, miauscan` (tsukimichi/ts_reader), `milftoon, orchisasia, paritehaber`. Skipped/blocked: 🌐 `octopusmanga` + `cucumbermanga` (AES chapter-protector, issue #63), ⏭️ `omegascans` (Next.js SPA), `mangadrama` (slider WP), ❎ `manhwacomics` (R2 CDN 403), `manhwaget` (CDN NXDOMAIN), `manhwalover/manhwax/nexcomic/nikatoons` (522/down), `manhwamanhua` (parked), `noxenscans` (lander). Engine gaps filed: smoke `--url` masks wrong stored baseUrl (issue #62), AES chapter-protector reader (issue #63). Tiap shipped source: smoke 5/5 + bulk live-test 4/4 + icon + manifest, analyze clean.

- **Bulk-source detail/reader fix wave** (openspec: `bulk-source-configs`, 2026-09-27): 35 configs diperbaiki berdasarkan markup live per source (bukan cuma smoke): `displayName`/`openInBrowserUrl` massal (sebelumnya ManhwaReads/Akaza Scans/manhwareads.com di semua clone; `readerdecadencescanscom` → Decadencescans), cover `data-src`↔`src` (gedecomix, hm2d, manga18free/fx, lilymanga, hunlight, gakamangas, owl, mangaread, mangadistrict, decadence, mangafree), taxonomy genreSearch per-site (`/type/`, `/comics-genre/`, `/book-genre/`, `/gl-genre/`, `/manga-genre-1/`, `/genres/`, h4f custom cards), detail fields yang hilang (hentai4free, manga18fx), konversi tema salah Madara→mangareader (lagoonscans, kingofshojo), gallery-mode hentai3, chapter-container hentailoop, reader-path hentaikun, urlPatterns.base hentairox, ajaxHtml→DOM (mangadistrict, milftoon). Grabberzone hidup (hanya genreSearch salah). Engine gaps difilekan: #64 smoke detail gate, #65 attribute fallback, #66 reader BFS ConcurrentModification, #67 script-JSON extractor, #68 video/HLS; bukti kedua #51 (hentaikun baseUrl path). Cross-change fix: `detailTimeout` override di kedua adapter (interface dari change comix masih jalan).

- **Unified page-transition language** (openspec: `smooth-page-transitions`): every GoRouter route now goes through `animatedPageBuilder` with a per-kind motion — `forward` drill-in slides horizontally with fade, `upward` layers (settings/about/filter/captcha) rise from the bottom, `tab` switches cross-fade. Push 300ms `easeOutCubic`, pop 220ms `easeIn`, plus a subtle GPU-only parallax on the outgoing page and an instant-switch fallback when reduced motion is on. No more half-default/half-custom transitions.
- **Reader identity avatar in drawer** (openspec: `reader-avatars`): the drawer header now shows a tier avatar computed 100% locally from SQLite — read-count thresholds 1/10/50/200 (`Pembaca Santai → Kutu Buku → Otaku Akut → Resi Manga`, trilingual id/en/zh) with a fans override (`Pengocok Handal / Certified Shaker / 手冲大师`) when the top completed-download source is in the curated hentai set. Avatars are 5 bundled CC0 Open Peeps PNGs (`assets/avatars/`, no network, no account). One stats line ("N selesai • Fans X") refreshes every drawer open; missing asset falls back to an icon, never a broken image.
- **Total app downloads in About** (openspec: `reader-avatars`): new row under the version badge showing the summed `download_count` of all GitHub Release assets, cached 24h in prefs; offline/failure hides the row instead of showing a misleading zero. Compact per-locale format (1,2rb / 1.2K / 1.2万).
- **Reading streak + Kuro mood + launcher widget** (openspec: `kuro-streak-widget-card`, 13/13): `ReadingStatistics` gained nullable `readDays` + a `GetReadingStreak` usecase; `ReaderCubit.loadContent` records the day fire-and-forget (on open, not per page). Pure-Dart `resolveKuroMood(lastReadDate, now)` (UTC calendar days; today → rotating happy/reader/ghost, 1–7 days → cry, >7/null → tsundere) shared by both surfaces. In-app `StreakCard` docked at the drawer bottom (count + one mood line, no checklist/CTA by design; refreshes on resume, syncs on pause). Launcher: 3 fixed-size Glance variants (4×2 full with Sn–Mn checklist, 4×1 strip, 2×2 mini), hourly worker + refresh-on-close, 6 exported `KuroMascot` PNGs; privacy-safe by construction — count, checklist and mascot only, never title/cover/tag/source. Trilingual (en/id/zh + native widget strings).
- **Kuro everywhere a thumbnail loads**: `KuroMascot` (CustomPaint, Ø48 `waiting` subset, zero tickers, drawn outside the shimmer wash so it stays crisp) is the reader loading face; `KuroThumbPlaceholder` (static mascot over `KuronShimmer`) is the default `ProgressiveImage` placeholder across 10 call sites (grid/featured/ContentCard+compact/recommendation/detail header+related), so home/by-tag/history/fav/detail share one face. Offline text rows (no images by design), inline chapter spinners and download progress bars untouched.
- **Tier avatars now drawn, not bundled** (`KuroTierAvatar`): same black-cat base + one accessory per tier (santai plain, kutubuku glasses, otaku headphones, resi hood, shaker sweat-drop) as bold static CustomPaint for 40–52px drawer badges; 5 PNGs + pubspec line deleted (~56KB). Drawer API unchanged (tier-based).
- **Hentaikun all-pages cookie mode** (openspec: `hentaikun-reader-cookie-mode`): `reader.cookies` templates gain `{slug}` (last path segment) alongside `{id}` — the chapter id carries the category prefix but the site sets the cookie on the bare slug, so `{id}` sent a full path the server ignored and every page showed 1 image. Live E2E: 86 images. The one-page ladder remains the fallback.
- **Generator conformance loop** (openspec: `generator-conformance-loop`): the generator emits `multi:true` author/artist fields + per-theme `tagQueryMapping.author/artist`/`tagRelations`/`features.contentByTag`, one URL bank, and the wizard asks URL overrides; smoke gains a 6th probe (live taxonomy tap, route must 200) with injectable delays; `--output` writes the JSON report, `--fix` auto-applies `fix_suggestion`, `generate --validate` exits non-zero correctly; the dead `discover` stub + `CmsSignature.urlPatterns` branch were removed. An ext-repo gate (`refresh_manifest --check`) blocks publishing non-conformant configs.
- **Config-driven pacing primitive**: `RateLimiter.throttle()` (wait your turn without holding a permit) used by the e-hentai/hitomi/hentanexus adapters for requests that run elsewhere; the existing `execute()` path is byte-identical.

### 🔧 Changed

- **The video play surfaces were pulled back to the app's own visual language** (issue #68 follow-up): the play card had drifted into decoration that no other surface in the app uses — a 64/88px `primary→secondary` gradient disc with a coloured glow, a tracked `VIDEO CHAPTER` eyebrow, the stream count inside a pill, 48px of padding around two short lines, and `elevation: 6` on a theme whose cards are flat with a hairline side. Sitting in a reader that is otherwise warm paper and thin borders, it read as a floating call-to-action rather than a chapter. A page-less video chapter is now the content title, one `FilledButton.icon`, and the count as plain supporting text directly on the reader background; the strip after the last page is a stock `Card` holding a 40dp flat `primaryContainer` play tile, the play label, the count when there is more than one stream, and a chevron. Type comes from the `TextStyleConst` ladder and spacing from the `DesignTokens` scale, so both surfaces now inherit the same decisions as the content cards around them; the unused `readerVideoEyebrow` string was dropped from all three locales. Both layouts were re-rendered and compared against the app's card, scrim, and status-border precedent before shipping.
- **A chapter that mixes photos and a video now shows the play card where the video actually is** (issue #68 follow-up): the card was appended after the *last* page in every reading mode, so a gallery whose site puts the embed first — cosplaytele's chapters title themselves "110 photos and 1 video" and put the embed above every photo — showed it 110 pages too late. `ChapterData` gained `videoIndex` (how many pages precede the stream, counted with the chapter's own image selector), and all three modes place the card at that slot with the page numbers below it shifted accordingly, so the counter never drifts. A stream the parser cannot position still lands after the last page, as before. Rendered and checked for both an embed-first and a mid-chapter gallery; the end-of-chapter nav keeps following the last page (putting it right after the card would have landed on page 1 when the card is first).
- **Drawer-docked streak card**: the Home-tab `StreakCard` with Sn–Mn checklist + "Lanjutkan Baca" CTA became a compact drawer-docked card (count + mood line); the `/kuro-preview` route, preview screen and Settings tile were deleted.
- **Reader loading face goes flat**: `_buildLoadingIndicator` drops `Card(elevation: 6)` + the headline `%` box for a 1px-outline `surfaceContainer` container (maxWidth 280, token spacing) with one merged caption (`1,2 MB / 2,6 MB • 47%`).
- **Packages hygiene** (openspec: `packages-tidy-ports-splits`, 21/23 — device smoke pending): pure-Dart ports `SecureValueStore`/`CookieStore`/`ClearanceDriver` in `kuron_core`; generic auth/bypass/cookie/clearance moved up to `kuron_generic`, `kuron_special` keeps thin Flutter-bound impls; `reader_image_resolver` + `search_query_routing` extracted from the scraper adapter. Zero behavior change (existing suites green).
- **Splash success screen speaks l10n**: `readyMessage` returns a token + payload (`readyLastSync{time}`) instead of three call-site-built English sentences; new keys for bundled-source/tag-config loading and offline-count states; the unused `readerVideoEyebrow` dropped from all locales.
- **Source install picker**: search field in the source-selection modal + select-all / clear-selection toggle.


### 🧪 Tests

- Bulk live-test config lookup (issues #51/#52/#62): the 58 `bulk_*_live_test.dart` files could not find their configs at all — the local `build/generated/` path only resolves from the workspace root and `informations/configs/` is gitignored — and `_fixture()` was silently a no-op, because it looked in `build/generated/fixtures/` while the 57 committed fixtures live in `test/integration/fixtures/`. Both now go through one shared loader (local-first, then the published `kuron-extensions` manifest), so every "offline replay" actually replays. 227 pass, 2 live-site content-drift failures left un-skipped on purpose.
- Chapter protector: 4 decoder tests against a **real captured octopusmanga payload** (15 `.theimage > .loader` placeholders → 15 live URLs), not an encrypt/decrypt round-trip, plus adapter-level coverage that a chapter without the protector falls through unchanged.
- Video chapters: 3 branch-decision tests on `isVideoChapter()` (HLS stream, image chapter, null data), 2 widget tests on the play card (a play affordance plus the stream count are present and tapping fires `onPlay`; the count is hidden for a single-stream chapter), plus engine tests that `<video><source src="…master.m3u8">` populates `videoUrls` with empty `images` while an `<img>`-only chapter yields neither, and a route-extra round-trip so the stream cannot silently drop on navigation.
- Reader pagination (issue #66) is red-proven: with the cursor fix stashed the fixture aggregates 4 of 8 images, with it 8.
- Generator smoke: `resolveClonedHomeUrl` probe behavior (keep on 200+match, reset on 404, reset on 200-no-match, no probe when already `/`) + the baseUrl host-mismatch block, and the settle/retry delays are injected (`Duration.zero` in tests) so the suite does not pay 11 s of wall clock.
- Author/artist routing (issue #69): mapper slug preservation, `author` staying distinct from `artist` through `getContentByTag`, and adapter routing (author → `authorSearch`, artist → `artistSearch`, fallback to `genreSearch` when the pattern is absent) — live-proven against `manhwaden`.
- Test-harness repairs that unblocked CI: config-contract tests now read from the published manifest instead of the retired `informations/configs/`; `hentairead` expectations rewritten to the live config's real contract (`.io`, not the stale `.com` that now 403s); fixtures that only ever existed under the gitignored `informations/documentation/` tree now skip with an explicit reason and a committed-fixture candidate path, so they auto-un-skip when the fixture lands. App suite: 7 failures → 0, including the `OfflineSearchCubit` state-ordering bug above.

- NClient import: +3 unit (picker-throw and parse-garbage rethrow with asserted log lines via an in-memory `LogOutput`; isolate-capture regression with a `Logger`-holding fake repository that is red-proven without the fix) + widget `Logger` registration for the now-logging failure path. 18/18 green, analyze clean.
- Streak: `kuro_mood` mapping (ceria rotation / cry / tsundere / null history), `GetReadingStreak` + repository streak persistence, `StreakCard` widget, PNG export harness — 43 new, green; analyze clean.
- Reader hardening: tall-static-AVIF conversion/heavy predicates, corrupt-eviction sweep, PWA-manifest + query-string video regex, hentaikun `{slug}` cookie mode, nested-slug nav fixture — green.
- Download gate: `blocTest` defers the queue off-Wi-Fi and parks `queued` without usecase calls (via `MockNetworkCubit`); taxonomy routing live-proven (manhwaden author tap).
- Generator: author-pattern emit, fix-applier auto-apply, smoke probe keep/reset matrix, wizard override fill — green.

## [0.9.27+37] - 2026-09-26

### ✨ Added

- **Kuron Backup & Restore** (openspec: `kuron-full-backup`, archived 2026-09-26): One-tap backup of the whole library + settings to a versioned `KuronBackup_<epoch>.zip` (`kuron-database.json`, `formatVersion: 1`) — favorites with gallery metadata, favorite collections + memberships, history entries, reader positions, and settings. No image bytes (metadata only), so a backup stays KB–MB. Export pages through `getHistory`/`getAllReaderPositions` (both paginated, default 50 — a single call would silently truncate). Restore is non-destructive with the same merge policy as the NClient importer: existing favorites skipped, collections merged by exact name (unioned memberships), history/positions filled only when absent, settings device-wins per key. A newer `formatVersion` aborts before any write; missing categories restore as empty; malformed rows are counted, never abort. UX reuses the NClient flow: preview counts → progress per category → succeeded/skipped/failed summary. New **BACKUP & RESTORE** section in Settings next to *Import from NClient*. Delivery = temp file + system share sheet (same pattern as `ExportService.shareExport()`) — no new native code, no new dependency. 11 new l10n keys (en/id/zh). 29 new tests + `integration_test/kuron_backup_roundtrip_test.dart` (device round-trip against real SQLite).
- **Import from NClient** (openspec: `nclient-v2v3-import`, archived 2026-09-26): Import a NClient V2/V3 `Backup_*.zip` (or raw `Database.json`) into Kuron with the same preview → progress → summary flow. Accepts `Database.json`/`database.json` case-insensitively, ignores `__MACOSX/`, and never materializes `Tags`/`GalleryTags` (a real backup holds 85k+ tag rows ≈ 7.7 MB for 5 galleries — typed models there risk OOM); `Downloads`/`Bookmark`/`Settings`/`ScrapedTags` are ignored entirely. **3 P0 bugs fixed against the upstream NClient sources**: (1) `Resume` reading positions were dropped whenever the `Gallery` row was absent — NClient prunes galleries outside `Downloads ∪ Favorite ∪ StatusManga` in `onOpen`, so real backups lose positions; they now import with `totalPages` 0 and title/cover fallbacks from `History` (page clamped `1..totalPages`, floored at 1, and `page` is 1-based — `ZoomActivity.java:303` stores `actualPage + 1`); (2) V2 `History.thumbType` is an `ImageExt` **ordinal int**, not a URL, so the `as String?` cast threw `TypeError` and silently lost *every* V2 history row; (3) V2 `Gallery.pages` is a compact run-length string (`"270pj35w245j"`, no `;`, V2 knows only `j`/`p`/`g`) which yielded page count 0 and a wrong cover extension. Validated against both real reporter backups from issue #50 (`Backup_92026_1046.zip`, `Backup_92226_548.zip`). **4 P1 follow-ups**: the progress dialog can no longer get stuck when `import()` throws (`barrierDismissible: false` + `late final summary` could leave the flow hanging or throw `LateInitializationError`) — idempotent settle + post-frame pop close both the fast and slow paths; parsing the 6.8 MB `Database.json` moved off the UI isolate (`Isolate.run`); preview counts are now honest (favorites = `Favorite ∪ StatusManga` galleries, positions only rows carrying id + page, `memberships` key dropped) with the invariant `keys(preview) ⊆ keys(summary)`; unreadable rows surface as a `malformed` row in the summary. 16 unit + 2 widget tests.
- **Per-key settings snapshot on `SettingsRepository`** (additive, used by the backup above): `exportSettingsKeys()` returns the raw per-key payload (same as `exportSettings()` minus `exportedAt`/`version`, only keys that actually hold a value), and `importSettingsKeys(values, {onlyIfAbsent: true})` returns `(applied, skipped)`. The legacy `importSettings()` overwrote the whole blob unconditionally, so per-key *device wins* was impossible; the old contract is untouched. Keys unknown to the app version are skipped, never failed. `content_filter_settings`, `proxy_settings` and `debug_settings` are intentionally excluded — the legacy exporter never produced them, so importing them would restore state the exporter could not have created. 6 round-trip tests.

### 🐛 Fixed

- **Splash hung on "Initializing tag database…"**: `assets/configs/tags-config.json` holds an empty `sources` map (480 B), so the tag loop was doing zero work — the label was a red herring. The real wait was the **Cloudflare check** (`checkCloudflareStatus()` → `RemoteDataSource.initialize()` with `cloudflareBypass.attemptBypass` + retry/rate-limit) and it only ever applied to nhentai, the legacy source. New `needsLegacyCloudflare(registry)` gates it on the active source config (config-driven sources carry `network.requiresBypass` and are bypassed lazily by `ReaderCubit`), the check result is cached in prefs with a 30-min TTL (written on all three success paths), and the label is only emitted when the manifest actually has sources. Next cold start skips the round trip. 5 new tests.
- **doujin.desu.xxx genres picker and by-tag search were effectively dead**: tag queries were sent as literal tag names to `/api/manga` (`/api/manga?search=Sole%20Male` returned 1 of 1,481 hits) because there was no `navigation.tagQueryMapping`, and the adapter treated `tagName` as free text. `navigation.tagQueryMapping` now maps raw tags → taxonomy slugs per facet (genre → `taxonomy_genre`, artist → `taxonomy_artist`, character → `taxonomy_character`, parody → `taxonomy_parody`, group → `taxonomy_group`, country/language/misc → `name`) with `valueSource: tagName` + `transform: lowercase` — the `tagIdOrName` trap returns `=0`. The adapter routes through `/api/taxonomy/<genres|artists|groups>/<slug>?page&sort&limit=30`, reads `pagination{total,totalPages}` plus a `x-total-count` header, parses `term_list` (artist/author/character/parody/circle) and `genres`, and the picker data source is configurable per source (`itemsPath`, `valuePath`, `decrypt`, `sort`). Verified live: genre *1* → **30** items, page 227 empty ✓, 149 genres / 30 authors / 2 groups / 1 character.
- **Cronet + AGP 9 manifest merge failure** (`Namespace 'org.chromium.net' is used in multiple modules and/or libraries`): `--dart-define=cronetHttpNoPlay=true` selects `org.chromium.net:cronet-embedded`, whose AARs (`cronet-api`, `cronet-shared`, `cronet-common`) all declare the same namespace, and AGP 9 flipped `android.uniquePackageNames` to `true`. `android/gradle.properties` now sets `android.uniquePackageNames=false` (Google's official mitigation, restoring the AGP 8 warning behavior). Verified with a full `devRelease` APK build.

### 🔧 Changed

- **`AGENTS.md` is now the single source of truth for AI tooling**: the surviving rules from `CLAUDE.md` were merged in (layer map with the `lib/domain/` pure-Dart constraint, import ordering, full branch list, the "always warmup before benchmarking" rule, dormant-code notes for the unused Rust image pipeline), and two false claims were corrected — DI is **manual** `get_it` registration (there is no `injectable` codegen) and the project is **Android-only** (no `ios/`, so `flutter build ipa` is irrelevant). `CLAUDE.md` and `.github/copilot-instructions.md` were deleted so no second rule set can drift.

### 🧪 Tests

- Kuron backup: serializer/parser 11, restore use case 8 (stateful fakes, also proving the membership path does not double-add), settings parity 6, widget restore flow 4, plus a device-only `integration_test/kuron_backup_roundtrip_test.dart` (seed → export → wipe → restore → assert counts, 1 favorite, 1 collection membership, 1 history, 1 reading position, identical settings snapshot, then a second restore proving device-wins).
- NClient import: 16 unit (dual `pages` encodings, V2 int `thumbType`, ZIP multi-entry decoys, resume without `Gallery`, page clamp/floor, 85k-tag skip) + 2 widget.
- `fvm dart analyze lib test` and `integration_test/` clean.

## [0.9.26+36] - 2026-09-06

### ✨ Added

- **Dynamic AI model catalog and provider expansion** (openspec: `ai-model-lov`): AI provider settings now load live model lists from each provider's verified `/models` endpoint instead of hardcoded model IDs or fallback lists. Added Meta Model API/Muse Spark, ClinePass, and Cohere provider types; Cohere uses native `v2/chat` with `image_url` support and `v1/models` vision metadata. Non-custom providers expose live LOV selection, nullable API-derived vision flags, searchable large lists, manual-entry fallback, stale-model handling, and per-type/key-hash in-memory caching. Added a dedicated clean `aiDio` without browser headers, Cohere-safe neutral image-translation prompts, 90-second AI request timeouts, and `isClosed` guards preventing post-dispose Cubit emits. Verified with `fvm dart analyze lib test` and focused model-catalog/Cubit tests.
- **Manual bubble shape tools in AI translate draw mode** (openspec: `improve-reader-translation-draw-and-architecture`): Three drawing tools — Rectangle (legacy behavior), Ellipse (inscribed ~24-point polygon, live `addOval` preview) and Freeform (path trace with terminal backtracking trim + greedy simplification, cap 160 points). Tool row in the draw-mode controls with icons and l10n labels (en/id/zh `aiDrawRect`/`aiDrawEllipse`/`aiDrawFreeform`). Manual bubbles now carry their polygon shape end-to-end: gesture → `BubbleBox.shape` → cubit → reattach post-AI via `_nearestManualShape` (interArea/smaller ≥ 0.6) → shape-aware rendering (smooth midpoint-quadratic bezier for oval/jagged, sharp rect for frame/narration boxes via `isRectLikePolygon` ≥ 0.95). Provider prompt stays rect-only — no model changes. Files: `reader_translation_draw_mode.dart`, `reader_translation_cubit.dart`, `reader_translation_widgets.dart`, `lib/l10n/*.arb`.
- **`DownloadService.fetchRemoteImageBytes`** (openspec: `improve-reader-translation-draw-and-architecture`): Presentation no longer builds raw `Dio` GETs for capture-time page bytes — `reader_mode_widgets.dart` calls `DownloadService.fetchRemoteImageBytes(sourceId, url)` which reuses the source's header pipeline (`_getHeadersForSource`; send/receive timeouts 30/60s). Removes the direct `getIt<Dio>` dependency from the reader screen.
- **`SaveGlossaryEntryUsecase`** (openspec: `improve-reader-translation-draw-and-architecture`): New domain use case wrapping `GlossaryRepository.save`, registered in DI; the translated-bubble sheet no longer touches the repository directly.
- **Show last update on cards** (openspec: `show-last-update-on-cards`, archived 2026-09-02): Home & by-tag cards show relative update time. **UI**: `MainGridCard`/`MainFeaturedCard` + `RelativeTimeUtils` (epoch/future guard, l10n en/id/zh `releasedLabel`/`updatedLabel` + `justNow`/`daysAgo` etc.). **Mapper**: Indonesian `menit/jam/hari/minggu/bulan/tahun lalu` + `baru saja`/`kemarin` parsing in `GenericContentMapper`. **Config**: `mangadex` `api.list.fields` `uploadDate: $.attributes.updatedAt`, `komikcast` `$.updatedAt`, `rawdevart` `manga_chapters[0].chapter_date_published`, `komiku` `.judul2` (optional). **E-Hentai**: `EHentaiScraperAdapter` extracts `posted_*/postedpop_*` (`2026-09-02 12:29`) per row → `postedDate` → `Content.uploadDate` enrichment. **DoujinDesu.xxx/Hitomi**: already have dates via adapter (`created_at`/`gallery['date']`), no config patch needed. Verified device.
- **MangaDex external chapter support** (openspec: `mangadex-external-chapter-support`, archived 2026-09-01): Dual-mode chapter handling — internal (`externalUrl=null`, `pages>0`, at-home valid) vs external (`externalUrl=comikey.com`, `pages=0`, at-home `hash:"" data:[]`). **Domain**: `Chapter` entity `externalUrl/pages/isUnavailable` + `isExternal`/`isReadableInApp` (`packages/kuron_core`). **Config**: `informations/configs/mangadex-config.json` `api.detail.chapters.fields` `externalUrl/pages/isUnavailable/title` via JSONPath. **Mapper**: `GenericContentMapper.toChapter` nullable backward-compat. **Adapter**: `GenericRestAdapter` guard skip at-home for external + no-retry on empty hash, `fetchChapters` extract new fields. **Persistence**: `ContentModel` `fromMap`/`toMap` + `reader_route_extra` serialize `externalUrl/pages/isUnavailable`. **Presentation**: `ChapterListBottomSheet` & `DetailInfoSections` badge `External • <host>` + `open_in_new` icon, tap external → `launchUrl(externalApplication)` with `Uri.tryParse`+`canLaunchUrl` guard, internal → `DetailCubit.openChapter`; full-external hint + download guard snackbar. **L10n**: 4 keys `externalChapterBadge/Hint/OpenFailed/DownloadBlocked` (en/id/zh). **Pipeline**: `PageResolutionPipeline` `externalChapter` diagnostic (info). Files: `chapter.dart`, `generic_content_mapper.dart`, `generic_rest_adapter.dart`, `content_model.dart`, `reader_route_extra.dart`, `detail_cubit.dart`, `chapter_list_bottom_sheet.dart`, `detail_info_sections.dart`, `download_button_widget.dart`, `page_resolution_pipeline.dart`, `lib/l10n/*.arb`, `CONFIG-GUIDE.md`.
- **Offline group-level pagination & source buckets** (openspec: `offline-ai-polish-pack`): `OfflineSearchCubit` browse + search paths now fetch filtered rows, group into series via `ContentGroup`/`_groupContent`, and slice 20 groups per page — `totalResults`/`hasMore`/`currentPage`/`totalPages` are group-based (1 series × 20 chapters = 1 group, not 20 rows). `loadMore` appends the next 20 groups; sort/filter reset to page 1. New `availableSourceIds` state (distinct store sources, refreshed on unfiltered loads) drives the All + per-source `FilterChip` row in `OfflineContentBody` (falls back to remote-config list pre-load); selection persists in `offline_selected_source_filter`.
- **Mosaic quality tiers** (openspec: `offline-ai-polish-pack`): `MosaicQuality { low, high }` + `AiPreferencesRepository.get/setMosaicQuality` (SharedPreferences, default `high`). `MosaicBuilder.buildMosaic(..., quality:)` — low = JPEG 75 cap 1 MB (Dart encoder, skips the fixed-quality Rust path), high = legacy JPEG 85 cap 2 MB; both keep 2× bubble scale with downscale loop until cap or width ≤ 64. Wired through `ReaderTranslationCubit` (incl. single-bubble retry) with an AI Settings dropdown (l10n en/id/zh `aiMosaicQuality*`).
- **Glossary-aware translation prompts** (openspec: `offline-ai-polish-pack`): before each mosaic request, `ReaderTranslationCubit` loads `GlossaryRepository` and injects up to 5 relevant entries as `Glossary: "src" -> "dst"` lines — substring match (case-insensitive, timestamp-desc) against known bubble texts (same-content previous result, retry bubble), most-recent-5 fallback on fresh pages. Threaded via `translatePage(glossaryContext:)` into OpenAI/Gemini/Cohere mosaic prompts inside the same single AI request.
- **Reader model switcher**: new ⋮-menu item "Ganti model" (`showReaderModelSwitcherSheet`) listing already-configured vision-capable providers (name + model, current default checked) → `setDefault(id)` + snackbar. No add/manage here (stays in Settings); takes effect on next translate. L10n en/id/zh `aiSwitchModel`/`aiModelSwitched`.
- **Structured translate-pipeline logging**: every provider `translatePage` logs start (model/mosaic/bubbles/bytes/glossary), truncated raw-response preview + latency (debug), mapped N/M counts (info), and on `AiTranslationException` an error with the raw preview before rethrow. `ModelJsonParser` logs which candidate decoded (+repaired flag); placeholder echoes log a warning; cubit logs provider+tier+glossary per translate plus per-attempt/fallback lines. Privacy: truncated previews, glossary on/off only, prompts/images never logged, debug-level stripped in release (DevelopmentFilter).

### 🐛 Fixed

- **MangaDex chapters not showing for non-external manga** (openspec: `mangadex-external-chapter-support`): `informations/configs/mangadex-config.json` `api.queryRules.chapters.ensureParams.includeExternalUrl=1` filtered to *only* external chapters — manga with 0 external (e.g. `143ed116...` Tonari no Seki) returned `total=0` vs `53` without param; `69dcebee...` (all external) `=0` → 0 vs `=1` → 4; mixed `f9c33607...` 458 vs 33. **Fix**: removed `ensureParams` — without param API returns both types with `externalUrl` still present (`has_key=True` verified), `fvm dart analyze` clean, JSON OK. Docs updated to warn against `includeExternalUrl`.
- **MangaForFree online reader blank pages** (openspec: `fix-mangaforfree-reader-online-blank`, archived 2026-08-27): Three root causes fixed: (1) `reader_cubit` emitted `loaded` with empty `imageUrls` on online-fetch failure → now emits explicit error state with retry action; (2) `_buildSinglePageReader` and `_buildVerticalPageReader` did not pass `sourceId` to `_ReaderImageViewer`, so bypass headers (Cookie/UA) never reached the image loader → all 3 reader modes now pass `sourceId`; (3) `_resolveAttribute` treated `_result.jpg` (WP-manga lazy-load placeholder) as a valid image src and never fell back to `data-src` where real URLs live → added `_result.jpg` to `_kPlaceholderSrcPattern`. Cloudflare bypass recovery (`cf_mangaforfree`) already triggers on challenge detection and retries once after clearance. 2 tasks deferred (H2 chapter-id mismatch not confirmed, H3 prefetch rate-limit not confirmed).
- **Draw-mode controls pill sluggish / sometimes unopenable in continuous scroll**: Two overlapping tap-zone bugs at the bottom-center: (1) the floating page indicator (`bottom: 24`, `AnimatedOpacity` 0 while idle but still hit-testable) sat on top of the draw pill (`bottom: 20`) and swallowed its taps; (2) the raw-tap `Listener` in continuous scroll fired `toggleUI()` on every pill tap — flashing the chrome, rewriting `showUI` to SharedPreferences, and flipping system UI for a 280ms slide animation, which read as "lag". Fixes in `reader_mode_widgets.dart`: the tap-middle handler now returns early whenever draw mode is active (draw mode owns all taps — drawing / bubble removal), and the floating page indicator is only mounted in continuous scroll when draw mode is off (it is useless while drawing). Draw-mode entry still reads no images (pure flag flip) — image work only happens on Detect/Translate, with ONNX inference on a background executor thread.
- **Manual bubbles silently dropped when tapping translate** (full-manual draw flow): `capturePage` wiped `_manualBubbles` whenever the capture signature changed, and translate re-captures the page before running — so every manual bubble drawn was deleted the moment the user tapped Translate, and the page fell back to full-image upload. `capturePage` now keeps manual bubbles (user corrections are authoritative for the active page; `resetPage` on page navigation still clears them). New regression tests: manual bubble survives re-capture, manual bubble still reaches the mosaic after re-capture.
- **Translate re-ran ONNX detection even with user boxes present**: `translatePage` detected again whenever `_detectedBoxes` was empty, ignoring manual bubbles — a full-manual page ran the 2.6s ONNX wait and (with the previous wipe) threw away the user's work. The detect guard is now `_manualBubbles.isEmpty && _detectedBoxes.isEmpty` — user-drawn boxes OR a draw-mode 🛰 detection short-circuit detection entirely. `capturePage` also keeps detected boxes across re-capture of the same logical page (re-detecting after the user pressed Detect first defeats the purpose; `resetPage` clears on real page navigation). New tests: manual-only translate → 0 ONNX calls; 🛰 boxes survive re-capture → 1 ONNX call total.
- **Translate returned the stale cached result after the user drew manual bubbles**: the translation cache key (`contentId:pageIndex:imageUrl#cropYTop`) does not include manual bubbles — if the page was translated before (or prefetched), tapping translate again replayed the old result and the user's freshly drawn bubbles never reached the AI. `translatePage` now bypasses the cache whenever `_manualBubbles` is non-empty (the cached result was generated without them) and runs the full mosaic pipeline. Regression test: translate → draw manual → translate again must re-run the pipeline and translate the manual bubble.
- **Equatable cubit state not re-emitting on manual-bubble mutations**: `ReaderTranslationCubit` manual/detected mutators (`addManualBubble`, `undoLastManual`, `removeManualBubble`, `clearManualBubbles`, `removeDetectedBubble`) now bump the internal `uiVersion` so the bloc emits a new state — previously undo/clear could leave the UI stale (e.g. red manual boxes not disappearing) because the state object compared equal.
- **All-tab hang on large offline libraries (3000+ rows)**: group-then-slice ran `getOfflineFirstImagePath` (~30 `File.exists()` per content) + `getReaderPosition` per row for ALL rows before first paint, so the All tab sat on shimmer indefinitely. Now two-phase: lightweight conversion + full grouping with no I/O (`_groupContent(..., includeReaderPositions: false)`), then `_enrichGroupWindow` resolves covers + positions for the visible 20 groups only (top-up when missing-cover drops leave the page short); `_consumedGroupCount` cursor lets `loadMore` continue without re-resolving. `TitleParserUtils` regexes hoisted to `static final`.
- **"Failed to parse model JSON" on weak-model template echo**: small models echo the prompt's example literally (literal `...` + translated placeholders like `<bacaan latin>`/`<terjemahan>`), and the naive single-attempt `_parseJson` failed the whole page while the raw `FormatException` leaked into the snackbar. New shared `ModelJsonParser` (all 3 providers, mosaic + full-image): fence strip, string-aware balanced extraction from every opener, mosaic-root validation (numeric keys, blocks nested shadowing), `...`/trailing-comma repair as fallback, user-actionable throw. `_mapMosaicResult` skips whole-value placeholders (`^<[^<>]*>$`, `...`) — partial echoes still yield real bubbles; all-placeholder throws a friendly retry/switch-model error while legit all-SKIP still returns empty. Mosaic prompts no longer contain `...` and carry an explicit never-output-placeholders rule.

### 🔧 Changed

- **`addManualBubble` signature** (openspec: `improve-reader-translation-draw-and-architecture`): `addManualBubble(Rect)` → `addManualBubble(BubbleBox)` — the bubble now carries its polygon `shape` (null = rect). Call sites updated; test fixtures use `BubbleBox(x,y,w,h,confidence:1.0)`.
- **`removeDetectedBubble`** marked `@Deprecated` — kept for the single draw-mode tap-to-delete handler.

### 🧪 Tests

- `reader_translation_cubit_test.dart`: 35/35 pass — new group 'manual bubble shape tools (D1-D3)': shape kept through `addManualBubble` + state bump, undo/remove/clear emit bumps, `removeDetectedBubble`, containment dedup provenance (`_manualCovers` semantics verified unchanged: inner rect dropped, 30% overlap kept), manual shape reattach post-translate. New group 'T2-D manual bubbles survive re-capture': bubble kept through signature-change re-capture, still translated; manual-only translate skips ONNX (0 detect calls); 🛰 boxes survive re-capture (1 call total); manual bubbles present → cache bypassed (stale cached result not replayed, pipeline re-runs, manual bubble translated).
- `reader_translation_draw_mode_test.dart`: 7/7 pass — ellipse drag → inscribed polygon bubble, freeform `timedDragFrom` → traced polygon, tool buttons + localized tooltips, existing rect/detect flows.
- Full suite: 16 pre-existing failures at clean HEAD (import_zip, download_content, download_bloc, ehviewer, reader_screen_policy, offline_content_body, end_of_chapter_overlay) — verified unrelated to this change via `git stash`.
- `fvm flutter analyze` clean.
- `offline_search_cubit_test.dart`: new 'Group Pagination' group — 25 distinct series paginate 20+5 with group counts, 20-chapter series yields 1 group, search groups-then-slices 30 hits, bucket listing/filter persistence, sort resets to page 1; existing stubs updated to fetch-all contract.
- `reader_glossary_test.dart` (new): glossary selector match/limit/no-match/empty, block rendering, prompt-embedding for OpenAI/Gemini/Cohere (payload capture), cubit propagation (low tier reaches builder, glossary reaches provider, exactly 1 AI call).
- `model_json_parser_test.dart` (new): fences, echoed `...`, trailing commas, brace chatter, legit-ellipsis preservation, garbage → actionable throw, placeholder detection incl. `<3`/inequality negatives, end-to-end echo/partial/all-SKIP via OpenAI provider.
- `mosaic_builder_test.dart` + `ai_preferences_mosaic_test.dart` (new): low < 1 MB / high < 2 MB / default-high, quality default `high` + persistence round-trip.

## [0.9.25+35] - 2026-08-16

### ✨ Added

- **AI translation prefetch detection (T2, openspec: `reader-ai-translate-improvements`)**: When a page settles (600ms no scroll/page change), bubble detection now runs ahead of time in the background and caches the result keyed by a page signature (`w:h:len:head24:tail24` of the captured bytes). Tapping translate reuses the prefetched boxes and skips the ~2.6s ONNX wait (`reuse prefetch — N boxes (no re-detect)`). Stale signature → prefetch dropped, re-detect. A race guard in `translatePage` waits (bounded 5s) for an in-flight prefetch instead of competing for the same non-thread-safe ONNX session. Empty prefetch results are never cached — translate re-detects rather than falling back to full-image upload. Loading overlay now appears on the very first frame of a translate tap (`emit Detecting` before provider resolution).
- **Fonts per translation style (T6)**: Bundled Bangers (action/SFX) + ComicNeue (formal) OFL-licensed fonts; `_styleFontMap` maps `natural/genz/romantis/kasar` → Komika, `action` → Bangers, `formal` → ComicNeue, `literal` → KosugiMaru, fallback default. (Anime Ace 2BB and CC Wild Words rejected: non-app licenses.)

### 🐛 Fixed

- **NNAPI session failure left bubble detection dead on MediaTek (openspec: `reader-ai-translate-improvements`)**: `env.createSession` with mixed NNAPI+CPU options threw `ORT_NOT_IMPLEMENTED` (MediaTek neuron shim has no kernel for the YOLO26s-seg `Flatten(13)` node) from the BubbleDetector constructor, so every detect call created a new detector that immediately failed → `[]` detections → translate silently fell back to full-image upload. `BubbleDetector.kt` now wraps session creation: on NNAPI build failure it rebuilds with a pure-CPU session (`nnapi=false, cpu-only`), keeps a CPU backup session for runtime failures, and switches permanently to CPU after one runtime failure. Detection now works on devices where NNAPI cannot execute the model.
- **Busy overlay stuck on screen after translate error**: `ReaderTranslationOverlay` `buildWhen` did not include `ReaderTranslationError`/`ReaderTranslationRateLimited`, so the busy overlay never closed when the AI request failed (e.g. provider 429). The `buildWhen` filter was removed entirely — the builder already returns `SizedBox.shrink` for non-visible states, and the filter had silently dropped Detecting too (loading never appeared on first tap).
- **ParentDataWidget crash from nested `Positioned`**: `AiBusyOverlay` used `Positioned.fill` at its root; when placed inside the already-`Positioned` translate overlay it wrote competing `StackParentData` into the same RenderObject ("Competing ParentDataWidgets"). Root switched to `SizedBox.expand` (fills any parent without writing parent data) — draw-mode and translate-path call sites both safe.

- **Areakomik source config** (`informations/configs/areakomik-config.json`, schemaVersion 2.0): New config-driven HTML source. Home list scoped to the UPDATE TERBARU section only (`#lin-update-terbaru + .status-filter + .komik-grid .komik-card`, 22 cards/page) with `/page/{page}/` pagination; search (`/?s={query}`) and genre pages (`/genre/{tag}/`); detail via `/series/{id}/` with cover from `meta[property='og:image']` (absolute); chapter list from `.chapter-grid .chapter-row` with ad rows filtered out via `:not(.lin-bonus-chapter-link)` (site's "Bonus Chapter" links are `reffpa.com` ads); reader images from `<img src>` (CDN `pic.gudangkomik.top` / `warungkomikcdn.icu`, no Referer needed). Validator `compatible`; verified live end-to-end via `GenericScraperAdapter` (home 22/22, search 17, genre 22, reader 48 images, JPEG 200). Not yet registered in the app — source registration still pending.
- **DoujinDesu.xxx detail tags + genre search** (openspec: `add-doujin-desu-xxx-source`, archived): `DoujinDesuXxxAdapter` now maps `manga_genres` → typed `Tag`s (id + slug, type `genre`) and parses `term_list` (`Name:type:slug|...`) into artists/characters/groups/parodies (N/A filtered), so detail pages show genre chips. Tag tap / genre search resolves numeric ids via a cached `/api/genres` list (148 items) and filters with `?genre=<slug>` (the API accepts slug, not id).
- **DoujinDesu.xxx pagination with totals**: Adapter now pages with `?limit=30&offset={page-1}*30` (the API ignores `page`/`per_page`/`skip`), reads the `x-total-count` header (10,261 titles → 343 pages; e.g. "neko" 237 → 8 pages, genre shota 1,239 → 42) and reports `totalItems`/`totalPages`/precise `hasNextPage`, falling back to the page-size heuristic if the header is missing. Config `doujindesuxxx-config.json` v1.1.0: endpoints synced with `offset={offset}` + new `genres` endpoint; `api` block documented as metadata (custom adapter reads the API directly).
- **Manga font rendering for AI translation overlay** (openspec: `reader-ai-render-polish`): Bundled `Komika Axis.ttf` (Latin) + `KosugiMaru.ttf` (CJK) as Flutter assets, picked per-bubble by script. Font-fit algorithm replaces rigid `rect.height * 0.18` — iterates font size large→small with `TextPainter` word-wrap, picks largest size that fits within the bubble (scale-down floor for tiny bubbles, bounded ~40 layout iterations). Tiny bubbles (below 44px touch target) are inflated outward from center so text fits and stays tappable. **Flat-bubble detection** (cypy heuristic: ratio ≥ 2.4, w ≥ 45% imgW, h ≤ 22% imgH) → `BubbleTranslation.needsWhitePatch`; only flat bubbles render the white patch (normal bubbles stay transparent — original balloon art visible). **White outline stroke** (3-layer `Shadow`, blur `size*0.18*i`) on text for contrast over bright artwork. Files: `pubspec.yaml`, `assets/fonts/`, `ai_translation.dart`, `reader_translation_cubit.dart`, `reader_translation_widgets.dart`, `reader_translation_cubit_test.dart` (+1), `reader_translation_overlay_test.dart`.

### 🐛 Fixed

- **DoujinDesu.xxx tag-tap search sent `?search=raw%3Asearch%3Dneko`**: Tap on a detail tag produced a `raw:search=neko` query that the custom adapter URL-encoded verbatim. `search()` now parses `raw:` params (`search`/`q`/`s` → search query; `genre`/`tag`/`tag_id`/`genre_id` → genre filter), supports `genre:`/`tag:` prefixes, and falls back to `includeTags` for genre navigation.
- **AI translate in continue-scroll now WYSIWYG (viewport-based)**: Replaced scroll-offset math (which drifted) with an actual on-screen viewport capture. Continue-scroll translate/detect now snapshots the visible `RenderRepaintBoundary` (the reader content) and runs the pipeline on that exact bitmap — bubbles align with what the user sees, not the full page image. Lazy capture on the draw-mode 🛰 Detect button (no capture on draw-mode entry, so toggling draw no longer janks). Re-encode to JPG runs on a background isolate. Added capture loading/success/failure snackbars (l10n en/id/zh). Bubbles are now interactive in continue-scroll (tap to edit, long-press save glossary). Files: `reader_mode_widgets.dart`, `reader_translation_cubit.dart`, `reader_image_widgets.dart`, `reader_translation_draw_mode.dart`, `reader_translation_widgets.dart`, `reader_overlay_widgets.dart`, `lib/l10n/*.arb`.

## [0.9.24+34] - 2026-08-07

### ✨ Added

- **Reader AI Learning Mode (image translation)**: BYOK multi-provider page translation with ONNX bubble detection. Pipeline: on-device `detectBubbles` (ONNX 1280 letterbox) → NMS IoU 0.45 + false-positive filter → mosaic (crop 2× + red labels, JPEG85/2MB) → AI provider → `Positioned` overlay scaled to fitWidth render. **Providers**: OpenAICompatible (OpenCode Go/OpenAI/OpenRouter/Zen/Custom) + Gemini — separate Go vs free endpoints, text-only `deepseek-v4-flash-free` excluded from vision path. **Features**: 7 translation styles (incl. Kasar 18+ confirm), target language, SFX skip toggle, per-bubble partial loading, tap-to-edit bubble (`isUserEdited`), long-press save glossary with romaji reading, manual draw mode (Detect blue / manual red, tap-delete, page-lock), continue-scroll guard, 429 multi-key round robin, SQLite `translation_cache` (SHA256 16-hex key, 30-day purge at launch), one-time full-screen tutorial. **kuron_native**: ONNX Runtime Android 1.23.0, `BubbleDetector.kt`, `BubbleBox` Dart class, `detectBubbles()` method channel. Full l10n (en/id/zh). 19 tests pass, analyze clean.
- **Nicomanga reader via `parseChapterApi`**: Reader page migrated to Next.js SPA — chapter images no longer in static HTML. New `GenericScraperAdapter.fetchChapterImages` mode `parseChapterApi`: `POST /api/parse-chapter` with `{"chapterUrl": ...}` → `{images: [...]}` (endpoint from legacy reader fixture). DOM fallback retained. Config `nicomanga-config.json` v1.2.0. +2 adapter tests (76/76 pass).
- **Rust Hitomi nozomi B-tree search**: Full binary-tree search via `hitomiDecodeNode` FFI using compact 21-byte binary struct (no JSON overhead). `_bSearchWithRust` replaces Dart `_decodeNode` + `_bSearch` loop — single-pass binary parse + SHA256-based key lookup. `cargo test` 33/33.
- **Rust EHentai regex batch**: `ehentaiExtractUrls` + `ehentaiExtractTags` FFI — compiled regex + dedup pipeline. Tag extraction with rawType parsing matching Dart `$rawType:$tagText` format. `clean_html_text` strips all HTML tags (regex `<[^>]+>`).
- **Rust file header inspection**: `headerInspect` + `headerInspectBatch` FFI — WebP/AVIF magic byte detection + dimensions. `inspect_webp` only returns format for animated VP8X (animation flag bit 1 set), matching Dart `looksLikeAnimatedWebPHeader` behavior.
- **Hitomi parallel nozomi fetch**: `_loadIds` now uses `Future.wait` to fetch positive/negative term nozomi files in parallel (was sequential — 7 terms = 7× latency).
- **Dart-Rust parity test**: `test/rust_parity_test.dart` — 18 tests validating Dart fallback output against expected values. On device (Rust available), also asserts Rust output == Dart output per function.
- **Image download cancellation on reader dispose**: Cancel all in-flight image network requests when reader screen is disposed — CancellationToken for ExtendedImage.network, Dio CancelToken for prefetch downloads, native HttpURLConnection.disconnect() in AnimatedWebPView.kt. Prevents orphaned requests causing UI lag on home screen.
- **Native-first heavy image routing**: Heavy images (E-Hentai 10MB+ AVIF/WebP) prefer native AnimatedWebPView where supported (static/animated), with Flutter ExtendedImage as fallback. Configurable via static URL sets in `extended_image_reader_widget.dart`.
- **Android CPU thermal management**: Prefetch throttle (back=1, forward=3) for heavy sources in continuous scroll. GPU memory budget eviction (heavy count tracking, evict farthest 25% only when exceeded). Repeated prefetch to same URL skipped.
- **CancellationToken post-completion lifecycle**: After heavy image detection fires in post-completion, CancellationToken is cancelled and recreated (with mounted guard) — prevents stale token from blocking future retries.
- **App Lock (PIN + Biometric)**: Full app-level lock with PIN setup/verify/change/remove and optional biometric (fingerprint/face) via `local_auth`. Session-based — 10 min session after unlock persisted in flutter_secure_storage (survives Activity recreation). Timer checks every 30s, re-locks when expired. Gate renders after splash on home route (not blocking root), so all sources load before lock appears.
- **Content Source loading fix**: `ContentBloc` removed from `MultiBlocProviderConfig` — `ContentSourceRegistry` no longer created eagerly at startup with only nhentai. Now created from `MainScreen.getIt<ContentBloc>()` after splash completes + RemoteConfigService loads all sources.
- **Session time-limit lock**: `AppLockCubit` starts 10-min session on unlock. Periodic 30s check — if expired, auto-lock. Short lifecycle pauses from biometric dialog (< 30s onPaused/resumed) ignored.
- **MIUI biometric compatibility**: `MainActivity.kt` changed from `FlutterActivity` to `FlutterFragmentActivity`. Auth uses `sensitiveTransaction: false`, `useErrorDialogs: false`, `stickyAuth: false`. `canCheckBiometrics` removed — MIUI false negative bug.
- **PIN/Biometric l10n**: Added 30+ ARB keys (en/id/zh) for PIN entry, setup, change, error strings, and settings toggles.

### 🔧 Changed

- **Remove dead Dart PDF chain**: Deleted `pdf_service.dart`, `pdf_isolate_worker.dart`, `image_splitter.dart` — active PDF path is Kotlin native (`PdfConversionService` → `NativePdfService` → `KuronNative.convertImagesToPdf`). `DownloadContentUseCase.convertToPdfIfRequested()` had zero callers. Removed `PdfService` DI registration + use case param + `pdf` dependency (unused after deletion; `image` kept — used by `image_cache_service`).
- **Rust `hitomiDecodeNode` binary format**: FFI now returns 21-byte fixed struct `[tag:u8][data:u64 LE][data:u32 LE]` instead of JSON string. Eliminates JSON serialization/deserialization per B-tree step. `hitomiBsetSearch` same format.
- **Rust-first, no Dart fallback policy**: All integration points (`_decodeGalleryIdsFromData`, `_decodeNozomiIds`, `_extractReaderLinks`, `_extractTags`, `batchInspectHeaders`, `inspectFileHeader`, `inspectAvifHeaderForRouting`) now skip Dart fallback when `RustBridge.instance != null`. Dart fallback only runs when Rust unavailable (compute isolates, dev platforms).
- **`header_inspector.dart` Dart fallback restored**: `inspectFileHeader` + `inspectAvifHeaderForRouting` Dart fallback uncommented — needed for `compute()` isolates where `RustBridge.instance` is null.
- **`clean_html_text` in Rust `ehentai.rs`**: Now strips all HTML tags via regex `<[^>]+>` (was only `<br>`/`<br/>`), matching Dart `_cleanHtmlText`.
- **ExtendedImageReaderWidget**: Added `_cancelToken` field (init → dispose), passed to `ExtendedImage.network` as `cancelToken`. Dead retry code removed (`_imageLoadRetries`, `_maxImageLoadRetries`, `_autoRetryTimer`, `_shouldAutoRetryImage`/`_scheduleAutoRetry`, `isRetrying`). Post-completion heavy detect now cancels + recreates token only when still mounted.
- **ReaderScreen dispose**: `_prefetchCancelTokens` map (`Map<int, CancelToken>`) tracks prefetch download tokens. On dispose: cancel all pending, clear map, clear `_decodeQueue`, reset `_isDecodeTickScheduled`, call `ExtendedImageReaderWidget.clearNativeAnimatedCache()`.
- **LocalImagePreloader**: Refactored `downloadAndCacheImage()` from raw dart:io HttpClient → Dio with optional `CancelToken` param. Removed ~28 lines of HttpClient boilerplate.
- **AnimatedWebPView.kt**: Added `@Volatile var activeConnection: HttpURLConnection?` — set in `fetchBytes()`, cleared in finally. Disconnected in `dispose()`. Added disposed guard in `fetchBytes()` (early throw on connection if already disposed).
- **pubspec.yaml**: Added `http_client_helper: ^3.0.0` dependency for CancellationToken.
- **App architecture**: `AppLockGate` now `StatefulWidget` with `didChangeDependencies` (one-time init, gated by `_inited`). `MultiBlocProviderConfig` no longer provides `ContentBloc` eagerly.
- **MainActivity.kt**: Extends `FlutterFragmentActivity` instead of `FlutterActivity` for `local_auth` FragmentActivity requirement.
- **ContentBloc access pattern**: Two `context.read<ContentBloc>()` calls in `main_screen_scrollable.dart` changed to `getIt<ContentBloc>()` (DI singleton, no BlocProvider needed).
- **GenericScraperAdapter tagTransform: base64**: `_resolvePattern()` now supports `tagTransform: "base64"` in pattern config — base64-encodes tag value before URL substitution. Used by nicomanga genreSearch.
- **CS Reader "Go to First Page" button**: Added `onGoToFirstPage` callback to `EndOfChapterOverlay` — when reaching chapter end in continuous scroll mode, tapping "Go to First Page" jumps back to page 0. Files: `end_of_chapter_overlay.dart`, `reader_screen.dart`.
- **HDoujin Source Integration**: New HDoujin source (`hdoujin.org`) reusing Schale Network's clearance engine and CDN architecture. Fully config-driven via `informations/configs/hdoujin-config.json`. Turnstile bypass scoped per-source with isolated storage keys. Refactored `SchaleClearanceService` to accept dynamic `domainUrl` + `sourceId`. Refactored `SchaleSourceFactory` for conditional domain routing. Registered hdoujin factory in service locator.
- **Lifecycle-aware Cubits**: `ReaderCubit` now pauses reading timer and disables `WakelockPlus` on lock screen (via `didChangeAppLifecycleState` in `ReaderScreen`). `DownloadBloc` has `pauseBackgroundWork()` / `resumeBackgroundWork()` — cancels DB flush timer (5s) and FrameTimingCallback on background, restores on foreground. Prevents CPU/GPU overheating saat app di lock screen.
- **ReaderCubit screen-level scoping**: Moved `ReaderCubit` from app-level `MultiBlocProviderConfig` to `BlocProvider` wrapping in route builder. Cubit `close()` sekarang kepanggil otomatis saat navigasi keluar dari reader — timer mati, wakelock di-disable, posisi baca tersimpan.
- **Native HTTP cancel untuk WebP thumbnail**: `getThumbnailForWebP` sekarang support `cancelWebPThumbnail(requestId)` via MethodChannel. `AnimatedWebPViewState` generate unique `_requestId`, kirim cancel signal di `dispose()`. Native Kotlin `downloadBytesForThumbnail()` check cancellation flag tiap read chunk untuk stop HTTP request lebih awal.

### 🐛 Fixed

- **Rust `extract_tags` double-joined tagSpec**: Was outputting `"language:korean:korean"` instead of `"language:korean"`. Now extracts rawType from tagSpec before joining.
- **Rust `inspect_webp` false positive for static WebP**: Was returning `format: "webp"` for ALL WebP files, causing reader to treat static WebP as animated heavy → continuous scroll break. Now returns `None` when no VP8X animation flag.
- **`_extractReaderLinks` Dart fallback missing**: Dart regex fallback was commented out → `return const []` when Rust unavailable. Restored full Dart regex + dedup pipeline.
- **Dead code removed**: `bsearch_json` in `hitomi.rs` (FFI now calls `decode_node_binary` directly).
- **CancellationToken leak after dispose**: Post-completion code ran `_cancelToken?.cancel(); _cancelToken = CancellationToken()` before `if (!mounted) return;`. If dispose fired between these, new token leaked. Fix: moved mounted guard before token creation.
- **TOCTOU race in AnimatedWebPView.kt**: `fetchBytes()` sets `activeConnection = conn`, but `dispose()` could read it as null before assignment — missed abort, 90s HTTP drain. Fix: disposed guard after setting activeConnection.
- **Orphaned prefetch downloads on reader close**: Prefetch using raw HttpClient had no cancellation mechanism. Fix: refactored to Dio + CancelToken tracked in `_prefetchCancelTokens`, all cancelled on dispose.
- **App Lock (PIN + Biometric)**: Full app-level lock with PIN setup/verify/change/remove and optional biometric (fingerprint/face) via `local_auth`. Session-based — 10 min session after unlock persisted in flutter_secure_storage (survives Activity recreation). Timer checks every 30s, re-locks when expired. Gate renders after splash on home route (not blocking root), so all sources load before lock appears.
- **Content Source loading fix**: `ContentBloc` removed from `MultiBlocProviderConfig` — `ContentSourceRegistry` no longer created eagerly at startup with only nhentai. Now created from `MainScreen.getIt<ContentBloc>()` after splash completes + RemoteConfigService loads all sources.
- **Session time-limit lock**: `AppLockCubit` starts 10-min session on unlock. Periodic 30s check — if expired, auto-lock. Short lifecycle pauses from biometric dialog (< 30s onPaused/resumed) ignored.
- **MIUI biometric compatibility**: `MainActivity.kt` changed from `FlutterActivity` to `FlutterFragmentActivity`. Auth uses `sensitiveTransaction: false`, `useErrorDialogs: false`, `stickyAuth: false`. `canCheckBiometrics` removed — MIUI false negative bug.
- **PIN/Biometric l10n**: Added 30+ ARB keys (en/id/zh) for PIN entry, setup, change, error strings, and settings toggles.
- **Fingerprint unlock → missing sources**: Root cause: `ContentSourceRegistry` initialized at `runApp()` with only nhentai (from DI) because `SplashBloc.smartInitialize()` hadn't run yet. Pin unlock "worked" only because PIN typing took enough time for splash to finish, but biometric instant unlock raced. Fix: removed `ContentBloc` from `MultiBlocProviderConfig` so `ContentSourceRegistry` is only created when home screen renders — after splash completes.
- **AppLockGate blocking splash**: Moved `AppLockGate` from `MaterialApp.builder` to home/main route wrappers. Splash runs freely, gate only appears after navigation to home.
- **AppLockGate re-init on rebuild**: `StatefulWidget` + `_inited` flag in `didChangeDependencies` prevents re-calling `cubit.init()` on rebuild.
- **Settings PIN setup sheet not closing**: `showPinSetupSheet` now passes `onSetupComplete: () => Navigator.pop()` so sheet auto-closes on success.
- **Gate showing PIN setup even when disabled**: Gate now checks `!lockState.hasPin && lockState.isPinEnabled` — only shows setup when PIN is explicitly enabled.
- **Gate triggering when already unlocked**: `AppLockCubit.init()` checks `isSessionActive()` — skips lock if session still valid.
- **HDoujin CDN headers**: `getImageDownloadHeaders()` in `generic_http_source.dart` now correctly restores Origin/Referer from config for hdoujin CDN requests (was using API URL instead of domain). Together with `schale-network`.
- **HDoujin cache refresh**: `content_repository_impl.dart` now forces detail cache refresh for hdoujin source (same policy as schale-network).
- **FlutterImageDecoder spam di log**: `FlutterError.onError` dan `PlatformDispatcher.instance.onError` skip `Failed to decode image` / `Invalid image data` dari Flutter engine native (`FlutterImageDecoderImplDefault`). Ini harmless — AVIF/WebP variant yang gak didukung engine dilewati dan ExtendedImage otomatis fallback. Tidak ada CPU hang atau crash.
- **Reader chapter selector crash**: `Navigator.of(context).pop()` di `_showChapterSelector` menggunakan `context` dari BlocBuilder yang sudah di-pop (settings sheet). Fatal: `Null check operator used on a null value` tiap tap chapter. Fix: ganti ke `ctx` dari builder bottom sheet selector. File: `reader_settings_widgets.dart:748`.
- **Continuous scroll tidak reset ke atas saat ganti chapter**: `_syncControllersWithState` selalu `return` untuk mode continuous scroll → scroll offset gak pernah di-reset pas navigasi chapter. Fix: track `_lastSyncedContentId`, skip sync cuma kalau content sama. Defer `_scrollController.animateTo(0)` ke post-frame callback biar ListView sudah mount. Files: `reader_screen.dart`.
- **Prev/next chapter navigasi 404 via EndOfChapterOverlay**: `_resolveNextChapterId` prioritaskan `state.chapterData?.nextChapterId` yang berisi raw URL dari source (misal `chapter-c35.3i294523.html`) — gak match format ID di `_allChapters` → `loadChapter` kirim URL korup → 404. Fix: balik prioritas — cek adjacent di `_allChapters` dulu, `chapterData` jadi fallback. File: `reader_cubit.dart:750-792`.
- **ManhwaRead side-story chapter double prefix `/manhwa/`**: Chapter URL `/manhwa/cliterary-book-club/side-story-2-minsuk-3/`. Regex `chapter-` gagal match → raw href dipakai → template `/manhwa/{id}` bikin `//manhwa//manhwa/...`. Fix 3 lapis: (1) config regex `contentIdPattern` jadi `[^/]+(?:/[^/]+)?` — tangkap 2 segmen path; (2) config chapter id regex hapus prefix `chapter-`; (3) adapter tambah `_normalizeChapterIdForTemplate()` — strip template prefix dari chapterID sebelum substitusi. Files: `manhwaread-config.json`, `generic_scraper_adapter.dart`.

### 🧪 Tests
- `cargo test` 33/33 (hitomi 8, ehentai 8, header 9, decrypt 2, unpack 3, imageproc 3)
- `flutter test test/rust_parity_test.dart` 18/18
- `flutter analyze`: No issues found

## [0.9.23+33] - 2026-07-14

### ✨ Added

- **Note Mode**: Added `note` (monochrome UI with light background) and `note_dark` (monochrome UI with dark background) themes. In both modes, all images (native WebP and Flutter-rendered) are dynamically desaturated to grayscale using `ColorMatrix` and `ColorFiltered` for a distraction-free reading experience.
- **Native theme sync**: Kotlin activities (`PdfReaderActivity`, `WebViewActivity`, `CaptchaWebViewActivity`) now parse the `textColor` intent extra to dynamically tint their `navigationIcon` (back button) and `overflowIcon` (menu button) to match the Flutter app's active theme.
- **Offline PDF routing**: `OfflineSeriesDetailScreen` now checks the offline chapter directory for `.pdf` files. If a PDF exists, clicking "Read Now (PDF)" correctly routes to the native PDF reader (`AppRouter.goToReaderPdf`) instead of the standard image reader.
- **Dual-rate scroll processing**: Page indicator (via vsync-aligned `Ticker`) updates at 120 FPS, while heavy ops (prefetch/evict/history) remain throttled at 300ms. Zero extra cost when idle.
- **GPU memory budget eviction**: Tracks heavy image count via `_heavyImageCount` — evicts farthest 25% pages only when budget exceeded (30 images within 5s window). No evict on low-memory chapters.
- **Rapid tap detection**: Non-CS page transitions skip `animateToPage` (200ms) when user taps faster than animation duration — jump directly for instant response.
- **WebP VP8X chunk parsing for native image dimensions**: `_inferNativeAnimatedCapableExtensionFromFileSync` now parses WebP VP8X chunk (width/height) and prefers WebP dimensions over AVIF `ispe` header for native AnimatedWebPView sizing. Fallback to AVIF dimensions when VP8X unavailable. Reduces scroll placeholder fallback from 90%→50% viewport height. AVIF pre-check now fires `onImageLoaded` via `addPostFrameCallback` for faster height cache population.
- **Responsive image sizing with cached height resolution in ReaderScreen**: `_resolveContinuousItemHeight()` uses neighbor-page cached heights (page±1, ±2 then last) before falling back to screen percentage. `ExtendedImageReaderWidget` wrapped in `SizedBox` with resolved height to prevent scroll jump during rebuild. Loading indicator redesigned for continuous scroll: card width 280px, linear progress bar, compact headline/detail layout.
- **DynamicFormSearchUI Advanced Filters panel**: Added expandable "Advanced Filters" toggle with animated expand/collapse (AnimatedSize + AnimatedSwitcher), active-filter badge count, and smooth chevron rotation — matching the polished UX of `QueryStringSearchUI`. Primary fields (text search, sort) remain always visible; all other fields hide behind the toggle panel.
- **Config `options` upgrade to label-value objects**: `SearchFormFieldConfig.options` now supports both plain strings (`["update"]`) and labeled objects (`[{"name": "Update", "value": "update"}]`). Added `SearchFormOptionConfig` model class with `value`, `name`, and `label` fields. Raw JSON path in `_optionsForField` and `_optionsForStaticField` now reads `"name"` key first, falling back to `"label"`. Typed path updated in `search_form_contract_adapter.dart`.
- **CMS template analysis**: Analyzed 20 source configs, live-verified 11 sites via Playwright. Identified 3 reusable templates (Madara, ZManga, Blogger) — see `output/cms-template-analysis.md`.
- **Config generator MangaThemesia support**: Added `cms_detector.dart` hints for mangareader theme, `listupd`/`bsx` class patterns. Full `mangathemesia` branch in `config_generator.dart` with correct containers, pagination, detail/chapter/reader selectors, genre URLs.
- **Config generator smart probes**: `generate --url` now extracts `defaultLanguage` from `<html lang>`, `iconPath` from `<link rel="icon">`, `brandColor` from `<meta name="theme-color">`.
- **Source health monitor proposal**: New OpenSpec change `source-health-monitor` — per-source HTTP health check (HEAD/GET to baseUrl, 10s timeout, staggered concurrency), green/red/grey dot indicators in settings, aggregate "N/N reachable" summary, manual "Check All" button. Advisory only, no auto-disable.
- **SpyFakku remote tag autocomplete**: Added `tagSource` block to `spyfakku-config.json` with 4,423 tags extracted from hentalk.pw boot data. Tags loaded via `TagDataManager.loadAndCacheTagsFromUrl()` on first autocomplete query. No dedicated API endpoint needed.
- **Multi-select filter support for query-string search UI**: `QueryStringSearchUI` now encodes multi-select filter selections (tag/artist/parody) into the query string (e.g. `-tag:"Lolicon" parody:"Azur Lane"`) so the generic REST adapter sends them via the `q=` parameter.
- **TagDataManager new method**: `loadAndCacheTagsFromUrl(url, source)` loads tags from a remote URL and caches them per-source for subsequent `hasTags()` / `searchTags()` lookups.
- **Ehentai heavy image continuous scroll support**: E-Hentai 10MB+ WebP images no longer auto-kick to singlePage mode. Added `ehentai` to `shouldSkipHeavyImageAutoSwitchForSource`, `_isHeavyPrefetchSource`, `_isHeavyReaderSource`. `AnimatedWebPView` now receives `visiblePageNotifier` in continuous scroll for heavy sources so off-screen thumbnails auto-pause. Added `_evictDistantPages()` call on scroll for heavy sources (±4 window). Works online + offline.
- **MangaFire chapter pagination**: Added page-based pagination fallback in `_nextOffsetPageUrl()` for `meta.page`/`meta.lastPage` response. Config endpoint from `?page=1` to `?language={language}&sort=number&order=asc&limit=20`.
- **MangaDex chapter language filtering**: `fetchChapters()` standalone injects `translatedLanguage[]` when `language` param passed. Detail initial load filters by first `availableTranslatedLanguages` language. Language chips from `available_language` tags.
- **Volume/chapter separation in adapter**: `scanGroup` respected in `fetchChapters()` — skips volumes when `scanGroup='Chapter'` and vice versa.
- **Reader lazy pool expansion**: `ReaderCubit._fetchAndMergePage()` fetches extra pages when prev/next hits boundary. `_ensureChapterInPool()` expands pool when chapter missing. Prev/next stays in same `scanGroup`.
- **General language selection handler**: `onLanguageSelected` works for all sources (not just MangaFire) via `DetailCubit.loadChapterLane()`.
- **ARB `loadMoreChapters` key**: Added to `app_en.arb`, `app_id.arb`, `app_zh.arb` with `{label}` placeholder.
- **Smart query syntax placeholder**: Added `(tag:yuri -tag:futanari language:english)` hint to search input placeholders in nhentai, ehentai, and hitomi configs.
- **MangaFire multi-select filters**: Upgraded MangaFire's search form to use dynamic `dataSources` hitting `/api/filter-options`. The hardcoded select dropdowns for `type` and `status` have been replaced with full multi-select tag pickers (similar to MangaDex). Added pickers for `Genres`, `Themes`, `Demographics`, `Formats`, and `Content Ratings`, allowing complex multi-field filtering directly in the search UI.
- **Domain entity for ReaderSettings**: Created `lib/domain/entities/reader_settings_entity.dart` with pure `ReaderSettings`, `ReadingMode`, `TapDirection`. Data model `ReaderSettingsModel` now extends the entity with JSON serialization only — eliminating the Presentation→Data import for reader settings across 3 files.
- **AppInitializer domain abstraction**: New `lib/domain/services/app_initializer.dart` interface for `initialize()`, `checkCloudflareStatus()`, `bypassCloudflare()`. `RemoteDataSource implements AppInitializer` — SplashBloc no longer imports data layer directly.
- **UserDataRepository search filter methods**: Implemented `saveSearchFilter`, `getLastSearchFilter`, `clearSearchFilter`, `addSearchHistory`, `getSearchHistory`, `clearSearchHistory`, `deleteSearchHistory` in `UserDataRepositoryImpl` — enabling 6 presentation files to drop direct `LocalDataSource` imports.

### 🐛 Fixed

- **Schale Network Image Loading**: Fixed `Bad state: Failed to load` CDN error on reader pages.
  - The `generic_rest_adapter.dart` inadvertently appended a `?w=$quality` query parameter to the CDN image URL.
  - Schale Network's Edge CDN (`erocdn.net`) rejects requests with query parameters (`404 Not Found`).
  - Removed the `?w=` parameter, as Schale already embeds the resolution within the path (e.g. `/1280/`).
  - Added Turnstile Challenge bypass using `showLoginWebView` and injected JavaScript to extract the `cf_clearance` cookie from `localStorage`.
  - Added `_SchaleHttpSource` to intercept image requests and inject the `cf_clearance` cookie and User-Agent headers, preventing 403 Forbidden errors.
- **ViHentai packed JS image URL extraction**: Fixed `_imageUrlRegex` in `ViHentaiPackedJs` — JS-escaped forward slashes (`\/`) in decoded `KuroReader` output caused regex mismatch, falling back to `<img>` tag extraction which grabbed `/imgs/fav2.png` instead of real chapter images. Normalized `\/` → `/` before regex matching. Also aligned `_packedArgsRegex` group 1 to `(.+)` per Tachiyomi reference implementation. 18/18 tests pass.
- **Dynamic Form multiple parameters**: Fixed a bug where multiple dropdowns or fields sharing the same `queryParam` (e.g. `rawParam` in MangaFire for `type` and `sort`) would overwrite each other when restoring the form state. `_setRestoredFieldValue` now properly checks if the restored value actually belongs to the field's available options before assigning it, allowing multiple `rawParam` fields to be selected and handled simultaneously.
- **GenericJSONParser prefix logic**: Fixed an issue where `extractRaw` would not apply a `prefix` or `suffix` if the extracted value was not initially a `String` (e.g., an integer ID). This caused MangaFire volume IDs to miss their `https://mangafire.to/api/volumes/` prefix, leading the app to mistakenly use the chapters endpoint when fetching volume reader images. Non-string values are now converted to strings when a prefix or suffix is provided.
- **MangaFire detail volume tabs**: Fixed an issue where the "Volumes" and "Chapters" tab selector would not appear on MangaFire detail pages. The generic JSON parser skips `fallback` fields if no JSON `selector` is provided, causing `scanGroup` to be null. Switched to using `value` to explicitly hardcode the `scanGroup` for both chapters and volumes, restoring the tab UI. Also restored chapter `date` extraction and removed hardcoded `en` language queries to fetch all available translations.
- **OfflineSearchCubit test**: Fixed `loadMoreContent` test that passed hardcoded `offset: 1` while the cubit tracks its own internal `_dbOffset`. Mock now uses `any(named: 'offset')` with `orderBy`/`descending` params to match the cubit's real call signature.
- **Dynamic form sort retention**: Fixed an issue where selecting a sort option from a Dynamic Form (like in MangaFire or Generic Scraper sources) would be lost and fall back to the default sort when returning to the main screen. The `MainScreenScrollable` no longer strips the `sort` parameter from the raw query string, ensuring the adapter correctly receives and processes the user's explicit sort selection.
- **Duplicate tags and string lists cleanup**: Fixed an issue where generic scraper string fields (like `Artists`) were cached with trailing counts and newlines (e.g. `Shiro Marimo\n1`), causing duplicate UI chips and deduplication failure. Added a regex rule to `hentairead-config.json` to cleanly extract the artist name, and patched `ContentModel._decodeStringList` to strip trailing counts directly from the local SQLite cache so old data is fixed without requiring a pull-to-refresh.
- **Tag resolution slug fallback**: Fixed a bug where clicking older corrupted tags failed to navigate because the missing `tagId` triggered a `navigation cancelled to avoid invalid query` error. `DetailTagQueryResolver` now falls back to generating a slug from the raw `tagName` when `resolvedTagId` is empty.
- **Offline metadata resync for hashed folders**: Full offline resync now rebuilds completed download rows from native `metadata.json` using the real `content_id`/source fields instead of the elegant/hash folder name. This fixes missing offline status detection on cards and detail actions for chapter-based sources like Crotpedia and KomikTap after DB recreation or local filesystem resync.
- **HentaiNexus detail cover + reader stability**: Detail cover scraping now uses `meta[property="og:image"]` instead of guessing from page URLs, so header covers no longer depend on unstable reader-image extensions like `.jpg.thumb.jpg` or `.png.thumb.webp`. The HentaiNexus decrypt/runtime path also now deduplicates page URLs by page key with stable format priority, avoids stale detail cache reuse, and stops static WebP/AVIF pages from being misclassified as heavy animated content that forced the reader out of continuous scroll.
- **ToonCubus reader and label routing**: ToonCubus now treats the detail `Baca Online` block as a real chapter lane, follows the explicit `tooncubus-read.my.id` reader URL before scraping images, uses Blogger cursor pagination from the live pager (`updated-max=...&start=...`) instead of repeating page 1, and routes detail-tag clicks to `/search/label/...` label pages instead of falling back to keyword search.
- **Numeric gallery ID search redirect**: When user types a numeric gallery ID (e.g. `544433`) in DynamicFormSearchUI, the form now redirects directly to `/content/{id}` instead of saving a search filter. Search APIs (nhentai, hentaifox, hentainexus, e-hentai, etc.) do full-text search and return empty results for numeric IDs. Detail endpoint fetches the gallery correctly.
- **ARB key naming violation**: Renamed `ReaderSettingsEntityResetSuccess`/`ReaderSettingsEntityReset`/`ReaderSettingsEntity` to valid camelCase keys (`readerSettingsLabel`, `readerSettingsResetSuccessMsg`, `readerSettingsResetMsg`), fixing build failure.
- **Crotpedia test config**: Added `home` pattern to `_crotpediaRawConfig` test fixture so empty query fallback resolves correctly instead of returning empty results.
- **print() violation in downloads_screen.dart**: Removed debug `print()` inside assert block — semgrep now reports 0 print violations.
- **`SearchFormFieldOption.fromMap` reads `name` key**: Canonical config bridge now reads `"name"` as label fallback (`displayLabel` → `label` → `name`). Fixes chip label display for configs using `{"name": "...", "value": "..."}` format.
- **Field restore cross-contamination fix**: When restoring saved filter raw query, values are only restored to fields whose `valuePrefix` matches (e.g. `includeTag` values with prefix `tag:` don't leak to `excludeTag`/`artist`/`parody`). Added `joinMode: space` to spyfakku q-fields for correct `_restoreJoinedParamGroup` routing.
- **Chip value double-prefix fix**: `_setRestoredFieldValue` now strips prefix/suffix from restored values using `_extractFieldCoreFromToken`, preventing `_formatFieldValue` from re-adding the prefix and producing `tag:"tag:Blowjob"`.
- **`_selectLanguage` setState fix**: Chips update immediately instead of waiting for async fetch.
- **DynamicFormSearchUI picker restore fix**: Fixed a bug where picker fields using `valuePrefix` (e.g. MangaFire's `genres_in[]=`) would fail to restore their selected state from a saved filter, causing them to either lose selection or duplicate dummy chips across fields that share the same `queryParam` (e.g. `rawParam`).
- **gitleaks config**: Created `.gitleaks.toml` to exclude documentation fixtures and build artifacts — 45 false-positive leaks reduced to 0.

### 🔧 Changed & Refactored

- **State management cleanup**: Replaced `ReaderInitial`/`ReaderLoading`/`ReaderLoaded`/`ReaderError` subclass pattern with `ReaderStatus` enum + single `ReaderState`. Removed `_undefined` sentinel `copyWith` — replaced with 7 focused copy methods (`copyWithPage`, `copyWithUI`, `copyWithContent`, `copyWithMessage`, `copyWithMode`, `copyWithTimer`, `copyWithOffline`). Reduced `Equatable.props` — `content?.id` instead of full object, removed `readingTimer`/`message`/`isOfflineMode` from equality comparison.
- **BlocListener prefetch scoped to CS only**: Removed redundant `_prefetchImages` call for singlePage/verticalPage modes — ExtendedImage handles its own caching via PageView item builder.
- **Rapid non-CS page sync**: Detects consecutive taps faster than 200ms and skips `animateToPage` — uses `jumpToPage` directly.
- **Removed stale eviction fields**: `_lastEvictedPage`/`_evictionWindowPages` replaced by budget-based eviction.
- **Removed `_resolveContinuousFallbackItemHeight`**: Replaced by `_resolveAverageItemHeight` + cached-heights scan.
- **Cursor pagination DRY**: Extracted duplicate 12-line cursor priming block (copy-pasted between `search()` and `_searchRaw()`) into single `_tryPrimeCursorPagination()` helper. Removed redundant `_hasCursorPagination()` method. Added `_maxPrimePages = 10` guard to prevent runaway serial HTTP requests. Net −63 lines, +1 import.
- **Clean Architecture violations (Path A)**: Moved `ReaderSettings`, `ReadingMode`, `TapDirection` from `data/models/` to `domain/entities/`. Updated `ReaderSettingsRepository` interface + impl. Updated 3 presentation files + 2 test files to import from domain.
- **Clean Architecture violations (Path B)**: Updated `search_bloc.dart`, `content_bloc.dart`, `main_screen_scrollable.dart`, `query_string_search_ui.dart`, `form_based_search_ui.dart`, `dynamic_form_search_ui.dart` to use `UserDataRepository`/`TagRepository` instead of direct `LocalDataSource`/`TagDataSource` imports. Updated `service_locator.dart` DI registration.
- **CLAUDE.md + AGENTS.md**: Added FVM prefix to all commands, new `/security-review` and `/review` commands, added gitleaks + typos-cli to search tools section, added hyphen to section headers, removed ast-grep references.

### 🏗️ ManhwaRead Source Config

- **Full config rewrite**: `informations/configs/manhwaread-config.json` rewritten from v2 compact to full format with `urlPatterns`, `selectors`, pagination, and `chapterDataScript` reader mode.
- **XHR Proxy reader**: New `chapterDataScript` reader mode extracts base64-encoded `chapterData` script variable → builds direct CDN URLs (`manread.xyz/{mangaId}/{chapterId}/mr_{page}.jpg`). Base64 only for metadata transport (1-2KB), images streamed direct from CDN.
- **`"self"` pseudo-selector**: `_extractElementFields` handler reads attributes/text from the container element directly (bypasses `querySelectorAll` limitation in `html` Dart package). Supports `regex` + `transform` chains.
- **Prefix-based tag routing**: `tag:`, `author:`, `artist:`, `publisher:`, `genre:` prefixes map to `tagSearch`/`authorSearch`/`artistSearch`/`publisherSearch`/`genreSearch` URL patterns — supports `{type}/{value}` routing for detail-page tag clicks.
- **Typed tag injection for author/artist/publisher**: `GenericContentMapper.toDetail()` now injects author, artist, and publisher as typed `Tag` objects (`type:"author"`, `type:"artist"`, `type:"publisher"`) so they appear as tappable chips on detail screens.
- **Tag count strip**: Author/artist/publisher selectors use regex `^(.*?)\s+\d+$` to strip trailing count (`Hwalhwasan\n7` → `Hwalhwasan`). Tags use `^(.*?)\s+[\d.]+K?$` for same purpose.
- **Generic html reader padding fix**: `_extractChapterDataScriptImageUrls` now pads base64 input to multiple of 4 (`padRight`) before decoding, fixing `Invalid length` errors on unpadded base64 from `chapterData` script variable.

### 🗑️ Removed

- **kuron_ads package**: Empty shell (no `lib/`, 0 Dart files, unreferenced) — deleted.
- **ast-grep config artifacts**: Removed `sgconfig.yml` + `ast-grep-rules/` directory from project root.
- **flutter_01.png**: Stray screenshot deleted.
- **Native DNS roll-out**: Promoted native Android DoH as canonical managed DNS path. Removed Dart-side DnsResolver from DI. Added device Private DNS diagnostics (ConnectivityManager API 29+), system DNS settings launch with layered fallback intent routing, and settings UI showing device-level Private DNS status with guidance text.
- **Chapter load more (MangaDex + MangaFire)**: Bottom sheet `_loadMoreChapters()` uses `page` (MangaFire) / `offset` (MangaDex) via `ContentRepository`. All hardcoded Dio/Dart calls removed.
- **Language emoji flags**: Replaced SVG files with Unicode emoji flags across all card widgets. 60 language entries in `assets/configs/languages.json`. Removed `flagFile`/`flagAssetPath`/`flutter_svg` dependency.
- **Deprecated legacy search UI removed**: Deleted `query_string_search_ui.dart` and `form_based_search_ui.dart`. `SearchScreen` hardwired to `DynamicFormSearchUI` unconditionally. Net -65KB, -3 imports, -3 routing methods (195->128 lines).

### 🧪 Tests

- **DoujinDesu tests disabled**: Wrapped in `_doujindesuTests()` function while source is down — re-enable by calling it.
- **Crotpedia test fixed**: Added mock for `home` URL fallback route.
- **ReaderSettings test alignment**: Updated 2 test files (`reader_cubit_hentairead_test`, `extended_image_reader_widget_test`) to use domain entity import.
- **Full test suite**: 73/73 passer (generic_scraper), 13/13 (ToonCubus + HentaiRead), 3/3 (ToonCubus config).

---

## [0.9.22+32] - 2026-06-27

### ✨ Highlights

- **Offline ZIP Import Polish**: Import notifications no longer appear prematurely if the file picker is cancelled, and bulk ZIP extractions now display progression indices (e.g., `[1/3]`) in the notification.
- **Core Upgrades & Cleanup**: Upgraded `flutter_local_notifications` to v22.0.1 (fixing breaking API changes) and purged deprecated UI packages (`shimmer`, `flutter_spinkit`, `pull_to_refresh`) in favor of native/local equivalents like `KuronShimmer`.
- **Tag & Offline Card Revamp**: `content_by_tag` now reuses the stronger home-card visual treatment, and offline library cards were refreshed to match with clearer offline/read badges plus safer bottom spacing near the last row.

---

## [0.9.21+31] - 2026-06-25

### ✨ Highlights

- **Home Card Status Borders**: Main cards now show read, offline, or combined read+offline borders with matching cover badges.
- **Theme-Aware UI Cleanup**: Fixed lingering hardcoded text/color mismatches across home, about, search, and bottom-sheet surfaces.
- **Cover Badge Polish**: Content covers now surface read/offline state directly on the image for quicker scanability.

#### 🏗️ Kuron Config Generator (Developer Tooling)
- **Interactive CLI Wizard**: New `packages/kuron_config_generator` with guided question flow for source identity, mode (REST/scraper), features, endpoints, and headers. Generates valid Source Config v2 JSON without manual writing.
- **URL-Assisted HTML Discovery**: `generate --url` probes any manga site, detects CMS (Madara/WordPress/custom), infers selectors for list/detail/chapters/reader, and produces a draft scraper config. Recognizes Cloudflare blocks and adds bypass annotations.
- **URL-Assisted API Discovery**: `generate --url` against JSON endpoints auto-detects response structure (arrays, `data[]`, `results[]`, or single detail objects), pagination hints, and outputs a REST API config with inferred endpoints.
- **Source Config Validator Integration**: Generated configs can be immediately validated with `kuron_config_validate` for compatibility status.
- **27 Unit Tests**: Coverage for wizard flow, CMS detection (Madara/WordPress/custom), API inference (array/map/detail patterns), probe response classification, and end-to-end smoke tests.

#### 🔥 MangaFire Integration & Deferred Chapter Lanes
- **MangaFire Source Support**: Added MangaFire with config-driven browse/detail parsing, VRF-backed search and reader capture, AJAX chapter lane support, and native image descrambling for scrambled pages.
- **Lazy Chapter Lane Loading**: MangaFire detail now prioritizes the default chapter lane on first load, keeps other language and volume lanes visible as selectable chips, and fetches those lanes only when the user activates them.
- **Related/Tag Detail Polish**: MangaFire detail now hides empty related sections, falls back to a simple list when related covers are missing, and keeps internal lane metadata out of the public tag UI.

#### 🧭 Chapter Language Tabs & MangaDex Paging
- **Tabbed Chapter Lanes**: Detail pages now group multi-language chapters into explicit lanes/chips, keep the selected lane stable across reader launches, and preserve reader same-language navigation with shared language normalization.
- **Scoped Chapter Browsing**: `View all chapters` now opens on the active lane, MangaDex detail fetches stop at the first chapter page by default, and the bottom sheet loads more chapters per selected language instead of pulling the entire feed at once.
- **Chapter Preview Polish**: The detail chapter preview section now uses a lighter container, compact language chips, slimmer rows, and clearer read/download actions for better scanability.

#### 🔎 Search Runtime Autowiring
- **Canonical Search Bridge**: Search runtime wiring now routes canonical form-backed configs into the dynamic search UI while keeping legacy configs available for compatibility.
- **Safer Search UX**: Picker-backed filters, query construction, and config-driven search behavior are preserved through the runtime bridge so search screens can render the right controls without duplicate field logic.

#### 🎨 Offline Library UI Polish
- **Ganteng UI Updates**: Improved Offline Content sorting/filter UI with a Glowing Gradient floating action button, modern AnimatedContainer filter chips, and pill-shaped TabBar ripples.
- **Smart FAB Auto-Hide**: Fixed FAB auto-hide behavior during scroll by implementing a `NotificationListener<ScrollUpdateNotification>`.
- **Filter State Stability**: Fixed filter state anomaly by reading `offline_selected_source_filter` from `SharedPreferences` during loading states to prevent UI flickering back to the "All" tab.
- **Advanced File Path Utility**: Added file path display in the offline long-press bottom sheet with "Copy Path" and "Open in Explorer" utilities.
- **Chapter Card Redesign**: Redesigned chapter list cards in the detail screen to be more premium with outline borders, icons, and badges.
- **Grouped Offline Metadata**: Offline grouped items now aggregate per-chapter DB file sizes, show available chapter counts instead of misleading single-item size, and keep multi-path information available for inspection.
- **Info-Only Offline Group Sheet**: Offline library long-press sheet now focuses on information only; read, delete, and PDF conversion actions live in `OfflineSeriesDetailScreen`.
- **Offline Detail Actions Fix**: Fixed offline detail delete/PDF/read flow by using the shared offline search cubit, refreshing local detail items after deletion, and keeping progress state in sync after returning from reader.
- **Offline Duplicate Chapter Fix**: Offline series detail now collapses duplicate chapter rows that point to the same source/title/local path, so stale duplicate DB IDs no longer inflate the visible chapter count.
- **Offline Content Body Dedupe**: `OfflineContentBody` now renders the deduped chapter set directly, so the grid card, chapter badge, and long-press info sheet all agree on the same count.

#### 📖 Reader Interaction & Progress
- **Offline Progress Flush**: Reader now force-saves offline reading progress into `reader_positions` before dispose, so offline library and detail progress update without requiring an app restart.
- **Animated Image Tap Zones**: Reader tap zones now work over native/animated image surfaces, restoring left/right next/previous navigation and center UI toggling behavior.
- **Draggable Chrome Toggle**: Added a draggable mini floating control to show/hide reader header/footer, clamped to the visible screen area.

#### 📥 Download Storage & Permissions
- **Custom Directory Permission Flow**: `DownloadsScreen` now treats `StorageSettings.custom_storage_root` as the download source of truth and no longer requires full storage permission when a custom directory is configured.
- **Storage Setup Prompt**: When no custom download directory is set, downloads now prompt the user to open Settings instead of requesting broad storage access.
- **PDF Conversion Permission Scope**: PDF conversion from downloads now skips storage permission when the custom download root is available and only requests notification permission when needed.

#### 🎨 Theme Polish
- **Animated Dice Theme Color**: `AnimatedDiceWidget` icon/painter color now follows `IconTheme` and the active app theme.
- **Search & Filter Chip Contrast**: Improved selected chip readability in light/dark mode for dynamic search select/checkbox fields, MangaDex include/exclude tag pickers, `FilterDataScreen`, and selected filter summaries. Include states now use a readable green palette and exclude states use a readable red palette.
- **Canonical Checkbox URL Loading**: Dynamic search checkbox fields now preserve `loadFromTags`/`tagType`/`tagSourceUrl` through the canonical contract bridge and can load tag options from remote URLs with loading and error feedback.
- **MangaDex search language filters**: Added `originalLanguage[]` and `availableTranslatedLanguage[]` multi-picker fields to `mangadex-config.json` searchForm with 62 language options via static `dataSources.languages` block. Proposed but not implemented: `mangadex-search-language-to-detail` — pass selected languages from search to detail page for auto-filtering chapters.
- **Crotpedia Search Dedupe**: Removed the redundant overlapping search input for Crotpedia by deduplicating form-backed query fields, so the UI now shows a single source-of-truth search field while preserving the `title` query param.
- **Crotpedia Genre Direct Source**: Genre chips now load from the explicit remote tag URL declared in `crotpedia-config.json`, removing the dependency on the legacy tag sync manifest for this screen.
- **Search Config Reload Action**: Added a Search screen reload button that force-refreshes the source config from `configUrl` and remounts the search widget so updated fields can appear without reinstalling the app.

#### 🚦 Source Rate-Limit Hardening
- **Config-Driven Runtime Limits**: Generic source pipeline now reads `network.rateLimit` config and applies request throttling (`requestsPerSecond`/`requestsPerMinute`, `maxConcurrentRequests`, and delay controls) across REST and scraper adapters.
- **Adaptive Cooldown on 429**: `RequestRateManager` now honors source config for cooldown duration and active state, and `RemoteDataSource` uses the manager cooldown path instead of fixed hardcoded timing.
- **Cooldown Behavior Safety**: Nhentai client wait flow now enforces cooldown checks in a loop and surfaces explicit rate-limit failures when API calls are attempted during active cooldown.
- **Test Compatibility Fix**: Updated secure storage test overrides to use `AppleOptions` so auth client tests remain compatible with current `flutter_secure_storage` API changes.

#### 🧩 Source Config Baseline
- Added baseline `network.rateLimit` blocks (`enabled`, `requestsPerSecond`, `maxConcurrentRequests`) for multiple source configs under `informations/configs` for safer default request pacing.

### 🐛 Bug Fixes & UX
- **MangaFire Tag Routing**: Fixed an issue where tapping Author or Magazine tags on MangaFire detail pages triggered a generic keyword search instead of navigating to the specific author/magazine routes.

---

## [0.9.20+30] - 2026-06-01

### ✨ Highlights

#### 🧩 Config Runtime & Source Adapter Hardening
- **Endpoint Schema Compatibility**: Updated `ApiConfig`, `GenericHttpSource`, and `GenericRestAdapter` to support the newer `api.endpoints` map structure and extension mapping flow.
- **Template URL Generation**: Added config-driven URL generation for search and browse paths from remote templates.
- **REST Adapter Reliability**: Improved pagination logic, tag query resolution, language defaults, sorting/detail URL generation, and rating sort mapping.
- **Komikcast REST Stability**: Completed Komikcast REST schema hardening and related integration coverage.
- **Scraper Pagination Improvements**: Enhanced `GenericScraperAdapter` pagination/template handling and improved parser error handling for invalid `--dir` usage.

#### 📖 Reader & UX
- **Tap Direction Control**: Added reader tap direction setting with localized labels and descriptions.
- **Zoom Toggle**: Added reader zoom toggle setting for better per-device readability preferences.
- **Page Estimation Refactor**: Refined reader page estimation logic for improved accuracy and smoother behavior.
- **Heavy Source Performance**: Optimized `ListView` caching for heavy image sources to reduce offscreen rebuild cost.
- **Settings Layout Polish**: Improved settings layout constraints for better usability on varied screen sizes.

#### 🎨 Visual & Localization
- **Tag Color Palette Revamp**: Implemented theme-aware tag color resolution and tuned dark-mode colors to more muted tones for readability.
- **Localization Updates**: Clarified blacklist descriptions across locales.

#### 🔌 Source Capability Expansion
- **DoujinDesuV2 Runtime Support**: Added category routing and AJAX reader support for DoujinDesuV2 integration.

#### 🛠 Build, Dependencies & Docs
- **Android Build Compatibility**: Updated Gradle/Kotlin-related configuration and fixed Android build compilation issues.
- **Dependency Refresh**: Updated `flutter_secure_storage` and related dependency lockfiles.
- **Documentation & Assets**: Added Indonesian/Chinese configuration guides, refreshed screenshots, cleaned README links, and corrected architecture-specific binary size notes.

## [0.9.19+29] - 2026-05-24

### ✨ Highlights

#### 🖼 AVIF Reader Conversion Pipeline
- **Auto AVIF -> WebP Conversion**: Added native conversion path for problematic tall animated AVIF (`avis`, height > 4096) so reader can route converted output into native animated rendering.
- **Offline In-Place Conversion**: Local/offline chapter pages now support in-place AVIF replacement to `.webp`, including metadata rewrite and offline cache invalidation.
- **Reader Loading UX**: Improved loading copy during native conversion with dedicated localized message for conversion state (`id/en/zh`).

#### 🛡 Release Stability Hardening
- **FFmpeg Runtime Guard**: Hardened native converter path to catch JNI/runtime failures from FFmpegKit in release and degrade gracefully (soft-fail) instead of crashing process.
- **R8/ProGuard Consumer Rules**: Added plugin-level consumer ProGuard rules in `kuron_native` for FFmpeg JNI classes and native method preservation.
- **Build Script Cleanup**: Removed hardcoded universal APK size text in `build_optimized.sh`; output now reports dynamic reference size or `N/A` when universal APK is not generated.

#### 📝 Documentation
- **Kuron Native README**: Added Android release integration guide for R8/ProGuard + FFmpegKit setup and verification steps.

## [0.9.18+28] - 2026-05-16

### ✨ Highlights

#### 🧭 Hentai Cosplay Scraper Reliability
- **Raw Search URL Fix**: Fixed duplicate raw query appending (`?query=...`) when query/tag already resolved in path templates.
- **Primary Section Filtering**: Added config-driven section filtering so only `Search Results`/`New Images` blocks are parsed.
- **Pagination Accuracy**: Added config-based `pagination.last` support and improved total-page fallback extraction.
- **ID Fallback Config**: Added `idFallbackSelectors` in source config to avoid hardcoded list-item fallback selectors.
- **List Parsing Robustness**: Improved list mapping resilience and diagnostics for empty-list cases.

---

## [0.9.18+27] - 2026-05-10

### ✨ Highlights

#### 📦 DoujinDesuV2 Integration
- **New Source**: Added DoujinDesuV2 API integration with full search, detail, and reader support.
- **Tag Search Fix**: Fixed tag search endpoint and image extraction bug.

#### 🚀 Source Expansion
- **6 New Config-Driven Sources**: Integrated Tachiyomi-style external sources via configuration.
- **Komiku Fix**: Fixed issues with Komiku source implementation.

#### 🛠 Dependency Updates
- **Deprecated Packages Removal**: Cleaned up deprecated packages for better performance.

#### 🎨 UI/UX Improvements
- **Icon Updates**: Replaced Frame.png with logo_app.png across the application for consistent branding.
- **Tag Visibility Fix**: Adjusted tag border opacity from `0.5` to `0.8` on detail screen for better contrast.
- **Tag Color Handling**: Fixed "other" tag case to use `colorScheme.outline` for dark mode.
- **Theme Refactor**: Refactored color constants to use AppColors in ThemeCubit and ThemeState.

#### 🌐 Localization
- **Empty State Suggestions**: Enhanced empty state suggestions with localized keys for better i18n support.

#### 📥 Download & Offline
- **Range Download**: Implemented range download with original page numbering and metadata preservation.
- **Offline Content Enhancement**: Improved metadata handling by removing repaired pages from failed_pages.
- **Failed Page Placeholders**: Enhanced offline reader with failed-page placeholders and cache invalidation.

#### 📖 Reader Improvements
- **Image Repair Handling**: Enhanced image repair handling with source page fallback options.
- **Reader Routing**: Improved reader routing and download management with new route extra handling.

#### 🏷️ Tag & Metadata
- **Uploader Tag**: Added uploader tag extraction and enhanced tag parsing for E-Hentai.
- **Namespace-Typed Tags**: Added namespace-typed tags and uploader tag injection for generic scraper.

#### 🧩 Architecture
- **Code Refactor**: Refactored code structure for improved readability and maintainability.
- **HTTP Client Fix**: Improved error handling for malformed Set-Cookie headers.
- **WebView Session**: Prevented duplicate CookieManager interceptors in Dio.
- **Parameter Merging**: Enhanced generic scraper parameter merging logic for clarity.

---

## [0.9.17+26] - 2026-04-19

### ✨ Highlights

#### 💬 Nhentai Comments & Auth Polish
- **Submit Comments**: Logged-in nhentai users can now post comments directly from gallery detail pages with inline validation, CAPTCHA fallback, and immediate prepend on success.
- **Auth User-Agent**: Standardized authenticated nhentai requests to `Kuron/<version> (+https://github.com/shirokun20/nhasixapp)` across the config-driven auth and comment flow.

#### 🖼 Reader & Download Reliability
- **Animated WebP Visibility Control**: Fixed the offline/native animated reader so off-screen pages pause correctly instead of continuing to play after the page is no longer current.
- **Original File Extension Preservation**: E-Hentai downloads now save pages using the detected real image format (`.webp`, `.png`, `.gif`, etc.) instead of forcing `.jpg`, improving offline animated-WebP support.
- **Legacy Detection Hardening**: The reader now sniffs local file bytes so older misnamed animated WebP downloads can still route to the native animated renderer.

#### 🛡 Privacy
- **Recent Apps Privacy Overlay**: Added a root-level blur + scrim overlay when the app transitions to background-facing lifecycle states.
- **Android 13+ Native Fallback**: Added a Recents-specific native fallback plus privacy-safe window background to make the recent-apps preview more reliable on modern Android.

### 🩹 Stability & UX
- **Continuous Scroll Cache Regression**: Restored selective image retention so normal non-animated pages recycle properly again in continuous scroll.
- **Native Loader Feedback**: Improved animated WebP native thumbnail preparation so cached files can still show meaningful loading progress.
- **Documentation Sync**: Updated README and FAQ documentation to reflect comment posting and recent-apps privacy behavior.

---


## [0.9.16+25] - 2026-04-12

### ✨ Highlights

#### 📦 MangaDex Integration
- **MangaDex Support**: Added initial support for MangaDex with partial API integration and supporting assets.
- **OpenAPI Config**: Configured `mangadex-config.json` with fallback mechanisms and local cache support.

#### ⭐ Local Collections & Favorites
- **Categorized Collections**: Introduced local collection categories for better organization of favorite series.
- **Management Tools**: Enhanced favorites management including search and deduplication improvements.

#### 📖 Reader Optimizations
- **Smart History Tracking**: Fixed a critical bug where reading progress could reset when navigating back. Introduced precise page tracking (`_lastTrackedPage`) independent of the UI state.
- **Asynchronous Navigation**: Refactored `goToReader` to return a `Future`, enabling better synchronization with reading history updates.

#### 🛠 E-Hentai Sync & Auth
- **Auth UI Cleanup**: Temporarily disabled the incompatible token-based login UI for E-Hentai to avoid user confusion.
- **Config Sync**: Harmonized config keys with the internal `GenericHttpSource` implementation.

### 🩹 Bug Fixes & UX
- **Blacklist Fixes**: Resolved regressions in the blacklist picker's "clear all" functionality.
- **Tag Metadata**: Improved search filters by including detailed tag metadata.

---

## [0.9.15+24] - 2026-04-03

### 🎉 QoL Enhancements — Issue #32

#### 🔐 Nhentai Login & Session Auth
- **Config-Driven Auth**: Added `SourceAuthService`, `SourceAuthCubit`, and `SourceLoginPage` — fully config-driven, no source hardcoding in UI.
- **CAPTCHA Solver (Native)**: Migrated CAPTCHA flow from embedded WebView page to `kuron_native` Android WebView activity (`CaptchaWebViewActivity`) with JS bridge token/error callbacks and status-bar-safe insets.
- **PoW Login Support**: nhentai-config now declares `powAction=login` + full auth endpoint mapping for PoW → CAPTCHA → session persist flow.
- **Route**: Generic `/source-login?source={id}` route and drawer entry appear automatically for any auth-capable config source.

#### ⭐ Online Favorites
- **2-Tab Favorites Screen**: New Offline / Online tab layout; online tab is driven by config capabilities (no source hardcode).
- **Online Favorite Actions**: Add, remove, and check favorite status via config-declared `auth.endpoints.galleryFavorite` template — with paginated online list support (`page` + `q` query).
- **Detail Screen**: Tap favorite heart to choose target — **Offline / Online / Both** — when source supports online write and user has an active session.
- **Resilience**: Auto-retry with bounded attempts + localized friendly error messages for transient network failures.

#### 🗂 Tag Blacklist (Offline + Online)
- **Settings Blacklist Manager**: Modern bottom-sheet editor with chip previews, multi-entry parsing, and nhentai login shortcut.
- **Persistent Local Rules**: `blacklistedTags` now persisted via `PreferencesService` + `SettingsCubit`; rules survive app restarts and work fully offline.
- **Online Sync (nhentai)**: Config-driven `TagBlacklistService` fetches nhentai `/api/v2/blacklist/ids` and merges with local rules for blur matching in feeds.
- **Blur Overlays Applied**: `MainGridCard`, `MainFeaturedCard`, `ContentCard`, `FeaturedContentCard`, offline library cards, and tag-browse result screen.
- **Detail Screen Banner**: Indicator banner when current gallery matches merged blacklist rules.
- **Picker Fix**: `Clear All` + `Apply` now correctly persists empty selection; results replace prior entries instead of appending stale metadata.

#### 🎲 Random Gallery
- **Random Button**: Tapping Random opens a loading dialog, fetches a random gallery from the configured source, and navigates directly to the Detail screen on success.
- **Unavailability Handling**: Clear localized message when the active source does not support random gallery.

#### 🧭 Gesture Navigation
- **Drawer Edge Drag**: Configurable edge drag width to open the navigation drawer with a swipe.
- **Haptic Feedback**: Tactile response on drawer open/close gestures.

#### ⚙️ Centralized Settings
- **Settings Hub**: All download and storage settings consolidated into the main Settings screen.
- **Download Settings Removed from Downloads Screen**: Storage path, download limits, and related options now live exclusively in Settings.
- **ZIP Import Improvements**: Native ZIP extraction with real-time progress dialog and improved large-file handling.

#### 🔍 Native Explorer (Advanced Search)
- **Dynamic Tag Browsing**: API-driven tag explorer with categorized browsing, search, and inline tag detail cards.
- **Tag Detail Screen**: Full tag info with gallery count, related gallery list, and tag-scoped navigation.
- **Tag API v2 Infrastructure**: Clean Architecture tag data source and use case layer for tag queries.

#### ♻️ Refactor
- **Source Config Auth Block**: `assets/configs/nhentai-config.json` now declares auth + blacklist feature flags and all endpoint templates.
- **CAPTCHA Solver Page**: Removed direct `webview_flutter` dependency; all CAPTCHA solving goes through `KuronNative.instance.showCaptchaWebView`.

> ⚠️ **Note**: Sources other than nhentai (E-Hentai, HentaiNexus, Hitomi, etc.) are **premium / advanced sources** requiring manual installation via Settings → Sources → Add via Link or Import ZIP.

---

## [0.9.14+23] - 2026-03-31

### 🔧 Build Update (Build #23)

#### ✨ Enhancement
- **Reader Experience**: Image height caching for instant page render without relayout; floating page indicator for quick navigation awareness.

#### 🐛 Bug Fixes
- **Offline Page**: Prevent duplicate items for externally imported content.
- **ZIP Import**: Calculate and persist `fileSize` when importing ZIP archives.
- **Offline Metadata**: Auto-generate `metadata.json` for manually imported offline content; fixes rendering errors on doujin import.
- **Lint**: Resolve lint errors introduced after ZIP import migration.

#### ♻️ Refactor
- **ZIP Import Handler**: Migrated from `MainActivity` to `kuron_native` plugin for cleaner native boundary separation.
- **ImportZipUseCase**: Improved code readability and formatting.

#### 📝 Docs
- Added comprehensive ZIP Import feature guide (`ZIP_IMPORT_GUIDE.md`).

---

## [0.9.14] - 2026-03-28

### 🎉 Phase 6 Complete: Multi-Provider Special Adapters
- **E-Hentai Source Added**:
  - Full E-Hentai gallery support with per-page reader image extraction
  - E-Hentai session adapter with igneous cookie verification and content warning bypass
  - Dynamic search form with token-based pagination
  - All smoke tests passing (Search→Detail→Reader validated)
- **HentaiNexus Source Added**:
  - HentaiNexus decryption adapter with Base64 → XOR stream decryption
  - Full image URL decryption pipeline for reader support
  - Gate A validation passed on live samples
  - All smoke tests passing (Search→Detail→Reader validated)
- **Hitomi Fallback Support Added**:
  - Hitomi source with fallback-safe registration (full protocol deferred due to gg.js volatility)
  - All smoke tests passing (Search→Detail→Reader via fallback mode validated)
- **Architecture Improvements**:
  - Added adapter override hook in GenericHttpSource for provider-specific adapters
  - Enhanced factory pattern across source resolvers for extensibility
  - All configs staged in manifest-driven `app/config/` layer

### ✅ Verification
- All Phase 6 tasks complete (10/10)
- Test coverage: 8 EHentai + 2 HentaiNexus tests passing
- flutter analyze: No issues found
- Smoke tests: All 3 providers (E-Hentai, HentaiNexus, Hitomi) validated

### 📊 Project Milestone
- **Multi-Provider Integration**: 100% complete (Phase 0-6)
- **Total projects completed**: 12/12 from onprogress → success-plan
- **Ready for**: Production rollout

---

## [0.9.13] - 2026-03-16

### 🚀 New Features
- **MangaDex Expansion**:
  - Added full MangaDex source support with language-aware gallery/chapter retrieval
  - Added original language and available translation metadata in API responses
  - Added chapter pagination support and integration tests for chapter fetch flow
- **Search UX Upgrade**:
  - Added included/excluded tag filtering with multi-select and combined picker support
  - Improved dynamic tag loading, endpoint sorting, and query mapping for search forms
  - Added raw query parameter support for advanced search scenarios
- **Metadata & Detail Enrichment**:
  - Added configurable tag-relations mapping to enrich tags and artists in detail pages
  - Improved detail field label routing and multi-candidate tag resolution
- **HentaiFox Support Improvements**:
  - Added API-first comments handling with CSRF/session fallback support
  - Added favorites/comments integration and robust full-resolution image fallback handling
  - Added upload date extraction and relative date parsing improvements

### 🛠 Fixes
- **Reader Navigation Stability**:
  - Fixed chapter navigation language and reading direction handling in reader settings
  - Fixed chapter list presentation to show chapter index consistently in detail view
  - Added fallback chapter title (`Oneshot`) for empty chapter title fields
- **Search Robustness**:
  - Prevented modal invocation when widget is unmounted to avoid runtime errors
  - Improved picker error handling, loading-state flow, and cache invalidation requirement handling

### 🛠 Improvements
- **Architecture & Source Management**:
  - Removed KomikTap dependency and refactored URL generation to use `SourceUrlResolver`
  - Refactored content URL building to prioritize config-driven URLs while keeping backward compatibility
  - Enhanced generic adapter query-rule support for multi-value parameters
- **Data & Performance**:
  - Added batch loading for completed downloads from local database
  - Improved chapter retrieval fallback logic and chapter ordering detection

### 🔧 Technical
- Updated `pubspec.yaml` to version `0.9.13+21`
- Updated MangaDex config versions through `1.1.4` with related manifest metadata updates

---

## [0.9.12] - 2026-02-15

### 🚀 New Features
- **Enhanced Chapter Reading Experience**:
  - End-of-chapter overlay with "Next Chapter" / "Back to Detail" options
  - Chapter navigation support (Next/Previous chapter buttons)
  - Integrated history tracking for each chapter
  - Chapter selector dropdown in reader settings
  - Support for chapter-based content (Crotpedia, Komiktap)
- **Improved Image Loading**:
  - Replaced `CachedNetworkImage` with `ProgressiveImageWidget` for better static GIF support
  - Source-specific HTTP headers passed to image loading widgets
  - Enhanced compatibility with various content sources
- **Auto-Hide UI**:
  - Reader UI (top/bottom bars) auto-hides and auto-shows on scroll
  - Improved reading experience for immersive content consumption

### 🛠 Fixes
- **Navigation Page Accessibility**:
  - Fixed PageView onPageChanged to report actual page number (35) instead of clamped (34)
  - Fixed nextPage() and updateCurrentPageFromSwipe() to allow pageCount+1 when navigation is enabled
  - UI now displays "Chapter Complete" (bold, primary color) instead of "Page 35 of 34"
  - UI now displays "100%" instead of "103%" overflow
  - Progress bar shows 100% instead of overflow
  - Navigation page accessible via both swipe AND tap "Next" button
  - Only enabled in online mode with content.imageUrls.isNotEmpty
- **Continuous Scroll Enhancement**:
  - Enhanced page detection accuracy using viewport center calculation
  - Adaptive item height calculation based on actual maxScrollExtent
  - Fixed false page saves during programmatic scroll operations
  - Better handling of webtoon (tall images) vs manga (normal images)

### 🛠 Improvements
- **Database**:
  - Database v11: Added chapter support to history table (chapter_id, chapter_index, chapter_title)
  - Database v12: Added parent_id to history for series/parent content tracking
- **History Tracking**:
  - Chapter-level read status tracking
  - Creative read indicators in chapter list:
    - Color-coded chapter badges (tertiary=completed, primary=in-progress)
    - Circular progress ring on chapter number
    - "Done" trophy badge for completed chapters
    - Percentage badge with mini progress for in-progress chapters
  - Auto-scroll to last read chapter when opening from history
- **Search**:
  - Search highlighting for Doujin List, Favorites, and Offline Downloads
  - Title-based search enabled in Favorites

### 🔧 Technical
- Updated `pubspec.yaml` to version `0.9.12+20`
- Added OpenCode configuration and skill definitions
- Modernized Crotpedia UI with Genre List, Doujin List (A-Z index), and Project Request screens

---

## [0.9.11] - 2026-02-11

### 🚀 New Features
- **View Comments**:
  - Added ability to view comments on gallery detail pages.
  - Integration with **NHentai JSON API** for reliable comment data.
  - Robust handling of avatar URLs and comment formatting (Markdown).
  - Modern, card-based UI optimized for readability in both Light and Dark modes.
- **Search Highlighting**:
  - Implemented search term highlighting for **Favorites**, **Offline Downloads**, and **Doujin List**.
  - Improved search experience with visual feedback on matching text.
- **Favorites Enhancement**:
  - Added ability to search favorites by **Title** (previously only ID).

### 🛠 Fixes
- **Favorites Bug Fix**: 
  - Fixed issue where items from certain sources (KomikTap, Crotpedia) displayed overflowing IDs and missing titles.
  - Implemented database migration (v10) to persist titles locally, ensuring data reliability.
  - Fixed UI layout overflow in Favorites cards for long IDs.

### 🛠 Improvements
- **Network Stability**:
  - Implemented `NativeAdapter` for Dio HTTP client to bypass Cloudflare TLS fingerprinting issues (`Connection reset by peer`).
  - Improved resilience of API requests and scraping fallbacks.
- **Architecture**:
  - Refactored `Comment` entity to `kuron_core` for better modularity across packages.
  - Cleaned up legacy scraping code in favor of API-first approach for comments.

### 🔧 Technical
- Updated `pubspec.yaml` to version `0.9.11+19`.
- Added unit tests for API model parsing and comment mapping.
- Enhanced error logging for network requests.

---

## [0.9.10] - 2026-02-08

### 🚀 New Features
- **Crotpedia Enhancements**: 
  - Added **Genre List** screen with browsable genre categories and item counts
  - Added **Doujin List** screen with alphabetical index (A-Z) for easy navigation
  - Added **Project Request** screen displaying community-requested content with pagination
- **Login Required Detection**: Implemented automatic detection and handling for content requiring authentication in Crotpedia

### 🎨 Reader UX Improvements
- **Auto-Hide UI on Scroll**: Reader interface now automatically hides on scroll for immersive reading experience
- **Disabled Zoom in Continuous Scroll**: Prevents accidental zoom gestures in continuous scroll mode for smoother reading
- **Conditional Page Count Display**: Page count now displayed contextually based on reading mode

### 🛠 Improvements
- Enhanced request list parsing with support for genres, ratings, and synopsis
- Updated Crotpedia config to version 1.2.0 with new menu configurations
- Propagated `LoginRequiredException` through content detail retrieval for better error handling

### 🔧 Technical
- New localization strings for login-required scenarios
- Removed debug print statements from Crotpedia scraper tests
- Added `flutter_02.png` screenshot to repository

---

## [0.9.9] - 2026-01-28

### 🚀 Pre-Release Polish
- **Git Migration**: Migrated local packages (`kuron_core`, etc.) to proper git structure.
- **Cleanup**: Removed legacy documentation and unused assets.
- **Stability**: Repository restructuring in preparation for v1.0.0.

## [0.9.0] - 2026-01-26

### 🚀 New Features
- **KomikTap Support**: Added full support for **KomikTap** source, including:
  - Latest updates feed
  - Search functionality
  - Detail view with chapter list
  - Reading capability
- **Dynamic Offline Filters**: 
  - Offline content filter chips are now dynamically generated from configuration.
  - Added support for source-specific coloring (Purple for Crotpedia, Orange for KomikTap, Red for nHentai).
- **Source Labels**: Added colored source labels to download items for easy identification.

### 🛠 Improvements
- **Configuration**: moved hardcoded UI elements to `assets/configs/` for flexibility.
- **Search Logic**: Improved search result prioritization logic.
- **Error Handling**: Enhanced error messages with localization support (EN, ID, ZH).

---

## [0.8.0] - 2026-01-15

### 🚀 Features & UX
- **Tag Pagination**: 
  - Implemented pagination for tag-based searches on **Nhentai** (`/tag/{slug}/?page={N}`).
  - Implemented pagination for genre browsing on **Crotpedia** (`/baca/genre/{slug}/page/{N}/`).
- **Nhentai Smart Search**:
  - Direct navigation to gallery detail page when inputting numeric ID (Gallery ID) in Nhentai search.
  - Skips search results step for faster access to known IDs.
  - Automatic normalization of numeric IDs (removes leading zeros).
- **Crotpedia Account Integration**:
  - Added login functionality for Crotpedia to access all chapters.
  - Source-aware account status in App Drawer.

### 🎨 Rebranding
- **APK Naming**: Updated APK output filename to `kuron_[version]_[date]_[abi].apk` to match the brand identity.

---

## [0.7.2] - 2025-12-28

### 🔒 Privacy & Safety
- **Blur Thumbnails by Default**: Thumbnail blur enabled by default for child safety protection.
- **Blur Toggle Setting**: New setting in Display section to enable/disable blur effect.

### 📋 Legal & Info
- **Terms and Conditions**: New menu in About screen with user agreement.
- **Privacy Policy**: New menu explaining data handling practices.
- **FAQ**: Frequently asked questions with helpful information.
- **Hybrid Loading**: Legal docs fetched from GitHub with local fallback for offline access.
- **2-Language Support**: All legal content available in English and Indonesian.

### Added
- `markdown_widget` package for rendering markdown content in bottom sheets.
- `LegalContentService` with GitHub fetch, caching, and local fallback.
- `LegalContentSheet` bottom sheet widget with loading/error states.

---

## [0.7.1] - 2025-12-21

### 🛠 Fixes & Improvements
- **Detail Screen Image**:
  - Replaced unreliable cover image source with **Page 1 Full Image** (guaranteed high definition & availability).
  - Fixed logic so Detail cover works **Offline** by checking downloaded pages.
- **Sync Notification Context**:
  - Notification `System Sync` now only appears during explicit storage scans (Import/Auto Scan).
  - Silenced notifications for internal DB refreshes and App Startup.
- **Image Fallback**:
  - Implemented robust fallback to Page 1 Thumbnail (`1t`) for list items if main cover fails.

## [0.7.0] - 2025-12-21

### 🌟 Rebranding & UI Overhaul
- **Rebranded to "Kuron"**: New name, identity, and premium feel.
- **Premium UI Redesign**:
  - **Glassmorphism App Drawer**: Animated logo, gradients, and modern navigation.
  - **Paper-Like Light Theme**: Completely revamped light mode with warm, comfortable tones.
  - **Refined Settings**: Card-based layouts, better controls, and cleaner typography.
- **New About Screen**: Interactive branding, changelog summary, and direct links.

### Added
- **In-App Update Checker**: Automatically checks GitHub releases for updates.
- **Animated Logos**: Pulsing animations in Drawer and About screen.
- **Sort By UI**: Improved sorting chips and dropdowns styling.

### Fixed
- **Localization Bug**: Fixed app name reverting to old name in some locales.
- **Text Visibility**: Fixed invisible text in light theme hardcoded colors.
- **Navigation Transitions**: Unified smooth fade transitions across all screens.

## [0.6.2] - 2025-12-21

### Fixed
- Fixed API sorting issue where "Popular" filters were ignored and defaulted to "Newest"
- Fixed content reader attempting to load items with 0 images (now forces fresh fetch)
- Improved cache validation to prevent using incomplete content data from search results

## [0.6.1] - 2025-12-14

### Fixed
- Fixed offline content bugs where deleted files persisted in list
- Fixed notification permission issues causing missing notifications
- Fixed build error related to desugaring libs

## [0.6.0] - 2025-12-12

### Added
- **Export Library**: Export database and content files to shareable folder with progress dialog
- **Import from Backup**: Manual import button to sync backup folder content to database
- **Database-First Loading**: Offline screen now loads from database first (faster startup)
- **Sync to Database**: Automatic sync of backup folder content with duplicate handling

### Changed
- Offline screen no longer auto-scans file system on startup (uses database)
- Delete now works for backup-scanned items (passes content path directly)
- AppBar redesigned with Import/Export buttons instead of permission debug button

### Fixed
- Delete offline content not working for items from backup folder
- Path lookup failing for content not in database

### Technical
- New `ExportService` for library export and sharing
- `OfflineSearchCubit` now uses `UserDataRepository.getAllDownloads()`
- `OfflineContentManager.syncBackupToDatabase()` with smart duplicate handling
- `OfflineContentManager.deleteOfflineContent()` now accepts optional `contentPath`

---

## [0.5.0] - 2025-11-26

### Added
- Initial release with core features
- Home screen with content discovery
- Immersive reader mode
- Smart search with filters
- App Disguise mode
- Offline downloads with bulk management
- History and favorites
- Dark/Light theme with Material 3

---

## Version History

| Version | Date | Type | Description |
|:--------|:-----|:-----|:------------|
| 0.6.0 | 2025-12-12 | Feature | Offline export & database-first |
| 0.5.0 | 2025-11-26 | Release | Initial public release |
