#!/usr/bin/env bash
# Checks of the andares-fix wave (docs/superpowers/specs/andares-1/x*.md): scripts/check-andares-fix.sh x1|x2|x3|x4|x5
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?x1|x2|x3|x4|x5}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter AndarCommandsTests --filter AndarTerminalTests --filter AndarMemoryTests --filter FieldCommandsTests --filter LaneWorktreeTests --filter WorkspaceTests"
case "$ID" in
  x1) suite AndarDropSafetyTests; swift_min 8 --filter AndarDropSafetyTests $OLD ;;
  x2) suite AndarIdentityTests;   swift_min 8 --filter AndarIdentityTests $OLD --filter PaddockManager ;;
  x3) suite AndarLoopBusyTests;   swift_min 6 --filter AndarLoopBusyTests --filter AndarModelTests --filter AndarBusyTests --filter WorkspaceTests ;;
  x4) suite AndarIdentityGitTests; swift_min 10 --filter AndarIdentityGitTests --filter AndarDropSafetyTests --filter AndarIdentityTests $OLD --filter FactoryBait --filter FactoryVerification ;;
  x5) suite AndarRebaseTests;     swift_min 8 --filter AndarRebaseTests --filter AndarIdentityGitTests --filter AndarIdentityTests --filter AndarDropSafetyTests --filter FactoryBait ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
