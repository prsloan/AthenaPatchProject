#!/usr/bin/env bash
# Native Metal verification for Athena's MSFS 2024 D3DMetal 4 fixes inside athena-engine.dylib
# (test_msfs_d3dm.m says what each mode checks):
#   1. Zero-copy MTLHeap placement aliasing for BC1_RGBA (128x128) -> RGBA16Uint (32x32) views,
#      and what happens to a view that cannot be aliased.
#   2. Cross-queue MTLSharedEvent serialization between MTLCommandQueue blits to shareable 4K
#      BGRA8 textures and MTL4CommandQueue commits (when Metal 4 is available on the host), with
#      its watchdog.
# Also checks that the library does not link Metal or Foundation, which every game's processes
# would then load.
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

DYLIB="$WORK/athena-engine.dylib"
bash "$ROOT/scripts/build-engine.sh" "$DYLIB" >/dev/null

if /usr/bin/otool -L "$DYLIB" | grep -E 'Metal\.framework|Foundation\.framework'; then
    echo "FAIL: athena-engine.dylib links Metal or Foundation" >&2
    exit 1
fi

/usr/bin/clang -O2 -Wall -Wextra -Werror -framework Foundation -framework Metal \
    -I "$ROOT/runtime/engine-hooks/msfs-d3dmetal" \
    "$HERE/test_msfs_d3dm.m" -o "$WORK/test_msfs_d3dm"
/usr/bin/codesign -f -s - "$WORK/test_msfs_d3dm" 2>/dev/null

# An empty ATHENA_PATCH_HOME, so no profile of this Mac's own reaches the test.
mkdir -p "$WORK/home"
run_mode() {
    local mode="$1"
    shift
    env ATHENA_PATCH_HOME="$WORK/home" \
        STEAM_COMPAT_APP_ID=2537590 \
        MGF_ENGINE_FIXES=msfs-d3dmetal \
        ATHENA_MSFS_D3DM_FORCE_ARM=1 \
        DYLD_INSERT_LIBRARIES="$DYLIB" \
        "$@" "$WORK/test_msfs_d3dm" "$mode"
}

run_mode alias-and-sync
run_mode detached ATHENA_MSFS_D3DM_BC_DETACHED=1

status=0
run_mode stock 2>"$WORK/stock.log" || status=$?
if [ "$status" -ne 42 ]; then
    cat "$WORK/stock.log" >&2
    echo "FAIL: an unaliasable view should be refused by Metal itself (exit 42), got $status" >&2
    exit 1
fi
echo "PASS (stock): Metal refused the view that has no alias"
