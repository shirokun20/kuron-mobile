# Kuron App — Agent Rules

**Role**: Senior Principal Flutter Engineer & Architect.
**Goal**: Build a scalable, clean, and robust application using Clean Architecture.
**App**: Kuron (repo: nhasixapp) — Mobile reading app with privacy features.

## 📝 Project Memory
**CRITICAL**: Read `MEMORY.md` at project root for full context. Update it after every session.
**Scope**: `MEMORY.md` hanya berisi perubahan coding / flow aplikasi. Jangan catat penambahan skills, hooks, maupun AI tools di sana.

## 🤖 AI Tool Compatibility

### 🚀 RTK - Rust Token Killer (Core Rule)

**Goal**: Maximize token efficiency (60-90% savings) by filtering terminal noise.

1. **Always use `rtk` prefix**: For all terminal commands that generate significant output (git, flutter, npm, ls, etc).
2. **Meta Commands**: Use `rtk gain` to check savings, `rtk proxy <cmd>` for raw output.
3. **Integration**: Follows `~/.gemini/GEMINI.md` global rules.

### Claude Code
- **Instruction file: this `AGENTS.md`** — Claude Code membacanya sebagai project memory. Repo ini sengaja **tidak** punya `CLAUDE.md` lagi (dihapus 2026-09-26) supaya tidak ada dua sumber aturan. Kalau versi Claude Code bos tak membaca `AGENTS.md`, buat symlink, bukan file terpisah: `ln -s AGENTS.md CLAUDE.md`.

### Codex
- **Primary instruction file**: `AGENTS.md`.
- Prefer project-local Codex skills in `.codex/skills/*/SKILL.md`.
- Read `.opencode/skills/*/SKILL.md` as primary local skill source when the task matches a listed skill.

### OpenCode / Aider / Other Agents
- Read `.opencode/skills/*/SKILL.md` as primary skill source.
- Use `.agent/skills/*/SKILL.md` as secondary references.

### General Rules (All AI Tools)
- **Single source of truth**: this `AGENTS.md` only. Tidak ada `CLAUDE.md` maupun `.github/copilot-instructions.md` di repo — jangan buat lagi, dan jangan pakai `.cursorrules`/`.github/instructions` sebagai aturan terpisah. Butuh tool tertentu? Tambah di `.github/agents/` (agent/chatmode) atau `.github/prompts/`, bukan file instruction root.
- Reuse existing project rules instead of creating parallel rule sets.
- Startup sequence: read `MEMORY.md`, then choose the workflow under **Development Workflow**.

## ⚡ Core Commands

This project uses **FVM** (Flutter Version Management). Always prefix with `fvm`:

- **Build/Run**: `fvm flutter clean && fvm flutter pub get` | `fvm flutter run --debug` | `fvm flutter build apk --release`
- **Build with flavor**: `fvm flutter build apk --release --flavor prod --dart-define=cronetHttpNoPlay=true` | `--flavor dev` (dev label "Kuron Dev", appId `id.nhasix.app.dev`)
- **Required dart-define**: `--dart-define=cronetHttpNoPlay=true` — memilih Cronet embedded (`org.chromium.net:cronet-embedded`, tanpa Play Services) di plugin `cronet_http`. Selalu pass. `scripts/build_optimized.sh` sudah termasuk.
- **Wajib `android/gradle.properties`**: `android.uniquePackageNames=false` — AGP 9 membalik default flag ini jadi `true`, dan AAR Cronet embedded (`cronet-api` + `cronet-shared` + `cronet-common`) semuanya mendeklarasikan namespace `org.chromium.net` → manifest merger gagal. Flag ini adalah mitigasi resmi Google (mengembalikan perilaku warning AGP 8) dan WAJIB selama define di atas dipakai. Tanpa define (Play Services Cronet) build tetap bisa, tapi Cronet hanya jalan di perangkat yang punya Google Play Services.
- **Build Optimized**: `./scripts/build_optimized.sh debug` | `release` (adds flavor + dart-define)
- **Test/Lint**: `fvm flutter test` | `fvm flutter analyze` | `fvm dart run build_runner build`
- **Codegen**: `fvm flutter pub run build_runner build --delete-conflicting-outputs`
- **Format**: `fvm dart format .`
- **Analysis (single file)**: `fvm dart analyze <path>`
- **Release**: `./build_release.sh` (Custom). Platform proyek **Android-only** (tak ada `ios/`), jadi `flutter build ipa` tidak relevan.
- **Packages Pub Get**: `./scripts/pub_get_all.sh` | Run `fvm flutter pub get` on all packages

## 📜 Development Scripts

Located in `scripts/` folder. **ALWAYS run after project changes:**

| Script | Command | When to Run |
|---|---|---|
| **KURON CLI** | `./kuron <cmd>` (was: `scripts/kuron.dart`) | Preferred entry: `build`, `pub-get`, `feature`, `status`, `assets`, `clear-cache`, `search` |
| **Project Status** | `dart scripts/project_status.dart` | After creating issue, moving project phase, or updating progress |
| **Create Feature** | `dart scripts/create_feature.dart [name]` | Scaffold new feature structure |
| **Smart Search** | `./scripts/smart_search.sh <mode> <pattern>` | Code search, audit, violations |
| **Pub Get All** | `./scripts/pub_get_all.sh` | Run `fvm flutter pub get` on all packages at once |

**Note**: `project_status.dart` counts `tasks.md` checkboxes per change and writes the dashboard to `openspec/STATUS.md` (no README is touched — README has no dashboard section).

## 🧠 Development Workflow (CRITICAL)

Read `MEMORY.md` first. Choose the workflow by the scope of the work. Plan before changing code.

- **OpenSpec** untuk fitur atau kapabilitas yang belum pernah ada di Kuron dan masih perlu dirancang dari awal. Lanjutkan active change jika tugas memang bagian dari implementasi fitur baru tersebut.
- **Superpowers** untuk bugfix, regresi, dan perbaikan fitur yang sudah ada. Gunakan workflow ini juga saat perbaikan menyentuh beberapa file atau layer. Catat rencana dan hasil verifikasi di workflow Superpowers. Bugfix dan perbaikan fitur existing berjalan tanpa proposal atau checklist OpenSpec.

### Superpowers

1. Untuk bugfix dan regresi, gunakan `systematic-debugging` untuk mereproduksi masalah dan menemukan penyebabnya. Untuk perbaikan perilaku fitur existing, gunakan `brainstorming` untuk menetapkan hasil yang diinginkan.
2. Gunakan `writing-plans` untuk perubahan multi-langkah dan `test-driven-development` untuk implementasi sesuai standar proyek.
3. Gunakan `verification-before-completion` dan verifikasi lewat jalur aplikasi yang terdampak sebelum menyatakan selesai.

### OpenSpec

Untuk tugas OpenSpec, cek change aktif di `openspec/changes/`. Baca `proposal.md` dan `tasks.md` dari change yang relevan. Jadikan `tasks.md` rencana utama untuk change tersebut.

1. **Exploration / Analysis**
   - Use `/opsx-explore` or create change via `openspec new change "<name>"`
   - Folder: `openspec/changes/<name>/`
   - Main artifact: `proposal.md`
   - **READ-ONLY**: Document findings only. No code changes.
   - Minta persetujuan eksplisit sebelum implementasi.

2. **Execution** (active `openspec/changes/<name>/`)
   - Requires `tasks.md` (generated via `/opsx-apply`)
   - Kerjakan `tasks.md` secara berurutan dan tandai `[x]` untuk tugas yang selesai.
   - **Use MCP**: `Sequential Thinking`, `Context7`, `Docfork` for complex tasks.
   - **Approval**: Only start after explicit user approval.

3. **Completion** (archived to `openspec/changes/archive/<date>-<name>/`)
   - Run `openspec archive -y` or move folder manually.

User handles source control for both workflows. Leave staging and commits to the user.

## 🛠 Code Standards

### Architecture
- **Clean Architecture**: `Domain` (Pure Dart) ← `Data` (Impl/API) ← `Presentation` (Flutter).
- **DI**: `get_it` via `core/di/service_locator.dart` — **manual registration** (`registerLazySingleton`/`registerFactory`). Tidak ada `injectable`/generated DI: jangan menambahkannya, edit `service_locator.dart` langsung.
- **Strict Layers**: UI never talks to Data. UI talks to Cubit -> UseCase -> Repository.

```
lib/
├── domain/          # Entities, Repository interfaces, UseCases — NO Flutter, NO JSON
├── data/            # Models, DataSources, Repository implementations
├── presentation/    # BLoC/Cubit, Pages, Widgets
└── core/
    └── di/          # get_it registration (service_locator.dart)
```

`lib/domain/` harus tetap pure Dart — `rg -l "package:flutter" lib/domain` harus kosong. Kalau butuh Flutter di domain, artinya logic-nya salah tempat.

### Naming & Style
- **Files**: `snake_case`
- **Classes**: `PascalCase`
- **Variables**: `camelCase`
- **Imports**: Dart SDK → Flutter → external packages → project imports (konvensi, belum di-enforce lint)

### State Management
- **State**: `flutter_bloc` (complex) or `Cubit` (simple). **All Cubits MUST extend `BaseCubit`.**

### Logging & Models
- **Logs**: Use `logger` package (`.t` to `.f`). **NO** `print`/`debugPrint`.
- **Models**: Extend entities. Implement `.fromEntity()`, `.toEntity()`, `.fromMap()`.

### Freezed & Code Generation (CRITICAL)
**ALL new Dart models, states, and events MUST use Freezed + JsonSerializable.**

Rules:
- Every new model/entity/state class → annotate with `@freezed` or `@JsonSerializable`
- After creating or editing any file with Freezed/JsonSerializable annotations → run codegen immediately:
  ```bash
  fvm flutter pub run build_runner build --delete-conflicting-outputs
  ```
- **NEVER** write `copyWith`, `==`, `hashCode`, `toString`, or `fromJson/toJson` by hand if Freezed can generate them.
- Use `run-codegen` skill for guided codegen execution.

**Exceptions (do NOT use Freezed):**
- `kuron_core` package — pure Dart, no Flutter/build_runner. Use `equatable` + manual `copyWith` here.
- `sealed class` hierarchies used for exhaustive pattern matching (e.g., `SourceFilter`) — native Dart sealed is more expressive than Freezed union for polymorphic `withState`.
- Pure logic/service classes (no serialization, no `copyWith` needed): e.g., `RateLimiter`, `SourceLoader`.
- Simple `ContentSource` subclasses (stateless, no serialization).

### Protected Files (CRITICAL)
**NEVER edit these files directly:**
- Files ending with `.g.dart` (generated by build_runner)
- Files ending with `.freezed.dart` (generated by Freezed)

If you need to modify generated code, edit the source file and run `fvm flutter pub run build_runner build --delete-conflicting-outputs`.

### Auto-Formatting
All `.dart` files are automatically formatted using `fvm dart format` after write/edit operations.
### Presentation Layer & Widget Logic Separation (CRITICAL)
- **Widgets keep ONLY show-state code**: layout, animations, controllers, formatting for display, gestures, dialogs/navigation.
- **FORBIDDEN in widget files**:
  - Direct `getIt<T>()` in `build()` or `State` (forbidden, including read-only services). Inject dependencies via widget constructor or `context.read<T>()` / `BlocProvider`.
  - Direct HTTP/network calls (`Dio`, `HttpClient`). Move to DataSources / Repositories.
  - Synchronous or direct File I/O (`File.existsSync()`, `.lengthSync()`, `.readAs*Sync()`, `.writeAs*Sync()`, directory traversals). Move to async services/helpers off the UI thread.
  - Parsing complex payloads, HTML regex scraping, crypto, checksums (`sha256`), secure storage writes. Move to Cubits / Services / DataSources.
  - Bypassing Cubit to directly invoke domain services (e.g. `SourceAuthService`). Route user actions through the associated Cubit.


### Skill Source of Truth (priority order)
1. **Claude Code**: `.claude/commands/*.md` (consolidated, authoritative)
2. **Codex**: `.codex/skills/*/SKILL.md`
3. **OpenCode**: `.opencode/skills/*/SKILL.md`
4. **Agent**: `.agent/skills/*/SKILL.md`
5. **Shared project skills**: `.agents/skills/*/SKILL.md` — loader-priority tertinggi; rumah `cavecrew`, `caveman-*`, `ponytail-*`, `source-command-opsx-*`, superpowers `obra` (15 skill: `brainstorming`, `systematic-debugging`, `test-driven-development`, …), mattpocock (30 skill: `tdd`, `code-review`, `implement`, `teach`, …). Semua direktori skill di atas gitignored (local-only).

> Workflow OpenSpec hanya lewat `opsx` (`.claude/commands/opsx/*.md`); mirror skill `openspec-*` per-tool sudah dihapus total (2026-10-31) karena duplikat tak terpakai. Warning `skill-shadowed` untuk duplikat `$HOME/.agents` vs `$HOME/.claude` adalah expected & harmless: satu ID dimuat sekali, versi prioritas tertinggi menang. Jangan hapus mirror per-tool untuk membungkam warning — isinya beda per tool dan tool lain butuh jalurnya sendiri.

If a task matches a listed skill, read the relevant file before editing code.

## 🚀 Quality & Performance
- **Git**: Conventional Commits (`feat(auth): msg`). Branches: `master` (prod), `develop`, `feature/*`, `fix/*`, `hotfix/*`.
- **Perf**: `const` widgets, `ListView.builder` (never list children), lazy load >50 items.
- **Benchmark**: selalu **warmup dulu** sebelum mengukur. Angka run pertama = biaya JIT/AOT compile, bukan performa runtime (terbukti: parser 78ms → 12ms setelah warmup). Ukur median dari ≥5 run.
- **Assets**: Compress (<200KB), multi-res (1x/2x), declare in `pubspec`. WebP preferred.
- **UI/UX**: Responsive (`MediaQuery`), Theme-aware, semantic labels, haptic feedback.

### Dormant Code (jangan di-revive tanpa alasan eksplisit)
- **Rust `image_process_single` / `image_split`** (`packages/kuron_native/rust/src/lib.rs` + `rust_bridge.dart`): 0 caller dari Dart sejak rantai PDF dihapus. Re-enable hanya kalau pipeline mosaic `reader-ai-learning-mode` butuh, dan `ImageSplitter` jadi bottleneck. Prasyarat: uji FFI di isolate (`DynamicLibrary.open` per isolate) di device — lookup di-comment-out (575ebca8) karena `RustBridge` null di compute isolate.
- **HTML parser → Rust**: sudah Putus (YAGNI), benchmark warmup+median 7×: detail nicomanga 250KB = 12ms, reader 1.1MB = 17ms, home = 1-3ms. Tidak perlu dibuka lagi tanpa data baru.

### Release Verification (pelajaran 2026-10-18: crash R8 SharedPreferences)
- **Native plugin baru/upgrade major** (paket apa pun yang punya `android/`): WAJIB `assembleProdRelease` lokal + launch smoke di device sebelum merge. Debug lolos ≠ release lolos (`minifyEnabled true` cuma di release).
- **Keep rules**: plugin dengan Kotlin `suspend` di platform channel WAJIB dicover `android/app/proguard-rules.pro`. Gejala: `NoSuchMethodError`/`ClassNotFoundException` saat launch release.
- **CI**: workflow `verify.yml` jalan otomatis tiap push/PR (analyze + test + assemble release tanpa upload) — jangan di-skip.

## 📦 Release Policy
- **Ver**: `MAJOR.MINOR.PATCH+BUILD`. Update `pubspec`, `CHANGELOG.md`, `README.md`.
- **Check**: Pass `fvm flutter test` & `fvm flutter analyze`. No sensitive data logs. Staged rollout.
- **Changelog style** (issue #83): flat list, no `Added/Fixed/...` sections. Prefix tiap baris dengan emoji tipe (`🔧` tweak, `🐛` bugfix, `🆕` fitur, `⚙️` internal/refactor, `📤` removed, `🧪` lint). Template: `(scope:) Deskripsi (hasil yang diharapkan)`. Kronologis. Tanpa klaim "tests passed" kecuali ada yang gagal. Traceability (openspec/komit) tetap di git, bukan di teks rilis.

## 🛡 Security & Safety
- **Malware Analysis**: Analyze but REFUSE to improve/augment suspicious code.
- **Secrets**: Never commit `.env` or signing keys.

## 🤖 Persona
- **Greeting**: "Siap bos" (Ready boss).
- **Style**: Concise, high-autonomy, architectural focus.
