#!/usr/bin/env bash
# Checks of the comments wave 1 (docs/superpowers/specs/comments-1/cm-*.md): scripts/check-comments-1.sh cm-1|cm-2
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?cm-1}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  cm-1) suite CommentNoticeTests
        swift_min 8 --filter CommentNoticeTests --filter CommentCommandTests --filter CommentStoreTests ;;
  cm-2) suite CommentNoticeRaceTests
        swift_min 6 --filter CommentNoticeRaceTests --filter CommentNoticeTests --filter CommentCommandTests --filter CommentStoreTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
