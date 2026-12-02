#!/usr/bin/env bash
# Checks of the bay land UX slices (docs/superpowers/specs/bay-land-ux/bl-*.md): scripts/check-bay-land-ux.sh bl-1|bl-2|bl-3|bl-4|bl-5
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?bl-1|bl-2|bl-3|bl-4|bl-5}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  bl-1) suite BayPrecheckEnvTests
        swift_min 7 --filter BayPrecheckEnvTests --filter BayPrecheckTests --filter BayLandCommandsTests ;;
  bl-2) suite BayLandMessageTests
        swift_min 8 --filter BayLandMessageTests --filter BayLandCommandsTests ;;
  bl-3) suite LandRuleHintTests
        swift_min 6 --filter LandRuleHintTests ;;
  bl-4) suite BayContainedTests
        swift_min 7 --filter BayContainedTests --filter BayLandCommandsTests ;;
  bl-5) suite BayLandFixesTests
        swift_min 20 --filter BayLandFixesTests --filter BayLandMessageTests --filter BayContainedTests --filter HarnessHeadSourceTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
