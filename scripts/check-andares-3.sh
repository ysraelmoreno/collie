#!/usr/bin/env bash
# Checks of the andares wave 3 (docs/superpowers/specs/andares-3/w3-*.md): scripts/check-andares-3.sh w3-1|...|w3-7
# Each check first requires its suites to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?w3-1|w3-2|w3-3|w3-4|w3-5|w3-6|w3-7|w3-8|w3-9|w3-10}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
LOOP="--filter WorkLoopTests --filter LoopCommandTests --filter LoopLaneLifecycleTests --filter LoopCancelTests"
ANDAR="--filter AndarBusyTests --filter AndarCommandsTests --filter AndarTerminalTests"
case "$ID" in
  w3-1) suite WorkAndarModelTests; suite AndarLoopIdentityTests
        need "andarId" Sources/CollieCore/Work.swift; need "func contextId" Sources/CollieDaemonKit/WorkLoopCommands.swift
        swift_min 16 --filter WorkAndarModelTests --filter AndarLoopIdentityTests $LOOP $ANDAR ;;
  w3-2) suite AndarIntegratorTests; need "contextId" Sources/CollieDaemonKit/Work/PaddockIntegrators.swift
        swift_min 8 --filter AndarIntegratorTests --filter LaneIntegratorRaceTests --filter LaneIntegratorWaitTests --filter AndarLoopIdentityTests ;;
  w3-3) suite WorktreeLockTests; need "func serialWorktree" Sources/CollieDaemonKit/Work/LaneWorktree.swift
        swift_min 8 --filter WorktreeLockTests --filter LaneWorktreeTests --filter PaddockCommandTests --filter AndarCommandsTests --filter FieldCommandsTests ;;
  w3-4) suite CheckGateTests; suite ChecksConfigTests
        need "actor CheckGate" Sources/CollieDaemonKit/Work/CheckGate.swift; need "maxChecks" Sources/CollieCore/ProjectWorkConfig.swift
        swift_min 16 --filter CheckGateTests --filter ChecksConfigTests --filter ProjectWorkConfigTests $LOOP ;;
  w3-5) suite DeviceLeaseTests; need "actor DeviceLease" Sources/CollieDaemonKit/Devices/DeviceLease.swift
        swift_min 10 --filter DeviceLeaseTests --filter PanelCommandTests --filter DeviceCommandTests ;;
  w3-6) suite AndarHarnessPinTests; need "andarId" Sources/CollieDaemonKit/HarnessPin.swift
        swift_min 9 --filter AndarHarnessPinTests --filter HarnessPinTests --filter HarnessRepoPinTests --filter HarnessCommandTests $ANDAR ;;
  w3-7) suite TwoAndarLoopsTests; need "andar" Sources/CollieDaemonKit/Work/WorkStatusText.swift
        swift_min 8 --filter TwoAndarLoopsTests --filter AndarLoopIdentityTests $LOOP $ANDAR ;;
  w3-8) suite CheckGateTests; suite ChecksConfigTests
        need "actor CheckGate" Sources/CollieDaemonKit/Work/CheckGate.swift; need "maxChecks" Sources/CollieCore/ProjectWorkConfig.swift
        if grep -nE 'Date\(\)|now:|Clock' Sources/CollieDaemonKit/Work/CheckGate.swift >&2; then echo "CheckGate nao pode ter relogio (spec w3-8)" >&2; exit 1; fi
        swift_min 20 --filter CheckGateTests --filter ChecksConfigTests --filter ProjectWorkConfigTests $LOOP ;;
  w3-9) suite CheckGateTests; suite ChecksConfigTests; suite CheckWaitBudgetTests
        need "actor CheckGate" Sources/CollieDaemonKit/Work/CheckGate.swift; need "maxChecks" Sources/CollieCore/ProjectWorkConfig.swift
        need "CheckWaitBox" Sources/CollieDaemonKit/WorkLoopCommands.swift
        if grep -nE 'Date\(\)|now:|Clock' Sources/CollieDaemonKit/Work/CheckGate.swift >&2; then echo "CheckGate nao pode ter relogio (spec w3-9)" >&2; exit 1; fi
        swift_min 27 --filter CheckGateTests --filter ChecksConfigTests --filter CheckWaitBudgetTests --filter ProjectWorkConfigTests $LOOP ;;
  w3-10) suite ChainLoopCapacityTests; suite MemoryStatsCohortTests
        swift_min 12 --filter ChainLoopCapacityTests --filter MemoryStatsCohortTests --filter ChecksConfigTests --filter MemoryTaskNudgeTests $LOOP ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
