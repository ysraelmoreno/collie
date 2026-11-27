#!/usr/bin/env bash
# Checks of the harness wave h3 (docs/superpowers/specs/harness3/hc*.md): scripts/check-harness3.sh hc1|hc2|hc3|hc4|hc5|hc6|hc7|hc8
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?hc1|hc2|hc3|hc4|hc5|hc6|hc7|hc8}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local suite=$1 min=$2; shift 2
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests --filter "$suite" "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "$suite: ${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter HarnessMatcherTests --filter HarnessClaudeHookTests --filter HarnessCursorHookTests --filter HarnessGitHooksTests --filter HarnessCommandTests"
case "$ID" in
  hc1) suite HarnessRepoPinTests;       swift_min HarnessRepoPinTests 8 --filter HarnessPinTests ;;
  hc2) suite HarnessEnvFormsTests;      swift_min HarnessEnvFormsTests 10 --filter HarnessEnvAliasTests --filter HarnessMatcherTests ;;
  hc3) suite HarnessDashedGitTests;     swift_min HarnessDashedGitTests 8 --filter HarnessMatcherTests --filter HarnessEnvAliasTests ;;
  hc4) suite HarnessProtectOutcomeTests; swift_min HarnessProtectOutcomeTests 10 --filter HarnessMatcherTests --filter HarnessPathTests --filter HarnessClaudeHookTests --filter HarnessCursorHookTests ;;
  hc5) suite HarnessCheckRaceTests;     swift_min HarnessCheckRaceTests 10 --filter HarnessCheckEvidenceTests --filter HarnessGitHooksTests --filter HarnessCommandTests ;;
  hc6) suite HarnessHiddenEditsTests;   swift_min HarnessHiddenEditsTests 8 --filter HarnessCheckEvidenceTests --filter HarnessClaudeHookTests ;;
  hc7) suite HarnessMinors3Tests;       swift_min HarnessMinors3Tests 10 --filter HarnessPinTests --filter HarnessClaudeHookTests --filter HarnessCursorHookTests --filter HarnessCommandTests ;;
  hc8) suite HarnessPushEvidenceTests; swift_min HarnessPushEvidenceTests 12 --filter HarnessCheckEvidenceTests --filter HarnessGitHooksTests --filter HarnessCommandTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
