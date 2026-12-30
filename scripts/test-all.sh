#!/usr/bin/env bash
# Unified local & CI test runner for Athena Patch.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> [1/5] SwiftPM build (AthenaPatchInterface, athena-patch, AthenaPatchClient) & unit tests (-warnings-as-errors)"
swift build -Xswiftc -warnings-as-errors
swift test -Xswiftc -warnings-as-errors

echo "==> [2/5] Native C ASan/UBSan tests (profile_loader + resampledmo)"
bash runtime/tests/profile_loader/run.sh
bash runtime/tests/resampledmo/run.sh

echo "==> [3/5] Universal athena-engine.dylib, athena-winemac.dylib & athena-pipeline-cache.dylib builds + native tests"
bash runtime/tests/engine_profile_e2e/run.sh
bash runtime/tests/msfs_d3dmetal/run.sh
bash runtime/tests/winemac_hooks/run.sh
bash scripts/build-pipeline-cache.sh

echo "==> [4/5] Declarative game manifest & locale copy catalog validation"
python3 scripts/validate-manifests.py
python3 scripts/test-generate-copy.py
python3 scripts/generate-copy.py --check

echo "==> [5/5] Legacy FH6 installer options tests"
python3 legacy/fixes/test-fh6-options.py

RUNNER="${MGVF_CHECK_RUNNER:-}"
if [[ -z "$RUNNER" ]]; then
    for candidate in "$HOME/Library/Application Support/notproton/runners"/crossover-27.*-fex/CrossOver; do
        if [[ -x "$candidate/lib/wine/x86_64-unix/wine" ]]; then
            RUNNER="$candidate"
        fi
    done
fi
if [[ -n "$RUNNER" && -x "$RUNNER/lib/wine/x86_64-unix/wine" ]] && [[ -f "runtime/tests/fh6-narrow-sparse/run.sh" ]]; then
    echo "==> [Bonus] Wine PE mock-COM tests (runtime/tests/fh6-narrow-sparse)"
    MGVF_CHECK_RUNNER="$RUNNER" bash runtime/tests/fh6-narrow-sparse/run.sh
fi

echo "ALL ATHENA PATCH CHECKS PASSED."
