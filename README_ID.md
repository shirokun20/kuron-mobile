<div align="center">

<img src="https://socialify.git.ci/shirokun20/kuron-mobile/image?description=1&font=Source+Code+Pro&forks=1&issues=1&logo=https://github.com/shirokun20/kuron-mobile/blob/master/assets/icons/logo_app.png%3Fraw%3Dtrue&name=1&owner=1&pattern=Floating+Cogs&pulls=1&stargazers=1&theme=Auto" alt="Kuron" width="100%"/>

# 📱 Kuron

### Klien Manga & Video Multi-Source Mengutamakan Privasi untuk Android

**Cepat, siap offline, ekstensi berbasis konfigurasi, pemutar video Media3, dan terjemahan AI di perangkat.**

[🇬🇧 Read in English](README.md) · 🇮🇩 Bahasa Indonesia

<a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-3.50+-02569B?style=for-the-badge&logo=flutter&logoColor=white" alt="Flutter" height="28"/></a>
<a href="https://dart.dev"><img src="https://img.shields.io/badge/Dart-3.14+-0175C2?style=for-the-badge&logo=dart&logoColor=white" alt="Dart" height="28"/></a>
<a href="https://www.android.com"><img src="https://img.shields.io/badge/Android-3DDC84?style=for-the-badge&logo=android&logoColor=white" alt="Android" height="28"/></a>
<a href="#-lisensi--legal"><img src="https://img.shields.io/badge/Age_Restriction-18%2B-red?style=for-the-badge&logo=warning&logoColor=white" alt="18+" height="28"/></a>
<a href="https://github.com/shirokun20/kuron-mobile/releases/tag/v0.11.0%2B41"><img src="https://img.shields.io/badge/Release-v0.11.0%2B41-green?style=for-the-badge&logo=android&logoColor=white" alt="Rilis v0.11.0+41" height="28"/></a>
<br/>
<a href="https://github.com/shirokun20/kuron-mobile/releases"><img src="https://img.shields.io/github/downloads/shirokun20/kuron-mobile/total?style=for-the-badge&logo=github&logoColor=white&color=007ec6" alt="Unduhan" height="28"/></a>
<a href="https://github.com/shirokun20/kuron-mobile/stargazers"><img src="https://img.shields.io/github/stars/shirokun20/kuron-mobile?style=for-the-badge&logo=github&logoColor=white&color=yellow" alt="Stars" height="28"/></a>
<a href="https://trakteer.id/shirokun20" target="_blank"><img src="https://img.shields.io/badge/Support_Me-Trakteer-be1e2d?style=for-the-badge&logo=ko-fi&logoColor=white" alt="Dukung Saya di Trakteer" height="28"/></a>

<br/><br/>

<a href="#-unduh">Unduh</a> ·
<a href="#-fitur-unggulan">Fitur</a> ·
<a href="#-tangkapan-layar">Tangkapan Layar</a> ·
<a href="#-dokumentasi">Dokumentasi</a> ·
<a href="#-mulai-cepat">Mulai Cepat</a> ·
<a href="#-dukung-developer">Donasi</a> ·
<a href="#-lisensi--legal">Lisensi</a>

</div>

---

## 📥 Unduh

**[Dapatkan v0.11.0+41 (Rilis Terbaru)](https://github.com/shirokun20/kuron-mobile/releases/latest)**

> **Sideload-only (Android):** Tidak tersedia di Google Play. Verifikasi unduhan memakai checksum `.sha256.txt` yang dipublikasikan. APK rilis memakai **tanda tangan v2+v3**, lolos **alignment halaman 16KB Android 16**, dan mendukung Obtainium (`https://github.com/shirokun20/kuron-mobile`).
> Panduan instalasi lengkap → [docs/id/GETTING-STARTED.md](docs/id/GETTING-STARTED.md)

---

## ✨ Fitur Unggulan

| Area | Apa yang Ditawarkan Kuron |
|---|---|
| **📖 Pembaca Imersif** | Mode scroll kontinu & halaman tunggal, rotasi mirror CDN `nhentai`, rute WebView terlihat `webviewDom` / `visibleOnly` dan `textChapter` |
| **🎬 Video Hub & Media3** | Rail Watch Hub bergaya Netflix, pemutar native Media3 (`1.5.1`) HLS/DASH/MP4, pilihan kualitas, failover stream macet, filter iklan & unduhan HLS/MP4 offline |
| **🧩 Ekstensi Multi-Source** | `nhentai` bawaan + config komunitas dari [kuron-extensions](https://github.com/shirokun20/kuron-extensions) (link/ZIP, filter manifest v2, update sekali ketuk, bypass anti-bot/age-gate) |
| **🤖 Terjemahan AI** | Deteksi balon teks ONNX di perangkat (**unduhan saat runtime**, verifikasi SHA-256) + BYOK kompatibel OpenAI / Gemini, 7 gaya, mode gambar manual & glosarium |
| **🛡️ Privasi & Keamanan** | App Disguise (Kalkulator/Catatan/Cuaca), kunci PIN + biometrik, blur Recent Apps, unduhan `.nomedia`, Private DNS (DoH) & tag blacklist |
| **📦 Offline & Backup** | Unduhan latar belakang, backup/restore penuh `KuronBackup_*.zip` dengan pratinjau, impor NClient V2/V3, widget reading streak & Sakuga VFX |

Detail lengkap → [docs/id/FEATURES.md](docs/id/FEATURES.md)

---

## 📱 Tangkapan Layar

<details>
<summary><b>🖼️ Klik untuk melihat tangkapan layar (peringatan konten 18+)</b></summary>

<br/>

<table>
  <tr>
    <td align="center"><b>Beranda & Feed</b></td>
    <td align="center"><b>Detail & Konten</b></td>
    <td align="center"><b>Pembaca Imersif</b></td>
  </tr>
  <tr>
    <td align="center"><img src="screenshots/flutter_02.png" width="250" alt="Layar Beranda"/></td>
    <td align="center"><img src="screenshots/flutter_13.png" width="250" alt="Layar Detail"/></td>
    <td align="center"><img src="screenshots/flutter_12.png" width="250" alt="Mode Pembaca"/></td>
  </tr>
  <tr>
    <td align="center"><b>Pencarian & Filter</b></td>
    <td align="center"><b>Pengaturan & Privasi</b></td>
    <td align="center"><b>Offline & Unduhan</b></td>
  </tr>
  <tr>
    <td align="center"><img src="screenshots/flutter_04.png" width="250" alt="Filter Pencarian"/></td>
    <td align="center"><img src="screenshots/flutter_06.png" width="250" alt="Pengaturan"/></td>
    <td align="center"><img src="screenshots/flutter_11.png" width="250" alt="Unduhan"/></td>
  </tr>
</table>

</details>

---

## 📚 Dokumentasi

| Topik | EN | ID | ZH |
|---|:---:|:---:|:---:|
| Panduan Memulai & Sideloading | [Guide](docs/en/GETTING-STARTED.md) | [Panduan](docs/id/GETTING-STARTED.md) | — |
| Fitur (Reader, Video, AI, Privasi) | [Guide](docs/en/FEATURES.md) | [Panduan](docs/id/FEATURES.md) | — |
| CLI `./kuron`, Build & QA 16KB | [Guide](docs/en/CLI-AND-BUILD.md) | [Panduan](docs/id/CLI-AND-BUILD.md) | — |
| Config Sumber Kustom (v2) | [Guide](docs/en/CONFIG-GUIDE.md) | [Panduan](docs/id/CONFIG-GUIDE.md) | [指南](docs/zh/CONFIG-GUIDE.md) |
| FAQ | [FAQ](docs/en/FAQ.md) | [FAQ](docs/id/FAQ.md) | [FAQ](docs/zh/FAQ.md) |
| Kebijakan Privasi & Syarat | [Privacy](docs/en/PRIVACY.md) · [Terms](docs/en/TERMS.md) | [Privasi](docs/id/PRIVACY.md) · [Syarat](docs/id/TERMS.md) | [隐私](docs/zh/PRIVACY.md) · [条款](docs/zh/TERMS.md) |

Dokumen proyek tambahan: [CHANGELOG.md](CHANGELOG.md) (khusus bahasa Inggris) · [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md)

---

## 🚀 Mulai Cepat

```bash
git clone https://github.com/shirokun20/kuron-mobile.git
cd nhasixapp
./kuron pub-get
fvm flutter run --debug --flavor dev --dart-define=cronetHttpNoPlay=true

# Build atau instal APK yang sudah ada secara interaktif (data aplikasi tetap aman)
./kuron build release --flavor prod
./kuron install
```

**Workspace:** Flutter 3.50+ / Dart 3.14+ · Clean Architecture · BLoC/Cubit · GetIt · GoRouter · SQLite · Media3 · ONNX Runtime

Paket: `kuron_core` · `kuron_generic` · `kuron_special` · `kuron_config_generator` · `kuron_native`

> **Menambahkan sumber kustom?** Pasang config siap pakai dari **[kuron-extensions](https://github.com/shirokun20/kuron-extensions)** lewat **Pengaturan → Sources → Add via Link**, atau baca [docs/id/CONFIG-GUIDE.md](docs/id/CONFIG-GUIDE.md) lalu validasi dengan:
> `fvm dart run packages/kuron_generic/bin/kuron_config_validate.dart <path-to-config.json>`

---

## 🆘 FAQ Singkat

<details>
<summary><b>Tidak bisa instal atau update?</b></summary>
Aktifkan "Instal aplikasi tidak dikenal" untuk browser/pengelola file. Pembaruan dipasang menimpa tanpa menghapus data.
</details>

<details>
<summary><b>Ganti HP / instal ulang?</b></summary>
Gunakan <b>Pengaturan → Backup & Restore → Backup now</b> untuk mengekspor <code>KuronBackup_*.zip</code>, lalu restore dengan aman di perangkat baru (atau impor dari NClient V2/V3).
</details>

<details>
<summary><b>Di mana sumber lainnya?</b></summary>
Hanya <code>nhentai</code> yang dibundel. Tambahkan sumber komunitas dari <a href="https://github.com/shirokun20/kuron-extensions">kuron-extensions</a> lewat <b>Pengaturan → Sources → Add via Link</b> atau <b>Import ZIP</b>.
</details>

Jawaban lengkap → [docs/id/FAQ.md](docs/id/FAQ.md)

---

## ☕ Dukung Developer

<a href="https://github.com/sponsors/shirokun20"><img src="https://img.shields.io/badge/Sponsor-shirokun20-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white" alt="Sponsor shirokun20" height="28"/></a>

<p align="center">
  <img src="assets/images/donation_qris.jpeg" width="280" alt="Donasi QRIS"/>
</p>

## 👥 Kontributor

<a href="https://github.com/shirokun20/kuron-mobile/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=shirokun20/kuron-mobile&max=150&columns=15&anon=1&v=20260309" alt="Kontributor"/>
</a>

---

## 📜 Lisensi & Legal

**⚠️ Peringatan Konten 18+** • **Hanya untuk Tujuan Edukasi** • **Lisensi MIT**

Dilisensikan di bawah Lisensi MIT. Lihat [LICENSE](LICENSE) untuk detailnya.

Dibangun dengan pengawasan rekayasa manusia dan dibantu agen coding AI (Claude, Codex, OpenCode).
