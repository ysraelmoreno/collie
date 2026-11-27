#!/usr/bin/env bash
# Checks of the harness wave h2 (docs/superpowers/specs/harness2/hb*.md): scripts/check-harness2.sh hb1|hb2|hb3|hb4|hb5|hb6
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?hb1|hb2|hb3|hb4|hb5|hb6}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local suite=$1 min=$2; shift 2
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests --filter "$suite" "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "$suite: ${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter HarnessMatcherTests --filter HarnessClaudeHookTests --filter HarnessCursorHookTests --filter HarnessGitHooksTests --filter HarnessCommandTests"
case "$ID" in
  hb1) suite HarnessPinTests;           swift_min HarnessPinTests 10 $OLD ;;
  hb2) suite HarnessEnvAliasTests;      swift_min HarnessEnvAliasTests 9 --filter HarnessMatcherTests ;;
  hb3) suite HarnessPathTests;          swift_min HarnessPathTests 12 --filter HarnessMatcherTests --filter HarnessClaudeHookTests ;;
  hb4) suite HarnessWrapperTests;       swift_min HarnessWrapperTests 12 --filter HarnessMatcherTests --filter HarnessClaudeHookTests --filter HarnessCursorHookTests ;;
  hb5) suite HarnessCheckEvidenceTests
       grep -q "harness.check" Sources/CollieProtocol/Commands.swift || { echo "falta harness.check em Commands.swift (spec hb5)" >&2; exit 1; }
       swift_min HarnessCheckEvidenceTests 8 $OLD ;;
  hb6) suite HarnessMinorsTests;        swift_min HarnessMinorsTests 10 --filter HarnessPinTests --filter HarnessWrapperTests --filter HarnessClaudeHookTests --filter HarnessCursorHookTests --filter HarnessGitHooksTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
