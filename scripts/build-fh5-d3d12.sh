#!/usr/bin/env bash
# Build the Forza Horizon 5 D3D12 compatibility proxy from Athena Patch's unified d3d12-proxy tree.
# Output defaults to runtime/build/d3d12-fh5.dll (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-fh5-d3d12.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/d3d12-proxy/fh6"
OUT="${1:-$ROOT/runtime/build/d3d12-fh5.dll}"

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

"$CC" -shared -O2 -Wall -static-libgcc -DMGF_FH6_PROFILE=0 \
    -o "$WORK/d3d12.dll" \
    "$SRC/d3d12.c" "$SRC/dxil_shadingrate.c" "$SRC/inspect.c" \
    "$SRC/d3d12.def" -Wl,--no-insert-timestamp -lntdll

mv -f "$WORK/d3d12.dll" "$OUT"
echo "Built unified d3d12-fh5.dll -> $OUT"
shasum -a 256 "$OUT"
