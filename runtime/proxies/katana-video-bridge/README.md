# Katana Engine Video Bridge (`amd_ags_x64-katana.dll` + `mgvf-asf-reader.dll`)

Upstream **MacGameFix** (GPL-3.0) D3D11/Media Foundation video bridge and software WebM/VP9/ASF reader, packaged in its own reusable area of concern for Koei Tecmo Katana Engine D3D12 titles (such as **Attack on Titan 3 / A.O.T. 3 DEMO** and **Nioh 3**).

## Attribution & Licensing

- **Upstream Author:** MacGameFix ([github.com/MathiasKowoll/MacGameFix](https://github.com/MathiasKowoll/MacGameFix)), licensed under **GPL-3.0-or-later**.
- **Bridge source:** `legacy/fixes/dwo-video-bridge.c` (compiled with `amd_ags_x64-katana.def` into `amd_ags_x64-katana.dll`, forwarding all 37 AGS exports to `amd_ags_x64_real.dll`).
- **Software decoder source:** `legacy/fixes/{asf-reader.c, wmv-dmo.c, wm-reader.c, dshow-graph.c}` linked against a minimal static LGPL-2.1+ FFmpeg 9.0.2 build (`mgvf-asf-reader.dll`). See `legacy/fixes/mgvf-asf-reader-LICENCES.md` (shipped alongside the DLL) for full FFmpeg LGPL notices.
- **Marker:** `mgvf-own-decoder-first.txt` instructs the bridge to decode VP9/WebM via `mgvf-asf-reader.dll` before Wine's Media Foundation decoder, avoiding VideoToolbox magenta-block artifacts under CrossOver Preview 27.

## Building

```bash
bash scripts/build-katana-video-bridge.sh
bash scripts/build-mgvf-asf-reader.sh
```
