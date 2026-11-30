#!/usr/bin/env bash
# Checks of the bays wave 8 (docs/superpowers/specs/bays-8/lf-*.md): scripts/check-bays-8.sh lf-1|lf-2
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?lf-1|lf-2}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  lf-1) suite ReviewerBayIdentityTests
        swift_min 6 --filter ReviewerBayIdentityTests --filter BayLoopIdentityTests --filter TwoBayLoopsTests ;;
  lf-2) suite LoopFloatContextTests
        swift_min 8 --filter LoopFloatContextTests --filter LoopFloatTests --filter WorkFeedFollowTests --filter WorkFeedClosedLoopTests --filter SidebarBaysTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
