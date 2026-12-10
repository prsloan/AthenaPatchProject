#!/usr/bin/env bash
# Build the Attack on Titan 3 / A.O.T. 3 DEMO Athena Patch proxy DLL from source.
# Output defaults to runtime/build/steam_api64-aot3.dll (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-aot3-proxy.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/proxies/aot3"
OUT="${1:-$ROOT/runtime/build/steam_api64-aot3.dll}"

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

"$CC" -shared -O2 -Wall -Wextra \
    -o "$WORK/steam_api64-aot3.dll" \
    "$SRC/athena-aot3-proxy.c" "$SRC/steam_api64.def" \
    -Wl,--enable-stdcall-fixup \
    -lole32 -luuid -lkernel32 -static-libgcc

mv -f "$WORK/steam_api64-aot3.dll" "$OUT"
echo "Built steam_api64-aot3.dll -> $OUT"
shasum -a 256 "$OUT"
