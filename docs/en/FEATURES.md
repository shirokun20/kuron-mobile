# Feature Guide

🇬🇧 English · [🇮🇩 Bahasa Indonesia](../id/FEATURES.md) · [← Back to README](../../README.md)

---

## Immersive Reader

- **Continuous scroll & single-page modes** with dual-rate scroll, tap zones, auto-bookmark, and draggable chrome controls.
- **Mirror rotation & failover:** Built-in `nhentai` mirror rotation (`i`, `i2`, `i3`, `i5`, `i7`) with unified cache keys and retry on failed pages.
- **WebViewDom & `visibleOnly` reader:** Hybrid sources using `reader.mode: "webviewDom"` can opt into `visibleOnly: true` to open directly in the visible WebView reader (no unnecessary fetch job; Back dismisses quietly back to detail).
- **Text-only chapter routing (`textChapter`):** Mixed comic/novel sources can open verified empty-image/empty-video chapters directly in a same-origin visible WebView with declarative `contentFilter.hideSelectors`.
- **Stale-load protection:** Generation fences drop late settles/errors from superseded chapter loads.

---

## Video Hub, Media3 Player & Offline Video

- **Watch Hub:** Netflix-style home rails, Continue Watching carousel, genre/tag filters, and role/exposure RBAC gates (`watchRole` / `exposure`).
- **Native Media3 player (`1.5.1`):** HLS/DASH/MP4 playback with quality picker (`Auto` or explicit track resolution), playback speed, compact `Sources` picker sheet, and auto-hiding WebView fallback controls.
- **Stalled playback recovery:** Watchdog automatically unpins slow mirrors, refreshes routes, and fails over across native/web candidates without looping dead mirrors.
- **Stream ad filtering:** `AdBlocker` + sniffer host filtering (`extraAdHosts` / `enforceAllowedHosts`) blocks third-party ad streams and foreign popup/redirect hops.
- **Offline HLS/MP4 downloads:** `VideoDownloadCoordinator` saves supported videos into **Downloads** with local `file://` / `content://` playback, URI-aware deletion, cellular warnings for large files, and tap-to-play completion notifications.
- **Separate History & Favorites lanes:** Reading vs Watching tabs in History and Bookmarks vs Watchlist in Favorites (SQLite v18 `watch_history` + `favorites.media_kind`).

---

## Multi-Source Extension System

- **5-package Dart workspace:** `kuron_core`, `kuron_generic`, `kuron_special`, `kuron_config_generator`, `kuron_native`.
- **Config-driven sources:** Install community configs from [kuron-extensions](https://github.com/shirokun20/kuron-extensions) via link or ZIP — no app update required.
- **A–Z / paginated directory (`ui.directory`):** Browse source directories with file-backed JSON caching.
- **Bypass & anti-bot handling:** `WebViewSessionAdapter` handles Cloudflare/Turnstile clearance, 403 JSON String `age-gate` challenges, and 2xx Anubis interstitial detection, with `autoCloseOnCookie` prefix matching and per-source rate limits.
- **Source provenance & updates:** Sidecar `install_metadata.json` tracks origin, schema version, `minAppVersion`, and one-click updates / Update All.

---

## AI Translation (On-Device + BYOK)

- **Runtime ONNX model download:** The 42MB `bubble_detector.onnx` model is downloaded on demand in **Settings → AI Model** from a pinned URL with SHA-256 verification (keeps APKs smaller).
- **BYOK providers:** Bring your own API key (OpenAI-compatible or Gemini).
- **Manga tools:** 7 translation styles, per-bubble editing, manual draw mode, glossary, and manga-style fonts.

---

## Privacy & Security

- **App Disguise:** Switch launcher icon/UI disguise (Calculator / Notes / Weather).
- **App Lock:** PIN + biometric lock (fail-closed wrapper, 10-min session, cooldown after 5 failed PIN attempts).
- **Recent Apps blur:** Obscures previews on background transitions (with Android 13+ native fallback).
- **Storage privacy:** `.nomedia` downloads, default blurred thumbnails, and native Android Private DNS (DoH).
- **Tag Blacklist:** Local offline rules merged with optional `nhentai` server-side blacklist sync.

---

## Reading Streak & Sakuga VFX

- **Reading Streak:** Daily streak counter + Kuro mood mascot, drawer card, and launcher widgets (`4×2`, `4×1`, `2×2`), stored 100% locally.
- **Sakuga VFX:** Custom animated `KuronSakugaProgressBar`, detail/slider visual effects, and mascot task notifications for downloads/deletions.
- **Tappable Creators & Smart Search:** Author/artist links route to internal by-tag search; dynamic search forms and multi-language MangaDex chapter lanes work across providers.
