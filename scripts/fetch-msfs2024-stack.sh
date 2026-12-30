#!/usr/bin/env bash
# Download the pinned MSFS 2024 runner stack archive and verify it before anything uses it.
#
# Usage:
#   bash scripts/fetch-msfs2024-stack.sh [--variant 41428] <output-archive-path>
#
# The archive URL and SHA-256 come from runtime/msfs2024/stack-archive.pin (or
# stack-<variant>-archive.pin when --variant is given). Three checks must pass
# before the archive is written to <output-archive-path>:
#   1. the archive's SHA-256 equals the pinned value;
#   2. every entry sits under msfs2024/ (or msfs2024-<variant>/) with no absolute paths or "..";
#   3. the files inside are exactly the ones listed in the matching checksums file,
#      each with the pinned SHA-256.
# On any failure the script exits non-zero and leaves <output-archive-path> untouched.
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VARIANT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --variant)
            [[ $# -ge 2 ]] || { echo "error: --variant requires a value" >&2; exit 2; }
            VARIANT="$2"
            shift 2
            ;;
        -*)
            echo "usage: $(basename "$0") [--variant 41428] <output-archive-path>" >&2
            exit 2
            ;;
        *)
            break
            ;;
    esac
done

[[ $# -eq 1 ]] || { echo "usage: $(basename "$0") [--variant 41428] <output-archive-path>" >&2; exit 2; }
DEST="$1"

if [[ -n "$VARIANT" ]]; then
    [[ "$VARIANT" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "error: invalid --variant '$VARIANT'" >&2; exit 2; }
    PIN="$ROOT/runtime/msfs2024/stack-${VARIANT}-archive.pin"
    CHECKSUMS="$ROOT/runtime/msfs2024/stack-${VARIANT}-checksums.sha256"
    TOP_DIR="msfs2024-${VARIANT}"
else
    PIN="$ROOT/runtime/msfs2024/stack-archive.pin"
    CHECKSUMS="$ROOT/runtime/msfs2024/stack-checksums.sha256"
    TOP_DIR="msfs2024"
fi
[[ -f "$PIN" ]] || { echo "error: missing $PIN" >&2; exit 1; }
[[ -f "$CHECKSUMS" ]] || { echo "error: missing $CHECKSUMS" >&2; exit 1; }

# The pin file is read as data, never sourced.
pin_value() { sed -n "s/^$1=//p" "$PIN" | head -n 1 | tr -d '[:space:]'; }
URL="$(pin_value url)"
EXPECTED="$(pin_value sha256 | tr 'A-F' 'a-f')"
[[ "$URL" == https://* ]] || { echo "error: $PIN has no https url= line" >&2; exit 1; }
[[ "$EXPECTED" =~ ^[0-9a-f]{64}$ ]] || { echo "error: $PIN has no valid sha256= line" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading pinned MSFS 2024 runner stack: $URL"
curl --fail --location --silent --show-error --retry 3 --retry-delay 2 --output "$WORK/stack.tar.gz" "$URL"

ACTUAL="$(shasum -a 256 "$WORK/stack.tar.gz" | awk '{print $1}')"
if [[ "$ACTUAL" != "$EXPECTED" ]]; then
    echo "error: runner stack archive does not match the pinned SHA-256." >&2
    echo "       expected $EXPECTED" >&2
    echo "       actual   $ACTUAL" >&2
    exit 1
fi

# Refuse anything that would land outside $TOP_DIR/ before extracting.
while IFS= read -r entry; do
    case "$entry" in
        "${TOP_DIR}/"|"${TOP_DIR}/"*) ;;
        *) echo "error: unexpected archive entry '$entry'" >&2; exit 1 ;;
    esac
    case "/$entry/" in
        */../*) echo "error: unsafe archive entry '$entry'" >&2; exit 1 ;;
    esac
done < <(tar -tzf "$WORK/stack.tar.gz")

mkdir "$WORK/unpacked"
tar -xzf "$WORK/stack.tar.gz" -C "$WORK/unpacked"
non_regular="$(find "$WORK/unpacked/$TOP_DIR" ! -type f ! -type d)"
if [[ -n "$non_regular" ]]; then
    echo "error: runner stack archive contains unsupported non-regular entries:" >&2
    printf '%s\n' "$non_regular" >&2
    exit 1
fi
(cd "$WORK/unpacked/$TOP_DIR" && shasum -a 256 -c --quiet "$CHECKSUMS")

# The archive must hold exactly the pinned files: nothing missing (checked above) and nothing extra.
expected_names="$(awk 'NF >= 2 && $1 !~ /^#/ {print $2}' "$CHECKSUMS" | sort)"
actual_names="$(cd "$WORK/unpacked/$TOP_DIR" && find . -type f | sed 's|^\./||' | sort)"
if [[ "$expected_names" != "$actual_names" ]]; then
    echo "error: runner stack archive contents differ from $CHECKSUMS:" >&2
    diff <(printf '%s\n' "$expected_names") <(printf '%s\n' "$actual_names") >&2 || true
    exit 1
fi

mkdir -p "$(dirname "$DEST")"
mv -f "$WORK/stack.tar.gz" "$DEST"
echo "Verified pinned MSFS 2024 runner stack ($(printf '%s\n' "$actual_names" | wc -l | tr -d ' ') files) -> $DEST"
