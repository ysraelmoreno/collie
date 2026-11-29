#!/usr/bin/env bash
# Checks of the CI repair wave 10 (docs/superpowers/specs/ci-10/c10-*.md): scripts/check-ci-10.sh c10-1|c10-2|c10-3|c10-4
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?c10-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  c10-1) suite CIShardGuardTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec c10-1: so testes e scripts de CI)" >&2; exit 1; }
        scripts/ci/test-run-tests.sh >/dev/null
        swift_min 4 --filter CIShardGuardTests --filter CIFinalGuardTests --filter CIGreenFixesTests --filter CIStaleTestsGuardTests ;;
  c10-2) suite CIRaceFixesTests
        swift_min 6 --filter CIRaceFixesTests --filter 'PTYProcessTests/immediateExitNeverLosesOutput' --filter 'PTYProcessTests/spawnRetriesTransientPTYErrors' --filter 'NetworkHostMigrationTests/detachHostWithABlockedKeychainReturnsWithTheProxyRestored' --filter 'CorrectionTests/digestRecordsCorrection' ;;
  c10-3) suite LoopTimingSeamTests
        swift_min 6 --filter LoopTimingSeamTests --filter 'WorkLoopCommandTests/(stopEndsARunningLoop|secondRunIsRefused|concurrentRunsStartOneLoop|aCheckThatAlreadyPassesStopsTheLoopInItsPreCheck|aCancelledWorkRunNeverLeavesThePaddockReserved)' ;;
  c10-4) suite CIAuditFixesTests
        swift_min 6 --filter CIAuditFixesTests --filter 'CorrectionTests/duplicateLeavesOneProposal' --filter 'AskClockTests/injectedHeldCapFreesTheSlot' --filter 'AskClockTests/injectedCapRecoversFromALostHook' --filter 'AskTests/timedOutTurnHoldsSlotForNextQueued' --filter 'RemoteAttachTests/outputIsCoalescedNothingDropped' --filter BaySweepTests --filter BayWordSweepTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
