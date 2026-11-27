#!/usr/bin/env bash
# Checks of the memory wave g (docs/superpowers/specs/memory-g/*.md): scripts/check-memory-g.sh mg1|mg2|mg3
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?mg1|mg2|mg3}"
suite() { grep -rq "struct $1" Tests/CollieDaemonKitTests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local suite=$1 min=$2; shift 2
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests --filter "$suite" "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "$suite: ${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  mg1) suite MemoryFlagUsefulTests
       swift_min MemoryFlagUsefulTests 6 --filter MemoryUseSignalTests --filter LifecycleEarnedEvidenceTests --filter LifecyclePassTests --filter MemoryObservabilityTests ;;
  mg2) suite MemoryLoopEvidenceTests
       swift_min MemoryLoopEvidenceTests 6 --filter MemoryUseSignalTests --filter LifecycleEarnedEvidenceTests --filter LifecyclePassTests --filter WorkLoopTests --filter MemoryHookTests ;;
  mg3) suite MemoryReadsMigrationTests
       swift_min MemoryReadsMigrationTests 6 --filter MemoryIndexTests --filter MemoryDedupDurableTests --filter MemoryObservabilityTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
