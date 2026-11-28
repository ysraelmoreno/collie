#!/usr/bin/env bash
# Checks of the bays wave 2 (docs/superpowers/specs/bays-2/w2-*.md): scripts/check-bays-2.sh w2-1|w2-2|w2-3|w2-4|w2-5|w2-6|w2-7
# Each check first requires its suites to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?w2-1|w2-2|w2-3|w2-4|w2-5|w2-6|w2-7}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
ANDAR1="--filter BayCommandsTests --filter BayTerminalTests"
case "$ID" in
  w2-1) suite BaySnapshotTests; suite BayAdminCommandsTests; suite BayClientTests
        need "bayRemoved" Sources/CollieCore/StreamFrames.swift; need '"admin.bay.new"' Sources/CollieProtocol/Commands.swift
        need "var bays" Sources/CollieClient/DaemonClient.swift
        swift_min 18 --filter BaySnapshotTests --filter BayAdminCommandsTests --filter BayClientTests $ANDAR1 --filter DaemonClientTests --filter WorkspaceTests ;;
  w2-2) suite SidebarBaysTests; suite NewBayFormTests
        need "bayGroups" Sources/CollieApp/SidebarModel.swift; need "struct NewBayForm" Sources/CollieApp/BayActions.swift
        swift_min 14 --filter SidebarBaysTests --filter NewBayFormTests --filter SidebarModelTests --filter AgentTreeTests --filter SidebarMigrationTests ;;
  w2-3) suite ContextTabsTests; suite CanvasScopeTests
        need "enum ContextTab" Sources/CollieApp/ContextTabs.swift; need "enum CanvasScope" Sources/CollieApp/ContextTabs.swift
        swift_min 16 --filter ContextTabsTests --filter CanvasScopeTests --filter SidebarBaysTests --filter CanvasStateTests --filter FullscreenNodeTests ;;
  w2-4) suite BayBarTests; suite BayActionsTests
        need "enum BayAction" Sources/CollieApp/BayBar.swift; need "armed" Sources/CollieApp/BayActions.swift
        swift_min 14 --filter BayBarTests --filter BayActionsTests --filter NewBayFormTests --filter ContextTabsTests --filter PaddockActionsTests ;;
  w2-5) suite BoardLayoutTests; suite TodosBoardsTests
        need "enum BoardLayout" Sources/CollieCanvas/BoardLayout.swift; need "enum TodosBoards" Sources/CollieApp/TodosBoards.swift
        swift_min 16 --filter BoardLayoutTests --filter TodosBoardsTests --filter CanvasScopeTests --filter BayBarTests --filter CanvasStateTests --filter NearestFreeTests ;;
  w2-6) suite BayPaletteTests; suite BayNeedsTests
        need "enum BayPalette" Sources/CollieApp/BayPalette.swift; need "enum BayNeeds" Sources/CollieApp/BayPalette.swift
        swift_min 12 --filter BayPaletteTests --filter BayNeedsTests --filter CommandPaletteEntriesTests --filter ContextTabsTests --filter SidebarBaysTests --filter FeatureTourTests --filter AccessStripTests ;;
  w2-7) suite BayWave2FixTests
        swift_min 10 --filter BayWave2FixTests --filter BayBarTests --filter ContextTabsTests --filter BayCommandsTests --filter BayTerminalTests --filter TodosBoardsTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
