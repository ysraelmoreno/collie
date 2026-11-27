#!/usr/bin/env bash
# Checks of the andares wave 1 (docs/superpowers/specs/andares-1/a*.md): scripts/check-andares-1.sh a1|a2|a3|a4
# Each check first requires its suites to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?a1|a2|a3|a4}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter FieldCommandsTests --filter LaneWorktreeTests --filter WorkspaceTests"
case "$ID" in
  a1) suite AndarModelTests; suite AndarCommandsTests
      need "struct Andar" Sources/CollieCore/Workspace.swift; need '"andar.new"' Sources/CollieProtocol/Commands.swift
      swift_min 12 --filter AndarModelTests --filter AndarCommandsTests $OLD ;;
  a2) suite AndarTerminalTests; need "andarId" Sources/CollieCore/Workspace.swift
      swift_min 8 --filter AndarTerminalTests --filter AndarCommandsTests $OLD --filter SandboxProfile ;;
  a3) suite AndarMemoryTests; need "andarHome" Sources/CollieDaemonKit/Memory/MemoryService.swift
      swift_min 7 --filter AndarMemoryTests --filter MemoryHookTests --filter MemoryDedupDurableTests --filter MemoryReadsMigrationTests --filter AndarCommandsTests --filter AndarTerminalTests ;;
  a4) suite AndarBusyTests; need "func andarBusy" Sources/CollieDaemonKit/Work/PaddockIntegrators.swift
      swift_min 5 --filter AndarBusyTests --filter FieldCommandsTests --filter FieldAutoLandTests --filter WorkLoopTests --filter AndarTerminalTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
