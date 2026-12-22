# `./kuron` CLI & Build Guide

🇬🇧 English · [🇮🇩 Bahasa Indonesia](../id/CLI-AND-BUILD.md) · [← Back to README](../../README.md)

---

## Workspace Overview

Kuron is a Dart workspace monorepo (`pubspec.yaml` `workspace:`):

| Package | Purpose |
|---|---|
| `packages/kuron_core` | Pure Dart core interfaces, entities, rate limiter |
| `packages/kuron_generic` | Config-driven HTTP/HTML/REST adapter & validator |
| `packages/kuron_special` | Special adapters (`comix`, `hanime`, `vihentai`, `schale`, `ehentai`, `webview_dom`, `webview_proxy`, `webview_session`, `generic_bypass`, etc.) |
| `packages/kuron_config_generator` | Config generator & live validation CLI |
| `packages/kuron_native` | Native Android Kotlin plugin (Media3, ONNX Runtime, DoH, ImageOps, WebView, downloads) |

> **Note:** Always prefix Flutter/Dart commands with `fvm`. The project uses `--dart-define=cronetHttpNoPlay=true` (embedded Cronet without Play Services) and `android.uniquePackageNames=false` in `android/gradle.properties`.

---

## `./kuron` Developer CLI

`./kuron` wraps `scripts/kuron.dart` (v1.1.0, zero external dependencies). Run it with no arguments on a TTY to launch the interactive wizard.

```bash
# Interactive wizard (TTY only)
./kuron

# Build optimized APK (adds cronetHttpNoPlay, keystore, outputs to apk-output/)
./kuron build release --flavor prod
./kuron build debug --flavor dev --no-clean

# Install an already-built APK without rebuilding (preserves app data via `adb install -r`)
./kuron install
./kuron install --device <serial> --apk <path> --dry-run

# Workspace dependencies (root + all packages/)
./kuron pub-get

# Utilities
./kuron feature <name>                  # Scaffold Clean Architecture module
./kuron assets [--limit-kb 200]         # Asset size budget audit
./kuron clear-cache [app-id]            # Wipe remote-config cache via adb
./kuron search <mode> <pattern> [dir]   # text|ast|audit|debugprint|violations
```

### Interactive `kuron install`

`./kuron install` discovers:
- **Connected ADB devices** (`adb devices -l`, `state == device` only; auto-selects when 1 device is attached, shows an interactive picker when >1).
- **Existing APKs** newest-first in `build/app/outputs/flutter-apk/`, `build/app/outputs/apk/`, and `apk-output/`.
- Spawns `adb -s <serial> install -r <apk>` safely (no shell injection, preserves data, never uninstalls or clears data). Use `--dry-run` to preview the exact command.

---

## Manual Build Commands

```bash
# Dependencies
fvm flutter pub get

# Codegen (after editing @freezed / @JsonSerializable files)
fvm flutter pub run build_runner build --delete-conflicting-outputs

# Run dev build
fvm flutter run --debug --flavor dev --dart-define=cronetHttpNoPlay=true

# Release build (prod)
fvm flutter build apk --release --flavor prod --dart-define=cronetHttpNoPlay=true
```

---

## Release APK QA Verification (Android 16 / 16KB)

Before distributing a release APK, run `scripts/qa_verify_release_apk.sh`:

```bash
./scripts/qa_verify_release_apk.sh apk-output/<file>.apk
# Optional flags: --out-dir DIR  --skip-signing
```

It validates:
1. **16KB ELF LOAD alignment (`0x4000`)** on every `.so` in `lib/arm64-v8a/` and `lib/x86_64/`.
2. **Zip alignment:** `zipalign -c -P 16 -v 4 <apk>`.
3. **APK signature:** `apksigner verify` with **v2 and v3** enabled.
4. **Checksum & naming:** generates `<apk>.sha256.txt` and checks Obtainium naming (`kuron_<version>_<date>_<type>[_<abi>].apk`).

---

## Config Validator CLI

Validate a source config JSON before testing:

```bash
fvm dart run packages/kuron_generic/bin/kuron_config_validate.dart <path-to-config.json>
```
