<p align="center">
  <img src="assets/AppIcon.svg" alt="Athena Patch Project Logo" width="128" height="128" />
</p>

# Athena Patch Project

> **An(other) open-source patching interface and macOS client for Windows games on Apple Silicon.**

Yes, it is another insufferable project to help games run better on your Mac. It doesn't wrap Wine, so you'll have to have CrossOver for it to work. That said, it carries some nifty fixes for Forza that I and MacGameFix built (see [CREDITS.md](CREDITS.md)). The other big one is MSFS 2024. Fixing that took some real work. Once someone notices, I imagine some of those fixes will migrate, and I hope they do (with attribution and transparency, of course).

> **Requirement:** Athena Patch integrates with Steam through NotProton's plugin interface (`plugin-host.dylib`) and requires **NotProton 1.3.0 or newer**.

## Install

Athena Patch needs an Apple Silicon Mac on macOS 14 or newer. Install [CrossOver](https://www.codeweavers.com/crossover) and [NotProton](https://github.com/NotProtonNot/NotProton/releases) 1.3.0 or newer first.

**By hand**

1. Download `AthenaPatchClient-<version>.dmg` from the [latest release](https://github.com/prsloan/AthenaPatchProject/releases/latest) and open it.
2. Drag **Athena Patch Client** onto the Applications folder in the window that appears, then open it from Applications. The app is signed and notarized by Apple.
3. The first time it opens, the app installs the Athena hook into NotProton, if NotProton 1.3.0 or newer is there. **System Readiness** in the sidebar lists anything still missing, with a download link.
4. Quit Steam, then pick a game in the sidebar and choose **Apply Latest Patch**. The app downloads the files that game needs, checks them, applies the fix, and adds the game's Steam Launch Options. If Steam was open, the game shows **Needs Setup**: quit Steam and choose **Finish Setup**.

**With Homebrew**

```bash
brew install --cask prsloan/athena/athena-patch-client
```

**Command-line tool only**

```bash
brew install prsloan/athena/athena-patch
```

Then run `athena-patch doctor` to see what is installed and what is missing and, with Steam closed, `athena-patch apply <game-id>` for each game. `apply` installs the Athena hook when the game needs it and adds the game's Steam Launch Options. The app already contains the command-line tool for its own use; install the formula only if you want `athena-patch` in your terminal.

## Why make another patching tool?

Well, this grew out of work helping patch Forza Horizon 6 for the great project [github.com/MathiasKowoll/MacGameFix](https://github.com/MathiasKowoll/MacGameFix). Mainly I wanted to centralize the work I was beginning on MSFS 2024 and keep it useful for work I could do to help contribute elsewhere. As I wanted more control over the design for MSFS (helpers for add-ons, SimConnect, VATSIM, etc.), I realized I needed a space for that to live. Hence this project. MSFS is the focus, but I've ported over many of the fixes MacGameFix has in their project as well for my own convenience. Use this tool, don't use this tool. I've tried to carry engineering principles from my career as a software engineer over into this project. That probably makes it over-engineered. Oh well, it's open-source and done in my spare time.

And on that note: I give no promises that I will end up maintaining this long term.  I mean , I intend to keep using flightsim, so I'll probably try to keep it running, and this is what I use on my machine to do that, but this doesn't and won't pay the bills. Nor should it.  It's an overengineered set of patches so I can practice using AI to make software and see where it's weaknesses lie. 

Why the name? Athena is the goddess of wisdom, and her symbol is an owl. I like Owls. Don't read too much into it. 

## Where do the patches come from and why?

When a mama game and a translation layer fall in love... well, sometimes the result works great out of the box and NotProton and CrossOver will run it fantastically. Perspicacious individuals will have observed an awful lot of games do not work immediately. Patching and plugins aim to help these games while maintaining a narrow scope as the side effects of trying to put them into the actual wine project are hard to know without extensive testing and review. Some of these patches may be fixing real bugs, some may be tweaking wine to behave in a way that accomodates this particular program but may break another.  The patches in this project are incorporated lovingly and appreciatively from whatever sources I find them that run with the GPL license. If a patch makes it in uncredited by mistake, open an issue, and the credit will be added toot-sweet. Most of the MSFS work is original. Some comes from Highball ([github.com/gauthierpiarrette/highball](https://github.com/gauthierpiarrette/highball)), but the rest was done with hours of tests and GPU tracing, etc. Too much free time for me, really.

## Flight Simulator 2024 Disclaimer

It runs well in the environment I tested, with an xbox controller on a macbook M5 pro.  I'd wager 24GB unified memory is the minimum requirement (the PC specs call for minimum combined RAM + VRAM of 20GB).  I have not tested peripherals.  If you have one and can test and report back if there are issues, I'd appreciate it.  I haven't tested scenery add-ons, or much outside of Beyond ATC and the things I like to use in flying. If you do, remember that msfs2024 will be part of a wine bottle and so the install path for scenery will be different. I may add something in the UI to make that easier to set up, but really it's just a path unique to your system setup.  I have no affiliation with the plugins that have helpers in the UI.  Those were built so I could launch my setup from one location based on if I was going to do VFR or IFR flight.  I haven't tested every game feature. There are a lot, and I will continue trying them out.  Some of the bugs are in the game itself. I can't do anything about that. PC users have a tough enough time getting this to run well.  

## Should I download this vibe-coded junk?

Well, probably not. Fewer users mean fewer bug reports after all. If you do, know that I did use AI a lot. I mean, a super ton. It isn't that I don't read code — my remaining student loan balance can attest to that. I have, and can still make a matrix calculator relying on nothing but pointers. I do my best to read all the code I vomit into here. I at least test it extensively, because that's how I was taught. The reality is that when it's used well, AI can make good software. It can also make pretty poor software. I hope I'm close to the former here.

## Two-Layer Architecture

To keep the core engine portable, scriptable, and independent of any single UI, the project is organized into two strictly decoupled layers inside one SwiftPM workspace:

1. **Athena Patch Interface (`AthenaPatchInterface` + `athena-patch` CLI)** *(also a pun)*
   - Headless SwiftPM library (`Sources/AthenaPatchInterface/`) and standalone CLI (`Sources/AthenaPatchCLI/` -> `athena-patch`) with human-readable and `--json` output.
   - Zero AppKit/SwiftUI dependencies — usable from terminal scripts, Homebrew, CI pipelines, or any third-party frontend.
   - Owns Steam VDF/ACF discovery, declarative `games/*.json` manifests with load-time invariant validation, hardware-aware `.env` profiles (`~/Library/Application Support/AthenaPatch/profiles/<appId>.env`), atomic SHA-256 patching with `.athena-original` backups, extensible crash diagnostics (`CrashDiagnosticEngine`), and C runtime hooks (`runtime/`).
   - Also owns the MSFS 2024 helpers under `Extensions/MSFS2024/`: the runner stack, `UserCfg.opt` graphics presets, the SimConnect TCP bridge, managed vPilot (VATSIM), BeyondATC, FSLTL Traffic Base Models, and the Telemetry & EFB Bridge (native Simlink + LAN EFB UDP + optional `launchd` daemon).
2. **Athena Patch Client (`AthenaPatchClient`)**
   - Native macOS SwiftUI desktop client (`Sources/AthenaPatchClient/`) built strictly on top of `AthenaPatchInterface`.
   - Provides a Library sidebar with a **"Show unowned"** Discovery toggle (with direct Steam Store links), unified Game Detail view with live `.env` profile toggles, Readiness/Crash Diagnostics, in-app self-updates, and centralized JSON UI copy (`locales/en/*.json`).
   - Per-game panels live in `Sources/AthenaPatchClient/Extensions/` and are picked by a manifest's `uiExtensionId`. Today that is ForzaTech (stall log probe) and MSFS 2024 (Flight Tools, External ATC Mode, BeyondATC, vPilot, FSLTL, Telemetry & EFB Bridge, graphics presets, and runner diagnostics).

The library is a normal SwiftPM product, so you can build your own tool on it. Add this repository as a package dependency and `import AthenaPatchInterface`. ← You too can build a janky UI, make it blue, call it George. Whatever you want.

## Repository Layout

```text
AthenaPatchProject/
├── Package.swift                      # SwiftPM workspace (AthenaPatchInterface, athena-patch, AthenaPatchClient)
├── Sources/
│   ├── AthenaPatchInterface/          # Headless core engine, models, Steam scanner, profiles, strategies, diagnostics
│   │   └── Extensions/MSFS2024/       # MSFS 2024 services (UserCfg.opt presets, SimConnect, vPilot, log analyzer)
│   ├── AthenaPatchCLI/                # Headless `athena-patch` CLI (`--json` supported)
│   └── AthenaPatchClient/             # Native macOS SwiftUI client
│       └── Extensions/                # Per-game detail panels (ForzaTech, MSFS 2024)
├── Tests/AthenaPatchInterfaceTests/   # Hermetic XCTest suite
├── games/                             # Declarative per-game JSON manifests + JSON Schema
├── locales/                           # Centralized UI copy catalogs (`en/*.json` + future translations)
├── runtime/
│   ├── common/profile_loader.h        # Stack-only C .env loader for dyld constructors
│   ├── d3d12-proxy/                   # D3D12 proxy C sources (Forza Horizon 6, Forza Horizon 5)
│   ├── engine-hooks/                  # Native Wine/dyld hook C sources (built as athena-engine.dylib)
│   ├── proxies/                       # Windows proxy DLL sources (aot3, buckshot, katana-video-bridge, resampledmo)
│   ├── msfs2024/                      # MSFS 2024 runner stack patches, tools, and pinned checksums
│   └── tests/                         # Native ASan/UBSan tests, dyld E2E tests, & Wine PE mock-COM tests
├── assets/                            # App icon and logo SVG sources
├── packaging/homebrew/                # Homebrew Formula (`athena-patch`) & Cask (`athena-patch-client`) templates
├── legacy/fixes/                      # Preserved legacy bash installers & C/Obj-C sources (source-only)
└── scripts/                           # Build scripts, manifest validator, and unified test runner
```

## Quickstart & CLI Usage (`athena-patch`)

These examples run from a source checkout. With an installed copy, leave out `swift run`.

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

All commands (run `athena-patch --help` for the same list):

| Command | What it does |
| --- | --- |
| `doctor [--json]` | Checks CrossOver, NotProton, and the Athena runtime hook. |
| `status [--all] [--json]` | Lists detected Steam games. `--all` adds supported titles you don't own. |
| `apply <game-id>` | Installs the fix and writes the recommended `.env` profile. Downloads the fix's payloads first when they are not on this Mac yet, installs or updates the Athena hook when the game needs it, and adds the game's Steam Launch Options when Steam is closed. |
| `restore <game-id> [--delete-profile]` | Puts the stock files back. |
| `profile <steamAppId> [--json]` | Prints a game's `.env` profile. |
| `set <steamAppId> <KEY> <VALUE>` / `unset <steamAppId> <KEY>` | Edits one profile value. No Steam restart needed. |
| `install-hook` | Installs or updates `athena-engine.dylib` in NotProton's plugins folder, downloading it first when needed. |
| `fetch-payloads [<game-id>] [--json]` | Downloads SHA-256 verified release payloads into the local cache, replacing older copies. `apply` and `install-hook` only fetch what is missing. |
| `check-updates [--json]` | Compares installed payloads with the latest release. |
| `update-agent <status\|enable\|disable> [--json]` | Manages the opt-in daily background update check (launchd). |
| `set-compat <game-id>` | Points Steam at the recommended compatibility tool. Quit Steam first. |
| `migrate-launch <game-id>` | Moves old Steam Launch Options variables into the `.env` profile. Quit Steam first. |

Microsoft Flight Simulator 2024 has its own group. These are the same operations the client's MSFS panel uses.

| Command | What it does |
| --- | --- |
| `msfs status [--json]` | Shows flight mode, VATSIM Mode, SimConnect, simulated traffic, graphics preset and vPilot. |
| `msfs vatsim <on\|off>` | Turns simulated traffic off in msfs and turns on SimConnect TCP on for online flying. `off` undoes exactly what `on` changed. |
| `msfs simconnect <on\|off> [--lan]` | Enables SimConnect TCP on `127.0.0.1:50500`. `--lan` also listens on the local network. |
| `msfs traffic <on\|off>` | Switches simulated air and parked traffic in `UserCfg.opt`. |
| `msfs preset <low\|medium\|high\|restore>` | Applies a graphics preset to `UserCfg.opt`, or restores the original. |
| `msfs mode <clean\|diagnostic>` | Switches the Metal HUD and diagnostic counters off or on in the `.env` profile. |
| `msfs log [--json]` | Summarizes frame rate and memory from the latest Wine log. |
| `msfs fsltl <install [--force]\|remove>` | Installs or removes FSLTL Traffic Base Models in the MSFS 2024 Community folder. |
| `msfs beyondatc <install\|toolbar\|launch\|stop>` | Installs, updates the toolbar for, starts, or stops BeyondATC in an isolated Wine prefix. |
| `msfs telemetry <run\|status\|daemon\|config>` | Runs or configures the Telemetry & EFB Bridge (Simlink + LAN EFB UDP / GDL90) and its optional `launchd` background daemon. |
| `msfs vpilot <install\|launch\|stop>` | Installs, starts or stops vPilot in its own Wine prefix. |

If you want to build your own tool on the library, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Signing and notarizing a release is covered in [docs/RELEASING.md](docs/RELEASING.md).

## Homebrew Packaging

The tap is [prsloan/homebrew-athena](https://github.com/prsloan/homebrew-athena). It holds a **Formula** for the headless CLI (`athena-patch`, installed from the release tarball) and a **Cask** for the app (`athena-patch-client`, installed from the release zip).

Both are rendered for each stable release from the templates in [packaging/homebrew/](packaging/homebrew/) by [scripts/render-homebrew.sh](scripts/render-homebrew.sh). See [docs/RELEASING.md](docs/RELEASING.md) for how the tap is updated.

## Testing

Run the full local verification suite (SwiftPM build & tests with `-warnings-as-errors`, C ASan/UBSan tests, universal `athena-engine.dylib` dyld E2E test, declarative manifest validation, and Wine PE mock-COM tests when CrossOver is installed):

```bash
bash scripts/test-all.sh
```

## Roadmap

- [x] **Phase 0 / 2 — Foundation:** `AthenaPatchInterface` SwiftPM engine, SOLID protocol seams, declarative manifest schema, `GameProfile` `.env` store, `profile_loader.h`, XCTest + C ASan/UBSan suites, GitHub Actions CI.
- [x] **Phase 1 — Runtime Profile Hook & Headless CLI:** Wired `profile_loader.h` into `runtime/engine-hooks/mgf-engine.c`, built `athena-patch` CLI (`--json` support) and source build scripts, verified live end-to-end on Forza Horizon 6 (45–52 FPS in night-time Shibuya, ~92% GPU utilization, zero in-process env vars in Steam Launch Options).
- [ ] **Phase 3 — Native macOS Client (`AthenaPatchClient`):**
  - *Done:* Library sidebar & Discovery toggle, state-driven Apply / Finish Setup / Up to Date actions, per-game payload status, contextual crash diagnostics, readiness checks, Compatibility Tool mapping, ForzaTech stall probe, full MSFS 2024 Flight Tools & add-on suite (External ATC Mode, SimConnect TCP, vPilot, BeyondATC, FSLTL, SimBrief path helper, Telemetry & EFB Bridge + background `launchd` daemon), `#if DEBUG` Dev Scenarios harness, and centralized JSON UI copy catalog (`locales/en/*.json` + compile-time typed `Copy.*` keys with locale overlay/fallback across all views and view models).
  - *Still to do:* Copy editing pass, non-English translations, accessibility labels, light appearance, and client UI tests.
- [ ] **Phase 4 — Unified Runtime & Release Pipeline:**
  - *Done:* Tagged releases built by GitHub Actions, Developer ID signed & Apple notarized, published with payload SHA-256 index, `.dmg`, Homebrew tap (Formula + Cask), in-app self-update (direct swap & Homebrew upgrade + duplicate bundle cleanup), and opt-in daily background update checker (`launchd`).
  - *Still to do:* Cross-game runtime toggles and additional game manifests.
- [ ] **Phase 5 — Continued over-engineering:**
  - [ ] Add an install helper for scenery or other mods for MSFS 2024.
  - [ ] Needlessly create a REST API hosted on AWS EC2 that serves live game config data, with an overly complicated login and OAuth token system. This will decouple the need to download small `.json` files.
  - [ ] Serve the needed patches and libraries on a global, cryptographic peer-to-peer artifact pipeline using S3 + IPFS Cluster and Cloudflare R2.
  - [ ] Implement a message queue. Why? Why not. That's why.

## License & Attribution

Athena Patch Project is licensed under the **GNU General Public License v3.0 or later** ([LICENSE](LICENSE)).
See [CREDITS.md](CREDITS.md) for full attribution to upstream projects, researchers, and contributors whose open-source work made these fixes possible. I am especially grateful to the Wine project, NotProton, MacGameFix, and Highball for the inspiration for this silly thing. Oh, and Mr. Bailey for teaching me C back in 1997.
