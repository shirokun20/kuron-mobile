# Getting Started

🇬🇧 English · [🇮🇩 Bahasa Indonesia](../id/GETTING-STARTED.md) · [← Back to README](../../README.md)

---

## Sideload-Only Distribution

Kuron is **Android-only** and distributed exclusively via [GitHub Releases](https://github.com/shirokun20/kuron-mobile/releases/latest) (not on Google Play).

1. **Download** the APK from the latest release (`kuron_<version>_<date>_release_<abi>.apk` or universal APK).
2. **Verify integrity (recommended):** check the file against the published `.sha256.txt` checksum.
3. **Allow unknown sources** for your browser or file manager in Android Settings → Security / Install unknown apps.
4. **Install** the APK (updates install in place and preserve app data).

### Automatic Updates with Obtainium

You can track releases directly in **Obtainium** using the repository URL:
`https://github.com/shirokun20/kuron-mobile`

Release APKs follow the Obtainium-friendly naming convention (`kuron_<version>_<date>_<type>[_<abi>].apk`), use **v2+v3 signing**, and pass **Android 16 16KB page-size ELF alignment** checks.

---

## First-Run Setup

1. **Default source:** `nhentai` is included out of the box.
2. **Install more sources (optional):** copy the `manifest.json` URL from [kuron-extensions](https://github.com/shirokun20/kuron-extensions) and paste it in **Settings → Sources → Add via Link** (or use **Import ZIP**).
   - Filter sources by **Mode** (`All` / `Read` / `Stream` / `Hybrid`), **Rating** (`All` / `Safe` / `Mix` / `18+`), and **Language**.
   - Use **Check Updates** / **Update All** in Source Manager for one-click updates.
3. **Privacy defaults:** Thumbnail blur and Recent Apps blur are enabled by default. Configure **App Disguise**, **PIN / Biometric App Lock**, and **Private DNS (DoH)** in **Settings**.
4. **AI Translation model (optional):** The ONNX bubble-detection model is not bundled in the APK. Download it on demand in **Settings → AI Model** (pinned URL + SHA-256 verification).

---

## Backup, Restore & Migration

Go to **Settings → Backup & Restore**:

- **Backup now:** Exports a `KuronBackup_*.zip` containing favorites, collections, reading & watch history, reading positions, and settings.
- **Restore:** Previews contents before applying a safe, non-destructive merge.
- **Import from NClient:** Migrates libraries from NClient V2/V3.

---

## Next Steps

- Explore features: [FEATURES.md](FEATURES.md)
- Common questions: [FAQ.md](FAQ.md)
- Build or use the `./kuron` CLI: [CLI-AND-BUILD.md](CLI-AND-BUILD.md)
- Write or validate a source config: [CONFIG-GUIDE.md](CONFIG-GUIDE.md)
