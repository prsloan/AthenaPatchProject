#!/usr/bin/env bash
# Native universal (arm64 + x86_64) unit test for athena-winemac.dylib.
# Builds athena-winemac.dylib into a scratch directory, compiles the Objective-C runtime
# swizzle harness for both arm64 and x86_64, and verifies both architectures pass.
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

DYLIB="$WORK/athena-winemac.dylib"
bash "$ROOT/scripts/build-winemac-hooks.sh" "$DYLIB" >/dev/null

/usr/bin/clang \
    -arch arm64 -arch x86_64 \
    -mmacosx-version-min=15.0 \
    -fobjc-arc -O2 -Wall -Wextra -Werror \
    -framework Foundation -framework CoreGraphics \
    "$HERE/test-winemac-hooks.m" \
    -o "$WORK/test-winemac-hooks"
/usr/bin/codesign -f -s - "$WORK/test-winemac-hooks" 2>/dev/null

if [[ "$(uname -m)" == "arm64" ]]; then
    arch -arm64 "$WORK/test-winemac-hooks" "$DYLIB"
    if /usr/bin/pgrep -q oahd 2>/dev/null || arch -x86_64 /usr/bin/true 2>/dev/null; then
        arch -x86_64 "$WORK/test-winemac-hooks" "$DYLIB"
    else
        echo "note: Rosetta 2 unavailable; skipped x86_64 slice execution"
    fi
else
    "$WORK/test-winemac-hooks" "$DYLIB"
fi
