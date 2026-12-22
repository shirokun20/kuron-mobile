# Panduan Fitur

[🇬🇧 English](../en/FEATURES.md) · 🇮🇩 Bahasa Indonesia · [← Kembali ke README](../../README_ID.md)

---

## Pembaca Imersif (Reader)

- **Mode scroll kontinu & halaman tunggal** dengan dual-rate scroll, zona ketuk, auto-bookmark, dan kontrol chrome yang bisa digeser.
- **Rotasi mirror & failover:** Rotasi mirror `nhentai` bawaan (`i`, `i2`, `i3`, `i5`, `i7`) dengan cache key terpadu dan retry otomatis saat halaman gagal dimuat.
- **Reader WebViewDom & `visibleOnly`:** Sumber hybrid dengan `reader.mode: "webviewDom"` bisa mengaktifkan `visibleOnly: true` untuk langsung membuka WebView terlihat (tanpa job fetch yang tidak perlu; tombol Back kembali diam-diam ke detail).
- **Rute chapter teks (`textChapter`):** Sumber komik/novel campuran dapat membuka chapter teks terverifikasi (tanpa gambar/video) langsung di WebView terlihat same-origin dengan `contentFilter.hideSelectors`.
- **Proteksi stale-load:** Generation fence mengabaikan hasil/error terlambat dari permintaan chapter yang sudah usang.

---

## Video Hub, Player Media3 & Video Offline

- **Watch Hub:** Rail beranda bergaya Netflix, carousel Continue Watching, filter genre/tag, serta gate RBAC `watchRole` / `exposure`.
- **Pemutar native Media3 (`1.5.1`):** Pemutaran HLS/DASH/MP4 dengan pilihan kualitas (`Auto` atau resolusi spesifik), kecepatan putar, bottom-sheet `Sources` ringkas, dan kontrol WebView fallback yang sembunyi otomatis.
- **Pemulihan buffering macet:** Watchdog otomatis melepas mirror lambat, me-refresh rute, dan berpindah ke kandidat native/web lain tanpa mengulang mirror mati.
- **Filter iklan stream:** `AdBlocker` + filter host sniffer (`extraAdHosts` / `enforceAllowedHosts`) memblokir stream iklan pihak ketiga serta popup/redirect lintas domain.
- **Unduhan HLS/MP4 offline:** `VideoDownloadCoordinator` menyimpan video yang didukung ke **Unduhan** dengan pemutaran lokal `file://` / `content://`, hapus sadar-URI, peringatan kuota seluler untuk file besar, dan notifikasi selesai ketuk-untuk-putar.
- **Tab terpisah Riwayat & Favorit:** Reading vs Watching di Riwayat dan Bookmarks vs Watchlist di Favorit (SQLite v18 `watch_history` + `favorites.media_kind`).

---

## Sistem Ekstensi Multi-Source

- **Workspace Dart 5 paket:** `kuron_core`, `kuron_generic`, `kuron_special`, `kuron_config_generator`, `kuron_native`.
- **Sumber berbasis konfigurasi:** Pasang config komunitas dari [kuron-extensions](https://github.com/shirokun20/kuron-extensions) lewat tautan atau ZIP tanpa update aplikasi.
- **Direktori A–Z / terpaginasi (`ui.directory`):** Telusuri direktori sumber dengan cache JSON berbasis file.
- **Penanganan bypass & anti-bot:** `WebViewSessionAdapter` menangani clearance Cloudflare/Turnstile, tantangan 403 JSON String `age-gate`, dan deteksi interstitial Anubis 2xx dengan pencocokan prefix `autoCloseOnCookie` serta rate limit per sumber.
- **Provenance & pembaruan sumber:** Sidecar `install_metadata.json` melacak asal, versi skema, `minAppVersion`, serta pembaruan sekali ketuk / Update All.

---

## Terjemahan AI (On-Device + BYOK)

- **Unduhan model ONNX saat runtime:** Model `bubble_detector.onnx` (42MB) diunduh sesuai kebutuhan lewat **Pengaturan → Model AI** dari URL ter-pin dengan verifikasi SHA-256 (membuat APK lebih ringan).
- **Provider BYOK:** Gunakan API key sendiri (kompatibel OpenAI atau Gemini).
- **Alat terjemahan manga:** 7 gaya terjemahan, edit per balon teks, mode gambar manual, glosarium, dan font bergaya manga.

---

## Privasi & Keamanan

- **App Disguise:** Samarkan ikon/tampilan peluncur aplikasi (Kalkulator / Catatan / Cuaca).
- **Kunci Aplikasi:** Kunci PIN + biometrik (wrapper fail-closed, sesi 10 menit, cooldown setelah 5x salah PIN).
- **Blur Recent Apps:** Mengaburkan preview saat berpindah ke background (dengan fallback native Android 13+).
- **Privasi penyimpanan:** Unduhan `.nomedia`, blur thumbnail default, dan Private DNS (DoH) native Android.
- **Tag Blacklist:** Aturan lokal offline digabung dengan sinkronisasi blacklist server-side `nhentai` opsional.

---

## Reading Streak & Sakuga VFX

- **Reading Streak:** Penghitung streak harian + maskot Kuro dengan mood, kartu drawer, dan widget launcher (`4×2`, `4×1`, `2×2`), 100% tersimpan lokal.
- **Sakuga VFX:** Animasi `KuronSakugaProgressBar`, efek visual detail/slider, serta notifikasi tugas maskot untuk unduhan/penghapusan.
- **Kreator yang Bisa Diketuk & Pencarian Cerdas:** Tautan penulis/artis membuka pencarian by-tag internal; form pencarian dinamis dan lane chapter multi-bahasa MangaDex bekerja di berbagai provider.
