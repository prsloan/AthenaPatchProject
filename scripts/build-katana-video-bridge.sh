#!/usr/bin/env bash
# Build the Katana Engine D3D11/Media Foundation video bridge DLL (amd_ags_x64-katana.dll)
# from upstream MacGameFix GPL-3.0 sources (legacy/fixes/dwo-video-bridge.c).
# Output defaults to runtime/build/amd_ags_x64-katana.dll (gitignored; never committed to Git).
# The bridge's marker file, mgvf-own-decoder-first.txt, is placed beside the DLL.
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
BRIDGE="$ROOT/runtime/proxies/katana-video-bridge"
OUT="${1:-$ROOT/runtime/build/amd_ags_x64-katana.dll}"

# shellcheck source=scripts/lib/mingw-cc.sh
source "$ROOT/scripts/lib/mingw-cc.sh"
CC="$(find_mingw64_cc)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

"$CC" -shared -O2 -I"$LEGACY" \
    -o "$WORK/amd_ags_x64-katana.dll" \
    "$LEGACY/dwo-video-bridge.c" "$BRIDGE/amd_ags_x64-katana.def" \
    -Wl,--enable-stdcall-fixup -Wl,--no-insert-timestamp \
    -lmfuuid -lole32 -luuid -lshlwapi -lkernel32 -static-libgcc

mv -f "$WORK/amd_ags_x64-katana.dll" "$OUT"
cp "$BRIDGE/mgvf-own-decoder-first.txt" "$(dirname "$OUT")/mgvf-own-decoder-first.txt"
echo "Built amd_ags_x64-katana.dll -> $OUT"
shasum -a 256 "$OUT"
