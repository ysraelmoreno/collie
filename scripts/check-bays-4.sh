#!/usr/bin/env bash
# Checks of the bays wave 4 (docs/superpowers/specs/bays-4/l4-*.md): scripts/check-bays-4.sh l4-1|l4-2|l4-3|l4-4|l4-5|l4-6|l4-7|l4-8|l4-9|l4-10|l4-11|l4-12|l4-13|l4-14|l4-15|l4-16|l4-17|l4-18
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
OLD="--filter BayCommandsTests --filter BayModelTests --filter FieldLandTests --filter LaneWorktreeTests"
case "$ID" in
  l4-1) suite BayStateTests
        need "blockedReason" Sources/CollieCore/Workspace.swift; need "struct BayPrecheck" Sources/CollieCore/Workspace.swift
        swift_min 12 --filter BayStateTests --filter BayModelTests --filter WorkspaceTests --filter BayCommandsTests ;;
  l4-2) suite BayLandConfigTests
        need "landing" Sources/CollieCore/FactoryProfile.swift; need "BayLandConfig" Sources/CollieDaemonKit/Work/BayLand.swift
        swift_min 14 --filter BayLandConfigTests --filter ProjectWorkConfigTests --filter WorkConfigTamperTests --filter FactoryEnglishTests --filter BayStateTests ;;
  l4-3) suite BayPrecheckTests
        need "enum BayMergeSim" Sources/CollieDaemonKit/Work/BayMergeSim.swift; need "createPrecheck" Sources/CollieDaemonKit/Work/LaneWorktree.swift
        swift_min 14 --filter BayPrecheckTests --filter LaneSweepScopeTests --filter BayLandConfigTests $OLD ;;
  l4-4) suite BayLandQueueTests
        need "beginBayLanding" Sources/CollieDaemonKit/Work/PaddockIntegrators.swift; need "enum BayLand" Sources/CollieDaemonKit/Work/BayLand.swift
        swift_min 14 --filter BayLandQueueTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorWaitTests --filter LaneIntegratorRaceTests $OLD ;;
  l4-5) suite BayBlockTests
        need "func gates" Sources/CollieDaemonKit/Work/BayLand.swift; need "var message" Sources/CollieCore/Workspace.swift
        swift_min 12 --filter BayBlockTests --filter BayLandQueueTests --filter HarnessPinTests --filter HarnessRepoPinTests --filter HarnessCommandTests --filter BayCommandsTests ;;
  l4-6) suite BayLandCommandsTests
        need '"bay.land"' Sources/CollieProtocol/Commands.swift; need '"admin.bay.land"' Sources/CollieProtocol/Commands.swift
        swift_min 14 --filter BayLandCommandsTests --filter BayBlockTests --filter BayTerminalTests --filter FieldCommandsTests --filter FieldAutoLandTests $OLD ;;
  l4-7) suite BayBlockTests
        need "func gates" Sources/CollieDaemonKit/Work/BayLand.swift; need "var message" Sources/CollieCore/Workspace.swift
        if grep -nE 'daemonRoot: *URL\? *= *nil' Sources/CollieDaemonKit/Work/BayLand.swift >&2; then echo "daemonRoot nao pode ser opcional (spec l4-7)" >&2; exit 1; fi
        need "BayLand.gates" Sources/CollieDaemonKit/BayLandCommands.swift
        if grep -n "l4-5's" Sources/CollieDaemonKit/BayLandCommands.swift >&2; then echo "o comentario ponytail da l4-5 deve sair (spec l4-7)" >&2; exit 1; fi
        swift_min 16 --filter BayBlockTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter HarnessPinTests --filter HarnessRepoPinTests --filter HarnessCommandTests --filter BayCommandsTests ;;
  l4-8) suite BayLandSafetyTests
        need "BayLandMarker" Sources/CollieDaemonKit/Work/BayLand.swift
        if grep -nE 'reset", "--hard"' Sources/CollieDaemonKit/Work/BayMergeSim.swift Sources/CollieDaemonKit/Work/BayLand.swift | grep -E 'nil|HEAD\^' >&2; then echo "undo sem commit proprio nao pode fazer reset --hard (spec l4-8)" >&2; exit 1; fi
        swift_min 24 --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-9) suite BayLandSafetyTests
        need "onto" Sources/CollieDaemonKit/Work/BayLand.swift
        swift_min 30 --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-10) suite BayLandSafetyTests; suite BayLandShepherdTests
        if grep -nE 'sandboxed\(' Sources/CollieDaemonKit/BayLandCommands.swift | grep -iE 'shepherd' >&2; then echo "o Pastor do land nao depende de sandbox (spec l4-10)" >&2; exit 1; fi
        swift_min 36 --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-11) suite BayLandRepairTests; suite BayLandShepherdTests
        swift_min 42 --filter BayLandRepairTests --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-12) suite BayLandMarkerLifecycleTests; suite BayLandRepairTests
        swift_min 48 --filter BayLandMarkerLifecycleTests --filter BayLandRepairTests --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-13) suite BayLandFinalStateMarkerTests; suite BayLandMarkerLifecycleTests
        swift_min 54 --filter BayLandFinalStateMarkerTests --filter BayLandMarkerLifecycleTests --filter BayLandRepairTests --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-14) suite BayLandDroppedRepairTests; suite BayLandFinalStateMarkerTests
        swift_min 59 --filter BayLandDroppedRepairTests --filter BayLandFinalStateMarkerTests --filter BayLandMarkerLifecycleTests --filter BayLandRepairTests --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-15) suite BayLandDroppedMarkerTableTests; suite BayLandDroppedRepairTests
        swift_min 67 --filter BayLandDroppedMarkerTableTests --filter BayLandDroppedRepairTests --filter BayLandFinalStateMarkerTests --filter BayLandMarkerLifecycleTests --filter BayLandRepairTests --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-16) suite BayLandAlienOpRetryTests; suite BayFinalWarningCardTests; suite BayLandDroppedMarkerTableTests
        swift_min 76 --filter BayLandAlienOpRetryTests --filter BayFinalWarningCardTests --filter BayActionsTests --filter BayLandDroppedMarkerTableTests --filter BayLandDroppedRepairTests --filter BayLandFinalStateMarkerTests --filter BayLandMarkerLifecycleTests --filter BayLandRepairTests --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-17) suite BayLandOrphanMarkerTests; suite BayLandAlienOpRetryTests
        swift_min 85 --filter BayLandOrphanMarkerTests --filter BayLandAlienOpRetryTests --filter BayFinalWarningCardTests --filter BayActionsTests --filter BayLandDroppedMarkerTableTests --filter BayLandDroppedRepairTests --filter BayLandFinalStateMarkerTests --filter BayLandMarkerLifecycleTests --filter BayLandRepairTests --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  l4-18) suite BayLandOrphanMarkerTests; suite BayLandAlienOpRetryTests
        if grep -nE 'state: *\.descartado|state = *\.descartado' Sources/CollieDaemonKit/BayLandCommands.swift Sources/CollieDaemonKit/Work/BayLand.swift Sources/CollieDaemonKit/BayCommands.swift >&2; then echo "codigo do daemon nao escreve .descartado (spec l4-18)" >&2; exit 1; fi
        swift_min 87 --filter BayLandOrphanMarkerTests --filter BayLandAlienOpRetryTests --filter BayFinalWarningCardTests --filter BayActionsTests --filter BayLandDroppedMarkerTableTests --filter BayLandDroppedRepairTests --filter BayLandFinalStateMarkerTests --filter BayLandMarkerLifecycleTests --filter BayLandRepairTests --filter BayLandShepherdTests --filter BayLandSafetyTests --filter BayLandQueueTests --filter BayLandCommandsTests --filter BayBlockTests --filter BayPrecheckTests --filter FieldAutoLandTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
