#!/usr/bin/env bash
# Checks of the CI repair wave 11 (docs/superpowers/specs/ci-11/c11-*.md): scripts/check-ci-11.sh c11-1
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?c11-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  c11-1) suite CIHangFixesTests
        grep -q 'GIT_OPTIONAL_LOCKS' Sources/CollieDaemonKit/GitRunner.swift || { echo "falta GIT_OPTIONAL_LOCKS em GitRunner.swift (spec c11-1)" >&2; exit 1; }
        swift_min 6 --filter CIHangFixesTests --filter 'DeviceHelperTests/uiAndScreenReadThroughTheHelperWithItsStates' --filter 'FactoryRunProfileTests/theProfilesPersonasAreCheckedAndItsRefusalNamesTheProfile' --filter VizinhoPluginTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
