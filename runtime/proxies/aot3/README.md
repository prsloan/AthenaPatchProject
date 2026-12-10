# Attack on Titan 3 / A.O.T. 3 DEMO — Athena Patch Proxy (`steam_api64-aot3.dll`)

Steamworks export-forwarding compatibility proxy (`athena-aot3-proxy.c` + `steam_api64.def`) for **Attack on Titan 3 / A.O.T. 3** (Steam AppID `2916700`) and **A.O.T. 3 DEMO** (Steam AppID `4517540`) running under NotProton / CrossOver + D3DMetal 4 on Apple Silicon.

## What It Fixes

1. **WASAPI / Spatial Audio static (`ATHENA_AOT3_AUDIO_FIX=1`)** — Refuses `ISpatialAudioClient`, `ISpatialAudioClient2`, and `IAudioClient3` so Katana Engine falls back cleanly to standard `IAudioClient`, eliminating audio crackling and CoreAudio IOProc churn.
2. **Battle black screen & focus hang (`ATHENA_AOT3_CURSOR_FIX=1`)** — Deduplicates identical `ClipCursor` calls, throttles re-entrant `SetCursorPos`, and breaks runaway `PeekMessageA` cursor-message storms (`WM_MOUSEMOVE`/`WM_SETCURSOR`/`WM_NCMOUSEMOVE`) synthesized by CrossOver's `winemac.so`. Zero rendering hacks.
3. **Graphics settings locked to Low (`ATHENA_AOT3_GPU_TIER_FIX=1`)** — Maps D3DMetal's `"AMD Compatibility Mode"` (`vid=0x1002`, where missing `amdadlx64.dll` yields `0.0` TFLOPS and triggers Katana's Tier 0 Low-only clamp) into the engine's own AMD tier table based on real `DedicatedVideoMemory` (`>= 12 GB` -> High/unlocked, `8–12 GB` -> Medium) while preserving `VendorId=0x1002`.
4. **PSO pre-warm memory bloat (`ATHENA_AOT3_SKIP_PSO_BIN=1`)** — Virtually hides `asset/shader/pso.bin` via `CreateFileW`/`CreateFileA`/`GetFileAttributesW` so Katana compiles only used PSOs on demand, saving ~4.5–5.3 GB of unified memory and preventing `AGX: exceeded compiled variants footprint limit` without altering any game files on disk.

All four fixes default to ON (`1`) and can be disabled individually via environment variables. Set `ATHENA_AOT3_LOG=1` for opt-in diagnostics (`C:\athena-aot3.log`).

## Companion Video Bridge

Main-menu and cutscene VP9/WebM video playback is handled separately by `runtime/proxies/katana-video-bridge/` (`amd_ags_x64-katana.dll` + `mgvf-asf-reader.dll`), built from upstream **MacGameFix** GPL-3.0 sources.

## Building

```bash
bash scripts/build-aot3-proxy.sh
```
