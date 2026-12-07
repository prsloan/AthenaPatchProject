#!/usr/bin/env bash
# Build Athena Patch's universal (arm64 + x86_64) mgf-engine.dylib with embedded Athena Patch .env profile loader.
# Output is written to runtime/build/mgf-engine.dylib (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-engine.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/engine-hooks"
HOOKABLE="$ROOT/legacy/fixes/d3dmetal-hookable/mgf-d3dmetal-hookable.c"
OUT="${1:-$ROOT/runtime/build/mgf-engine.dylib}"

mkdir -p "$(dirname "$OUT")"

/usr/bin/clang \
    -arch arm64 -arch x86_64 \
    -mmacosx-version-min=15.0 \
    -Werror=unguarded-availability-new \
    -std=c17 -dynamiclib -O2 -Wall -Wextra -Werror \
    -install_name @rpath/mgf-engine.dylib \
    -o "$OUT" \
    "$SRC/mgf-engine.c" \
    "$SRC/low-allocations/mgf-low-allocations.c" \
    "$SRC/package-family/mgf-package-family.c" \
    "$SRC/timer-overflow/mgf-timer-overflow.c" \
    "$SRC/dualstack-ipv4/mgf-dualstack-ipv4.c" \
    "$SRC/rosetta-cpu/mgf-rosetta-cpu.c" \
    "$SRC/direct-syscall/mgf-direct-syscall.c" \
    "$SRC/once-reentry/mgf-once-reentry.c" \
    "$SRC/enumerator-name/mgf-enumerator-name.c" \
    "$SRC/mgf-signals.c" \
    -DMGF_ENGINE "$HOOKABLE"

/usr/bin/codesign -f -s - "$OUT" 2>/dev/null
echo "Built universal mgf-engine.dylib -> $OUT"
shasum -a 256 "$OUT"
