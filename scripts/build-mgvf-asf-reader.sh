#!/usr/bin/env bash
# Build mgvf-asf-reader.dll (MacGameFix software WebM/VP9/ASF Media Foundation reader)
# from upstream MacGameFix GPL-3.0 sources (legacy/fixes/{asf-reader,wmv-dmo,wm-reader,dshow-graph}.c)
# linked statically against a minimal LGPL-2.1+ FFmpeg 9.0.2 build.
# Output defaults to runtime/build/mgvf-asf-reader.dll (gitignored; never committed to Git).
#
# Usage:
#   bash scripts/build-mgvf-asf-reader.sh [output_path]
#
# Upstream attribution: MacGameFix (https://github.com/MathiasKowoll/MacGameFix), GPL-3.0-or-later.
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LEGACY="$ROOT/legacy/fixes"
OUT="${1:-$ROOT/runtime/build/mgvf-asf-reader.dll}"

FFVER="9.0.2"
FFSHA="8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e"
CACHE="${ATHENA_FFMPEG_CACHE:-$HOME/.cache/athena-patch/ffmpeg}"

CC="${MGVF_MINGW_CC:-}"
if [ -z "$CC" ]; then
    for candidate in \
        "$HOME/.local/cxge/toolchains/llvm-mingw/bin/x86_64-w64-mingw32-clang" \
        x86_64-w64-mingw32-clang x86_64-w64-mingw32-gcc; do
        if [[ "$candidate" = */* ]]; then
            [ -x "$candidate" ] && { CC="$candidate"; break; }
        elif command -v "$candidate" >/dev/null 2>&1; then
            CC="$candidate"; break
        fi
    done
fi
[ -n "$CC" ] || { echo "error: no x86_64-w64-mingw32 C compiler found" >&2; exit 1; }

CC_DIR="$(dirname "$(command -v "$CC")")"
export PATH="$CC_DIR:$PATH"
CC_BASENAME="$(basename "$CC")"

mkdir -p "$CACHE"
TAR="$CACHE/ffmpeg-$FFVER.tar.xz"
if [ ! -f "$TAR" ]; then
    echo "Downloading FFmpeg $FFVER source tarball..."
    curl --fail --location --silent --show-error --retry 3 --retry-delay 2 \
        -o "$TAR.tmp" "https://ffmpeg.org/releases/ffmpeg-$FFVER.tar.xz"
    mv -f "$TAR.tmp" "$TAR"
fi
echo "$FFSHA  $TAR" | shasum -a 256 -c - >/dev/null || {
    echo "error: $TAR does not match pinned SHA-256 $FFSHA" >&2
    rm -f "$TAR"
    exit 1
}

FFCODECS="vc1,wmv3,wmv2,wmv1,wmapro,wmav2,vp9,vp8,opus,vorbis"
FFDEMUX="asf,matroska"
FFPARSE="vc1,vp9"
FFBSF="vp9_superframe_split"
CFG_HASH="$(printf '%s|%s|%s|%s|%s' "$CC_BASENAME" "$FFCODECS" "$FFDEMUX" "$FFPARSE" "$FFBSF" | shasum | cut -c1-8)"
PREFIX="$CACHE/win64-$FFVER-$CFG_HASH"

if [ ! -f "$PREFIX/lib/libavcodec.a" ]; then
    echo "Building minimal static FFmpeg $FFVER ($CC_BASENAME) into $PREFIX ..."
    BUILD="$(mktemp -d)"
    trap 'rm -rf "$BUILD"' EXIT
    tar xf "$TAR" -C "$BUILD"
    (
        cd "$BUILD/ffmpeg-$FFVER"
        ./configure --prefix="$PREFIX" --enable-cross-compile --target-os=mingw32 --arch=x86_64 \
            --cross-prefix=x86_64-w64-mingw32- --cc="$CC_BASENAME" \
            --disable-everything --disable-programs --disable-doc --disable-network \
            --disable-autodetect --disable-x86asm --disable-debug \
            --enable-static --disable-shared --enable-w32threads \
            --disable-avdevice --disable-avfilter --disable-swscale --disable-swresample \
            --enable-decoder="$FFCODECS" --enable-demuxer="$FFDEMUX" \
            --enable-parser="$FFPARSE" --enable-bsf="$FFBSF" >/dev/null
        make -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)" >/dev/null
        make install >/dev/null
    )
    rm -rf "$BUILD"
    trap - EXIT
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT")"

"$CC" -shared -O2 -Wall -I"$PREFIX/include" \
    -o "$WORK/mgvf-asf-reader.dll" \
    "$LEGACY/asf-reader.c" "$LEGACY/wmv-dmo.c" "$LEGACY/wm-reader.c" "$LEGACY/dshow-graph.c" \
    "$PREFIX/lib/libavformat.a" "$PREFIX/lib/libavcodec.a" "$PREFIX/lib/libavutil.a" \
    -lmfplat -lmfuuid -lole32 -lstrmiids -luuid -lbcrypt -Wl,--no-insert-timestamp -s

mv -f "$WORK/mgvf-asf-reader.dll" "$OUT"
echo "Built mgvf-asf-reader.dll -> $OUT"
shasum -a 256 "$OUT"
