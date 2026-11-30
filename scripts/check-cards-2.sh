#!/usr/bin/env bash
# Checks of the agent-cards slice 2 (docs/superpowers/specs/cards-2/cd2-*.md): scripts/check-cards-2.sh cd2-1
# cd2-1: 45 card-core tests + >= 18 AgentCardsTests = 63; cd2-2: >= 18 AgentCardsTests + >= 14 AgentCardActTests = 32
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?cd2-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
need() { grep -q "$2" "$1" || { echo "falta $2 em $1 (spec ${ID})" >&2; exit 1; }; }
case "$ID" in
  cd2-1) suite AgentCardsTests
        [ -f Sources/CollieDaemonKit/AgentCards.swift ] || { echo "falta Sources/CollieDaemonKit/AgentCards.swift (spec cd2-1)" >&2; exit 1; }
        for c in card.show card.update card.close card.list; do need Sources/CollieProtocol/Commands.swift "\"$c\""; done
        need Sources/CollieCore/StreamFrames.swift 'agentCardRemoved'
        need Sources/CollieCore/StreamFrames.swift 'agentCard('
        grep -rq 'func wire()' Sources/CollieCore || { echo "falta AgentCardSpec.wire() (spec cd2-1)" >&2; exit 1; }
        need Sources/CollieDaemonKit/AgentCards.swift 'card.too_many_cards'
        swift_min 63 --filter AgentCardsTests --filter CardSpecTests --filter CardSpecPolishTests ;;
  cd2-2) suite AgentCardActTests
        need Sources/CollieProtocol/Commands.swift '"card.act"'
        need Sources/CollieProtocol/Commands.swift '"card.event"'
        grep -rq 'card.not_yet' Sources || { echo "falta o código card.not_yet (spec cd2-2)" >&2; exit 1; }
        grep -q 'closeAll(terminal' Sources/CollieDaemonKit/CommandRouter.swift || { echo "remove() não fecha os cards do terminal (spec cd2-2)" >&2; exit 1; }
        swift_min 32 --filter AgentCardActTests --filter AgentCardsTests ;;
  cd2-3) suite AgentCardFixTests
        ! grep -q '_ = flushOne(id)' Sources/CollieDaemonKit/AgentCards.swift || { echo "update ainda descarta o flushOne (spec cd2-3, item 2)" >&2; exit 1; }
        ! grep -q 'eventos de app anteriores' Sources/CollieDaemonKit/PaddockApps.swift || { echo "linha do excedente ainda fala só de app (spec cd2-3, item 4)" >&2; exit 1; }
        ! grep -q 'waitFor(10)' Tests/CollieDaemonKitTests/AgentCardActTests.swift || { echo "AgentCardActTests ainda espera com waitFor(10) (spec cd2-3, item 3)" >&2; exit 1; }
        grep -q 'u{202E}' Tests/CollieDaemonKitTests/AgentCardsTests.swift || { echo "o teste do título limpo não põe bidi na entrada (spec cd2-3, item 3)" >&2; exit 1; }
        swift_min 42 --filter AgentCardFixTests --filter AgentCardsTests --filter AgentCardActTests ;;
  cd2-4) suite AgentCardNoticeGapTests
        ! grep -rq 'PaddockApps.noticeGap *=' Tests || { echo "um teste ainda muda o PaddockApps.noticeGap global (spec cd2-4)" >&2; exit 1; }
        ! grep -rq 'static var noticeGap' Sources || { echo "noticeGap ainda é static var (spec cd2-4)" >&2; exit 1; }
        swift_min 46 --filter AgentCardNoticeGapTests --filter AgentCardFixTests --filter AgentCardActTests --filter AgentCardsTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
