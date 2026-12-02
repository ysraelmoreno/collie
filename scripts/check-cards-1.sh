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
  cd1-2) suite CardSpecPolishTests
        ! grep -q 'clean("e\\u{301}", limit: 10, lines: 1) == "é"' Tests/CollieCoreTests/CardSpecTests.swift || { echo "o teste de NFC ainda compara String (spec cd1-2, item 3)" >&2; exit 1; }
        r=$(sed -n '/^## Resultado/,$p' docs/superpowers/specs/cards-1/cd1-1.md | sed 1d | tr -d '[:space:]')
        [ -n "$r" ] && [ "$r" != "(olaçopreenche)" ] || { echo "falta a ## Resultado de cd1-1.md (spec cd1-2, item 2)" >&2; exit 1; }
        grep -q 'openAppURL' docs/superpowers/specs/cards-1/cd1-1.md || { echo "cd1-1.md não documenta openAppURL (spec cd1-2, item 2)" >&2; exit 1; }
        grep -qiE 'ZWJ|U\+200D[^\n]*emoji' docs/superpowers/specs/cards-1/cd1-1.md && grep -qi 'emoji' docs/superpowers/specs/cards-1/cd1-1.md || { echo "cd1-1.md não documenta a exceção do ZWJ de emoji (spec cd1-2, item 2)" >&2; exit 1; }
        swift_min 44 --filter CardSpecTests --filter CardSpecPolishTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
