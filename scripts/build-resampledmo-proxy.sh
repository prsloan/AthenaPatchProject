#!/usr/bin/env bash
# Build the 32-bit Windows IMediaObject audio resampler DMO proxy
# (resampledmo.dll) for Wine WASAPI / NAudio clients (e.g., vPilot Audio for VATSIM).
# Output defaults to runtime/build/resampledmo-x86.dll (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-resampledmo-proxy.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/proxies/resampledmo"
OUT="${1:-$ROOT/runtime/build/resampledmo-x86.dll}"

CC="${ATHENA_MINGW32_CC:-}"
if [ -z "$CC" ]; then
    for candidate in \
        "$HOME/.local/cxge/toolchains/llvm-mingw/bin/i686-w64-mingw32-clang" \
        i686-w64-mingw32-clang i686-w64-mingw32-gcc; do
        if [[ "$candidate" = */* ]]; then
            [ -x "$candidate" ] && { CC="$candidate"; break; }
        elif command -v "$candidate" >/dev/null 2>&1; then
            CC="$candidate"; break
        fi
    done
fi
[ -n "$CC" ] || { echo "error: no i686-w64-mingw32 C compiler found" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

"$CC" -shared -O2 -Wall -Wextra \
    -o "$WORK/resampledmo.dll" \
    "$SRC/resampledmo.c" "$SRC/resampledmo.def" \
    -Wl,--kill-at -Wl,--enable-stdcall-fixup -Wl,--no-insert-timestamp \
    -lole32 -luuid -lkernel32 -lm -static-libgcc

mv -f "$WORK/resampledmo.dll" "$OUT"
echo "Built resampledmo-x86.dll -> $OUT"
shasum -a 256 "$OUT"
