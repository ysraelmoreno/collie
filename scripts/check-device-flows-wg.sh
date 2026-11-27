#!/usr/bin/env bash
# Checks of the device-flows wave g (specs device-flows-g/wg1..wg3): scripts/check-device-flows-wg.sh wg1|wg2|wg3
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?wg1|wg2|wg3}"
suite() { grep -rq "struct $1" Tests/CollieDaemonKitTests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local suite=$1 min=$2; shift 2
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests --filter "$suite" "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "$suite: ${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
D=Sources/CollieDaemonKit/Devices
J=Helpers/android-device/helper/src/com/collie/helper/HelperService.java
case "$ID" in
  wg1) suite FlowGuardHelperTests; need "node gone" $J; need "not clickable" $J; need '"expect"' $D/DeviceService+Android.swift
       swift_min FlowGuardHelperTests 6 --filter FlowGuardTests --filter FlowGuardRefTests --filter FlowGuardEdgeTests --filter FlowClassifierFailClosedTests ;;
  wg2) suite FlowGuardRaceTests
       swift_min FlowGuardRaceTests 7 --filter FlowGuardTests --filter FlowGuardRefTests --filter FlowGuardEdgeTests --filter FlowRunnerTests --filter FlowMaskFreshnessTests ;;
  wg3) suite FlowGuardKeyTests
       swift_min FlowGuardKeyTests 8 --filter FlowGuardTests --filter FlowGuardEdgeTests --filter FlowRunnerTests --filter FlowDestructiveTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
