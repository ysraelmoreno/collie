#!/usr/bin/env bash
# Checks of the test-speed program (docs/superpowers/specs/ci-perf/*.md): scripts/check-ci-perf.sh p1-1|p1-2
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?p1-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  p1-1) suite CIShardBalanceTests
        [ -x scripts/ci/update-durations.sh ] || { echo "falta scripts/ci/update-durations.sh executavel (spec p1-1)" >&2; exit 1; }
        scripts/ci/test-run-tests.sh >/dev/null
        swift_min 8 --filter CIShardBalanceTests --filter CIShardGuardTests ;;
  p1-2) suite CILoadFixesTests
        swift_min 6 --filter CILoadFixesTests --filter PushOutputPerfTests --filter 'MemoryCaptureTests/scrubIsLinearOnBigText' --filter 'FigcraftServerTests/restartKeepsItsPort' --filter 'DeviceHelperTests/uiAndScreenReadThroughTheHelperWithItsStates' ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
