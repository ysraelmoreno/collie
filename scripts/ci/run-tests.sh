#!/bin/bash
# The CI test run, with a verdict that depends on the code only. Run after `swift build --build-tests`:
#   scripts/ci/run-tests.sh            (SHARDS=6, logs in $OUT, default a temp dir)
# Knobs: DURATIONS_FILE (per-suite seconds, default scripts/ci/test-durations.tsv), CI_TEST_PARALLEL=1 (no --no-parallel).
# At the end, pass or fail, it writes $OUT/durations.tsv (same format as the baseline; refresh it with
# scripts/ci/update-durations.sh) and $OUT/summary.md (time per shard, the 30 slowest tests).
#
# Why not a bare `swift test`: its exit code is the test process's, and that process can end early. Run 44660112287
# went green with 237 recorded issues because the process exited 0 mid-run (no "Test run with N tests" line), and
# 44521855224 died on a Fatal error. Running everything in parallel on a 3-core runner also starved the tests (median
# 43 s for tests that take 0.1 s), so timeouts failed at random.
#
# So: the tests listed by `swift test list`, minus scripts/ci/ci-skip.txt, are split by top-level suite into SHARDS
# processes balanced by measured duration (LPT over DURATIONS_FILE) and run side by side, each serial (`--no-parallel`). A shard passes only if swift test exits 0, prints no
# failure or Fatal error, and its last line says "Test run with N tests … passed" with N the count it was given.
# Each shard also has CI_SHARD_TIMEOUT seconds (default 1500): past it, it fails naming the last suite/test started.
set -euo pipefail
cd "$(dirname "$0")/../.."
SWIFT="${SWIFT:-swift}"             # the test replaces it
SKIP_FILE="${SKIP_FILE:-scripts/ci/ci-skip.txt}"
SHARDS="${SHARDS:-6}"
DURATIONS_FILE="${DURATIONS_FILE:-scripts/ci/test-durations.tsv}"
# a suite missing from DURATIONS_FILE weighs max(1, tests * this): the baseline mean (4495 s / ~6600 tests)
SECONDS_PER_UNKNOWN_TEST=0.7
OUT="${OUT:-$(mktemp -d)}"
mkdir -p "$OUT"
fail() { echo "run-tests: $*" >&2; exit 1; }

# ci-skip.txt: "<regex over the test id>  # <reason>" per line; a pattern without a reason, or matching no test, fails
patterns=()
while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    [[ "$line" == *" # "* ]] || fail "$SKIP_FILE: no reason (\"  # why\") in: $line"
    p="${line%% # *}"; p="${p%"${p##*[![:space:]]}"}"
    [ -n "${line#* # }" ] && [ -n "$p" ] || fail "$SKIP_FILE: empty pattern or reason in: $line"
    # swift-testing matches --skip against more than the listed id: a "$" there skips nothing (the count check would fail)
    [[ "$p" != *'$' ]] || fail "$SKIP_FILE: no trailing \$ (swift-testing would skip nothing): $p"
    patterns+=("$p")
done < "$SKIP_FILE"

"$SWIFT" test list --skip-build > "$OUT/all.txt" || fail "swift test list failed"
grep -q . "$OUT/all.txt" || fail "swift test list listed no test"
cp "$OUT/all.txt" "$OUT/run.txt"
for p in ${patterns[@]+"${patterns[@]}"}; do
    grep -Eq -- "$p" "$OUT/all.txt" || fail "$SKIP_FILE: '$p' matches no test: remove it"
    grep -Ev -- "$p" "$OUT/run.txt" > "$OUT/tmp.txt" || true; mv "$OUT/tmp.txt" "$OUT/run.txt"
done
echo "run-tests: $(wc -l < "$OUT/all.txt" | tr -d ' ') tests, $(wc -l < "$OUT/run.txt" | tr -d ' ') to run, ${#patterns[@]} skip patterns"

# shards (LPT): suites (the id up to its first "/") heaviest first, each to the shard with the least weight so far; the
# weight is the suite's seconds in DURATIONS_FILE, else max(1, tests * SECONDS_PER_UNKNOWN_TEST); ties by name.
# count-N.txt stays the number of tests of shard N (the final check compares it with what ran)
[ -r "$DURATIONS_FILE" ] || : > "$OUT/no-durations.tsv"
cut -d/ -f1 "$OUT/run.txt" | sort | uniq -c \
    | awk -v per="$SECONDS_PER_UNKNOWN_TEST" -F'\t' -v d="$( [ -r "$DURATIONS_FILE" ] && echo "$DURATIONS_FILE" || echo "$OUT/no-durations.tsv")" '
        BEGIN { while ((getline l < d) > 0) { if (l ~ /^#/) continue; split(l, f, "\t"); w[f[1]] = f[2] + 0 } }
        { split($0, a, " "); n = a[1]; s = a[2]
          x = (s in w) ? w[s] : n * per; if (!(s in w) && x < 1) x = 1
          printf "%.3f %d %s\n", x, n, s }' \
    | sort -k1,1gr -k3,3 | awk -v n="$SHARDS" -v out="$OUT" '
    { best = 0; for (i = 1; i < n; i++) if (w[i] < w[best]) best = i
      w[best] += $1; c[best] += $2; print $3 > (out "/suites-" best ".txt") }
    END { for (i = 0; i < n; i++) { print c[i] + 0 > (out "/count-" i ".txt"); printf "%.1f\n", w[i] > (out "/weight-" i ".txt") } }'

# Every process the shards leave behind with no parent (a hung swiftpm-testing-helper, an adb server) is killed at the
# end; those already running before this script are left alone.
orphans() { ps -A -o pid=,ppid=,comm= | awk '$2 == 1 && $3 ~ /(^|\/)(swiftpm-testing[^\/]*|adb)$/ { print $1 }'; }
before=" $(orphans | tr '\n' ' ') "

# A shard has CI_SHARD_TIMEOUT seconds. The watchdog is plain bash (macOS has no `timeout`, and gtimeout is not on every
# runner): the shard runs in its own process group (set -m), polled until it writes its exit code; past the limit the
# whole group gets TERM, then KILL. The group is killed at the end of every shard, so a stuck child does not hold the job.
TO="${CI_SHARD_TIMEOUT:-1500}"
killgroup() { kill -"$1" -- "-$2" 2>/dev/null || true; }
pids=()
for ((i = 0; i < SHARDS; i++)); do
    [ -s "$OUT/suites-$i.txt" ] || continue
    args=()
    # a suite filters as "^Mod\.Suite/"; a @Test outside any suite is its own group ("Mod.f()", no "/"), filtered by
    # its whole id with the regex characters escaped: "^Mod\.f()/" would match nothing and drop it from every shard
    while IFS= read -r s; do
        e=$(sed 's/[][\.*^$()+?{}|]/\\&/g' <<< "$s")
        [[ "$s" == *"("* ]] && args+=(--filter "^$e") || args+=(--filter "^$e/")
    done < "$OUT/suites-$i.txt"
    for p in ${patterns[@]+"${patterns[@]}"}; do args+=(--skip "$p"); done
    rm -f "$OUT/exit-$i" "$OUT/exit-$i.tmp"
    # --ignore-lock: the shards only read the built .build (--skip-build); without it they would wait for each other
    # CI_TEST_PARALLEL=1 drops --no-parallel (swift-testing then runs in parallel): off by default until P2 measures it
    par=(--no-parallel); [ "${CI_TEST_PARALLEL:-0}" = 1 ] && par=()
    ( start=$SECONDS; set +e; set -m
      # the event stream (one JSON line per event) survives a KILL; the console log is block-buffered to the file and
      # lost its last 4 KB in run 44969188276, so on a timeout the test named comes from the stream
      ( "$SWIFT" test --skip-build --ignore-lock --disable-sandbox ${par[@]+"${par[@]}"} "${args[@]}" \
            --event-stream-output-path "$OUT/shard-$i.jsonl" --event-stream-version 0 > "$OUT/shard-$i.log" 2>&1
        echo $? > "$OUT/exit-$i.tmp"; mv "$OUT/exit-$i.tmp" "$OUT/exit-$i" ) &
      g=$!
      while [ ! -e "$OUT/exit-$i" ] && [ $((SECONDS - start)) -lt "$TO" ]; do sleep 0.2; done
      if [ -e "$OUT/exit-$i" ]; then rc=$(cat "$OUT/exit-$i"); timedout=0
      else rc=124; timedout=1; killgroup TERM "$g"; sleep 1; fi
      killgroup KILL "$g"
      wait "$g" 2>/dev/null
      echo "$rc $((SECONDS - start)) $timedout" > "$OUT/rc-$i.txt" ) 2>/dev/null &
    pids+=($!)
done
wait ${pids[@]+"${pids[@]}"}
for p in $(orphans); do [[ "$before" == *" $p "* ]] || kill -KILL "$p" 2>/dev/null || true; done

# the report, pass or fail: per test function (ids "Mod.Suite/f()/file.swift:L:C"), testStarted→testEnded by testID
report() {
    cat "$OUT"/shard-*.jsonl 2>/dev/null | scripts/ci/durations-from-events.awk > "$OUT/tests.tsv" || true
    { echo "# suite	seconds	tests  (from run-tests.sh; refresh the baseline with scripts/ci/update-durations.sh)"
      awk -F'\t' '{ s = $1; sub(/\/.*/, "", s); t[s] += $2; n[s]++ } END { for (s in t) printf "%s\t%.1f\t%d\n", s, t[s], n[s] }' \
          "$OUT/tests.tsv" | sort -t$'\t' -k2,2gr -k1,1; } > "$OUT/durations.tsv"
    { echo "## Testes: tempo por shard"; echo; echo "| shard | testes | segundos | peso previsto |"; echo "|---|---|---|---|"
      total=0
      for ((i = 0; i < SHARDS; i++)); do
          [ -s "$OUT/suites-$i.txt" ] || continue
          secs=?; [ -r "$OUT/rc-$i.txt" ] && read -r _ secs _ < "$OUT/rc-$i.txt"
          [ "$secs" = "?" ] || total=$((total + secs))
          echo "| $i | $(cat "$OUT/count-$i.txt") | $secs | $(cat "$OUT/weight-$i.txt" 2>/dev/null) |"
      done
      echo; echo "Soma: ${total} s em $SHARDS shards."; echo
      echo "### Os 30 testes mais lentos"; echo; echo "| segundos | teste |"; echo "|---|---|"
      sort -t$'\t' -k2,2gr "$OUT/tests.tsv" | head -30 | awk -F'\t' '{ printf "| %.1f | `%s` |\n", $2, $1 }'; } > "$OUT/summary.md"
}

bad=0
for ((i = 0; i < SHARDS; i++)); do
    [ -s "$OUT/suites-$i.txt" ] || continue
    log="$OUT/shard-$i.log"; want=$(cat "$OUT/count-$i.txt"); read -r rc secs timedout < "$OUT/rc-$i.txt"
    touch "$log"
    last=$(grep -E '^(✔|✘) Test run with [0-9]+ tests? ' "$log" | tail -1 || true)
    got=$(sed -E 's/^(✔|✘) Test run with ([0-9]+) .*/\2/' <<< "$last")
    why=()
    if [ "$timedout" = 1 ]; then
        started=$(grep '"kind":"testStarted"' "$OUT/shard-$i.jsonl" 2>/dev/null | tail -1 \
            | sed -nE 's/.*"testID":"([^"]*)".*/\1/p' | sed 's#\\/#/#g' || true)
        [ -z "$started" ] || started="$started (event stream)"
        [ -n "$started" ] || started=$(grep -E '◇ (Suite|Test) .* started|Test (Case|Suite) .* started' "$log" | grep -v '◇ Test run started' | tail -1 || true)
        [ -n "$started" ] || started=$(grep -E 'started' "$log" | tail -1 || true)
        why+=("timeout after ${TO}s (CI_SHARD_TIMEOUT); last started: ${started:-nothing}")
    else
        [ "$rc" = 0 ] || why+=("exit $rc")
        [ -n "$last" ] || why+=("no 'Test run with N tests' line: the test process ended early")
    fi
    [ -z "$last" ] || [ "$got" = "$want" ] || why+=("ran $got tests, expected $want")
    [ -z "$last" ] || [[ "$last" == *" passed after "* ]] || why+=("$last")
    grep -q '^✘ ' "$log" && why+=("$(grep -c '^✘ Test .* recorded an issue' "$log" || true) recorded issues")
    grep -q 'Fatal error' "$log" && why+=("Fatal error")
    if [ ${#why[@]} = 0 ]; then
        echo "run-tests: shard $i ok: $want testes, ${secs}s"
    else
        bad=1
        echo "::group::shard $i FALHOU: $want testes, ${secs}s: $(IFS=';'; echo "${why[*]}")"
        grep -E '^✘ |Fatal error' "$log" | head -200 || true
        echo "--- last 40 lines of $log"; tail -40 "$log"
        echo "::endgroup::"
        echo "run-tests: shard $i FALHOU: $want testes, ${secs}s: $(IFS=';'; echo "${why[*]}")" >&2
    fi
done
report
[ "$bad" = 0 ] || { echo "run-tests: full logs in $OUT" >&2; exit 1; }
echo "run-tests: all shards passed"
