<div align="center">

<img src="https://socialify.git.ci/shirokun20/kuron-mobile/image?description=1&font=Source+Code+Pro&forks=1&issues=1&logo=https://github.com/shirokun20/kuron-mobile/blob/master/assets/icons/logo_app.png%3Fraw%3Dtrue&name=1&owner=1&pattern=Floating+Cogs&pulls=1&stargazers=1&theme=Auto" alt="Kuron" width="100%"/>

# 📱 Kuron

### Privacy-First Multi-Source Manga & Video Client for Android

**Fast, offline-ready, config-driven extensions, Media3 video player, and on-device AI translation.**

🇬🇧 English · [🇮🇩 Baca dalam Bahasa Indonesia](README_ID.md)

<a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-3.50+-02569B?style=for-the-badge&logo=flutter&logoColor=white" alt="Flutter" height="28"/></a>
<a href="https://dart.dev"><img src="https://img.shields.io/badge/Dart-3.14+-0175C2?style=for-the-badge&logo=dart&logoColor=white" alt="Dart" height="28"/></a>
<a href="https://www.android.com"><img src="https://img.shields.io/badge/Android-3DDC84?style=for-the-badge&logo=android&logoColor=white" alt="Android" height="28"/></a>
<a href="#-license--legal"><img src="https://img.shields.io/badge/Age_Restriction-18%2B-red?style=for-the-badge&logo=warning&logoColor=white" alt="18+" height="28"/></a>
<a href="https://github.com/shirokun20/kuron-mobile/releases/tag/v0.11.0%2B41"><img src="https://img.shields.io/badge/Release-v0.11.0%2B41-green?style=for-the-badge&logo=android&logoColor=white" alt="Release v0.11.0+41" height="28"/></a>
<br/>
<a href="https://github.com/shirokun20/kuron-mobile/releases"><img src="https://img.shields.io/github/downloads/shirokun20/kuron-mobile/total?style=for-the-badge&logo=github&logoColor=white&color=007ec6" alt="Downloads" height="28"/></a>
<a href="https://github.com/shirokun20/kuron-mobile/stargazers"><img src="https://img.shields.io/github/stars/shirokun20/kuron-mobile?style=for-the-badge&logo=github&logoColor=white&color=yellow" alt="Stars" height="28"/></a>
<a href="https://trakteer.id/shirokun20" target="_blank"><img src="https://img.shields.io/badge/Support_Me-Trakteer-be1e2d?style=for-the-badge&logo=ko-fi&logoColor=white" alt="Support Me on Trakteer" height="28"/></a>

<br/><br/>

<a href="#-download">Download</a> ·
<a href="#-highlights">Highlights</a> ·
<a href="#-screenshots">Screenshots</a> ·
<a href="#-documentation">Docs</a> ·
<a href="#-quick-start">Quick Start</a> ·
<a href="#-support-developer">Donate</a> ·
<a href="#-license--legal">License</a>

</div>

---

## 📥 Download

**[Get v0.11.0+41 (Latest Release)](https://github.com/shirokun20/kuron-mobile/releases/latest)**

> **Sideload-only (Android):** Not on Google Play. Verify downloads with the published `.sha256.txt` checksum. Release APKs use **v2+v3 signing**, pass **Android 16 16KB page-size alignment**, and follow Obtainium naming (`https://github.com/shirokun20/kuron-mobile`).
> Step-by-step install guide → [docs/en/GETTING-STARTED.md](docs/en/GETTING-STARTED.md)

---

## ✨ Highlights

| Area | What Kuron Offers |
|---|---|
| **📖 Immersive Reader** | Continuous scroll & single-page modes, `nhentai` CDN mirror rotation, `webviewDom` / `visibleOnly` and `textChapter` visible WebView routing |
| **🎬 Video Hub & Media3** | Netflix-style Watch Hub rails, native Media3 (`1.5.1`) HLS/DASH/MP4 player, quality picker, stalled-stream failover, ad filtering & offline HLS/MP4 downloads |
| **🧩 Multi-Source Extensions** | `nhentai` bundled + community configs from [kuron-extensions](https://github.com/shirokun20/kuron-extensions) (link/ZIP, v2 manifest filters, one-click updates, anti-bot/age-gate bypass) |
| **🤖 AI Translation** | On-device ONNX bubble detection (**runtime download**, SHA-256 verified) + BYOK OpenAI-compatible / Gemini, 7 styles, manual draw & glossary |
| **🛡️ Privacy & Security** | App Disguise (Calculator/Notes/Weather), PIN + biometric lock, Recent Apps blur, `.nomedia` downloads, Private DNS (DoH) & tag blacklist |
| **📦 Offline & Backup** | Background downloads, `KuronBackup_*.zip` full backup/restore with preview, NClient V2/V3 import, reading streak widgets & Sakuga VFX |

Deep dive → [docs/en/FEATURES.md](docs/en/FEATURES.md)

---

## 📱 Screenshots

<details>
<summary><b>🖼️ Click to view screenshots (18+ content warning)</b></summary>

<br/>

<table>
  <tr>
    <td align="center"><b>Home & Feed</b></td>
    <td align="center"><b>Detail & Content</b></td>
    <td align="center"><b>Immersive Reader</b></td>
  </tr>
  <tr>
    <td align="center"><img src="screenshots/flutter_02.png" width="250" alt="Home Screen"/></td>
    <td align="center"><img src="screenshots/flutter_13.png" width="250" alt="Detail Screen"/></td>
    <td align="center"><img src="screenshots/flutter_12.png" width="250" alt="Reader Mode"/></td>
  </tr>
  <tr>
    <td align="center"><b>Search & Filters</b></td>
    <td align="center"><b>Settings & Privacy</b></td>
    <td align="center"><b>Offline & Downloads</b></td>
  </tr>
  <tr>
    <td align="center"><img src="screenshots/flutter_04.png" width="250" alt="Search Filters"/></td>
    <td align="center"><img src="screenshots/flutter_06.png" width="250" alt="Settings"/></td>
    <td align="center"><img src="screenshots/flutter_11.png" width="250" alt="Downloads"/></td>
  </tr>
</table>

</details>

---

## 📚 Documentation

| Topic | EN | ID | ZH |
|---|:---:|:---:|:---:|
| Getting Started & Sideloading | [Guide](docs/en/GETTING-STARTED.md) | [Panduan](docs/id/GETTING-STARTED.md) | — |
| Features (Reader, Video, AI, Privacy) | [Guide](docs/en/FEATURES.md) | [Panduan](docs/id/FEATURES.md) | — |
| `./kuron` CLI, Build & 16KB QA | [Guide](docs/en/CLI-AND-BUILD.md) | [Panduan](docs/id/CLI-AND-BUILD.md) | — |
| Custom Source Configs (v2) | [Guide](docs/en/CONFIG-GUIDE.md) | [Panduan](docs/id/CONFIG-GUIDE.md) | [指南](docs/zh/CONFIG-GUIDE.md) |
| FAQ | [FAQ](docs/en/FAQ.md) | [FAQ](docs/id/FAQ.md) | [FAQ](docs/zh/FAQ.md) |
| Privacy Policy & Terms | [Privacy](docs/en/PRIVACY.md) · [Terms](docs/en/TERMS.md) | [Privasi](docs/id/PRIVACY.md) · [Syarat](docs/id/TERMS.md) | [隐私](docs/zh/PRIVACY.md) · [条款](docs/zh/TERMS.md) |

Additional project docs: [CHANGELOG.md](CHANGELOG.md) (English-only) · [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md)

---

## 🚀 Quick Start

```bash
git clone https://github.com/shirokun20/kuron-mobile.git
cd nhasixapp
./kuron pub-get
fvm flutter run --debug --flavor dev --dart-define=cronetHttpNoPlay=true

# Build or install an existing APK interactively (preserves app data)
./kuron build release --flavor prod
./kuron install
```

**Workspace:** Flutter 3.50+ / Dart 3.14+ · Clean Architecture · BLoC/Cubit · GetIt · GoRouter · SQLite · Media3 · ONNX Runtime

Packages: `kuron_core` · `kuron_generic` · `kuron_special` · `kuron_config_generator` · `kuron_native`

> **Adding a custom source?** Install ready-made configs from **[kuron-extensions](https://github.com/shirokun20/kuron-extensions)** via **Settings → Sources → Add via Link**, or read [docs/en/CONFIG-GUIDE.md](docs/en/CONFIG-GUIDE.md) and validate with:
> `fvm dart run packages/kuron_generic/bin/kuron_config_validate.dart <path-to-config.json>`

---

## 🆘 Quick FAQ

<details>
<summary><b>Can't install or update?</b></summary>
Enable "Install unknown apps" for your browser/file manager. Updates install in place without losing data.
</details>

<details>
<summary><b>Switching phones / reinstalling?</b></summary>
Use <b>Settings → Backup & Restore → Backup now</b> to export <code>KuronBackup_*.zip</code>, then restore safely on the new device (or import from NClient V2/V3).
</details>

<details>
<summary><b>Where are the other sources?</b></summary>
Only <code>nhentai</code> is bundled. Add community sources from <a href="https://github.com/shirokun20/kuron-extensions">kuron-extensions</a> via <b>Settings → Sources → Add via Link</b> or <b>Import ZIP</b>.
</details>

More answers → [docs/en/FAQ.md](docs/en/FAQ.md)

---

## ☕ Support Developer

<a href="https://github.com/sponsors/shirokun20"><img src="https://img.shields.io/badge/Sponsor-shirokun20-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white" alt="Sponsor shirokun20" height="28"/></a>

<p align="center">
  <img src="assets/images/donation_qris.jpeg" width="280" alt="QRIS Donation"/>
</p>

## 👥 Contributors

<a href="https://github.com/shirokun20/kuron-mobile/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=shirokun20/kuron-mobile&max=150&columns=15&anon=1&v=20260309" alt="Contributors"/>
</a>

---

## 📜 License & Legal

**⚠️ 18+ Content Warning** • **Educational Use Only** • **MIT License**

Licensed under the MIT License. See [LICENSE](LICENSE) for details.

Built with human engineering supervision assisted by AI coding agents (Claude, Codex, OpenCode).
