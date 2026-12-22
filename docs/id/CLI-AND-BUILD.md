# Panduan CLI `./kuron` & Build

[🇬🇧 English](../en/CLI-AND-BUILD.md) · 🇮🇩 Bahasa Indonesia · [← Kembali ke README](../../README_ID.md)

---

## Ringkasan Workspace

Kuron adalah monorepo Dart workspace (`pubspec.yaml` `workspace:`):

| Paket | Fungsi |
|---|---|
| `packages/kuron_core` | Interface inti, entitas, dan rate limiter pure Dart |
| `packages/kuron_generic` | Adapter HTTP/HTML/REST berbasis konfigurasi & validator |
| `packages/kuron_special` | Adapter khusus (`comix`, `hanime`, `vihentai`, `schale`, `ehentai`, `webview_dom`, `webview_proxy`, `webview_session`, `generic_bypass`, dll.) |
| `packages/kuron_config_generator` | Generator config & CLI validasi live |
| `packages/kuron_native` | Plugin native Android Kotlin (Media3, ONNX Runtime, DoH, ImageOps, WebView, downloads) |

> **Catatan:** Selalu awali perintah Flutter/Dart dengan `fvm`. Proyek ini memakai `--dart-define=cronetHttpNoPlay=true` (Cronet embedded tanpa Play Services) dan `android.uniquePackageNames=false` di `android/gradle.properties`.

---

## CLI Developer `./kuron`

`./kuron` membungkus `scripts/kuron.dart` (v1.1.0, tanpa dependensi eksternal). Jalankan tanpa argumen di TTY untuk membuka wizard interaktif.

```bash
# Wizard interaktif (khusus TTY)
./kuron

# Build APK teroptimasi (menambahkan cronetHttpNoPlay, keystore, output ke apk-output/)
./kuron build release --flavor prod
./kuron build debug --flavor dev --no-clean

# Instal APK yang sudah dibuild tanpa rebuild (data aplikasi tetap aman lewat `adb install -r`)
./kuron install
./kuron install --device <serial> --apk <path> --dry-run

# Dependensi workspace (root + semua packages/)
./kuron pub-get

# Utilitas
./kuron feature <name>                  # Scaffold modul Clean Architecture
./kuron assets [--limit-kb 200]         # Audit batas ukuran aset
./kuron clear-cache [app-id]            # Hapus cache remote-config lewat adb
./kuron search <mode> <pattern> [dir]   # text|ast|audit|debugprint|violations
```

### `kuron install` Interaktif

`./kuron install` mendeteksi:
- **Perangkat ADB terhubung** (`adb devices -l`, hanya `state == device`; otomatis pilih jika 1 perangkat, tampilkan picker interaktif jika >1).
- **APK yang sudah ada** terbaru terlebih dahulu di `build/app/outputs/flutter-apk/`, `build/app/outputs/apk/`, dan `apk-output/`.
- Menjalankan `adb -s <serial> install -r <apk>` secara aman (tanpa shell injection, data tetap tersimpan, tidak pernah uninstall/clear data). Gunakan `--dry-run` untuk melihat perintahnya.

---

## Perintah Build Manual

```bash
# Dependensi
fvm flutter pub get

# Codegen (setelah mengedit file @freezed / @JsonSerializable)
fvm flutter pub run build_runner build --delete-conflicting-outputs

# Jalankan build dev
fvm flutter run --debug --flavor dev --dart-define=cronetHttpNoPlay=true

# Build release (prod)
fvm flutter build apk --release --flavor prod --dart-define=cronetHttpNoPlay=true
```

---

## Verifikasi QA APK Rilis (Android 16 / 16KB)

Sebelum mendistribusikan APK rilis, jalankan `scripts/qa_verify_release_apk.sh`:

```bash
./scripts/qa_verify_release_apk.sh apk-output/<file>.apk
# Flag opsional: --out-dir DIR  --skip-signing
```

Script ini memvalidasi:
1. **Alignment ELF LOAD 16KB (`0x4000`)** pada setiap `.so` di `lib/arm64-v8a/` dan `lib/x86_64/`.
2. **Zip alignment:** `zipalign -c -P 16 -v 4 <apk>`.
3. **Tanda tangan APK:** `apksigner verify` dengan **v2 dan v3** aktif.
4. **Checksum & penamaan:** membuat `<apk>.sha256.txt` dan memvalidasi format Obtainium (`kuron_<version>_<date>_<type>[_<abi>].apk`).

---

## CLI Validator Config

Validasi file JSON config sumber sebelum pengujian:

```bash
fvm dart run packages/kuron_generic/bin/kuron_config_validate.dart <path-to-config.json>
```
