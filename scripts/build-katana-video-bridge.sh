#!/usr/bin/env bash
# Build the Katana Engine D3D11/Media Foundation video bridge DLL (amd_ags_x64-katana.dll)
# from upstream MacGameFix GPL-3.0 sources (legacy/fixes/dwo-video-bridge.c).
# Output defaults to runtime/build/amd_ags_x64-katana.dll (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-katana-video-bridge.sh [output_path]
#
# Upstream attribution: MacGameFix (https://github.com/MathiasKowoll/MacGameFix), GPL-3.0-or-later.
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LEGACY="$ROOT/legacy/fixes"
DEF="$ROOT/runtime/proxies/katana-video-bridge/amd_ags_x64-katana.def"
OUT="${1:-$ROOT/runtime/build/amd_ags_x64-katana.dll}"

CC="${MGVF_MINGW_CC:-}"
if [ -z "$CC" ]; then
    for candidate in \
        "$HOME/.local/cxge/toolchains/llvm-mingw/bin/x86_64-w64-mingw32-clang" \
        x86_64-w64-mingw32-clang x86_64-w64-mingw32-gcc; do
        if [[ "$candidate" = */* ]]; then
            [ -x "$candidate" ] && { CC="$candidate"; break; }
        elif command -v "$candidate" >/dev/null 2>&1; then
            CC="$candidate"; break
        fi
    done
fi
[ -n "$CC" ] || { echo "error: no x86_64-w64-mingw32 C compiler found" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

"$CC" -shared -O2 -I"$LEGACY" \
    -o "$WORK/amd_ags_x64-katana.dll" \
    "$LEGACY/dwo-video-bridge.c" "$DEF" \
    -Wl,--enable-stdcall-fixup \
    -lmfuuid -lole32 -luuid -lshlwapi -lkernel32 -static-libgcc

mv -f "$WORK/amd_ags_x64-katana.dll" "$OUT"
if [ "$(dirname "$OUT")" = "$ROOT/runtime/build" ]; then
    cp "$ROOT/runtime/proxies/katana-video-bridge/mgvf-own-decoder-first.txt" "$ROOT/runtime/build/mgvf-own-decoder-first.txt"
    cp "$ROOT/legacy/fixes/mgvf-asf-reader-LICENCES.md" "$ROOT/runtime/build/mgvf-asf-reader-LICENCES.md"
fi
echo "Built amd_ags_x64-katana.dll -> $OUT"
shasum -a 256 "$OUT"
