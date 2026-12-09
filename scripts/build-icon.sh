#!/usr/bin/env bash
# Generate macOS AppIcon.icns at build time from pure-source assets/AppIcon.svg using built-in
# macOS tools (qlmanage + sips + iconutil). Output is gitignored (never committed to Git).
#
# Usage:
#   bash scripts/build-icon.sh [output_icns_path]
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/assets/AppIcon.svg"
OUT="${1:-$ROOT/runtime/build/AppIcon.icns}"

[[ -f "$SRC" ]] || { echo "error: missing $SRC" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

qlmanage -t -s 1024 -o "$TMP" "$SRC" >/dev/null 2>&1
MASTER="$TMP/$(basename "$SRC").png"
[[ -f "$MASTER" ]] || { echo "error: qlmanage failed to render $SRC" >&2; exit 1; }

ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"

for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$MASTER" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$MASTER" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done

mkdir -p "$(dirname "$OUT")"
iconutil -c icns "$ICONSET" -o "$OUT"
echo "Generated $OUT from $SRC"
