#!/usr/bin/env bash
# Build Athena Patch's universal (arm64 + x86_64) athena-engine.dylib with embedded .env profile loader.
# Output defaults to runtime/build/athena-engine.dylib (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-engine.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib/universal-clang.sh
source "$ROOT/scripts/lib/universal-clang.sh"
SRC="$ROOT/runtime/engine-hooks"
HOOKABLE="$ROOT/legacy/fixes/d3dmetal-hookable/mgf-d3dmetal-hookable.c"
OUT="${1:-$ROOT/runtime/build/athena-engine.dylib}"
DYLIB_NAME="$(basename "$OUT")"

mkdir -p "$(dirname "$OUT")"

/usr/bin/clang \
    "${ATHENA_UNIVERSAL_DYLIB_FLAGS[@]}" \
    -std=c17 \
    -install_name "@rpath/$DYLIB_NAME" \
    -framework Foundation \
    -framework Metal \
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
    "$SRC/msfs-d3dmetal/athena-msfs-d3dmetal.m" \
    "$SRC/mgf-signals.c" \
    -DMGF_ENGINE "$HOOKABLE"

finish_universal_dylib "$OUT"
