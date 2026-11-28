#!/usr/bin/env bash
# Checks of the andares wave 4 (docs/superpowers/specs/andares-4/l4-*.md): scripts/check-andares-4.sh l4-1|l4-2|l4-3|l4-4|l4-5|l4-6|l4-7|l4-8|l4-9|l4-10|l4-11|l4-12|l4-13|l4-14|l4-15|l4-16|l4-17|l4-18
# Each check first requires its suites to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?l4-1|l4-2|l4-3|l4-4|l4-5|l4-6|l4-7|l4-8|l4-9|l4-10|l4-11|l4-12|l4-13|l4-14|l4-15|l4-16|l4-17|l4-18}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter AndarCommandsTests --filter AndarModelTests --filter FieldLandTests --filter LaneWorktreeTests"
case "$ID" in
  l4-1) suite AndarStateTests
        need "blockedReason" Sources/CollieCore/Workspace.swift; need "struct AndarPrecheck" Sources/CollieCore/Workspace.swift
        swift_min 12 --filter AndarStateTests --filter AndarModelTests --filter WorkspaceTests --filter AndarCommandsTests ;;
  l4-2) suite AndarLandConfigTests
        need "landing" Sources/CollieCore/FactoryProfile.swift; need "AndarLandConfig" Sources/CollieDaemonKit/Work/AndarLand.swift
        swift_min 14 --filter AndarLandConfigTests --filter ProjectWorkConfigTests --filter WorkConfigTamperTests --filter FactoryEnglishTests --filter AndarStateTests ;;
  l4-3) suite AndarPrecheckTests
        need "enum AndarMergeSim" Sources/CollieDaemonKit/Work/AndarMergeSim.swift; need "createPrecheck" Sources/CollieDaemonKit/Work/LaneWorktree.swift
        swift_min 14 --filter AndarPrecheckTests --filter LaneSweepScopeTests --filter AndarLandConfigTests $OLD ;;
  l4-4) suite AndarLandQueueTests
        need "beginAndarLanding" Sources/CollieDaemonKit/Work/PaddockIntegrators.swift; need "enum AndarLand" Sources/CollieDaemonKit/Work/AndarLand.swift
        swift_min 14 --filter AndarLandQueueTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorWaitTests --filter LaneIntegratorRaceTests $OLD ;;
  l4-5) suite AndarBlockTests
        need "func gates" Sources/CollieDaemonKit/Work/AndarLand.swift; need "var message" Sources/CollieCore/Workspace.swift
        swift_min 12 --filter AndarBlockTests --filter AndarLandQueueTests --filter HarnessPinTests --filter HarnessRepoPinTests --filter HarnessCommandTests --filter AndarCommandsTests ;;
  l4-6) suite AndarLandCommandsTests
        need '"andar.land"' Sources/CollieProtocol/Commands.swift; need '"admin.andar.land"' Sources/CollieProtocol/Commands.swift
        swift_min 14 --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarTerminalTests --filter FieldCommandsTests --filter FieldAutoLandTests $OLD ;;
  l4-7) suite AndarBlockTests
        need "func gates" Sources/CollieDaemonKit/Work/AndarLand.swift; need "var message" Sources/CollieCore/Workspace.swift
        if grep -nE 'daemonRoot: *URL\? *= *nil' Sources/CollieDaemonKit/Work/AndarLand.swift >&2; then echo "daemonRoot nao pode ser opcional (spec l4-7)" >&2; exit 1; fi
        need "AndarLand.gates" Sources/CollieDaemonKit/AndarLandCommands.swift
        if grep -n "l4-5's" Sources/CollieDaemonKit/AndarLandCommands.swift >&2; then echo "o comentario ponytail da l4-5 deve sair (spec l4-7)" >&2; exit 1; fi
        swift_min 16 --filter AndarBlockTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter HarnessPinTests --filter HarnessRepoPinTests --filter HarnessCommandTests --filter AndarCommandsTests ;;
  l4-8) suite AndarLandSafetyTests
        need "AndarLandMarker" Sources/CollieDaemonKit/Work/AndarLand.swift
        if grep -nE 'reset", "--hard"' Sources/CollieDaemonKit/Work/AndarMergeSim.swift Sources/CollieDaemonKit/Work/AndarLand.swift | grep -E 'nil|HEAD\^' >&2; then echo "undo sem commit proprio nao pode fazer reset --hard (spec l4-8)" >&2; exit 1; fi
        swift_min 24 --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-9) suite AndarLandSafetyTests
        need "onto" Sources/CollieDaemonKit/Work/AndarLand.swift
        swift_min 30 --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-10) suite AndarLandSafetyTests; suite AndarLandShepherdTests
        if grep -nE 'sandboxed\(' Sources/CollieDaemonKit/AndarLandCommands.swift | grep -iE 'shepherd' >&2; then echo "o Pastor do land nao depende de sandbox (spec l4-10)" >&2; exit 1; fi
        swift_min 36 --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-11) suite AndarLandRepairTests; suite AndarLandShepherdTests
        swift_min 42 --filter AndarLandRepairTests --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-12) suite AndarLandMarkerLifecycleTests; suite AndarLandRepairTests
        swift_min 48 --filter AndarLandMarkerLifecycleTests --filter AndarLandRepairTests --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-13) suite AndarLandFinalStateMarkerTests; suite AndarLandMarkerLifecycleTests
        swift_min 54 --filter AndarLandFinalStateMarkerTests --filter AndarLandMarkerLifecycleTests --filter AndarLandRepairTests --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-14) suite AndarLandDroppedRepairTests; suite AndarLandFinalStateMarkerTests
        swift_min 59 --filter AndarLandDroppedRepairTests --filter AndarLandFinalStateMarkerTests --filter AndarLandMarkerLifecycleTests --filter AndarLandRepairTests --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-15) suite AndarLandDroppedMarkerTableTests; suite AndarLandDroppedRepairTests
        swift_min 67 --filter AndarLandDroppedMarkerTableTests --filter AndarLandDroppedRepairTests --filter AndarLandFinalStateMarkerTests --filter AndarLandMarkerLifecycleTests --filter AndarLandRepairTests --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-16) suite AndarLandAlienOpRetryTests; suite AndarFinalWarningCardTests; suite AndarLandDroppedMarkerTableTests
        swift_min 76 --filter AndarLandAlienOpRetryTests --filter AndarFinalWarningCardTests --filter AndarActionsTests --filter AndarLandDroppedMarkerTableTests --filter AndarLandDroppedRepairTests --filter AndarLandFinalStateMarkerTests --filter AndarLandMarkerLifecycleTests --filter AndarLandRepairTests --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-17) suite AndarLandOrphanMarkerTests; suite AndarLandAlienOpRetryTests
        swift_min 85 --filter AndarLandOrphanMarkerTests --filter AndarLandAlienOpRetryTests --filter AndarFinalWarningCardTests --filter AndarActionsTests --filter AndarLandDroppedMarkerTableTests --filter AndarLandDroppedRepairTests --filter AndarLandFinalStateMarkerTests --filter AndarLandMarkerLifecycleTests --filter AndarLandRepairTests --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-18) suite AndarLandOrphanMarkerTests; suite AndarLandAlienOpRetryTests
        if grep -nE 'state: *\.descartado|state = *\.descartado' Sources/CollieDaemonKit/AndarLandCommands.swift Sources/CollieDaemonKit/Work/AndarLand.swift Sources/CollieDaemonKit/AndarCommands.swift >&2; then echo "codigo do daemon nao escreve .descartado (spec l4-18)" >&2; exit 1; fi
        swift_min 87 --filter AndarLandOrphanMarkerTests --filter AndarLandAlienOpRetryTests --filter AndarFinalWarningCardTests --filter AndarActionsTests --filter AndarLandDroppedMarkerTableTests --filter AndarLandDroppedRepairTests --filter AndarLandFinalStateMarkerTests --filter AndarLandMarkerLifecycleTests --filter AndarLandRepairTests --filter AndarLandShepherdTests --filter AndarLandSafetyTests --filter AndarLandQueueTests --filter AndarLandCommandsTests --filter AndarBlockTests --filter AndarPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
