#!/usr/bin/env bash
# Build the universal (arm64 + x86_64) Rosetta Metal pipeline cache NotProton plugin dylib from
# Athena Patch's pure-source tree (derived from MacGameFix's GPL-3.0 pbz-pipeline-cache).
# Output defaults to runtime/build/athena-pipeline-cache.dylib (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-pipeline-cache.sh [output_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/pipeline-cache"
OUT="${1:-$ROOT/runtime/build/athena-pipeline-cache.dylib}"

# pipeline_cache.mm names Metal 4's classes (MTL4CompilerDescriptor and others), which are only in
# the macOS 26 SDK and later. GitHub's macos-15 runners select Xcode 16.4 (macOS 15.5 SDK) and
# keep Xcode 26 beside it, so where the selected SDK is too old this build alone moves to the
# newest installed Xcode that has them. Nothing else in the calling job changes toolchain.
METAL4_HEADER="System/Library/Frameworks/Metal.framework/Headers/MTL4Compiler.h"
has_metal4_sdk() {
    local sdk
    sdk="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null)" || return 1
    [ -f "$sdk/$METAL4_HEADER" ]
}
if ! has_metal4_sdk; then
    while IFS= read -r xcode; do
        export DEVELOPER_DIR="$xcode/Contents/Developer"
        has_metal4_sdk && break
        unset DEVELOPER_DIR
    done < <(ls -d /Applications/Xcode*.app 2>/dev/null | sort -rV)
    if ! has_metal4_sdk; then
        echo "error: athena-pipeline-cache.dylib needs the macOS 26 SDK or later (Xcode 26+); none found" >&2
        exit 1
    fi
    echo "Selected SDK has no Metal 4 headers; building with $DEVELOPER_DIR"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

/usr/bin/clang++ -arch x86_64 -arch arm64 -std=c++17 -dynamiclib -mmacosx-version-min=14.0 \
    -Wall -Wextra -Werror -I"$SRC" \
    "$SRC/rosetta_pipeline_cache.mm" "$SRC/pipeline_cache.mm" \
    -framework Foundation -framework Metal \
    -install_name @rpath/athena-pipeline-cache.dylib \
    -o "$WORK/athena-pipeline-cache.dylib"

codesign --force --sign - "$WORK/athena-pipeline-cache.dylib" 2>/dev/null || true
mv -f "$WORK/athena-pipeline-cache.dylib" "$OUT"
chmod 755 "$OUT"

echo "Built universal athena-pipeline-cache.dylib -> $OUT"
shasum -a 256 "$OUT"
