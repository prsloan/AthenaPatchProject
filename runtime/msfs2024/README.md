# MSFS 2024 Apple Silicon FEX Stack — Source Patches & Provenance

This directory contains the **pure-source** patch series and tools that produce Athena Patch's Microsoft Flight Simulator 2024 (Steam AppID `2537590`) runner stack for Apple Silicon under NotProton's CrossOver `27.0.0.41303` FEX (ARM64EC) runner.

> **Pure-source policy:** Compiled `.dll`, `.so`, and `.dylib` binaries are never committed to Git. End users download the SHA-256-verified `msfs2024-fex-stack.tar.gz` archive via `PayloadRepository` from GitHub Releases; developers can stage binaries locally into gitignored `runtime/build/msfs2024/` using `scripts/stage-msfs2024-stack.sh`.

## Patch Series & Upstream Bases

| Series | Base | License |
|---|---|---|
| `patches/wine-27.0.0.41303-arm64/` (`0001`–`0014`) | CrossOver `27.0.0.41303` Wine ARM64EC tree (MacGameFix arm64 engine patches + Highball ports: x86 debug registers, `MAP_JIT` race-safe fallback, `HB_FAULT_FASTPATH`, `HB_LOCAL_TIMER` + `NtSetTimer` clamp, async XInput rumble worker, `advapi32` CredEnumerate fix, `win32u`/`winemac` Vulkan shared memory, `colorcnv`/`msvproc` video fixes) | LGPL-2.1-or-later |
| `patches/moltenvk/` (`0018`–`0041`) | KhronosGroup/MoltenVK `db66022` (1.4.2) + Highball `0001`–`0017` (tail arrays `hb5`, `HB_MVK_UNTRACKED`, `HB_MVK_SKIP_BDA_USE_RES`, `HB_MVK_ASYNC_DEFER_RELEASE`, `HB_MVK_TRIM_BUFPOOL`, `HB_MVK_COMPUTE_BARRIER_MERGE`, `HB_MVK_LENIENT_INTERFACES`, attachment-less tile-memory cap, unified-memory `encodeDirectCopyResults`, VRAM percentage cap, B-29 zero-churn temp buffers, B-32 interleaved tessellation batching + reflection strides + `heapTextureSizeAndAlign` cache) | Apache-2.0 |
| `patches/spirv-cross/` (`0005`–`0006`) | KhronosGroup/SPIRV-Cross `6c09849f` + Highball `0001`–`0004` (`argument_buffer_tail_array_limit` v2) | Apache-2.0 |
| `patches/vkd3d-proton/` (`0011`–`0013`) | HansKristian-Work/vkd3d-proton `3b10bd7a` (v3.0.1) + Highball `0001`–`0010` + dxil-spirv `62dbb07f` (negative pipeline cache, pre-SPIR-V `HB_VKD3D_GS_FASTFAIL`, viewport-bounded attachment-less `renderArea`) | LGPL-2.1-or-later / MIT |
| `tools/patch-xtajit64-keepafp.py` | Reproducible 1-instruction `ExitFunctionEC` keep-AFP patch on Highball FEX `xtajit64.dll` (`a6e116bc` → `4c9bf4ce`, eliminates serializing `msr fpcr` exits while keeping hardware `FEAT_AFP` in JIT) | MIT |

Additional unmodified upstream components in the runtime stack:
- Highball FEX `libarm64ecfex.so` (FEX 2610 + Highball FEX `0001`–`0023`, MIT)
- Highball DXVK `dxgi.dll`, `d3d11.dll`, `d3d10core.dll` (zlib)
- NotProton's `ntdll-patch` Steam-bridge detour applied to `ntdll.dll`

## How the archive reaches a release

The prebuilt archive is published once as a `msfs2024-stack-<n>` pre-release and pinned by URL and SHA-256 in `stack-archive.pin`. The release build downloads it, verifies it against that pin and against `stack-checksums.sha256`, and ships it unchanged. See "The MSFS 2024 runner stack" in `docs/RELEASING.md`.

## Local Developer Staging

```bash
# Stage verified binaries from ../msfs2024-lab/bin into runtime/build/msfs2024/
bash scripts/stage-msfs2024-stack.sh

# Optionally package dist/msfs2024-fex-stack.tar.gz for GitHub Releases
bash scripts/stage-msfs2024-stack.sh --archive dist/msfs2024-fex-stack.tar.gz
```
