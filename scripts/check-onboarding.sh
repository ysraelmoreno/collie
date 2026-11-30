#!/usr/bin/env bash
# Checks of the AI onboarding (docs/superpowers/specs/onboarding/ob-*.md): scripts/check-onboarding.sh ob-1
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?ob-1}"
pinned() {   # the spec's fixed test: an attempt that edits it fails
  local got; got=$(shasum -a 256 "$1" | cut -d' ' -f1)
  [ "$got" = "$2" ] || { echo "$1 foi alterado (a spec o fixa)" >&2; exit 1; }
}
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  ob-1) pinned Tests/CollieCoreTests/AgentCatalogTests.swift 4cb45e4d8b4859c500348a62d948c00048e96477a87128e9245bf6d5fbb273d3
        [ -f Sources/CollieCore/AgentCatalog.swift ] || { echo "falta Sources/CollieCore/AgentCatalog.swift" >&2; exit 1; }
        ! grep -nE '\bProcess\(|FileManager|URLSession' Sources/CollieCore/AgentCatalog.swift || { echo "AgentCatalog deve ser puro" >&2; exit 1; }
        swift_min 7 --filter AgentCatalogTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
