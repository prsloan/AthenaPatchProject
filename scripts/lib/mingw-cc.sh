#!/usr/bin/env bash
# Shared by the Windows proxy build scripts: finds 64-bit or 32-bit mingw-w64 C compilers.
#
# Usage (after sourcing this file):
#   CC="$(find_mingw64_cc)"
#   CC="$(find_mingw32_cc)"
#
# Honors MGVF_MINGW_CC / ATHENA_MINGW32_CC, then the llvm-mingw toolchain under ~/.local/cxge, then PATH.
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later

_find_mingw_cc() {
    local override="$1" arch="$2" cc="$1" candidate
    if [ -z "$cc" ]; then
        for candidate in \
            "$HOME/.local/cxge/toolchains/llvm-mingw/bin/${arch}-w64-mingw32-clang" \
            "${arch}-w64-mingw32-clang" "${arch}-w64-mingw32-gcc"; do
            if [[ "$candidate" = */* ]]; then
                [ -x "$candidate" ] && { cc="$candidate"; break; }
            elif command -v "$candidate" >/dev/null 2>&1; then
                cc="$candidate"; break
            fi
        done
    fi
    [ -n "$cc" ] || { echo "error: no ${arch}-w64-mingw32 C compiler found" >&2; return 1; }
    printf '%s\n' "$cc"
}

find_mingw64_cc() {
    _find_mingw_cc "${MGVF_MINGW_CC:-}" "x86_64"
}

find_mingw32_cc() {
    _find_mingw_cc "${ATHENA_MINGW32_CC:-}" "i686"
}
