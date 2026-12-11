#!/usr/bin/env bash
# Render the Homebrew formula and cask for one release into a checkout of the tap.
#
# Usage: scripts/render-homebrew.sh <tag> <SHA256SUMS.txt> <tap directory>
#   <tag>             the release tag, for example v0.2.1
#   <SHA256SUMS.txt>  the checksum file build-release.sh wrote for that release (dist/SHA256SUMS.txt,
#                     or the copy attached to the published release)
#   <tap directory>   a checkout of prsloan/homebrew-athena; Formula/ and Casks/ are written into it
#
# The templates are packaging/homebrew/athena-patch.rb (the command-line tool, from the release
# tarball) and packaging/homebrew/athena-patch-client.rb (the app, from the release zip). Nothing
# is committed or pushed here: the release workflow, or whoever runs this by hand, does that.
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

if [[ $# -ne 3 ]]; then
    echo "usage: $(basename "$0") <tag> <SHA256SUMS.txt> <tap directory>" >&2
    exit 2
fi
TAG="$1"
SUMS="$2"
TAP="$3"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATES="$ROOT/packaging/homebrew"

if [[ ! "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: '$TAG' is not a stable release tag (expected vMAJOR.MINOR.PATCH)." >&2
    echo "       Pre-releases are not published to the tap, so that 'brew upgrade' never offers one." >&2
    exit 2
fi
if [[ ! -f "$SUMS" ]]; then
    echo "error: checksum file '$SUMS' was not found." >&2
    exit 1
fi
if [[ ! -d "$TAP" ]]; then
    echo "error: tap directory '$TAP' was not found." >&2
    exit 1
fi
VERSION="${TAG#v}"

# checksum_of <file name> -- the SHA-256 recorded for exactly that file, or an error.
checksum_of() {
    local name="$1" sum
    sum="$(awk -v name="$name" '$2 == name { print $1 }' "$SUMS")"
    if [[ ! "$sum" =~ ^[0-9a-f]{64}$ ]]; then
        echo "error: no SHA-256 for $name in $SUMS." >&2
        exit 1
    fi
    printf '%s' "$sum"
}
CLI_SHA256="$(checksum_of "athena-patch-${TAG}-macos.tar.gz")"
APP_SHA256="$(checksum_of "AthenaPatchClient-${TAG}.zip")"

mkdir -p "$TAP/Formula" "$TAP/Casks"
render() {
    sed -e "s/@TAG@/$TAG/g" -e "s/@VERSION@/$VERSION/g" \
        -e "s/@CLI_SHA256@/$CLI_SHA256/g" -e "s/@APP_SHA256@/$APP_SHA256/g" "$1" > "$2"
    if grep -q '@[A-Z0-9_]*@' "$2"; then
        echo "error: $2 still contains an unfilled placeholder." >&2
        exit 1
    fi
}
render "$TEMPLATES/athena-patch.rb" "$TAP/Formula/athena-patch.rb"
render "$TEMPLATES/athena-patch-client.rb" "$TAP/Casks/athena-patch-client.rb"
echo "Rendered athena-patch $VERSION and athena-patch-client $VERSION into $TAP"
