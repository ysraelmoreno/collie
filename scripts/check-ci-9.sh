#!/usr/bin/env bash
# Checks of the CI repair wave 9 (docs/superpowers/specs/ci-9/c9-*.md): scripts/check-ci-9.sh c9-1|c9-2|c9-3|c9-4
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?c9-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  c9-1) suite CIGreenFixesTests
        scripts/ci/test-run-tests.sh >/dev/null
        swift_min 8 --filter CIGreenFixesTests --filter FactoryModelsTests --filter BayWordSweepTests ;;
  c9-2) suite CIStaleTestsGuardTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec c9-2: so testes)" >&2; exit 1; }
        swift_min 6 --filter CIStaleTestsGuardTests --filter HarnessGitHooksTests --filter HybridSearchTests --filter LoopNitsTests --filter MemoryFlagTests --filter MemoryRetractionTests --filter PromptDeliveryTests ;;
  c9-3) suite CIWrapGuardTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec c9-3: so testes)" >&2; exit 1; }
        swift_min 6 --filter CIWrapGuardTests --filter WorkLoopCommandTests --filter AskCheckTests --filter ShepherdTests --filter TwoBayLoopsTests --filter ArtifactTests ;;  # SandboxGrantTests fica de fora: sandbox-exec real nao aninha no sandbox do agente (o item 5 e coberto pelo teste de forma (d))
  c9-4) suite CIFinalGuardTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec c9-4: so testes)" >&2; exit 1; }
        swift_min 5 --filter CIFinalGuardTests --filter 'DesignCommandTests/storedLinkFollowsServerPort' --filter 'WorkLoopReviewTests/reviewSnapshotIgnoresTheCommitsAttributes' --filter MCPTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
