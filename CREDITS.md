# Credits & Upstream Attribution

**Athena Patch Project** builds upon an active community of macOS gaming researchers, reverse engineers, and open-source contributors. All derived GPL-3.0 source trees retain their original license headers and provenance notes.

## Upstream Projects

- **MacGameFix** — [github.com/MathiasKowoll/MacGameFix](https://github.com/MathiasKowoll/MacGameFix) (GPL-3.0)
  - Original collection of macOS CrossOver/Wine game fixes, `legacy/fixes/` shell installers, `runtime/engine-hooks/` native Wine hooks, Forza Horizon 5/6 fix infrastructure, and the Katana Engine D3D11/Media Foundation video bridge (`dwo-video-bridge.c` → `amd_ags_x64-katana.dll`) plus FFmpeg 9.0.2 WebM/VP9 software reader (`mgvf-asf-reader.dll`, shipped with `mgvf-asf-reader-LICENCES.md`) used alongside Athena's *A.O.T. 3* proxy (`runtime/proxies/aot3/`). That proxy's log writer, vtable and import-table patch helpers, and `IMMDevice::Activate` refusal are adapted from MacGameFix's `godot-crossover-fix.c`.
  - Diagnosis of the *A.O.T. 3* in-play freeze (Wine's server queues a `WM_MOUSEMOVE` for every `SetCursorPos`) and the fix for it, from `setcursorpos.c` in [MacGameFix#333](https://github.com/MathiasKowoll/MacGameFix/pull/333): a `SetCursorPos` call that would not move the cursor is not made. Athena's proxy adopts that check in place of its own earlier throttle. The server-side fix is Paul Gofman's [ValveSoftware/wine `cb7dbb5605`](https://github.com/ValveSoftware/wine/commit/cb7dbb5605).
  - The Rosetta Metal pipeline cache, second version (`runtime/pipeline-cache/` → `athena-pipeline-cache.dylib`, GPL-3.0): `pipeline_cache.mm` and `rosetta_pipeline_cache.mm` are MacGameFix's `fixes/pbz-pipeline-cache/` unchanged, from [MacGameFix#393](https://github.com/MathiasKowoll/MacGameFix/pull/393) and [MacGameFix#401](https://github.com/MathiasKowoll/MacGameFix/pull/401). Its classic-only mode, the default, comes from **tlzxsun**'s [MacGameFix#392](https://github.com/MathiasKowoll/MacGameFix/pull/392) (below).
  - The CrossOver Preview 41428 call site for the *Forza Horizon 6* software exception chain (`runtime/d3d12-proxy/fh6/exception_chain.h`), from [MacGameFix#365](https://github.com/MathiasKowoll/MacGameFix/pull/365).
  - `runtime/engine-hooks/rosetta-cpu/` follows MacGameFix's copy, including **bxsonic**'s [MacGameFix#379](https://github.com/MathiasKowoll/MacGameFix/pull/379) (below).
- **Highball (`tsshim`)** — Gauthier Piarrette ([github.com/gauthierpiarrette/highball](https://github.com/gauthierpiarrette/highball))
  - Base D3D12 proxy architecture (`runtime/d3d12-proxy/`) and D3DMetal instrumentation.
- **NotProton** — NotProtonNot ([github.com/NotProtonNot/NotProton](https://github.com/NotProtonNot/NotProton))
  - Wine/CrossOver compatibility runner and plugin injection hooks (`inject.h`).
- **fh5-crossover-steam-fix** — Andytizer ([github.com/Andytizer/fh5-crossover-steam-fix](https://github.com/Andytizer/fh5-crossover-steam-fix)) & **xvferxedd**
  - Original Forza Horizon 5 D3D12 descriptor-stride translation (`stride.h`) and Xbox Live UDP socket workarounds.
- **Recall** — Josh ([github.com/AsherJN/recall](https://github.com/AsherJN/recall), Apache-2.0) & **@Seglats** (SteamDriver / Recall PR #89)
  - Discovery and design of the MacBook Pro XDR EDR screen-parameter & activation display re-sync filter, and the AppKit display-synchronized event-loop toggle (`NSApplicationUpdateCycleEnabled = NO`), adapted as Objective-C runtime hooks in `runtime/winemac-hooks/athena-winemac.m`.

## Third-Party Flight Simulation Clients & Networks

- **vPilot** — **Ross Carlson** ([vpilot.rosscarlson.dev](https://vpilot.rosscarlson.dev))
  - Official VATSIM pilot client and Audio for VATSIM integration for Microsoft Flight Simulator. Athena Patch Project does not redistribute or modify vPilot binaries; its optional one-click installer downloads official vPilot releases and `SimConnect.dll` directly from [vpilot.rosscarlson.dev](https://vpilot.rosscarlson.dev) at runtime and runs them in an isolated Wine prefix alongside our `resampledmo.dll` audio proxy.

## Research & Bug Fixes

- **ineshd** ([gethighball.com](https://gethighball.com))
  - Root-cause analysis of the macOS 27 Metal narrow sparse BC texture mip bug (`highball-engine#35`) addressed by `runtime/d3d12-proxy/fh6/narrow_sparse.h`.
- **tlzxsun** ([github.com/tlzxsun](https://github.com/tlzxsun))
  - Found the pipeline cache's Metal 4 half stalling the shader precompile on CrossOver Preview 41428 and made its classic-only mode ([MacGameFix#392](https://github.com/MathiasKowoll/MacGameFix/pull/392)), the mode `athena-pipeline-cache.dylib` runs in.
- **bxsonic** ([github.com/bxsonic](https://github.com/bxsonic))
  - Execution breakpoints set from another thread (`NtSetContextThread` on a thread other than the caller's), their Dr6 bit, and the checks for them in `runtime/engine-hooks/rosetta-cpu/` ([MacGameFix#379](https://github.com/MathiasKowoll/MacGameFix/pull/379)).
- **Wine / CodeWeavers CrossOver / Apple Game Porting Toolkit (D3DMetal)**
  - Underlying translation stack enabling DirectX 12 titles on Apple Silicon.

## Affiliation Disclaimer

Athena Patch Project is an independent, community open-source project. It has **no affiliation with, endorsement from, or sponsorship by vPilot, Ross Carlson, or the VATSIM Network** (nor with Microsoft, Asobo Studio, Valve, or CodeWeavers). All trademarks, product names, and client software belong to their respective owners.

If any attribution is missing or inaccurate, please open an issue or pull request on [prsloan/AthenaPatchProject](https://github.com/prsloan/AthenaPatchProject).
