#!/usr/bin/env bash
# Checks of the review-submit hardening (docs/superpowers/specs/review-submit/rv-*.md): scripts/check-review-submit.sh rv-1
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?rv-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  rv-1) suite ReviewSubmitHardeningTests
        swift_min 10 --filter ReviewSubmitHardeningTests --filter AskClockTests --filter PromptInjectorTests ;;
  rv-2) swift_min 40 --filter HerdApplyTests --filter DesignCommandTests --filter SandboxRootsTests \
          --filter AskTests --filter RemoteAskTests --filter WorkChatCommandTests --filter ReviewSubmitHardeningTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
