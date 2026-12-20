#!/usr/bin/env bash
# Checks of the memory quality slices (docs/superpowers/specs/2026-12-10-memory-quality-design.md): scripts/check-memory-quality.sh mq-0|mq-1
# With COLLIE_MEMORY_EVAL set, the suite also prints the totals of the real set (kept outside git).
# The comparison ends with the six criteria of the `on` gate (MemoryGate) and the capture-rate baseline. The real set
# is read with the new engine on words alone (the dense loop is deferred); capture for the new engine needs shadow.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?mq-0|mq-1}"
SUITE=Tests/CollieDaemonKitTests/MemoryQualityTests.swift
[ -f "$SUITE" ] || { echo "falta a suíte $SUITE (spec ${ID})" >&2; exit 1; }
case "$ID" in
  mq-0) ;;
  mq-1) ! grep -q 'withKnownIssue("mq-1' "$SUITE" || { echo "o caso de silêncio ainda é falha conhecida (spec ${ID})" >&2; exit 1; } ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
# the owner's set (kept outside git) is used when it is there; only aggregates are printed
[ -n "${COLLIE_MEMORY_EVAL:-}" ] || { [ -f "$HOME/Documents/collie-memory-eval/cases.json" ] && export COLLIE_MEMORY_EVAL="$HOME/Documents/collie-memory-eval"; }
out=$(scripts/dev/test-filter.sh MemoryQuality 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
echo "$out" | sed -n '/^memory quality:/,/^captura/p'
n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
[ "${n:-0}" -ge 3 ] || { echo "${n:-0} testes, a spec pede pelo menos 3" >&2; exit 1; }
