#!/usr/bin/env bash
# Checks of the memory-b wave (docs/superpowers/specs/memory-b/mb*.md): scripts/check-memory-b.sh mb1|mb2
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?mb1|mb2}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  mb1) suite MemoryTaskNudgeTests; swift_min 12 --filter MemoryTaskNudgeTests --filter UseEvidenceTests --filter LifecycleRulesTests --filter MemoryObservabilityTests ;;
  mb2) suite MemoryStatsCohortTests; swift_min 8 --filter MemoryStatsCohortTests --filter MemoryObservabilityTests --filter LifecycleRulesTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
