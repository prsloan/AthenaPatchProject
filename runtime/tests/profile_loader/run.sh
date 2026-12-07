#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mktemp -t athena-profile-loader-test.XXXXXX)"
trap 'rm -f "$OUT"' EXIT

/usr/bin/clang -std=c11 -O2 -Wall -Wextra -Werror \
    -fsanitize=address,undefined -fno-omit-frame-pointer \
    "$DIR/test_profile_loader.c" -o "$OUT"

"$OUT"
