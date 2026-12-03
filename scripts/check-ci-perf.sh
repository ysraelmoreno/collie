#!/usr/bin/env bash
# Checks of the test-speed program (docs/superpowers/specs/ci-perf/*.md): scripts/check-ci-perf.sh p1-1|p1-2|p1-3|p1-4|p2-1|p2-2|p2-3|p2-4|p3-0|p3-1..p3-5
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?p1-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  p1-1) suite CIShardBalanceTests
        [ -x scripts/ci/update-durations.sh ] || { echo "falta scripts/ci/update-durations.sh executavel (spec p1-1)" >&2; exit 1; }
        scripts/ci/test-run-tests.sh >/dev/null
        swift_min 8 --filter CIShardBalanceTests --filter CIShardGuardTests ;;
  p1-2) suite CILoadFixesTests
        swift_min 6 --filter CILoadFixesTests --filter PushOutputPerfTests --filter 'MemoryCaptureTests/scrubIsLinearOnBigText' --filter 'FigcraftServerTests/restartKeepsItsPort' --filter 'DeviceHelperTests/uiAndScreenReadThroughTheHelperWithItsStates' ;;
  p1-3) suite CILoadToleranceTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec p1-3: so testes)" >&2; exit 1; }
        swift_min 8 --filter CILoadToleranceTests --filter 'DesignSystemTests/newFileWarnsWhenScopeLockIsHeld' --filter 'DesignSystemTests/createAndPublishKeepOneDeadline' --filter 'DesignCommandTests/timedOutEditDropsItsClient' --filter 'WorkChatCommandTests/rerailInjectsIntoPTY' --filter 'ArtifactImportTests/agentHTMLBecomesScreen' --filter 'MemoryCaptureTests/scrubIsLinearOnBigText' --filter 'ClaudeImportTests/unclosedTagsStayLinear' --filter PushOutputPerfTests --filter 'HybridSearchTests/vectorsFillInBackground' --filter 'ArtifactTests/systemTokensShareTheExportDeadline' ;;
  p1-4) suite CITestSeamsTests
        swift_min 6 --filter CITestSeamsTests --filter 'ArtifactImportTests/agentHTMLBecomesScreen' --filter 'HybridSearchTests/hybridSearchFast' --filter FigcraftServerTests ;;
  p2-1) suite CIQuarantineTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec p2-1: so CI e guardas)" >&2; exit 1; }
        [ -s scripts/ci/ci-flaky.txt ] || { echo "falta scripts/ci/ci-flaky.txt (spec p2-1)" >&2; exit 1; }
        scripts/ci/test-run-tests.sh >/dev/null
        swift_min 8 --filter CIQuarantineTests --filter CIShardBalanceTests --filter CIShardGuardTests --filter CIGreenFixesTests ;;
  p2-2) suite CIRunnerVerdictTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec p2-2: so CI e guardas)" >&2; exit 1; }
        scripts/ci/test-run-tests.sh >/dev/null
        swift_min 6 --filter CIRunnerVerdictTests --filter CIQuarantineTests --filter CIShardBalanceTests --filter CIShardGuardTests ;;
  p2-3) suite CIShardRoomTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec p2-3: so CI e teste)" >&2; exit 1; }
        scripts/ci/test-run-tests.sh >/dev/null
        swift_min 5 --filter CIShardRoomTests --filter 'ArtifactTests/systemTokensShareTheExportDeadline' --filter CIQuarantineTests --filter CIRunnerVerdictTests --filter CIShardBalanceTests --filter CIShardGuardTests --filter CIGreenFixesTests ;;
  p2-4) suite CIShardJobsTests
        grep -q 'SHARD_INDEX' scripts/ci/run-tests.sh || { echo "run-tests.sh nao le SHARD_INDEX (spec p2-4)" >&2; exit 1; }
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec p2-4: so CI)" >&2; exit 1; }
        scripts/ci/test-run-tests.sh >/dev/null
        swift_min 4 --filter CIShardJobsTests --filter CIShardRoomTests --filter CIQuarantineTests --filter CIGreenFixesTests ;;
  p3-0) [ -x scripts/ci/clock-inventory.sh ] || { echo "falta scripts/ci/clock-inventory.sh executavel (spec p3-0)" >&2; exit 1; }
        [ -x scripts/ci/test-clock-inventory.sh ] || { echo "falta scripts/ci/test-clock-inventory.sh executavel (spec p3-0)" >&2; exit 1; }
        scripts/ci/test-clock-inventory.sh
        [ "$(grep -c '^| Tests/' docs/ci-clock-inventory.md)" -ge 20 ] || { echo "inventario com menos de 20 arquivos (spec p3-0)" >&2; exit 1; }
        [ -z "$(git diff --name-only HEAD -- Sources Tests)" ] || { echo "Sources/ ou Tests/ mudou (spec p3-0)" >&2; exit 1; } ;;
  p3-1|p3-2|p3-3|p3-4|p3-5)
        case "$ID" in
          p3-1) F=DesignCommandTests.swift; MAX=3; S=(--filter DesignCommandTests) ;;
          p3-2) F=AskTests.swift; MAX=11; S=(--filter AskInboxPersistenceTests --filter AskTests --filter PasteModeTrackerTests --filter SoakCompanionTests) ;;
          p3-3) F=AutoLandTests.swift; MAX=2; S=(--filter AutoLandTests) ;;
          p3-4) F=WorkLoopReviewTests.swift; MAX=4; S=(--filter WorkLoopReviewTests) ;;
          p3-5) F=ApprovalTests.swift; MAX=10; S=(--filter ApprovalTests --filter ApprovalTrackerTests) ;;
        esac
        INV=$(mktemp); scripts/ci/clock-inventory.sh "$INV" >/dev/null   # fora da arvore: o pre-check do laco nao suja o worktree
        row=$(grep -F "| Tests/CollieDaemonKitTests/$F |" "$INV" || true); rm -f "$INV"
        n=0; [ -z "$row" ] || n=$(echo "$row" | awk -F'|' '{gsub(/ /,"",$(NF-1)); print $(NF-1)}')
        [ "$n" -le "$MAX" ] || { echo "$F ainda tem $n esperas de relogio, a spec pede no maximo $MAX ($ID)" >&2; exit 1; }
        swift_min 1 "${S[@]}"; swift_min 1 "${S[@]}" ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
