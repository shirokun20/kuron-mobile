# Panduan Memulai

[🇬🇧 English](../en/GETTING-STARTED.md) · 🇮🇩 Bahasa Indonesia · [← Kembali ke README](../../README_ID.md)

---

## Distribusi Sideload-Only

Kuron khusus **Android** dan didistribusikan secara eksklusif melalui [GitHub Releases](https://github.com/shirokun20/kuron-mobile/releases/latest) (tidak tersedia di Google Play).

1. **Unduh** APK dari rilis terbaru (`kuron_<version>_<date>_release_<abi>.apk` atau APK universal).
2. **Verifikasi integritas (disarankan):** cocokkan file dengan checksum `.sha256.txt` yang dipublikasikan.
3. **Izinkan sumber tidak dikenal** untuk browser atau pengelola file di Pengaturan Android → Keamanan / Instal aplikasi tidak dikenal.
4. **Instal** APK (pembaruan dipasang menimpa tanpa menghapus data aplikasi).

### Pembaruan Otomatis dengan Obtainium

Kamu bisa melacak rilis langsung di **Obtainium** memakai URL repositori:
`https://github.com/shirokun20/kuron-mobile`

APK rilis mengikuti konvensi penamaan ramah Obtainium (`kuron_<version>_<date>_<type>[_<abi>].apk`), menggunakan **tanda tangan v2+v3**, dan lolos pemeriksaan **alignment halaman ELF 16KB Android 16**.

---

## Pengaturan Pertama Kali

1. **Sumber bawaan:** `nhentai` sudah tersedia langsung.
2. **Pasang sumber tambahan (opsional):** salin URL `manifest.json` dari [kuron-extensions](https://github.com/shirokun20/kuron-extensions) lalu tempel di **Pengaturan → Sources → Add via Link** (atau gunakan **Import ZIP**).
   - Filter sumber berdasarkan **Mode** (`All` / `Read` / `Stream` / `Hybrid`), **Rating** (`All` / `Safe` / `Mix` / `18+`), dan **Bahasa**.
   - Gunakan **Check Updates** / **Update All** di Source Manager untuk pembaruan sekali ketuk.
3. **Default privasi:** Blur thumbnail dan blur Recent Apps aktif secara default. Atur **App Disguise**, **Kunci Aplikasi PIN / Biometrik**, dan **Private DNS (DoH)** di **Pengaturan**.
4. **Model Terjemahan AI (opsional):** Model ONNX deteksi balon teks tidak dibundel di dalam APK. Unduh sesuai kebutuhan di **Pengaturan → Model AI** (URL ter-pin + verifikasi SHA-256).

---

## Backup, Restore & Migrasi

Buka **Pengaturan → Backup & Restore**:

- **Backup now:** Mengekspor `KuronBackup_*.zip` berisi favorit, koleksi, riwayat baca & tonton, posisi baca, dan pengaturan.
- **Restore:** Menampilkan pratinjau sebelum menggabungkan data secara aman tanpa menimpa data yang sudah ada.
- **Import from NClient:** Memigrasikan pustaka dari NClient V2/V3.

---

## Langkah Selanjutnya

- Jelajahi fitur: [FEATURES.md](FEATURES.md)
- Pertanyaan umum: [FAQ.md](FAQ.md)
- Build atau gunakan CLI `./kuron`: [CLI-AND-BUILD.md](CLI-AND-BUILD.md)
- Buat atau validasi config sumber: [CONFIG-GUIDE.md](CONFIG-GUIDE.md)
