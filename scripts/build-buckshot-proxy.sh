#!/usr/bin/env bash
# Build the Buckshot Roulette Godot 4 / MoltenVK + WASAPI proxy DLL from source.
# Output defaults to runtime/build/steam_api64-buckshot.dll (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-buckshot-proxy.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/proxies/buckshot"
OUT="${1:-$ROOT/runtime/build/steam_api64-buckshot.dll}"

source "$ROOT/scripts/lib/mingw-cc.sh"
CC="$(find_mingw64_cc)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

"$CC" -shared -O2 -Wall \
    -o "$WORK/steam_api64-buckshot.dll" \
    "$SRC/godot-crossover-fix.c" "$SRC/steam_api64.def" \
    -Wl,--enable-stdcall-fixup -Wl,--no-insert-timestamp \
    -lole32 -luuid -lkernel32 -static-libgcc

mv -f "$WORK/steam_api64-buckshot.dll" "$OUT"
echo "Built steam_api64-buckshot.dll -> $OUT"
shasum -a 256 "$OUT"
