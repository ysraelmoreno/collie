#!/usr/bin/env bash
# Checks of the Ask Collie slices (docs/superpowers/specs/ask-collie/ask-*.md): scripts/check-ask-collie.sh ask-1..ask-6
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?ask-1..ask-6}"
suite() { grep -rq "struct $1\b\|class $1\b" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
has() { grep -qF "$1" "$2" || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  ask-1) suite AskCatalogTests
         has 'enum AskCatalog' Sources/CollieCore/Ask/AskCatalog.swift
         swift_min 10 --filter AskCatalogTests ;;
  ask-2) suite AskReposTests
         has 'func candidates' Sources/CollieCore/Ask/AskRepos.swift
         swift_min 4 --filter AskReposTests ;;
  ask-3) suite AskRunnerTests
         suite AskBarStateTests
         swift_min 12 --filter AskRunnerTests --filter AskBarStateTests ;;
  ask-4) suite AskPlanCommandTests
         has '"admin.ask.plan"' Sources/CollieProtocol/Commands.swift
         has '"admin.ask.cancel"' Sources/CollieProtocol/Commands.swift
         swift_min 7 --filter AskPlanCommandTests ;;
  ask-5) suite AskSpawnTests
         has 'func openAgent' Sources/CollieClient/DaemonClient.swift
         has 'func planAsk' Sources/CollieClient/DaemonClient.swift
         swift_min 3 --filter AskSpawnTests ;;
  ask-6) suite AskModelTests
         has 'AskView' Sources/CollieApp/CommandPalette.swift
         has 'keyboardShortcut("p"' Sources/CollieApp/CollieApp.swift
         swift_min 4 --filter AskModelTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
