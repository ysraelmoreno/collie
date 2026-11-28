#!/usr/bin/env bash
# Checks of the andares wave 5 (docs/superpowers/specs/andares-5/r5-*.md): scripts/check-andares-5.sh r5-1|r5-2|r5-3|r5-4|r5-5|r5-6|r5-7|r5-8|r5-9|r5-10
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
OLD="--filter AndarLandCommandsTests --filter AndarLandQueueTests --filter AndarCommandsTests"
case "$ID" in
  r5-1) suite AndarAutoConfigTests
        need "denyPaths" Sources/CollieCore/FactoryProfile.swift; need "curator" Sources/CollieCore/FactoryProfile.swift
        swift_min 14 --filter AndarAutoConfigTests --filter AndarLandConfigTests --filter ProjectWorkConfigTests --filter FactoryEnglishTests ;;
  r5-2) suite AndarRiskTests
        need "enum AndarRisk" Sources/CollieDaemonKit/Work/AndarRisk.swift; need "func combine" Sources/CollieDaemonKit/Work/AndarRisk.swift
        swift_min 16 --filter AndarRiskTests --filter AndarAutoConfigTests --filter PersonaTests --filter AndarPrecheckTests ;;
  r5-3) suite AndarCuratorTests
        need "enum AndarCurator" Sources/CollieDaemonKit/Work/AndarCurator.swift; need "ReviewVerdict.parse" Sources/CollieDaemonKit/Work/AndarCurator.swift
        swift_min 16 --filter AndarCuratorTests --filter AndarRiskTests --filter ReviewVerdictTests --filter PersonaTests --filter WorkLoopReviewTests ;;
  r5-4) suite AndarDecisionFlowTests
        need "struct AndarDecision" Sources/CollieCore/Workspace.swift; need "afterGreen" Sources/CollieDaemonKit/Work/AndarLand.swift
        swift_min 14 --filter AndarDecisionFlowTests --filter AndarCuratorTests --filter AndarRiskTests --filter AndarStateTests $OLD ;;
  r5-5) suite AndarCardCommandsTests
        need '"admin.andar.answer"' Sources/CollieProtocol/Commands.swift; need '"admin.andar.cards"' Sources/CollieProtocol/Commands.swift
        swift_min 12 --filter AndarCardCommandsTests --filter AndarDecisionFlowTests --filter AdminPeerCheckTests $OLD ;;
  r5-6) suite AndarShepherdSelfBusyTests; suite AndarRiskPathEdgeTests
        need "symlink" Sources/CollieDaemonKit/Work/AndarRisk.swift; need "fieldLandHolds" Sources/CollieDaemonKit/AndarLandCommands.swift
        swift_min 10 --filter AndarShepherdSelfBusyTests --filter AndarRiskPathEdgeTests --filter AndarRiskTests --filter AndarDecisionFlowTests --filter AndarCardCommandsTests $OLD ;;
  r5-7) suite AndarCardReasonsTests; suite AndarHoldClientDeathTests
        need "submodule" Sources/CollieDaemonKit/Work/AndarRisk.swift
        swift_min 12 --filter AndarCardReasonsTests --filter AndarHoldClientDeathTests --filter AndarShepherdSelfBusyTests --filter AndarRiskPathEdgeTests --filter AndarRiskTests --filter AndarDecisionFlowTests --filter AndarCardCommandsTests $OLD ;;
  r5-8) suite AndarAutoPinTests; suite AndarSubmoduleIgnoreTests
        need '"admin.paddock.auto-pin"' Sources/CollieProtocol/Commands.swift; need "ignore-submodules=none" Sources/CollieDaemonKit/Work/AndarRisk.swift
        swift_min 15 --filter AndarAutoPinTests --filter AndarSubmoduleIgnoreTests --filter AndarCardReasonsTests --filter AndarRiskTests --filter AndarDecisionFlowTests --filter AndarCardCommandsTests --filter AndarAutoConfigTests $OLD ;;
  r5-9) suite AndarAutoPinCoverageTests; suite AndarAutoPinExpectTests
        need "LandPinInput" Sources/CollieCore/FactoryProfile.swift; need '"expect"' Sources/CollieProtocol/Commands.swift
        swift_min 18 --filter AndarAutoPinCoverageTests --filter AndarAutoPinExpectTests --filter AndarAutoPinTests --filter AndarSubmoduleIgnoreTests --filter AndarCardReasonsTests --filter AndarRiskTests --filter AndarDecisionFlowTests --filter AndarCardCommandsTests --filter AndarAutoConfigTests $OLD ;;
  r5-10) suite AndarAllowPathsTests
        need "allowPaths" Sources/CollieCore/FactoryProfile.swift; need "notAllowed" Sources/CollieDaemonKit/Work/AndarRisk.swift
        swift_min 18 --filter AndarAllowPathsTests --filter AndarAutoPinCoverageTests --filter AndarAutoPinExpectTests --filter AndarAutoPinTests --filter AndarSubmoduleIgnoreTests --filter AndarCardReasonsTests --filter AndarRiskTests --filter AndarRiskPathEdgeTests --filter AndarDecisionFlowTests --filter AndarCardCommandsTests --filter AndarAutoConfigTests $OLD ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
