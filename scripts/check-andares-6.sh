#!/usr/bin/env bash
# Checks of the andares wave 6 (docs/superpowers/specs/andares-6/p6-*.md): scripts/check-andares-6.sh p6-1|p6-2|p6-3|p6-4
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
OLD="--filter AndarCommandsTests --filter AndarLandCommandsTests --filter AndarBlockTests"
case "$ID" in
  p6-1) suite GitForgeTests
        need "enum GitForge" Sources/CollieCore/GitForge.swift; need "struct GitRemote" Sources/CollieCore/GitForge.swift
        swift_min 22 --filter GitForgeTests ;;
  p6-2) suite PushOutputTests
        need "enum PushOutput" Sources/CollieDaemonKit/PushOutput.swift; need "func pullRequestURL" Sources/CollieDaemonKit/PushOutput.swift
        swift_min 20 --filter PushOutputTests --filter GitForgeTests ;;
  p6-3) suite AndarPRCommandsTests
        need '"admin.andar.pr"' Sources/CollieProtocol/Commands.swift; need "struct AndarPR" Sources/CollieCore/Workspace.swift
        swift_min 16 --filter AndarPRCommandsTests --filter PushOutputTests --filter GitForgeTests --filter AdminPeerCheckTests $OLD ;;
  p6-4) suite AndarPRCheckTests
        need '"admin.andar.pr-check"' Sources/CollieProtocol/Commands.swift; need '"admin.andar.merged"' Sources/CollieProtocol/Commands.swift
        swift_min 12 --filter AndarPRCheckTests --filter AndarPRCommandsTests --filter AndarStateTests $OLD ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
