#!/usr/bin/env bash
# Checks of the CI repair wave 12 (docs/superpowers/specs/ci-12/c12-*.md): scripts/check-ci-12.sh c12-1|c12-2
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?c12-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  c12-1) suite CI12FixesTests
        swift_min 30 --filter CI12FixesTests --filter TestTimeRulesTests --filter BayCardCommandsTests --filter BayContainedTests ;;
  c12-2) suite CI12FlakeTests
        for i in 1 2 3; do swift_min 20 --filter CI12FlakeTests --filter DeviceHelperTests --filter WorkAssistantTests; done ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
