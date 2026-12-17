#!/usr/bin/env bash
# Build the Forza Horizon 6 NotProton-injected plugin DLL from Athena Patch's source tree.
# Output defaults to runtime/build/athena-fh6-plugin.dll (gitignored; never committed to Git).
#
# Built with -DMGF_FH6_PROFILE=1 -DMGF_FH6_INJECT=1: instead of sitting in front of D3DMetal as a
# game-folder d3d12.dll (requiring a prefix-specific apd12.dll alias), NotProton injects this
# export-free DLL directly into forzahorizon6.exe where it hooks D3DMetal's D3D12CreateDevice and
# D3D12GetInterface in memory, installs the Xbox sign-in DeviceIoControl hook on advapi32.dll,
# clamps K32GetProcessMemoryInfo, and arms the 41303/41428 software exception chain + guarded
# sound interpreter.
#
# Usage:
#   bash scripts/build-fh6-plugin.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/d3d12-proxy/fh6"
INTERP="$ROOT/runtime/engine-hooks/rosetta-interp/mgf-x64-interp.c"
OUT="${1:-$ROOT/runtime/build/athena-fh6-plugin.dll}"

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

"$CC" -shared -O2 -Wall -static-libgcc -DMGF_FH6_PROFILE=1 -DMGF_FH6_INJECT=1 \
    -Wl,--exclude-all-symbols -Wl,--no-insert-timestamp \
    -o "$WORK/athena-fh6-plugin.dll" \
    "$SRC/d3d12.c" "$SRC/dxil_shadingrate.c" "$SRC/inspect.c" \
    "$INTERP" -lntdll

mv -f "$WORK/athena-fh6-plugin.dll" "$OUT"
echo "Built athena-fh6-plugin.dll -> $OUT"
shasum -a 256 "$OUT"
