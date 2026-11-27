#!/usr/bin/env bash
# Checks of the memory wave g2 (docs/superpowers/specs/memory-g2/mg4.md): scripts/check-memory-g2.sh mg4
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?mg4}"
suite() { grep -rq "struct $1" Tests/CollieDaemonKitTests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local suite=$1 min=$2; shift 2
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests --filter "$suite" "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "$suite: ${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  mg4) suite MemoryLoopEvidenceFixTests
       swift_min MemoryLoopEvidenceFixTests 7 --filter MemoryLoopEvidenceTests --filter MemoryFlagUsefulTests --filter MemoryReadsMigrationTests --filter MemoryUseSignalTests --filter LifecycleEarnedEvidenceTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
