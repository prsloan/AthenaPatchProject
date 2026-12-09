<p align="center">
  <img src="assets/AppIcon.svg" alt="Athena Patch Project Logo" width="128" height="128" />
</p>

# Athena Patch Project

> **An open-source patching interface and macOS client for Windows games on Apple Silicon.**

**Athena Patch Project** makes running Windows Steam games on Apple Silicon (via CrossOver, D3DMetal, and Wine/NotProton) clean, reversible, and low-friction — without pasting fragile walls of environment variables into Steam Launch Options or quitting Steam every time you tweak a setting.

## Why make another patching tool?

Well, this grew out of work helping patch Forza Horizon 6 for the great project [github.com/MathiasKowoll/MacGameFix](https://github.com/MathiasKowoll/MacGameFix). Mainly I wanted to centralize the work I was beginning on MSFS 2024 and keep it useful for work I could do to help contribute elsewhere. As I wanted more control over the design for MSFS (helpers for add-ons, SimConnect, VATSIM, etc.), I realized I needed a space for that to live. Hence this project. MSFS is the focus, but I've ported over many of the fixes MacGameFix has in their project as well for my own convenience. Use this tool, don't use this tool. I've tried to carry engineering principles from my career as a software engineer over into this project. That probably makes it over-engineered. Oh well, it's open-source and done in my spare time.

Why the name? Athena is the goddess of wisdom.

## Two-Layer Architecture

To keep the core engine portable, scriptable, and independent of any single UI, the project is organized into two strictly decoupled layers inside one SwiftPM workspace:

1. **Athena Patch Interface (`AthenaPatchInterface` + `athena-patch` CLI)**
   - Headless SwiftPM library (`Sources/AthenaPatchInterface/`) and standalone CLI (`Sources/AthenaPatchCLI/` -> `athena-patch`) with human-readable and `--json` output.
   - Zero AppKit/SwiftUI dependencies — usable from terminal scripts, Homebrew, CI pipelines, or any third-party frontend.
   - Owns Steam VDF/ACF discovery, declarative `games/*.json` manifests with load-time invariant validation, hardware-aware `.env` profiles (`~/Library/Application Support/AthenaPatch/profiles/<appId>.env`), atomic SHA-256 patching with `.athena-original` backups, extensible crash diagnostics (`CrashDiagnosticEngine`), and C runtime hooks (`runtime/`).
2. **Athena Patch Client (`AthenaPatchClient`)**
   - Native macOS SwiftUI desktop client (`Sources/AthenaPatchClient/`) built strictly on top of `AthenaPatchInterface`.
   - Provides a Library sidebar with a **"Show unowned"** Discovery toggle (with direct Steam Store links), unified Game Detail view with live `.env` profile toggles, and Readiness/Crash Diagnostics.

## Repository Layout

```text
AthenaPatchProject/
├── Package.swift                      # SwiftPM workspace (AthenaPatchInterface, athena-patch, AthenaPatchClient)
├── Sources/
│   ├── AthenaPatchInterface/          # Headless core engine, models, Steam scanner, profiles, strategies, diagnostics
│   ├── AthenaPatchCLI/                # Headless `athena-patch` CLI (`--json` supported)
│   └── AthenaPatchClient/             # Native macOS SwiftUI client
├── Tests/AthenaPatchInterfaceTests/   # Hermetic XCTest suite
├── games/                             # Declarative per-game JSON manifests + JSON Schema
├── runtime/
│   ├── common/profile_loader.h        # Stack-only C .env loader for dyld constructors
│   ├── d3d12-proxy/                   # D3D12 proxy C sources (Forza Horizon 6, Forza Horizon 5)
│   ├── engine-hooks/                  # Native Wine/dyld hook C sources
│   └── tests/                         # Native ASan/UBSan tests, dyld E2E tests, & Wine PE mock-COM tests
├── packaging/homebrew/                # Homebrew Formula (`athena-patch`) & Cask (`athena-patch-client`) templates
├── legacy/fixes/                      # Preserved legacy bash installers & C/Obj-C sources (source-only)
└── scripts/                           # Build scripts, manifest validator, and unified test runner
```

## Quickstart & CLI Usage (`athena-patch`)

```bash
# Check host readiness (human-readable or JSON)
swift run athena-patch doctor
swift run athena-patch doctor --json

# Scan installed Steam games (or include unowned supported titles)
swift run athena-patch status --all
swift run athena-patch status --all --json

# One-command hardware-aware apply & live .env profile updates (no Steam restart)
swift run athena-patch apply forza-horizon-6
swift run athena-patch set 2483190 MTL_HUD_ENABLED 1
swift run athena-patch profile 2483190 --json

# Launch the native macOS SwiftUI client
swift run AthenaPatchClient
```

## Homebrew Packaging (Planned Tap)

Headless CLI builds are packaged as a **Homebrew Formula** ([packaging/homebrew/athena-patch.rb](packaging/homebrew/athena-patch.rb)), while the macOS `.app` bundle is packaged as a **Homebrew Cask** ([packaging/homebrew/athena-patch-client.rb](packaging/homebrew/athena-patch-client.rb)) once the first tagged release is published.

## Testing

Run the full local verification suite (SwiftPM build & tests with `-warnings-as-errors`, C ASan/UBSan tests, universal `mgf-engine.dylib` dyld E2E test, declarative manifest validation, and Wine PE mock-COM tests when CrossOver is installed):

```bash
bash scripts/test-all.sh
```

## Roadmap

- [x] **Phase 0 / 2 — Foundation:** `AthenaPatchInterface` SwiftPM engine, SOLID protocol seams, declarative manifest schema, `GameProfile` `.env` store, `profile_loader.h`, XCTest + C ASan/UBSan suites, GitHub Actions CI.
- [x] **Phase 1 — Runtime Profile Hook & Headless CLI:** Wired `profile_loader.h` into `runtime/engine-hooks/mgf-engine.c`, built `athena-patch` CLI (`--json` support) and source build scripts, verified live end-to-end on Forza Horizon 6 (45–52 FPS in night-time Shibuya, ~92% GPU utilization, zero in-process env vars in Steam Launch Options).
- [ ] **Phase 3 — Native macOS Client (`AthenaPatchClient`):** Initial SwiftUI shell scaffolded; next: seamless dark titlebar, contextual per-game crash widget, state-driven Up-to-Date actions, CrossOver readiness checks, and automatic Compatibility Tool mapping.
- [ ] **Phase 4 — Unified Runtime & Release Pipeline:** GitHub Actions release artifacts, Homebrew tap automation (Formula + Cask), Apple Developer ID signing/notarization, and cross-game runtime toggles.

## License & Attribution

Athena Patch Project is licensed under the **GNU General Public License v3.0 or later** ([LICENSE](LICENSE)).
See [CREDITS.md](CREDITS.md) for full attribution to upstream projects, researchers, and contributors whose open-source work made these fixes possible.
