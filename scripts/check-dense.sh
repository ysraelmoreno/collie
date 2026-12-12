#!/usr/bin/env bash
# Checks of the dense embedding loop (docs/superpowers/specs/dense-embedding/d*.md): scripts/check-dense.sh d1..d5
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?d1..d5}"
ACCEPT=Tests/CollieDaemonKitTests/DenseModelStoreAcceptanceTests.swift
[ "$(git hash-object "$ACCEPT")" = b6ed6162b78824d2068e5c5ba4e2324d08afe95c ] || { echo "$ACCEPT foi alterado: os testes de aceite não mudam" >&2; exit 1; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox "$@" 2>&1) || { echo "$out" | grep -E ': error:|recorded an issue|Test run with' | head -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
need() { grep -qF -- "$2" "$1" || { echo "$1: falta '$2' ($3)" >&2; exit 1; }; }
case "$ID" in
  d1) swift_min 13 --filter DenseModelStoreTests --filter DenseModelStoreExtraTests ;;
  d2) need Package.swift 'https://github.com/huggingface/swift-transformers' "spec d2"
      need Package.swift 'exact: "1.4.0"' "spec d2: versão exata"
      [ "$(grep -c 'name: "Tokenizers"' Package.swift)" = 1 ] || { echo "Package.swift: o produto Tokenizers entra em um alvo só" >&2; exit 1; }
      ! grep -rn 'import Tokenizers' Sources | grep -v '^Sources/CollieDense/' || { echo "Tokenizers só pode ser importado em Sources/CollieDense" >&2; exit 1; }
      swift_min 8 --filter DenseModelTests ;;
  d3) swift_min 8 --filter DenseWiringTests
      swift_min 40 --filter MemoryEngine
      swift_min 10 --filter DenseModelStoreTests ;;
  d4) swift_min 6 --filter DenseLifecycleTests
      swift_min 8 --filter DenseWiringTests
      swift_min 10 --filter DenseModelStoreTests ;;
  d5) for f in scripts/dense/convert.py scripts/dense/package.sh scripts/dense/README.md; do [ -s "$f" ] || { echo "falta $f (spec d5)" >&2; exit 1; }; done
      need Tests/CollieDaemonKitTests/MemoryQualityTests.swift 'COLLIE_DENSE_MODEL' "spec d5"
      need Tests/CollieDaemonKitTests/MemoryQualityTests.swift 'atual + denso' "spec d5"
      need docs/superpowers/specs/2026-12-11-memory-engine-design.md 'Vetores de significado em produção' "spec d5: seção no desenho"
      ! grep -rn '/Users/' scripts/dense || { echo "scripts/dense não pode ter caminho do dono" >&2; exit 1; }
      swift_min 15 --filter MemoryEngine --filter MemoryQuality
      swift_min 10 --filter DenseModelStoreTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
