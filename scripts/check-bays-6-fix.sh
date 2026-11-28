#!/usr/bin/env bash
# Checks of the bays wave 6 review fixes (docs/superpowers/specs/bays-6/f6-*.md): scripts/check-bays-6-fix.sh f6-1|f6-2|f6-3|f6-4
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?f6-1|f6-2|f6-3}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  f6-1) suite BayPRHooksTests
        need "enum BayPRHooks" Sources/CollieDaemonKit/BayPRHooks.swift; need "func trusted" Sources/CollieDaemonKit/BayPRHooks.swift
        swift_min 8 --filter BayPRHooksTests --filter BayPRCommandsTests ;;
  f6-2) suite PushOutputPerfTests
        swift_min 5 --filter PushOutputPerfTests --filter PushOutputTests --filter BayPRCheckTests ;;
  f6-3) suite BayPRLandMarkerTests
        swift_min 6 --filter BayPRLandMarkerTests --filter BayPRCommandsTests --filter BayLandCommandsTests ;;
  f6-4) suite BayPRNoHooksTests
        ! grep -q 'repoHooks' Sources/CollieDaemonKit/GitRunner.swift || { echo "GitRunner ainda tem repoHooks (spec f6-4)" >&2; exit 1; }
        [ ! -e Sources/CollieDaemonKit/BayPRHooks.swift ] || { echo "BayPRHooks.swift deve sair (spec f6-4)" >&2; exit 1; }
        swift_min 6 --filter BayPRNoHooksTests --filter BayPRCommandsTests --filter PushOutputTests --filter PushOutputPerfTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
