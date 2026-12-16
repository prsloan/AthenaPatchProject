#!/usr/bin/env bash
# Build Athena Patch's universal (arm64 + x86_64) athena-winemac.dylib NotProton plugin.
# Output defaults to runtime/build/athena-winemac.dylib (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-winemac-hooks.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/winemac-hooks/athena-winemac.m"
OUT="${1:-$ROOT/runtime/build/athena-winemac.dylib}"
DYLIB_NAME="$(basename "$OUT")"

mkdir -p "$(dirname "$OUT")"

/usr/bin/clang \
    -arch arm64 -arch x86_64 \
    -mmacosx-version-min=15.0 \
    -Werror=unguarded-availability-new \
    -fobjc-arc -dynamiclib -O2 -Wall -Wextra -Werror \
    -install_name "@rpath/$DYLIB_NAME" \
    -framework Foundation -framework CoreGraphics \
    -o "$OUT" \
    "$SRC"

/usr/bin/codesign -f -s - "$OUT" 2>/dev/null
echo "Built universal $DYLIB_NAME -> $OUT"
shasum -a 256 "$OUT"
