#!/usr/bin/env bash
# Checks of the bays wave 6 (docs/superpowers/specs/bays-6/p6-*.md): scripts/check-bays-6.sh p6-1|p6-2|p6-3|p6-4
# Each check first requires its suites to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?p6-1|p6-2|p6-3|p6-4}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -q "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter BayCommandsTests --filter BayLandCommandsTests --filter BayBlockTests"
case "$ID" in
  p6-1) suite GitForgeTests
        need "enum GitForge" Sources/CollieCore/GitForge.swift; need "struct GitRemote" Sources/CollieCore/GitForge.swift
        swift_min 22 --filter GitForgeTests ;;
  p6-2) suite PushOutputTests
        need "enum PushOutput" Sources/CollieDaemonKit/PushOutput.swift; need "func pullRequestURL" Sources/CollieDaemonKit/PushOutput.swift
        swift_min 20 --filter PushOutputTests --filter GitForgeTests ;;
  p6-3) suite BayPRCommandsTests
        need '"admin.bay.pr"' Sources/CollieProtocol/Commands.swift; need "struct BayPR" Sources/CollieCore/Workspace.swift
        swift_min 16 --filter BayPRCommandsTests --filter PushOutputTests --filter GitForgeTests --filter AdminPeerCheckTests $OLD ;;
  p6-4) suite BayPRCheckTests
        need '"admin.bay.pr-check"' Sources/CollieProtocol/Commands.swift; need '"admin.bay.merged"' Sources/CollieProtocol/Commands.swift
        swift_min 12 --filter BayPRCheckTests --filter BayPRCommandsTests --filter BayStateTests $OLD ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
