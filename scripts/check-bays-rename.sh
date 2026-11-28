#!/usr/bin/env bash
# Checks of the andar -> bay rename (docs/superpowers/specs/bays-rename/b*.md): scripts/check-bays-rename.sh b1|b3|b4
# Each check first requires its suites to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?b1|b3}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter BayCommandsTests --filter BayLandCommandsTests --filter BayStateTests --filter BayModelTests --filter BayAdminCommandsTests --filter BayDecisionFlowTests"
case "$ID" in
  b1) for s in BayLegacyDecodeTests BayLegacyFilesTests BayLegacyGitNamesTests BayLegacyConfigTests BayLegacyUpgradeTests; do suite $s; done
      need "legacyKeys" Sources/CollieCore/BayLegacy.swift
      swift_min 20 --filter BayLegacyDecodeTests --filter BayLegacyFilesTests --filter BayLegacyGitNamesTests --filter BayLegacyConfigTests --filter BayLegacyUpgradeTests $OLD ;;
  b3) suite BayUiTextTests; suite BaySweepTests
      swift_min 15 --filter BayUiTextTests --filter BaySweepTests --filter BayLegacyUpgradeTests --filter BayPaletteTests --filter BayBarTests --filter NewBayFormTests $OLD ;;
  b4) suite BayLegacyFreeKeysTests; suite BayWordSweepTests
      swift_min 9 --filter BayLegacyFreeKeysTests --filter BayWordSweepTests --filter BayLegacyUpgradeTests --filter BaySweepTests --filter BayUiTextTests --filter DeviceLeaseTests --filter WorkChatCommandTests --filter WorkPanelTests $OLD ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
