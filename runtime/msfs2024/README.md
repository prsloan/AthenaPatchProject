# MSFS 2024 Apple Silicon FEX Stack — Source Patches & Provenance

This directory contains the **pure-source** patch series and tools that produce Athena Patch's Microsoft Flight Simulator 2024 (Steam AppID `2537590`) runner stacks for Apple Silicon under NotProton's CrossOver `27.0.0.41428` (Wine 11.23) and `27.0.0.41303` (Wine 11.21) FEX (ARM64EC) runners.

> **Pure-source policy:** Compiled `.dll`, `.so`, and `.dylib` binaries are never committed to Git. End users download the SHA-256-verified `msfs2024-fex-stack.tar.gz` (graphics/FEX + `41303`) and `msfs2024-fex-41428-stack.tar.gz` (`41428` Wine overlay) archives via `PayloadRepository` from GitHub Releases; developers can stage binaries locally into gitignored `runtime/build/msfs2024/` and `runtime/build/msfs2024-41428/`.

## Patch Series & Upstream Bases

| Series | Base | License |
|---|---|---|
| `patches/wine-27.0.0.41428-arm64/` (`0001`–`0013`) | CrossOver `27.0.0.41428` Wine 11.23 ARM64EC tree + MacGameFix `NTDLL_ARM64` patches (`wine-11.21` `0021`, `0022`, `0026`, `0027`, `0037`) (ports of Highball x86 debug registers onto Wine 11.23 `struct xcontext`, `MAP_JIT` race-safe fallback, `HB_FAULT_FASTPATH`, `HB_LOCAL_TIMER`, async XInput rumble worker, `advapi32` CredEnumerate fix, `win32u`/`winemac` Vulkan shared memory with `fd_desc`, `colorcnv`/`msvproc` video fixes) | LGPL-2.1-or-later |
| `patches/wine-27.0.0.41303-arm64/` (`0001`–`0015`) | Pristine CrossOver `27.0.0.41303` Wine 11.21 ARM64EC tree (MacGameFix arm64 engine patches + Highball ports: x86 debug registers, `MAP_JIT` race-safe fallback, `HB_FAULT_FASTPATH`, `HB_LOCAL_TIMER` + `NtSetTimer` clamp, async XInput rumble worker, `advapi32` CredEnumerate fix, `win32u`/`winemac` Vulkan shared memory, `colorcnv`/`msvproc` video fixes) | LGPL-2.1-or-later |
| `patches/moltenvk/` (`0018`–`0042`) | KhronosGroup/MoltenVK `db66022` (1.4.2) + Highball `0001`–`0017` (tail arrays, `HB_MVK_UNTRACKED`, `HB_MVK_SKIP_BDA_USE_RES`, `HB_MVK_ASYNC_DEFER_RELEASE`, `HB_MVK_TRIM_BUFPOOL`, `HB_MVK_COMPUTE_BARRIER_MERGE`, `HB_MVK_LENIENT_INTERFACES`, attachment-less tile-memory cap, unified-memory `encodeDirectCopyResults`, VRAM percentage cap, B-29 zero-churn temp buffers, B-32 interleaved tessellation batching + reflection strides + `heapTextureSizeAndAlign` cache, `hb7` pipeline cache tag bump for B-33) | Apache-2.0 |
| `patches/spirv-cross/` (`0005`–`0007`) | KhronosGroup/SPIRV-Cross `6c09849f` + Highball `0001`–`0004` (`argument_buffer_tail_array_limit` v2, B-33 mixed-usage bindless descriptor array `texture*` preservation with call-site `depth*` casts) | Apache-2.0 |
| `patches/vkd3d-proton/` (`0011`–`0014`) | HansKristian-Work/vkd3d-proton `3b10bd7a` (v3.0.1) + Highball `0001`–`0010` + dxil-spirv `62dbb07f` (negative pipeline cache, pre-SPIR-V `HB_VKD3D_GS_FASTFAIL`, viewport-bounded attachment-less `renderArea`, the stack's settings as built-in defaults) | LGPL-2.1-or-later / MIT |
| `tools/patch-xtajit64-keepafp.py` | Reproducible 1-instruction `ExitFunctionEC` keep-AFP patch on Highball FEX `xtajit64.dll` (`a6e116bc` → `4c9bf4ce`, eliminates serializing `msr fpcr` exits while keeping hardware `FEAT_AFP` in JIT) | MIT |

Additional unmodified upstream components in the runtime stack:
- Highball FEX `libarm64ecfex.so` (FEX 2610 + Highball FEX `0001`–`0023`, MIT)
- Highball DXVK `dxgi.dll`, `d3d11.dll`, `d3d10core.dll` (zlib)
- NotProton's `ntdll-patch` Steam-bridge detour applied to `ntdll.dll`

## Built-in defaults

NotProton lets a plugin section export at most 16 variables before Wine starts (`env =` lines), and the Windows DLLs and `ntdll.so` read theirs before anything later can set them. So that the recommended profile does not spend those lines on settings that never change, the binaries built here default to them. The manifest lists them under `builtInEnv`; they are not exported unless a profile overrides one.

| Setting | Built-in value | Binary | To change it |
|---|---|---|---|
| `VKD3D_CONFIG` | `force_native_fp16,no_staggered_submit` | `d3d12core.dll` (vkd3d-proton `0014`) | set the variable (`none` for stock behaviour) |
| `VKD3D_DISABLE_EXTENSIONS` | `VK_KHR_maintenance7` | `d3d12core.dll` | set the variable (`none` to disable nothing) |
| `VKD3D_FEATURE_LEVEL` | `12_1` | `d3d12core.dll` | set the variable |
| `VKD3D_SHADER_MODEL` | `6_7` | `d3d12core.dll` | set the variable |
| `HB_VKD3D_GS_FASTFAIL` | on | `d3d12core.dll` | `=0` |
| `HB_FAULT_FASTPATH` | on | `ntdll.so` (Wine `41303` `0015`, `41428` `0013`) | `=0` |
| `HB_LOCAL_TIMER` | on | `ntdll.so` | `=0` |

`HB_FEX_MAPJIT` is deliberately not one of them: Highball FEX (`xtajit64.dll`, not built here) reads the same variable for its half of the `MAP_JIT` write toggle, so it stays in `defaultEnv` and both halves see it.

## Rebuilding `ntdll.so` and `d3d12core.dll`

Both recipes were checked by rebuilding the previous series unchanged: every section of the result matched the published binary (the PE differed only in its link timestamp and checksum).

- **`ntdll.so`**: apply the series to its base (table above) and build the arm64 side as MacGameFix's `engine/build.sh` does: Apple `clang -arch arm64`, `-mmacosx-version-min=14.0`, `--host=aarch64-apple-darwin --enable-archs=aarch64,arm64ec`, the same `--without-*` list, `LDFLAGS` with `-Wl,-headerpad_max_install_names`, then `make dlls/ntdll/all`. Finish with `strip -x`, for `41428` only `install_name_tool -add_rpath @loader_path/../../../lib/aarch64`, and `codesign -f -s -`.
- **`d3d12core.dll`**: apply `0011`–`0014` to the vkd3d-proton base, `ninja -C build`, `x86_64-w64-mingw32-strip --strip-unneeded build/libs/d3d12core/d3d12core.dll`, then write Wine's builtin marker (`Wine builtin DLL` followed by 16 zero bytes) at file offset `0x40`. `d3d12.dll` is unaffected by `0014`.

## How the archive reaches a release

The prebuilt archives are published as `msfs2024-stack-<n>` pre-releases and pinned by URL and SHA-256 in `stack-archive.pin` (primary graphics/FEX + `41303` stack) and `stack-41428-archive.pin` (`41428` Wine overlay). The release build downloads them, verifies them against those pins and against `stack-checksums.sha256` / `stack-41428-checksums.sha256`, and ships them unchanged. See "The MSFS 2024 runner stack" in `docs/RELEASING.md`.

## Local Developer Staging

```bash
# Stage verified binaries from ../msfs2024-lab/bin into runtime/build/msfs2024/
bash scripts/stage-msfs2024-stack.sh

# Optionally package dist/msfs2024-fex-stack.tar.gz for GitHub Releases
bash scripts/stage-msfs2024-stack.sh --archive dist/msfs2024-fex-stack.tar.gz
```
