#!/usr/bin/env bash
# Stage the SHA-256-verified MSFS 2024 FEX runner stack binaries from msfs2024-lab into
# gitignored runtime/build/msfs2024/ (and optionally package msfs2024-fex-stack.tar.gz).
#
# Usage:
#   bash scripts/stage-msfs2024-stack.sh [--lab-dir /path/to/msfs2024-lab] [--archive dist/msfs2024-fex-stack.tar.gz]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LAB_DIR="${MSFS2024_LAB_DIR:-$ROOT/../msfs2024-lab}"
OUT_DIR="$ROOT/runtime/build/msfs2024"
CHECKSUMS="$ROOT/runtime/msfs2024/stack-checksums.sha256"
ARCHIVE_OUT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --lab-dir)
            [[ $# -ge 2 ]] || { echo "error: --lab-dir requires a value" >&2; exit 2; }
            LAB_DIR="$2"; shift 2 ;;
        --out-dir)
            [[ $# -ge 2 ]] || { echo "error: --out-dir requires a value" >&2; exit 2; }
            OUT_DIR="$2"; shift 2 ;;
        --archive)
            [[ $# -ge 2 ]] || { echo "error: --archive requires a value" >&2; exit 2; }
            ARCHIVE_OUT="$2"; shift 2 ;;
        -h|--help)
            sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "error: unknown option '$1'" >&2; exit 2 ;;
    esac
done

[[ -d "$LAB_DIR/bin" ]] || { echo "error: MSFS lab bin directory not found at $LAB_DIR/bin" >&2; exit 1; }
[[ -f "$CHECKSUMS" ]] || { echo "error: missing $CHECKSUMS" >&2; exit 1; }

mkdir -p "$OUT_DIR"

# Map clean runtime/build/msfs2024/<name> <- lab bin/<sha8>-<name>
staged=0
while read -r expected_sha name; do
    [[ -z "$expected_sha" || "$expected_sha" == \#* ]] && continue
    matched=""
    for candidate in "$LAB_DIR/bin/"*"-$name"; do
        [[ -f "$candidate" ]] || continue
        got="$(shasum -a 256 "$candidate" | awk '{print $1}')"
        if [[ "$got" == "$expected_sha" ]]; then
            matched="$candidate"
            break
        fi
    done
    if [[ -z "$matched" ]]; then
        echo "error: no binary matching $name ($expected_sha) in $LAB_DIR/bin" >&2
        exit 1
    fi
    tmp="$OUT_DIR/.$name.stage.$$"
    cp -p "$matched" "$tmp"
    mv -f "$tmp" "$OUT_DIR/$name"
    staged=$((staged + 1))
done < "$CHECKSUMS"

(cd "$OUT_DIR" && shasum -a 256 -c --quiet "$CHECKSUMS")
echo "Staged and verified $staged MSFS 2024 stack binaries -> $OUT_DIR"

if [[ -n "$ARCHIVE_OUT" ]]; then
    mkdir -p "$(dirname "$ARCHIVE_OUT")"
    # Neutral owner and no macOS metadata, so the archive does not carry the builder's account name.
    COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs --uid 0 --gid 0 --uname root --gname wheel \
        -czf "$ARCHIVE_OUT" -C "$(dirname "$OUT_DIR")" "$(basename "$OUT_DIR")"
    echo "Packaged archive -> $ARCHIVE_OUT"
    shasum -a 256 "$ARCHIVE_OUT"
fi
