#!/usr/bin/env bash
# Checks of the harness adopt fix (docs/superpowers/specs/harness-adopt/ha-*.md): scripts/check-harness-adopt.sh ha-1
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?ha-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  ha-1) suite AdminRoutingTests
        grep -rq 'harness.adopt' Sources/collie Sources/CollieClient Sources/CollieCore || { echo "harness.adopt nao esta na lista de admin do CLI (spec ha-1)" >&2; exit 1; }
        swift_min 8 --filter AdminRoutingTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
