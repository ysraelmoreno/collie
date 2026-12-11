#!/usr/bin/env bash
# Checks of the memory engine loop (docs/superpowers/specs/memory-engine/e*.md): scripts/check-memory-engine.sh e1..e5
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?e1..e5}"
ACCEPT=Tests/CollieDaemonKitTests/MemoryEngineAcceptanceTests.swift
[ "$(git hash-object "$ACCEPT")" = 6ac13aa0ecc6d806d13917e4fa325899adf4979d ] || { echo "$ACCEPT foi alterado: os testes de aceite não mudam" >&2; exit 1; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox "$@" 2>&1) || { echo "$out" | grep -E ': error:|recorded an issue|Test run with' | head -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  e1) swift_min 3 --filter MemoryEngineStoreTests ;;
  e2) swift_min 8 --filter MemoryEngineStoreTests --filter MemoryEngineRecallTests ;;
  e3) swift_min 7 --filter MemoryEngineRecallTests --filter MemoryEngineLifecycleTests ;;
  e4) swift_min 12 --filter MemoryEngine
      swift_min 8 --filter MemoryHookTests ;;
  e5) grep -qF 'motor novo' Tests/CollieDaemonKitTests/MemoryQualityTests.swift || { echo "MemoryQuality ainda não mede o motor novo (spec e5)" >&2; exit 1; }
      grep -qF '## 10. Resultado' docs/superpowers/specs/2026-12-11-memory-engine-design.md || { echo "falta o §10 Resultado no desenho (spec e5)" >&2; exit 1; }
      swift_min 15 --filter MemoryEngine --filter MemoryQuality ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
