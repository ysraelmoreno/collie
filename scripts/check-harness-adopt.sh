#!/usr/bin/env bash
# Checks of the harness-from-the-worktree change (docs/superpowers/specs/harness-adopt/ha-*.md): scripts/check-harness-adopt.sh ha-2|ha-3
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?ha-2|ha-3}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  ha-2) suite HarnessHeadSourceTests
        swift_min 10 --filter HarnessHeadSourceTests --filter HarnessCommandTests --filter HarnessProtect ;;
  ha-3) suite HarnessAdoptRemovedTests
        if grep -rn "harness-pins\|HarnessPin" Sources --include='*.swift' | grep -v '^[^:]*:[0-9]*:[[:space:]]*//' | grep -q .; then
          echo "sobrou HarnessPin/harness-pins em Sources (spec ha-3)" >&2; exit 1; fi
        swift_min 5 --filter HarnessAdoptRemovedTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
