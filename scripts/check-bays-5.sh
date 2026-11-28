#!/usr/bin/env bash
# Checks of the bays wave 5 (docs/superpowers/specs/bays-5/r5-*.md): scripts/check-bays-5.sh r5-1|r5-2|r5-3|r5-4|r5-5|r5-6|r5-7|r5-8|r5-9|r5-10
# Each check first requires its suites to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?r5-1|r5-2|r5-3|r5-4|r5-5|r5-6|r5-7|r5-8|r5-9|r5-10}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter BayLandCommandsTests --filter BayLandQueueTests --filter BayCommandsTests"
case "$ID" in
  r5-1) suite BayAutoConfigTests
        need "denyPaths" Sources/CollieCore/FactoryProfile.swift; need "curator" Sources/CollieCore/FactoryProfile.swift
        swift_min 14 --filter BayAutoConfigTests --filter BayLandConfigTests --filter ProjectWorkConfigTests --filter FactoryEnglishTests ;;
  r5-2) suite BayRiskTests
        need "enum BayRisk" Sources/CollieDaemonKit/Work/BayRisk.swift; need "func combine" Sources/CollieDaemonKit/Work/BayRisk.swift
        swift_min 16 --filter BayRiskTests --filter BayAutoConfigTests --filter PersonaTests --filter BayPrecheckTests ;;
  r5-3) suite BayCuratorTests
        need "enum BayCurator" Sources/CollieDaemonKit/Work/BayCurator.swift; need "ReviewVerdict.parse" Sources/CollieDaemonKit/Work/BayCurator.swift
        swift_min 16 --filter BayCuratorTests --filter BayRiskTests --filter ReviewVerdictTests --filter PersonaTests --filter WorkLoopReviewTests ;;
  r5-4) suite BayDecisionFlowTests
        need "struct BayDecision" Sources/CollieCore/Workspace.swift; need "afterGreen" Sources/CollieDaemonKit/Work/BayLand.swift
        swift_min 14 --filter BayDecisionFlowTests --filter BayCuratorTests --filter BayRiskTests --filter BayStateTests $OLD ;;
  r5-5) suite BayCardCommandsTests
        need '"admin.bay.answer"' Sources/CollieProtocol/Commands.swift; need '"admin.bay.cards"' Sources/CollieProtocol/Commands.swift
        swift_min 12 --filter BayCardCommandsTests --filter BayDecisionFlowTests --filter AdminPeerCheckTests $OLD ;;
  r5-6) suite BayShepherdSelfBusyTests; suite BayRiskPathEdgeTests
        need "symlink" Sources/CollieDaemonKit/Work/BayRisk.swift; need "fieldLandHolds" Sources/CollieDaemonKit/BayLandCommands.swift
        swift_min 10 --filter BayShepherdSelfBusyTests --filter BayRiskPathEdgeTests --filter BayRiskTests --filter BayDecisionFlowTests --filter BayCardCommandsTests $OLD ;;
  r5-7) suite BayCardReasonsTests; suite BayHoldClientDeathTests
        need "submodule" Sources/CollieDaemonKit/Work/BayRisk.swift
        swift_min 12 --filter BayCardReasonsTests --filter BayHoldClientDeathTests --filter BayShepherdSelfBusyTests --filter BayRiskPathEdgeTests --filter BayRiskTests --filter BayDecisionFlowTests --filter BayCardCommandsTests $OLD ;;
  r5-8) suite BayAutoPinTests; suite BaySubmoduleIgnoreTests
        need '"admin.paddock.auto-pin"' Sources/CollieProtocol/Commands.swift; need "ignore-submodules=none" Sources/CollieDaemonKit/Work/BayRisk.swift
        swift_min 15 --filter BayAutoPinTests --filter BaySubmoduleIgnoreTests --filter BayCardReasonsTests --filter BayRiskTests --filter BayDecisionFlowTests --filter BayCardCommandsTests --filter BayAutoConfigTests $OLD ;;
  r5-9) suite BayAutoPinCoverageTests; suite BayAutoPinExpectTests
        need "LandPinInput" Sources/CollieCore/FactoryProfile.swift; need '"expect"' Sources/CollieProtocol/Commands.swift
        swift_min 18 --filter BayAutoPinCoverageTests --filter BayAutoPinExpectTests --filter BayAutoPinTests --filter BaySubmoduleIgnoreTests --filter BayCardReasonsTests --filter BayRiskTests --filter BayDecisionFlowTests --filter BayCardCommandsTests --filter BayAutoConfigTests $OLD ;;
  r5-10) suite BayAllowPathsTests
        need "allowPaths" Sources/CollieCore/FactoryProfile.swift; need "notAllowed" Sources/CollieDaemonKit/Work/BayRisk.swift
        swift_min 18 --filter BayAllowPathsTests --filter BayAutoPinCoverageTests --filter BayAutoPinExpectTests --filter BayAutoPinTests --filter BaySubmoduleIgnoreTests --filter BayCardReasonsTests --filter BayRiskTests --filter BayRiskPathEdgeTests --filter BayDecisionFlowTests --filter BayCardCommandsTests --filter BayAutoConfigTests $OLD ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
