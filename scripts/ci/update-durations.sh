#!/bin/bash
# Regenerates scripts/ci/test-durations.tsv (the LPT baseline of run-tests.sh) from the event streams of a green run.
# ci.yml runs one shard per job (ci-perf p2-4), each uploading test-logs-<shard> (jsonl) and test-durations-<shard>:
#   gh run download <run> -p 'test-logs-*' -D /tmp/logs && scripts/ci/update-durations.sh /tmp/logs
# The directory is searched recursively (one subdirectory per artifact), so the old single test-logs layout works too.
# Format: "suite<TAB>seconds<TAB>tests" per top-level suite, function-level tests only, sorted by seconds desc.
set -euo pipefail
DIR="$(cd "${1:?usage: update-durations.sh <dir with shard-*.jsonl or durations.tsv, in it or in its subdirectories>}" && pwd)"
cd "$(dirname "$0")/../.."
DEST="${DEST:-scripts/ci/test-durations.tsv}"
tmp=$(mktemp); found=$(mktemp); trap 'rm -f "$found"' EXIT
# the quarantine lane's streams (shard-flaky-*) are not the required lane's baseline
find "$DIR" -type f -name 'shard-*.jsonl' ! -name 'shard-flaky-*' | sort > "$found"
if [ ! -s "$found" ]; then
    # the small test-durations-<shard> artifacts have durations.tsv only (already this format): summed per suite, re-sorted
    find "$DIR" -type f -name durations.tsv | sort > "$found"
    [ -s "$found" ] || { rm -f "$tmp"; echo "update-durations: no shard-*.jsonl nor durations.tsv in $DIR" >&2; exit 1; }
    { echo "# suite	seconds	tests  (from $(basename "$DIR") on $(date -u +%Y-%m-%d), $(wc -l < "$found" | tr -d ' ') durations.tsv; refresh with scripts/ci/update-durations.sh)"
      while IFS= read -r f; do grep -v '^#' "$f" || true; done < "$found" \
        | awk -F'\t' 'NF >= 3 { t[$1] += $2; n[$1] += $3 } END { for (s in t) printf "%s\t%.1f\t%d\n", s, t[s], n[s] }' \
        | sort -t$'\t' -k2,2gr -k1,1; } > "$tmp"
else
{ echo "# suite	seconds	tests  (from $(basename "$DIR") on $(date -u +%Y-%m-%d), function-level tests; refresh with scripts/ci/update-durations.sh)"
  while IFS= read -r f; do cat "$f"; done < "$found" | scripts/ci/durations-from-events.awk \
    | awk -F'\t' '{ s = $1; sub(/\/.*/, "", s); t[s] += $2; n[s]++ } END { for (s in t) printf "%s\t%.1f\t%d\n", s, t[s], n[s] }' \
    | sort -t$'\t' -k2,2gr -k1,1; } > "$tmp"
fi
[ "$(grep -vc '^#' "$tmp")" -gt 0 ] || { rm -f "$tmp"; echo "update-durations: no test durations found" >&2; exit 1; }
mv "$tmp" "$DEST"; echo "update-durations: $(grep -vc '^#' "$DEST") suites -> $DEST"
