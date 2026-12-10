# Attack on Titan 3 / A.O.T. 3 DEMO — Athena Patch Proxy (`steam_api64-aot3.dll`)

Steamworks export-forwarding compatibility proxy (`athena-aot3-proxy.c` + `steam_api64.def`) for **Attack on Titan 3 / A.O.T. 3** (Steam AppID `2916700`) and **A.O.T. 3 DEMO** (Steam AppID `4517540`) running under NotProton / CrossOver + D3DMetal 4 on Apple Silicon.

## What It Fixes

1. **WASAPI / Spatial Audio crackle (`ATHENA_AOT3_AUDIO_FIX=1`)** — Refuses `ISpatialAudioClient`, `ISpatialAudioClient2`, and `IAudioClient3` so Katana Engine falls back to standard `IAudioClient`, which stops the audio crackling and CoreAudio IOProc churn.
2. **Battle black screen & focus hang (`ATHENA_AOT3_CURSOR_FIX=1`)** — Drops identical `ClipCursor` calls made within 250 ms, drops repeated identical `SetCursorPos` calls beyond two per frame, and ends a `PeekMessageA` drain after 16 consecutive cursor messages (`WM_MOUSEMOVE`/`WM_SETCURSOR`/`WM_NCMOUSEMOVE`), which stops the game's message loop from running forever: the game re-centres the cursor on almost every message, and Wine's server in CrossOver 27.0.0.41303 queues a `WM_MOUSEMOVE` for every `SetCursorPos`, even one that does not move the cursor. Rendering is not touched.
3. **Graphics settings locked to Low (`ATHENA_AOT3_GPU_TIER_FIX=1`)** — Maps D3DMetal's `"AMD Compatibility Mode"` adapter (`VendorId=0x1002`, where the missing `amdadlx64.dll` yields `0.0` TFLOPS and triggers Katana's Tier 0 Low-only clamp) into the engine's own AMD tier table based on real `DedicatedVideoMemory` (`>= 12 GB` -> High/unlocked, `8–12 GB` -> Medium). `VendorId` is left unchanged.
4. **PSO pre-warm memory bloat (`ATHENA_AOT3_SKIP_PSO_BIN=1`)** — Hides `asset/shader/pso.bin` from the game: `CreateFileW`, `CreateFileA`, `GetFileAttributesW`, `FindFirstFileW` and `FindFirstFileExW` report it missing, and directory listings (`FindFirstFileW`/`FindFirstFileExW`/`FindNextFileW`) leave it out. Katana then compiles only the PSOs it uses, on demand, saving ~4.5–5.3 GB of unified memory and avoiding `AGX: exceeded compiled variants footprint limit`. No game file on disk is changed.

All four fixes default to ON (`1`) and can be disabled individually via environment variables. Set `ATHENA_AOT3_LOG=1` for opt-in diagnostics (`C:\athena-aot3.log`).

## Companion Video Bridge

Main-menu and cutscene VP9/WebM video playback is handled separately by `runtime/proxies/katana-video-bridge/` (`amd_ags_x64-katana.dll` + `mgvf-asf-reader.dll`), built from upstream **MacGameFix** GPL-3.0 sources.

## Attribution

The log writer, the vtable and import-table patch helpers, and the `IMMDevice::Activate` refusal are adapted from **MacGameFix**'s `godot-crossover-fix.c` (`runtime/proxies/buckshot/`, GPL-3.0-or-later).

The server-side cause of the cursor-message storm was identified by MacGameFix in [MathiasKowoll/MacGameFix#333](https://github.com/MathiasKowoll/MacGameFix/pull/333), which fixes it with its own `setcursorpos.dll`. Proton fixes it in Wine's server: [ValveSoftware/wine `cb7dbb5605`](https://github.com/ValveSoftware/wine/commit/cb7dbb5605) by Paul Gofman (CodeWeavers). The cursor hooks in this proxy were written independently and take no code from either; once the runner carries the server fix, `ATHENA_AOT3_CURSOR_FIX` can be retired.

## Building

```bash
bash scripts/build-aot3-proxy.sh
```
