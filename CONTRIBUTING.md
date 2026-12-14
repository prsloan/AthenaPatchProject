# Contributing to Athena Patch Project

Thank you for helping improve Mac gaming compatibility on Apple Silicon!

## Branching & Release Workflow

Athena Patch Project uses a **`feat/* → dev → main`** workflow so `main` always stays release-ready:

```text
feat/* (or fix/*)     ──[Squash PR + Green CI]──▶  dev  ──[Regression test + Merge PR]──▶  main (Release)
                                                                                             ▲
hotfix/*  ────────────────────────────────────────[Emergency fix]────────────────────────────┘ (then merge back to dev)
```

1. **Always branch off `dev`** (never commit directly to `main`):
   ```bash
   git checkout dev
   git pull origin dev
   git checkout -b feat/my-feature   # or fix/my-bug, refactor/..., docs/...
   ```
   Keep each branch to one logical scope of work so it can be reviewed and squash-merged on its own.
2. **Open a Pull Request into `dev`:**
   - All GitHub Actions CI checks (`swift build/test -warnings-as-errors`, C ASan/UBSan tests, dyld constructor E2E tests, manifest schema validation) must pass before merging.
   - The same checks run locally with `bash scripts/test-all.sh`.
   - Feature PRs are **squash-merged** into `dev` for a clean, single-commit-per-feature history.
3. **Regression test on `dev` before promoting to `main`:**
   - Test changes live on real Steam / NotProton / CrossOver titles on a `dev` build.
4. **Promote `dev → main` (Release):**
   - Use a **regular merge commit (no squash)** from `dev` into `main` so Git preserves the common ancestor and future promotions never hit bogus conflicts.
   - Live releases (GitHub Releases artifacts + Homebrew Formula/Cask updates) are triggered by a version bump / semver tag (`vX.Y.Z`) on `main` — preventing doc-only fixes from spamming user update alerts.

## Architecture Principles

- **`Sources/AthenaPatchInterface/`** — Pure Swift library (zero `AppKit` / `SwiftUI` imports) shared by the headless `athena-patch` CLI and `AthenaPatchClient`. All filesystem, process, Steam discovery, and hardware dependencies are injected via protocols for unit testability.
- **`Sources/AthenaPatchCLI/`** — Portable headless CLI (`athena-patch`) with `--json` output for scripting and third-party frontends.
- **`Sources/AthenaPatchClient/`** — Native macOS SwiftUI client consuming `AthenaPatchInterface`.
- **Where logic goes:** if a second frontend would need it (the CLI, or someone's own tool built on the library), it belongs in `AthenaPatchInterface` with a unit test. The client keeps only presentation: view state, layout, wording, and things like which panel is expanded. A rule of thumb is that the client should never write a file, read a game config, or decide which env keys a feature needs.
- **Wording:** the library should not mention buttons or screens ("Click Install…"). It reports what is wrong and each frontend decides how to say what to do about it.
- **`games/*.json`** — Single source of truth for per-game metadata (`summary`, `technicalSummary`, `tips`), payloads, compatibility-tool recommendations, hardware profile rules, and crash engines (validated against `games/schema/game.schema.json`).
- **`locales/en/*.json`** — Centralized copy catalog for all `AthenaPatchClient` UI strings, paired with generated type-safe Swift keys in `Sources/AthenaPatchInterface/Localization/Generated/Copy+*.swift`.
- **Source-only repository:** Never commit compiled `.dll`, `.dylib`, `.exe`, or `.so` binaries. Local builds go into gitignored `runtime/build/`.

## UI Copy & Localization (`locales/en/*.json`)

Do not hardcode user-facing English prose directly inside SwiftUI views or view models in `Sources/AthenaPatchClient/` (the only exception is `#if DEBUG`-only developer tooling such as `DevScenarioManager.swift`). Instead, keep all client copy in `locales/en/*.json`:

### Where prose belongs

| Kind of text | Where it lives |
| --- | --- |
| Per-game catalog metadata (`summary`, `technicalSummary`, `tips`, `credits`) | `games/<game-id>.json` |
| Reusable buttons, status badges, and labels (`Cancel`, `Dismiss`, `Open Folder`, `Installed`, `Patched`, support tiers, etc.) | `locales/en/common.json` (`Copy.common.*`) |
| App chrome, menus, sidebar, update banners/dialogs, System Readiness / Diagnostics, and app-wide status and failure banners (`app.status.*`, `app.failure.*`) | `locales/en/app.json` (`Copy.app.*`) |
| Shared per-game detail cards (`GameHeroCard`, Steam config, payloads, `.env` editor, crash diagnostics, tips/info headers) and their status banners (`gamedetail.status.*`) | `locales/en/gamedetail.json` (`Copy.gamedetail.*`) |
| Custom per-game or per-engine UI extension cards | `locales/en/<namespace>.json` (e.g., `msfs2024.json`, `forzatech.json`) |

### Rules when adding a game or UI extension

1. **Manifest-only games need no `locales/` changes.** Add `summary`, `technicalSummary`, and `tips` in `games/<game-id>.json`; all surrounding cards and labels already read from `Copy.gamedetail.*` and `Copy.common.*`.
2. **Reuse `Copy.common.*` first.** Before adding a new button label, status pill, or common phrase to a screen or game file, check `locales/en/common.json` and reuse an existing key (or promote genuinely shared terms into `common.json`).
3. **Create one JSON file per UI extension.** If you add a `GameDetailExtension`, create `locales/en/<namespace>.json` where `<namespace>` is lowercase ASCII alphanumeric (`^[a-z][a-z0-9]*$`, e.g., `forzatech.json`, `msfs2024.json`) and prefix every key in that file with `<namespace>.` (for example `"forzatech.summary.title"`).
4. **Regenerate typed Swift keys after every JSON edit:**
   ```bash
   python3 scripts/generate-copy.py
   ```
   This writes `Sources/AthenaPatchInterface/Localization/Generated/Copy+<namespace>.swift` with compile-time-checked keys and embedded English fallbacks. CI runs `python3 scripts/generate-copy.py --check` and fails if generated files are stale or missing.
5. **Read copy through `@Environment(\.copy)` in views (or `host?.copyText(...)` in extension ViewModels):**
   ```swift
   struct MyGameCard: View {
       @Environment(\.copy) private var copy

       var body: some View {
           VStack(alignment: .leading) {
               Text(copy(Copy.mygame.card.title))
               Text(copy(Copy.mygame.card.portStatus(port: String(port))))
               Button(copy(Copy.common.action.openFolder)) { /* ... */ }
           }
       }
   }
   ```
   Pass numeric values as `String(n)` (for example `String(port)` or `String(appId)`) so SwiftUI does not insert locale thousands separators.
6. **Key & placeholder constraints (enforced by `scripts/generate-copy.py`):**
   - Keys must have at least two dot-separated ASCII identifier segments (each starting with a letter) and match their file's `<namespace>.` prefix.
   - No duplicate keys (within or across files), no empty values, and no prefix/leaf collisions (for example you cannot have both `mygame.card` and `mygame.card.title`).
   - Named placeholders use `{placeholderName}` (ASCII identifier) and become labelled Swift parameters in order of first appearance. Avoid Swift-reserved names (`self`, `Self`, `Type`, `Protocol`, `init`, `Any`) in both key segments and placeholders.
   - All strings are rendered verbatim (`Text(String)`), not as Markdown, so backticks and `**` would show up literally.
   - Write each variant of a message as its own full sentence (for example `payloadSyncComplete` and `payloadSyncCompleteWithMissing`) rather than gluing optional fragments together in Swift.

### Fast copy-editing loop

Because `AthenaPatchClient` loads `locales/en/*.json` from disk on launch, you can edit wording in `locales/en/*.json` and relaunch immediately with `swift run --skip-build AthenaPatchClient` without recompiling Swift. When you are happy with your edits, run `python3 scripts/generate-copy.py` so the generated Swift fallback literals match the JSON, then verify with `bash scripts/test-all.sh`.

## Local Build & Verification

Run all fast checks before opening a PR:

```bash
# 1. Swift build & unit tests (strict warnings-as-errors)
swift build -Xswiftc -warnings-as-errors
swift test -Xswiftc -warnings-as-errors

# 2. Native C runtime tests (ASan + UBSan) & dyld constructor E2E
bash runtime/tests/profile_loader/run.sh
bash runtime/tests/resampledmo/run.sh
bash runtime/tests/engine_profile_e2e/run.sh

# 3. Declarative game manifest schema validation
python3 scripts/validate-manifests.py

# UI copy lives in locales/en/*.json. After editing it, regenerate the typed Swift keys;
# --check (run by CI) fails when the generated files are stale.
python3 scripts/generate-copy.py
python3 scripts/generate-copy.py --check

# 4. Build local runtime payloads into gitignored runtime/build/ (optional, requires llvm-mingw for Windows DLLs)
bash scripts/build-engine.sh
bash scripts/build-fh6-d3d12.sh
bash scripts/build-fh5-d3d12.sh
bash scripts/build-buckshot-proxy.sh
bash scripts/build-aot3-proxy.sh
bash scripts/build-katana-video-bridge.sh
bash scripts/build-mgvf-asf-reader.sh   # first run downloads and builds a minimal static FFmpeg
bash scripts/build-resampledmo-proxy.sh
```

## Licensing & Attribution

Athena Patch Project is licensed under **GPL-3.0-or-later** (`LICENSE`). Any ported or derived runtime code must retain original SPDX headers and upstream attribution in `CREDITS.md` and the relevant `games/*.json` manifest.
