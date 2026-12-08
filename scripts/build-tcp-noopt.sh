#!/usr/bin/env bash
# Build the universal (arm64 + x86_64) tcp-noopt.dylib NotProton plugin for Red Dead Online.
# Output defaults to runtime/build/tcp-noopt.dylib (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-tcp-noopt.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/notproton-plugins/tcp-noopt.c"
OUT="${1:-$ROOT/runtime/build/tcp-noopt.dylib}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

/usr/bin/clang \
    -arch arm64 -arch x86_64 \
    -mmacosx-version-min=15.0 \
    -Werror=unguarded-availability-new \
    -std=c17 -dynamiclib -O2 -Wall -Wextra \
    -install_name "@rpath/tcp-noopt.dylib" \
    -o "$WORK/tcp-noopt.dylib" \
    "$SRC"

/usr/bin/codesign -f -s - "$WORK/tcp-noopt.dylib" 2>/dev/null
mv -f "$WORK/tcp-noopt.dylib" "$OUT"
echo "Built tcp-noopt.dylib -> $OUT"
shasum -a 256 "$OUT"
