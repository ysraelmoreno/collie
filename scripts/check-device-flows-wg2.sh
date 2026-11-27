#!/usr/bin/env bash
# Checks of the device-flows wave g2 (specs device-flows-g2/wg4..wg5): scripts/check-device-flows-wg2.sh wg4|wg5
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?wg4|wg5}"
suite() { grep -rq "struct $1" Tests/CollieDaemonKitTests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local suite=$1 min=$2; shift 2
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests --filter "$suite" "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "$suite: ${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  wg4) suite FlowGuardSecondReadTests
       swift_min FlowGuardSecondReadTests 6 --filter FlowGuardRaceTests --filter FlowGuardTests --filter FlowGuardEdgeTests --filter FlowGuardKeyTests ;;
  wg5) suite FlowGuardActivationTests
       swift_min FlowGuardActivationTests 8 --filter FlowGuardKeyTests --filter FlowGuardHelperTests --filter FlowGuardTests --filter FlowRunnerTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
