#!/bin/bash
# Regenerates scripts/ci/test-durations.tsv (the LPT baseline of run-tests.sh) from the event streams of a green run:
#   gh run download <run> -n test-logs -D /tmp/logs && scripts/ci/update-durations.sh /tmp/logs
# Format: "suite<TAB>seconds<TAB>tests" per top-level suite, function-level tests only, sorted by seconds desc.
set -euo pipefail
DIR="$(cd "${1:?usage: update-durations.sh <dir with shard-*.jsonl or durations.tsv>}" && pwd)"
cd "$(dirname "$0")/../.."
DEST="${DEST:-scripts/ci/test-durations.tsv}"
tmp=$(mktemp)
# the small test-durations artifact has durations.tsv only (already this format): taken as is, re-sorted
if ! ls "$DIR"/shard-*.jsonl >/dev/null 2>&1; then
    [ -s "$DIR/durations.tsv" ] || { echo "update-durations: no shard-*.jsonl nor durations.tsv in $DIR" >&2; exit 1; }
    { grep '^#' "$DIR/durations.tsv" | head -1; grep -v '^#' "$DIR/durations.tsv" | sort -t$'\t' -k2,2gr -k1,1; } > "$tmp"
else
{ echo "# suite	seconds	tests  (from $(basename "$DIR") on $(date -u +%Y-%m-%d), function-level tests; refresh with scripts/ci/update-durations.sh)"
  cat "$DIR"/shard-*.jsonl | scripts/ci/durations-from-events.awk \
    | awk -F'\t' '{ s = $1; sub(/\/.*/, "", s); t[s] += $2; n[s]++ } END { for (s in t) printf "%s\t%.1f\t%d\n", s, t[s], n[s] }' \
    | sort -t$'\t' -k2,2gr -k1,1; } > "$tmp"
fi
[ "$(grep -vc '^#' "$tmp")" -gt 0 ] || { rm -f "$tmp"; echo "update-durations: no test durations found" >&2; exit 1; }
mv "$tmp" "$DEST"; echo "update-durations: $(grep -vc '^#' "$DEST") suites -> $DEST"
