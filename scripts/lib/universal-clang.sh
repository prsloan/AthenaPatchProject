#!/usr/bin/env bash
# Shared by the scripts that build Athena Patch's native macOS binaries: the clang flags for a
# universal (arm64 + x86_64) build, and the ad-hoc signature a fresh dylib needs before it loads.
#
# Usage (after sourcing this file):
#   /usr/bin/clang "${ATHENA_UNIVERSAL_DYLIB_FLAGS[@]}" -install_name "@rpath/$NAME" -o "$OUT" src.c
#   finish_universal_dylib "$OUT"
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later

# The oldest macOS these binaries load on.
ATHENA_MACOS_MIN_VERSION="15.0"

# Flags every universal binary is built with, test harnesses included.
ATHENA_UNIVERSAL_FLAGS=(
    -arch arm64 -arch x86_64
    "-mmacosx-version-min=$ATHENA_MACOS_MIN_VERSION"
    -O2 -Wall -Wextra -Werror
)

# Flags for a dylib that ships: the same, and no API newer than the minimum macOS unguarded.
ATHENA_UNIVERSAL_DYLIB_FLAGS=(
    "${ATHENA_UNIVERSAL_FLAGS[@]}"
    -Werror=unguarded-availability-new
    -dynamiclib
)

adhoc_sign() {
    /usr/bin/codesign -f -s - "$1" 2>/dev/null
}

# Signs a freshly linked dylib ad hoc and prints where it is and its SHA-256.
finish_universal_dylib() {
    local out="$1"
    adhoc_sign "$out"
    echo "Built universal $(basename "$out") -> $out"
    shasum -a 256 "$out"
}
