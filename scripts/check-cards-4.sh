#!/usr/bin/env bash
# Checks of the agent-cards slice 4 (docs/superpowers/specs/cards-4/cd4-*.md): scripts/check-cards-4.sh cd4-1
# Minimums: the new suite plus the card suites it must keep green (daemon: 20+14+10; app: 20+12+8+6 today).
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?cd4-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
need() { grep -q "$2" "$1" || { echo "falta $2 em $1 (spec ${ID})" >&2; exit 1; }; }
loop_untouched() {
  git diff --quiet c01bd73b -- Sources/CollieApp/LoopFloat.swift Sources/CollieApp/LoopSection.swift \
    || { echo "LoopFloat.swift/LoopSection.swift mudaram (spec ${ID}: não mude o laço)" >&2; exit 1; }
}
case "$ID" in
  cd4-1) suite AgentCardProcessTests; loop_untouched
        need Sources/CollieCore/AgentCardWire.swift 'AgentCardProcessStatus'
        grep -rq 'card.app_not_approved' Sources/CollieDaemonKit || { echo "falta o código card.app_not_approved (spec cd4-1)" >&2; exit 1; }
        ! grep -q 'card.not_yet' Sources/CollieDaemonKit/AgentCards.swift || { echo "process.* ainda responde card.not_yet (spec cd4-1)" >&2; exit 1; }
        swift_min $((12 + 20 + 14 + 10)) --filter AgentCardProcessTests --filter AgentCardsTests --filter AgentCardActTests --filter AgentCardFixTests ;;
  cd4-2) suite AgentCardProcessViewTests; loop_untouched
        ! grep -q 'notYet' Sources/CollieApp/AgentCardFloat.swift || { echo "o app ainda recusa process.* com 'fatia 4' (spec cd4-2)" >&2; exit 1; }
        need Sources/CollieApp/AgentCardView.swift 'approval'
        swift_min $((8 + 20 + 12 + 8 + 6)) --filter AgentCardProcessViewTests --filter AgentCardStackTests --filter AgentCardViewTests --filter AgentCardFixUITests --filter LoopFloatTests ;;
  cd4-3) suite AgentCardProcessFixTests; loop_untouched
        grep -rq 'struct AgentCardProcessFixTests' Tests/CollieDaemonKitTests || { echo "falta a suíte AgentCardProcessFixTests no daemon (spec cd4-3)" >&2; exit 1; }
        swift_min $((4 + 16 + 20 + 14 + 10)) --filter AgentCardProcessFixTests --filter AgentCardProcessTests --filter AgentCardsTests --filter AgentCardActTests --filter AgentCardFixTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
