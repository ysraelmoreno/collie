#!/usr/bin/env bash
# Checks of the CI repair wave 8 (docs/superpowers/specs/ci-8/c8-*.md): scripts/check-ci-8.sh c8-1|c8-2
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?c8-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  c8-1) suite NetworkServiceInitShapeTests
        swift_min 6 --filter NetworkServiceInitShapeTests --filter NetworkServiceTests --filter NetworkSystemProxyStageTests ;;
  c8-2) suite TypedThrowsClosureShapeTests
        swift_min 4 --filter TypedThrowsClosureShapeTests --filter FactoryBaitRunTests --filter NetworkServiceInitShapeTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
