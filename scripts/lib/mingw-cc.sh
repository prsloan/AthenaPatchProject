#!/usr/bin/env bash
# Shared by the Windows proxy build scripts: finds a 64-bit mingw-w64 C compiler.
#
# Usage (after sourcing this file):
#   CC="$(find_mingw64_cc)"
#
# Honors MGVF_MINGW_CC, then the llvm-mingw toolchain under ~/.local/cxge, then PATH.
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later

find_mingw64_cc() {
    local cc="${MGVF_MINGW_CC:-}" candidate
    if [ -z "$cc" ]; then
        for candidate in \
            "$HOME/.local/cxge/toolchains/llvm-mingw/bin/x86_64-w64-mingw32-clang" \
            x86_64-w64-mingw32-clang x86_64-w64-mingw32-gcc; do
            if [[ "$candidate" = */* ]]; then
                [ -x "$candidate" ] && { cc="$candidate"; break; }
            elif command -v "$candidate" >/dev/null 2>&1; then
                cc="$candidate"; break
            fi
        done
    fi
    [ -n "$cc" ] || { echo "error: no x86_64-w64-mingw32 C compiler found" >&2; return 1; }
    printf '%s\n' "$cc"
}
