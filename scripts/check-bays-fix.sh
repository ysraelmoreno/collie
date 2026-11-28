#!/usr/bin/env bash
# Checks of the bays-fix wave (docs/superpowers/specs/bays-1/x*.md): scripts/check-bays-fix.sh x1|x2|x3|x4|x5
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
OLD="--filter BayCommandsTests --filter BayTerminalTests --filter BayMemoryTests --filter FieldCommandsTests --filter LaneWorktreeTests --filter WorkspaceTests"
case "$ID" in
  x1) suite BayDropSafetyTests; swift_min 8 --filter BayDropSafetyTests $OLD ;;
  x2) suite BayIdentityTests;   swift_min 8 --filter BayIdentityTests $OLD --filter PaddockManager ;;
  x3) suite BayLoopBusyTests;   swift_min 6 --filter BayLoopBusyTests --filter BayModelTests --filter BayBusyTests --filter WorkspaceTests ;;
  x4) suite BayIdentityGitTests; swift_min 10 --filter BayIdentityGitTests --filter BayDropSafetyTests --filter BayIdentityTests $OLD --filter FactoryBait --filter FactoryVerification ;;
  x5) suite BayRebaseTests;     swift_min 8 --filter BayRebaseTests --filter BayIdentityGitTests --filter BayIdentityTests --filter BayDropSafetyTests --filter FactoryBait ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
