#!/usr/bin/env bash
# Checks of the agent-cards slice 1 (docs/superpowers/specs/cards-1/cd1-*.md): scripts/check-cards-1.sh cd1-1
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?cd1-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  cd1-1) suite CardSpecTests
        for f in Sources/CollieCore/AgentCard.swift Sources/CollieCore/AgentCardText.swift Sources/CollieCore/AgentCardAction.swift; do
          [ -f "$f" ] || { echo "falta $f (spec cd1-1)" >&2; exit 1; }
        done
        swift_min 30 --filter CardSpecTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
