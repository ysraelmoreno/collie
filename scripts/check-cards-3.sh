#!/usr/bin/env bash
# Checks of the agent-cards slice 3 (docs/superpowers/specs/cards-3/cd3-*.md): scripts/check-cards-3.sh cd3-1
# Minimums: the new suite plus LoopFloatTests (6 today), so the loop's own tests must keep passing.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?cd3-1}"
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
  cd3-1) suite AgentCardStackTests; loop_untouched
        [ -f Sources/CollieApp/AgentCardFloat.swift ] || { echo "falta Sources/CollieApp/AgentCardFloat.swift (spec cd3-1)" >&2; exit 1; }
        need Sources/CollieClient/DaemonClient.swift 'func actCard('
        need Sources/CollieClient/DaemonClient.swift 'func dismissCard('
        swift_min $((14 + 6)) --filter AgentCardStackTests --filter LoopFloatTests ;;
  cd3-2) suite AgentCardViewTests; loop_untouched
        [ -f Sources/CollieApp/AgentCardView.swift ] || { echo "falta Sources/CollieApp/AgentCardView.swift (spec cd3-2)" >&2; exit 1; }
        need Sources/CollieApp/CanvasViewport.swift 'syncAgentCards'
        ! grep -qE 'AttributedString\(markdown|Link\(|WKWebView|NSAttributedString\(html' Sources/CollieApp/AgentCardView.swift \
          || { echo "AgentCardView usa markdown/Link/WebView (spec cd3-2)" >&2; exit 1; }
        swift_min $((22 + 6)) --filter AgentCardViewTests --filter AgentCardStackTests --filter LoopFloatTests ;;
  cd3-3) suite AgentCardFixUITests; loop_untouched
        grep -q 'static func scrollsCanvas' Sources/CollieApp/CanvasViewport.swift || { echo "falta o predicado scrollsCanvas que deixa a rolagem passar ao card (spec cd3-3, item 1)" >&2; exit 1; }
        grep -q 'NSTextView' Sources/CollieApp/AgentCardView.swift || { echo "code grande ainda é Text (spec cd3-3, item 5)" >&2; exit 1; }
        grep -q 'isAutomaticLinkDetectionEnabled = false' Sources/CollieApp/AgentCardView.swift || { echo "o NSTextView do code precisa desligar a detecção de link (spec cd3-3, item 5)" >&2; exit 1; }
        swift_min $((8 + 20 + 11 + 6 + 2)) --filter AgentCardFixUITests --filter AgentCardViewTests --filter AgentCardStackTests --filter LoopFloatTests --filter PanelZoomRoutingTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
