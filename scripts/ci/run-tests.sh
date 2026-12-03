#!/bin/bash
# The CI test run, with a verdict that depends on the code only. Run after `swift build --build-tests`:
#   scripts/ci/run-tests.sh            (SHARDS=4, logs in $OUT, default a temp dir)
#   CI_LANE=flaky scripts/ci/run-tests.sh   (only scripts/ci/ci-flaky.txt, informative: see below)
#   SHARD_INDEX=1 SHARDS=4 scripts/ci/run-tests.sh   (only shard 1 of the same split: one shard per CI job, ci-perf p2-4)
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
#
# SHARD_INDEX=i (0 <= i < SHARDS, p2-4): the same LPT split (deterministic: every CI job computes the same one), but only
# shard i runs, with the same count check and timeout. Four shards side by side on a 3-core macos-26 runner starved the
# deadline tests (runs 46990377218, 47017451182, 47024801553), so ci.yml runs one shard per job, each on its own machine.
# Unset: every shard, side by side (local use). Out of range or not a number: exit 2 before anything runs.
#
# Two lanes (p2-1, policy in docs/ci-quarantine.md). The default (required) lane also skips every FLAKY_FILE entry
# (scripts/ci/ci-flaky.txt, the quarantine). CI_LANE=flaky runs only those entries, one serial process, re-runs the ones
# that failed up to 2 more times, writes $OUT/flaky-summary.md and exits 0 even when some failed (reported, not fatal);
# a malformed list, an entry matching no test or a broken `swift test list` still exit nonzero, in either lane.
set -euo pipefail
cd "$(dirname "$0")/../.."
SWIFT="${SWIFT:-swift}"             # the test replaces it
SKIP_FILE="${SKIP_FILE:-scripts/ci/ci-skip.txt}"
SHARDS="${SHARDS:-4}"
FLAKY_FILE="${FLAKY_FILE:-scripts/ci/ci-flaky.txt}"
CI_LANE="${CI_LANE:-}"
SHARD_INDEX="${SHARD_INDEX:-}"
DURATIONS_FILE="${DURATIONS_FILE:-scripts/ci/test-durations.tsv}"
# a suite missing from DURATIONS_FILE weighs max(1, tests * this): the baseline mean (4495 s / ~6600 tests)
SECONDS_PER_UNKNOWN_TEST=0.7
OUT="${OUT:-$(mktemp -d)}"
mkdir -p "$OUT"
fail() { echo "run-tests: $*" >&2; exit 1; }
[[ "$SHARDS" =~ ^[1-9][0-9]*$ ]] || { echo "run-tests: SHARDS must be a positive integer, got '$SHARDS'" >&2; exit 2; }
if [ -n "$SHARD_INDEX" ] && { ! [[ "$SHARD_INDEX" =~ ^[0-9]+$ ]] || [ "$((10#$SHARD_INDEX))" -ge "$SHARDS" ]; }; then
    echo "run-tests: SHARD_INDEX must be an integer in 0..$((SHARDS - 1)) (SHARDS=$SHARDS), got '$SHARD_INDEX'" >&2; exit 2
fi
[ -z "$SHARD_INDEX" ] || SHARD_INDEX=$((10#$SHARD_INDEX))
# mine I: shard I runs here (every shard without SHARD_INDEX, else only that one)
mine() { [ -z "$SHARD_INDEX" ] || [ "$1" = "$SHARD_INDEX" ]; }
# the mark that starts swift-testing's final line (and a test's own result line): ✔ passed, ✘ failed, ━ (U+2501) passed
# or failed with a known issue (withKnownIssue). Run 46311838106 read only ✔|✘ and failed a shard that had passed (p2-2)
SUMMARY_MARK='✔|✘|━'
# No pipe into a reader that stops early (head, sed -n Np, grep -q) in this script: with pipefail the writer dies on
# SIGPIPE and its exit (2 from sort, run 46311838106) became the script's. Sort to a file, then read the first lines.

# ci-skip.txt and ci-flaky.txt: "<regex over the test id>  # <reason>" per line; a pattern without a reason, or matching
# no test, fails. readlist FILE leaves FILE's patterns in $list
readlist() {
    list=()
    [ -r "$1" ] || fail "$1: missing"
    while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        [[ "$line" == *" # "* ]] || fail "$1: no reason (\"  # why\") in: $line"
        p="${line%% # *}"; p="${p%"${p##*[![:space:]]}"}"
        [ -n "${line#* # }" ] && [ -n "$p" ] || fail "$1: empty pattern or reason in: $line"
        # swift-testing matches --skip against more than the listed id: a "$" there skips nothing (the count check would fail)
        [[ "$p" != *'$' ]] || fail "$1: no trailing \$ (swift-testing would skip nothing): $p"
        list+=("$p")
    done < "$1"
}
readlist "$SKIP_FILE"; patterns=(${list[@]+"${list[@]}"})
readlist "$FLAKY_FILE"; flaky=(${list[@]+"${list[@]}"})

"$SWIFT" test list --skip-build > "$OUT/all.txt" || fail "swift test list failed"
grep -q . "$OUT/all.txt" || fail "swift test list listed no test"
cp "$OUT/all.txt" "$OUT/run.txt"
for p in ${flaky[@]+"${flaky[@]}"}; do
    grep -Eq -- "$p" "$OUT/all.txt" || fail "$FLAKY_FILE: '$p' matches no test: remove it"
done
# the required lane skips the quarantine too: from here on it is one more skip pattern
[ "$CI_LANE" = flaky ] || patterns+=(${flaky[@]+"${flaky[@]}"})
for p in ${patterns[@]+"${patterns[@]}"}; do
    grep -Eq -- "$p" "$OUT/all.txt" || fail "$SKIP_FILE: '$p' matches no test: remove it"
    grep -Ev -- "$p" "$OUT/run.txt" > "$OUT/tmp.txt" || true; mv "$OUT/tmp.txt" "$OUT/run.txt"
done
echo "run-tests: $(wc -l < "$OUT/all.txt" | tr -d ' ') tests, $(wc -l < "$OUT/run.txt" | tr -d ' ') to run, ${#patterns[@]} skip patterns, ${#flaky[@]} in quarantine"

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
# launch I ARGS...: one swift test process in the background under the watchdog; writes $OUT/shard-I.log|jsonl, rc-I.txt
launch() {
    local i=$1; shift; local args=("$@")
    rm -f "$OUT/exit-$i" "$OUT/exit-$i.tmp"
    # --ignore-lock: the shards only read the built .build (--skip-build); without it they would wait for each other
    # CI_TEST_PARALLEL=1 drops --no-parallel (swift-testing then runs in parallel): off by default until P2 measures it
    local par=(--no-parallel); [ "${CI_TEST_PARALLEL:-0}" = 1 ] && par=()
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
}
reap() { for p in $(orphans); do [[ "$before" == *" $p "* ]] || kill -KILL "$p" 2>/dev/null || true; done; }
esc() { sed 's/[][\.*^$()+?{}|]/\\&/g' <<< "$1"; }

# the quarantine lane: run.txt holds every test an entry matches; pass 1 runs them all in one serial process, passes 2
# and 3 only those not yet passed. A test passed when its log has "<SUMMARY_MARK> Test <name> passed" (✔, or ━ with a known issue) (ponytail: by function name, so
# two quarantined tests with the same name in different suites would share a verdict; none do today)
if [ "$CI_LANE" = flaky ]; then
    grep -E -- "$(IFS='|'; echo "${flaky[*]:-^$}")" "$OUT/run.txt" > "$OUT/flaky.txt" || true
    cp "$OUT/flaky.txt" "$OUT/todo.txt"; : > "$OUT/verdicts.txt"
    for pass in 1 2 3; do
        [ -s "$OUT/todo.txt" ] || break
        args=(); while IFS= read -r t; do args+=(--filter "^$(esc "$t")"); done < "$OUT/todo.txt"
        pids=(); launch "flaky-$pass" "${args[@]}"; wait ${pids[@]+"${pids[@]}"}; reap
        : > "$OUT/next.txt"
        while IFS= read -r t; do
            if grep -qE "($SUMMARY_MARK) Test $(esc "${t##*/}") passed" "$OUT/shard-flaky-$pass.log" 2>/dev/null; then
                [ "$pass" = 1 ] && echo "$t	passou na 1a" >> "$OUT/verdicts.txt" || echo "$t	passou na repeticao" >> "$OUT/verdicts.txt"
            else echo "$t" >> "$OUT/next.txt"; fi
        done < "$OUT/todo.txt"
        mv "$OUT/next.txt" "$OUT/todo.txt"
    done
    while IFS= read -r t; do echo "$t	falhou sempre" >> "$OUT/verdicts.txt"; done < "$OUT/todo.txt"
    { echo "## Testes frageis (informativo)"; echo
      echo "Quarentena: scripts/ci/ci-flaky.txt (politica em docs/ci-quarantine.md). Nao falha o job."; echo
      echo "| teste | resultado |"; echo "|---|---|"
      sort "$OUT/verdicts.txt" | awk -F'\t' '{ printf "| `%s` | %s |\n", $1, $2 }'; } > "$OUT/flaky-summary.md"
    cat "$OUT/flaky-summary.md"
    echo "run-tests: quarantine lane: $(grep -c 'passou na 1a' "$OUT/verdicts.txt" || true) passed, $(grep -c 'repeticao' "$OUT/verdicts.txt" || true) on retry, $(grep -c 'falhou sempre' "$OUT/verdicts.txt" || true) always failed (informative, exit 0)"
    exit 0
fi

for ((i = 0; i < SHARDS; i++)); do
    [ -s "$OUT/suites-$i.txt" ] && mine "$i" || continue
    args=()
    # a suite filters as "^Mod\.Suite/"; a @Test outside any suite is its own group ("Mod.f()", no "/"), filtered by
    # its whole id with the regex characters escaped: "^Mod\.f()/" would match nothing and drop it from every shard
    while IFS= read -r s; do
        e=$(esc "$s")
        [[ "$s" == *"("* ]] && args+=(--filter "^$e") || args+=(--filter "^$e/")
    done < "$OUT/suites-$i.txt"
    for p in ${patterns[@]+"${patterns[@]}"}; do args+=(--skip "$p"); done
    launch "$i" "${args[@]}"
done
wait ${pids[@]+"${pids[@]}"}
reap

# the report, pass or fail: per test function (ids "Mod.Suite/f()/file.swift:L:C"), testStarted→testEnded by testID
report() {
    cat "$OUT"/shard-*.jsonl 2>/dev/null | scripts/ci/durations-from-events.awk > "$OUT/tests.tsv" || true
    { echo "# suite	seconds	tests  (from run-tests.sh; refresh the baseline with scripts/ci/update-durations.sh)"
      awk -F'\t' '{ s = $1; sub(/\/.*/, "", s); t[s] += $2; n[s]++ } END { for (s in t) printf "%s\t%.1f\t%d\n", s, t[s], n[s] }' \
          "$OUT/tests.tsv" | sort -t$'\t' -k2,2gr -k1,1; } > "$OUT/durations.tsv"
    { echo "## Testes: tempo por shard"; echo; echo "| shard | testes | segundos | peso previsto |"; echo "|---|---|---|---|"
      total=0
      for ((i = 0; i < SHARDS; i++)); do
          [ -s "$OUT/suites-$i.txt" ] && mine "$i" || continue
          secs=?; [ -r "$OUT/rc-$i.txt" ] && read -r _ secs _ < "$OUT/rc-$i.txt"
          [ "$secs" = "?" ] || total=$((total + secs))
          echo "| $i | $(cat "$OUT/count-$i.txt") | $secs | $(cat "$OUT/weight-$i.txt" 2>/dev/null) |"
      done
      if [ -n "$SHARD_INDEX" ]; then echo; echo "Shard rodado: $SHARD_INDEX de $SHARDS (SHARD_INDEX, um shard por job)."
      else echo; echo "Shards rodados: todos os $SHARDS, lado a lado."; fi
      echo; echo "Soma: ${total} s em $SHARDS shards."; echo
      echo "### Os 30 testes mais lentos"; echo; echo "| segundos | teste |"; echo "|---|---|"
      sort -t$'\t' -k2,2gr "$OUT/tests.tsv" > "$OUT/tests.sorted"
      awk -F'\t' 'NR <= 30 { printf "| %.1f | `%s` |\n", $2, $1 }' "$OUT/tests.sorted"; } > "$OUT/summary.md"
}

bad=0
for ((i = 0; i < SHARDS; i++)); do
    [ -s "$OUT/suites-$i.txt" ] && mine "$i" || continue
    log="$OUT/shard-$i.log"; want=$(cat "$OUT/count-$i.txt"); read -r rc secs timedout < "$OUT/rc-$i.txt"
    touch "$log"
    last=$(grep -E "^($SUMMARY_MARK) Test run with [0-9]+ tests? " "$log" | tail -1 || true)
    got=$(sed -E "s/^($SUMMARY_MARK) Test run with ([0-9]+) .*/\\2/" <<< "$last")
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
        grep -E '^✘ |Fatal error' "$log" | awk 'NR <= 200' || true
        echo "--- last 40 lines of $log"; tail -40 "$log"
        echo "::endgroup::"
        echo "run-tests: shard $i FALHOU: $want testes, ${secs}s: $(IFS=';'; echo "${why[*]}")" >&2
    fi
done
# the verdict is settled above; the report is informative: its failure is a warning, never the exit code
( report ) || echo "run-tests: the report (summary.md, durations.tsv) failed; the verdict above stands" >&2
[ "$bad" = 0 ] || { echo "run-tests: full logs in $OUT" >&2; exit 1; }
[ -z "$SHARD_INDEX" ] && echo "run-tests: all shards passed" || echo "run-tests: shard $SHARD_INDEX of $SHARDS passed"
