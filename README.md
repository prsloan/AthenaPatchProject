# Stryx

> **A wise open-source patching tool for Windows games on Apple Silicon.**

Stryx makes running Windows Steam games on Apple Silicon (via CrossOver, D3DMetal, and Wine/NotProton) clean, reversible, and low-friction — without pasting fragile environment strings into Steam Launch Options or quitting Steam every time you tweak a setting.

## Design Goals

- **Zero Steam Launch Options pasting:** Per-game runtime settings live in `~/Library/Application Support/Stryx/profiles/<appId>.env` and are loaded automatically inside the native Wine/dyld hook (`runtime/common/profile_loader.h`) before D3DMetal initializes. Explicit Steam overrides still win (`setenv(..., 0)`).
- **Hardware-aware presets:** Automatically tailors recommendations to your Mac's chip generation (M1–M5), core count, and macOS version (for example, M5 NVIDIA GPU spoofing, macOS 27 narrow sparse BC texture workaround, and sensible core caps).
- **Safe, atomic, reversible patching:** Payloads are verified by SHA-256, installed atomically onto new inodes (`replaceItemAt`), and original game files are preserved with `.stryx-original` backups.
- **Discovery ("Show unowned"):** Browse the entire catalog of supported Apple Silicon titles — even games you don't own yet — with support tiers, tested hardware notes, and direct Steam Store links.
- **Clean OOP / Protocol-Oriented Architecture:** Modular SwiftPM package (`StryxCore`) with dependency-injected protocols (`FileSystemProtocol`, `ProcessRunning`, `GameDiscovering`, `ProfileStoring`, `FixStrategy`), comprehensive `XCTest` coverage, native C ASan/UBSan tests, and Wine PE mock-COM tests.
- **Source-only repository:** Compiled `.dll`/`.dylib`/`.exe` payloads are never committed to Git; all binaries are built from source via CI and distributed through GitHub Releases.

## Repository Layout

```text
Stryx/
├── Package.swift                 # SwiftPM workspace (StryxCore + StryxCoreTests)
├── Sources/StryxCore/            # Core engine, models, Steam scanner, profile store, strategies, diagnostics
├── Tests/StryxCoreTests/         # Hermetic XCTest suite
├── games/                        # Declarative per-game JSON manifests + JSON Schema
├── runtime/
│   ├── common/profile_loader.h   # Stack-only C .env loader for dyld constructors
│   ├── d3d12-proxy/              # D3D12 proxy C sources (Forza Horizon 6, Forza Horizon 5)
│   ├── engine-hooks/             # Native Wine/dyld hook C sources
│   └── tests/                    # Native ASan/UBSan tests & Wine PE mock-COM tests
├── legacy/fixes/                 # Preserved legacy bash installers & C/Obj-C sources (source-only)
└── scripts/                      # Manifest validator and unified test runner
```

## Quickstart & Testing

Run the `stryx` CLI directly via SwiftPM:

```bash
swift run stryx doctor
swift run stryx status --all
swift run stryx apply forza-horizon-6
```

Run the entire local verification suite (SwiftPM unit tests with `-warnings-as-errors`, C ASan/UBSan tests, universal `mgf-engine.dylib` dyld E2E test, declarative manifest validation, and Wine PE mock-COM tests when CrossOver is installed):

```bash
bash scripts/test-all.sh
```

Or run individual checks:

```bash
swift test -Xswiftc -warnings-as-errors
bash runtime/tests/profile_loader/run.sh
bash runtime/tests/engine_profile_e2e/run.sh
python3 scripts/validate-manifests.py
```

## Roadmap

- [x] **Phase 0 / 2 — Foundation:** `StryxCore` SwiftPM engine, declarative manifest schema, `GameProfile` `.env` store, `profile_loader.h`, XCTest + C ASan/UBSan suites, GitHub Actions CI.
- [x] **Phase 1 — Runtime Profile Hook & CLI:** Wired `profile_loader.h` into `runtime/engine-hooks/mgf-engine.c`, added `StryxCLI` (`stryx`) and source build scripts (`scripts/build-engine.sh`, `scripts/build-fh6-d3d12.sh`), verified live end-to-end on Forza Horizon 6 (45–52 FPS in night-time Shibuya, ~92% GPU utilization, zero in-process env vars in Steam Launch Options).
- [ ] **Phase 3 — Native macOS App (`StryxApp`):** SwiftUI app with Library + "Show unowned" catalog, unified Game Detail toggles, and built-in Crash Diagnostics.
- [ ] **Phase 4 — Unified Runtime & Release Pipeline:** Consolidate D3D12 proxy builds into a single release workflow with Apple Developer ID signing and notarization, and ship cross-game runtime toggles (e.g., async controller haptics).

## License & Attribution

Stryx is licensed under the **GNU General Public License v3.0 or later** ([LICENSE](LICENSE)).
See [CREDITS.md](CREDITS.md) for full attribution to upstream projects, researchers, and contributors whose open-source work made these fixes possible.
