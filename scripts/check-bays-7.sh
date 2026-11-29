#!/usr/bin/env bash
# Checks of the bays wave 7 (docs/superpowers/specs/bays-7/d7-*.md): scripts/check-bays-7.sh d7-1|d7-2|d7-3
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?d7-1|d7-2}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  d7-1) suite SystemProxyOwnershipTests
        need "enum SystemProxyOwnership" Sources/CollieDaemonKit/Network/SystemProxyOwnership.swift; need "func mayDetach" Sources/CollieDaemonKit/Network/SystemProxyOwnership.swift
        swift_min 10 --filter SystemProxyOwnershipTests --filter NetworkSystemProxyStageTests --filter NetworkServiceTests ;;
  d7-2) suite FieldLandHoldClientDeathTests
        ! grep -rq 'fieldLandHolds' Sources || { echo "fieldLandHolds ainda existe (spec d7-2)" >&2; exit 1; }
        swift_min 6 --filter FieldLandHoldClientDeathTests --filter FieldLandTests --filter BayShepherdSelfBusyTests ;;
  d7-3) suite SystemProxyOwnershipRecoveryTests
        swift_min 8 --filter SystemProxyOwnershipRecoveryTests --filter SystemProxyOwnershipTests --filter NetworkSystemProxyStageTests --filter NetworkServiceTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
