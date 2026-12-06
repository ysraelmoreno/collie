#!/usr/bin/env bash
# Checks of the collie-run slices (docs/superpowers/specs/collie-run/cr-*.md): scripts/check-collie-run.sh cr-1|cr-2|cr-2b|cr-2c
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?cr-1|cr-2|cr-2b|cr-2c}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  cr-1) suite CollieRunDtsTests
        grep -q 'CollieRunKit' Package.swift || { echo "falta o alvo CollieRunKit" >&2; exit 1; }
        grep -q 'collie_api' Sources/collie/MCPServer.swift || { echo "falta a ferramenta collie_api no MCPServer" >&2; exit 1; }
        swift_min 10 --filter CollieRunDtsTests ;;
  cr-2) suite CollieRunSandboxTests
        grep -q 'collie_run' Sources/collie/MCPServer.swift || { echo "falta a ferramenta collie_run no MCPServer" >&2; exit 1; }
        swift_min 14 --filter CollieRunSandboxTests --filter CollieRunDtsTests ;;
  cr-2b) suite CollieRunHardeningTests
        swift_min 10 --filter CollieRunHardeningTests --filter CollieRunSandboxTests --filter CollieRunDtsTests ;;
  cr-2c) suite CollieRunCleanupTests
        swift_min 15 --filter CollieRunCleanupTests --filter CollieRunHardeningTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
