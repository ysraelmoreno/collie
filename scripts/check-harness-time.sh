#!/usr/bin/env bash
# Checks of the test-time harness rules (docs/superpowers/specs/harness-time/hr-*.md): scripts/check-harness-time.sh hr-1
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?hr-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  hr-1) suite TestTimeRulesTests
        [ -z "$(git diff --name-only HEAD -- Sources)" ] || { echo "Sources/ mudou (spec hr-1: so CI, harness e testes)" >&2; exit 1; }
        scripts/ci/test-lint.sh >/dev/null
        scripts/ci/lint.sh >/dev/null
        scripts/ci/lint.sh --tests >/dev/null
        swift_min 8 --filter TestTimeRulesTests --filter HarnessConfigTests --filter HarnessPresetTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
