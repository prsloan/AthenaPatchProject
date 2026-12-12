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

# shellcheck source=scripts/lib/mingw-cc.sh
source "$ROOT/scripts/lib/mingw-cc.sh"
CC="$(find_mingw64_cc)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

"$CC" -shared -O2 -Wall -Wextra \
    -o "$WORK/steam_api64-aot3.dll" \
    "$SRC/athena-aot3-proxy.c" "$SRC/steam_api64.def" \
    -Wl,--enable-stdcall-fixup -Wl,--no-insert-timestamp \
    -lole32 -luuid -lkernel32 -static-libgcc

mv -f "$WORK/steam_api64-aot3.dll" "$OUT"
echo "Built steam_api64-aot3.dll -> $OUT"
shasum -a 256 "$OUT"
