#!/bin/bash
# Offline check of scripts/ci/run-tests.sh with a fake `swift`. Run: scripts/ci/test-run-tests.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
R="$PWD/scripts/ci/run-tests.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# the fake: `test list` prints $T/list; a run appends its args to $T/args and prints $T/out-<last suite filtered>, or
# $T/out-<suite>.<n> when there is one for this run's n-th process (the quarantine lane's re-runs)
cat > "$T/swift" <<'EOF'
#!/bin/bash
[ "$2" = list ] && { cat "$FAKE/list"; exit 0; }
echo "$*" >> "$FAKE/args"
f=$(sed -E 's/.*--filter \^([^ /]*)\/.*/\1/; s/\\//g' <<< "$*")
n=$(wc -l < "$FAKE/args" | tr -d ' ')
if [ -e "$FAKE/out-$f.$n" ]; then cat "$FAKE/out-$f.$n"; else cat "$FAKE/out-$f"; fi
ev=$(sed -nE 's/.*--event-stream-output-path ([^ ]*).*/\1/p' <<< "$*")
[ -n "$ev" ] && [ -e "$FAKE/events-$f" ] && cp "$FAKE/events-$f" "$ev"
# a hang: leaves a child in its group and an adb in a session of its own (as adb start-server does), then never ends
if [ -e "$FAKE/hang-$f" ]; then
    sleep 300 & echo $! > "$FAKE/child-pid"
    perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' "$FAKE/adb" 300 & echo $! > "$FAKE/adb-pid"
    while :; do sleep 1; done
fi
exit "$(cat "$FAKE/rc-$f" 2>/dev/null || echo 0)"
EOF
chmod +x "$T/swift"; cp /bin/sleep "$T/adb"
export SWIFT="$T/swift" FAKE="$T" SKIP_FILE="$T/skip" FLAKY_FILE="$T/flaky" SHARDS=2 DURATIONS_FILE="$T/dur"
: > "$T/dur"; printf '# the quarantine, empty\n' > "$T/flaky"
printf 'A.S1/a()\nA.S1/b()\nA.S1/c()\nA.S2/d()\nA.S2/e()\n' > "$T/list"
printf '# comment\n\n^A\\.S2/e\\(\\)  # needs a GPU\n' > "$T/skip"
pass() { printf '◇ Test run started.\n✔ Test run with %s tests in 1 suite passed after 1.0 seconds.\n' "$1"; }
run() { rm -f "$T/args"; rm -rf "$T/o"; set +e; OUT="$T/o" "$R" >"$T/stdout" 2>"$T/err"; rc=$?; set -e; }
ok() { pass 3 > "$T/out-A.S1"; pass 1 > "$T/out-A.S2"; rm -f "$T"/rc-* "$T"/hang-*; }
alive() { [ -s "$T/$1" ] && kill -0 "$(cat "$T/$1")" 2>/dev/null; }

ok; run; [ "$rc" = 0 ] || fail "all pass should pass: $(cat "$T/err")"
grep -q "shard 0 ok: 3 testes, [0-9]*s" "$T/stdout" && grep -q "shard 1 ok: 1 testes" "$T/stdout" || fail "summary per shard: $(cat "$T/stdout")"
grep -q "all shards passed" "$T/stdout" || fail "says all passed"

# a shard that hangs: fails within the timeout, names the last test started, and leaves no process behind
ok; printf '◇ Test run started.\n◇ Suite S1 started.\n◇ Test a() started.\n✔ Test a() passed after 0.1 seconds.\n◇ Test b() started.\n' > "$T/out-A.S1"
touch "$T/hang-A.S1"; rm -f "$T/child-pid" "$T/adb-pid"
t0=$SECONDS; CI_SHARD_TIMEOUT=2 run; took=$((SECONDS - t0))
[ "$rc" = 1 ] || fail "a hung shard must fail"
[ "$took" -le 5 ] || fail "timeout 2s took ${took}s"
grep -q "shard 0 FALHOU: 3 testes, [0-9]*s: timeout after 2s" "$T/err" || fail "says timeout: $(cat "$T/err")"
grep -q "last started: ◇ Test b() started" "$T/err" || fail "names the last test started: $(cat "$T/err")"
grep -q "shard 1 ok" "$T/stdout" || fail "the other shard still passes"
grep -q "last 40 lines" "$T/stdout" || fail "prints the log tail"
sleep 0.5; ! alive child-pid || fail "child of the hung shard still alive"
! alive adb-pid || fail "orphan adb still alive"
grep -q -- '--no-parallel' "$T/args" || fail "shards run serially"
grep -q -- '--event-stream-output-path [^ ]*/shard-0.jsonl' "$T/args" || fail "each shard writes an event stream"

# the console log lost its last block (buffered, then KILL): the test named on a timeout comes from the event stream
printf '{"kind":"testStarted","payload":{"testID":"A.S1\\/a()\\/x.swift:1:1"}}\n{"kind":"testStarted","payload":{"testID":"A.S1\\/c()\\/x.swift:9:1"}}\n' > "$T/events-A.S1"
CI_SHARD_TIMEOUT=2 run; rm -f "$T/events-A.S1" "$T/hang-A.S1"
[ "$rc" = 1 ] || fail "a hung shard must fail"
grep -qF "last started: A.S1/c()/x.swift:9:1 (event stream)" "$T/err" || fail "names the test from the event stream: $(cat "$T/err")"
grep -qF -- '--filter ^A\.S1/' "$T/args" && grep -qF -- '--filter ^A\.S2/' "$T/args" || fail "suites filtered anchored: $(cat "$T/args")"
grep -qF -- '--skip ^A\.S2/e\(\)' "$T/args" || fail "skip pattern passed on"
[ "$(wc -l < "$T/args")" -eq 2 ] || fail "one process per shard"

# the false green of run 44660112287: exit 0, issues recorded, no final line
ok; printf '◇ Test a() started.\n✘ Test a() recorded an issue at x.swift:1:1: Expectation failed\n◇ Test b() started.\n' > "$T/out-A.S1"
run; [ "$rc" = 1 ] || fail "exit 0 without the final line must fail"
grep -q "shard .* FALHOU.*the test process ended early" "$T/err" || fail "says it ended early: $(cat "$T/err")"
grep -q "1 recorded issues" "$T/err" || fail "counts issues"
ok; printf '◇ Test run started.\n◇ Test a() started.\n✔ Test a() passed after 0.1 seconds.\n' > "$T/out-A.S1"
run; [ "$rc" = 1 ] || fail "exit 0 with nothing failed but no final line must fail"

# a summary saying passed but an issue in the log, or a Fatal error
ok; { printf '✘ Test a() recorded an issue at x.swift:1:1: boom\n'; pass 3; } > "$T/out-A.S1"
run; [ "$rc" = 1 ] || fail "recorded issue must fail even with a passed summary"
ok; { printf 'Fatal error: Attempted to read an unowned reference\n'; pass 3; } > "$T/out-A.S1"
run; [ "$rc" = 1 ] || fail "Fatal error must fail"; grep -q "Fatal error" "$T/err" || fail "names Fatal error"

# fewer tests than given (the run stopped part way), a failed summary, a nonzero exit
ok; pass 2 > "$T/out-A.S1"
run; [ "$rc" = 1 ] || fail "wrong count must fail"; grep -q "ran 2 tests, expected 3" "$T/err" || fail "names the counts"
ok; printf '✘ Test run with 3 tests in 1 suite failed after 1.0 seconds with 1 issue.\n' > "$T/out-A.S1"
run; [ "$rc" = 1 ] || fail "failed summary must fail"
ok; echo 1 > "$T/rc-A.S2"
run; [ "$rc" = 1 ] || fail "nonzero exit must fail"; grep -q "shard 1 FALHOU: 1 testes, [0-9]*s: exit 1" "$T/err" || fail "names the exit"
ok; { printf '✘ Test d() recorded an issue at x.swift:1:1: boom text\n'; } > "$T/out-A.S2"; echo 1 > "$T/rc-A.S2"
run; [ "$rc" = 1 ] || fail "a failing shard must fail"; grep -q "boom text" "$T/stdout" || fail "prints the log tail"

# ci-skip.txt: a pattern without a reason, or one matching nothing, fails before running anything
ok; printf '^A\\.S2/e\\(\\)\n' > "$T/skip"
run; [ "$rc" = 1 ] || fail "pattern without reason must fail"; grep -q "no reason" "$T/err" || fail "says no reason"
[ ! -e "$T/args" ] || fail "nothing runs on a bad skip file"
printf '^A\\.S2/e\\(\\)$  # anchored\n' > "$T/skip"
run; [ "$rc" = 1 ] || fail "trailing \$ must fail"; grep -q 'no trailing' "$T/err" || fail "says no trailing \$"
printf '^A\\.S9/x\\(\\)  # gone\n' > "$T/skip"
run; [ "$rc" = 1 ] || fail "stale pattern must fail"; grep -q "matches no test" "$T/err" || fail "says stale"

# a @Test outside any suite (id "A.f()", no "/") runs: filtered by its escaped id, not "^A\.f()/" (matches nothing)
printf '' > "$T/skip"; printf 'A.S1/a()\nA.S1/b()\nA.S1/c()\nA.f()\n' > "$T/list"; ok; pass 4 > "$T/out-A.S1"
SHARDS=1 run; [ "$rc" = 0 ] || fail "a free test function must run: $(cat "$T/err")"
grep -qF -- '--filter ^A\.f\(\)' "$T/args" || fail "free function filtered by its escaped id: $(cat "$T/args")"
! grep -qF -- 'A\.f\(\)/' "$T/args" || fail "no trailing / on a free function: $(cat "$T/args")"

# p1-1 (a) LPT by DURATIONS_FILE: a giant suite goes alone, the rest share the other shard
printf '' > "$T/skip"; rm -f "$T"/rc-* "$T"/hang-*
printf 'B.Big/t()\nB.a/t()\nB.b/t()\nB.c/t()\nB.d/t()\n' > "$T/list"
printf '# suite\tseconds\ttests\nB.Big\t100\t1\nB.a\t10\t1\nB.b\t10\t1\nB.c\t10\t1\nB.d\t10\t1\n' > "$T/dur"
pass 1 > "$T/out-B.Big"; pass 4 > "$T/out-B.d"  # the fake answers by the last suite filtered
run; [ "$rc" = 0 ] || fail "LPT run should pass: $(cat "$T/err")"
[ "$(cat "$T/o/suites-0.txt")" = "B.Big" ] || fail "the giant suite goes alone: $(cat "$T/o/suites-0.txt")"
[ "$(tr '\n' ' ' < "$T/o/suites-1.txt")" = "B.a B.b B.c B.d " ] || fail "the rest by name on the other shard: $(cat "$T/o/suites-1.txt")"
[ "$(cat "$T/o/weight-0.txt") $(cat "$T/o/weight-1.txt")" = "100.0 40.0" ] || fail "weights per shard"
# (c) count-N.txt is the number of tests, and they add up to the run
[ "$(cat "$T/o/count-0.txt") $(cat "$T/o/count-1.txt")" = "1 4" ] || fail "count-N is tests, not weight"
[ $(( $(cat "$T/o/count-0.txt") + $(cat "$T/o/count-1.txt") )) = "$(wc -l < "$T/o/run.txt" | tr -d ' ')" ] || fail "counts add up"
# balanced: with 12 equal suites of 1 s and 5 of 3 s on 3 shards, the heaviest is at most one biggest suite over the mean
: > "$T/list"; : > "$T/dur"
for k in $(seq 10 21); do echo "E.s$k/t()" >> "$T/list"; printf 'E.s%s\t1\t1\n' "$k" >> "$T/dur"; done
for k in 1 2 3 4 5; do echo "E.g$k/t()" >> "$T/list"; printf 'E.g%s\t3\t1\n' "$k" >> "$T/dur"; done
SHARDS=3 run
max=$(cat "$T"/o/weight-*.txt | sort -g | tail -1); [ "$(awk -v m="$max" 'BEGIN { print (m <= 27 / 3 + 3) }')" = 1 ] || fail "LPT within one suite of the mean: $max"

# (b) a suite missing from DURATIONS_FILE weighs max(1, tests * 0.7)
printf 'C.x/t%s()\n' $(seq 1 30) > "$T/list"; printf 'C.y/t()\nC.z/t()\n' >> "$T/list"
printf 'C.y\t20\t1\n' > "$T/dur"
SHARDS=3 run
[ "$(cat "$T"/o/weight-*.txt | sort -g | tr '\n' ' ')" = "1.0 20.0 21.0 " ] || fail "unknown suite weight: $(cat "$T"/o/weight-*.txt)"
grep -qx C.x "$T/o/suites-0.txt" || fail "30 unknown tests (21 s) outweigh 20 s"

# (d) SHARDS defaults to 4 (p2-1)
printf 'D.s%s/t()\n' 1 2 3 4 5 6 7 > "$T/list"; : > "$T/dur"
(unset SHARDS; run; ls "$T"/o/count-*.txt | wc -l | tr -d ' ' > "$T/nshards")
[ "$(cat "$T/nshards")" = 4 ] || fail "SHARDS defaults to 4: $(cat "$T/nshards")"

# (e) durations.tsv and summary.md are written, also when a shard fails; (f) CI_TEST_PARALLEL=1 drops --no-parallel
printf 'A.S1/a()\nA.S1/b()\nA.S1/c()\nA.S2/d()\n' > "$T/list"; ok
printf '{"kind":"event","payload":{"instant":{"absolute":10.0},"kind":"testStarted","testID":"A.S1\\/a()\\/x.swift:1:1"}}\n{"kind":"event","payload":{"instant":{"absolute":10.0},"kind":"testStarted","testID":"A.S1"}}\n{"kind":"event","payload":{"instant":{"absolute":15.5},"kind":"testEnded","testID":"A.S1\\/a()\\/x.swift:1:1"}}\n' > "$T/events-A.S1"
echo 1 > "$T/rc-A.S2"
CI_TEST_PARALLEL=1 run; rm -f "$T/events-A.S1"
[ "$rc" = 1 ] || fail "the failing shard still fails"
grep -qx $'A.S1\t5.5\t1' "$T/o/durations.tsv" || fail "durations.tsv per suite: $(cat "$T/o/durations.tsv")"
grep -q '^#' "$T/o/durations.tsv" || fail "durations.tsv has the comment line"
grep -qF '| 5.5 | `A.S1/a()/x.swift:1:1` |' "$T/o/summary.md" || fail "summary lists the slowest: $(cat "$T/o/summary.md")"
grep -q '^| 0 | 3 | ' "$T/o/summary.md" && grep -q 'Soma: ' "$T/o/summary.md" || fail "summary has the shards and the sum"
! grep -q -- '--no-parallel' "$T/args" || fail "CI_TEST_PARALLEL=1 drops --no-parallel"
ok; run; grep -q -- '--no-parallel' "$T/args" || fail "without CI_TEST_PARALLEL it stays serial"
[ -s "$T/o/summary.md" ] && [ -e "$T/o/durations.tsv" ] || fail "report on a passing run"

# update-durations.sh: from the event streams, sorted by seconds desc
mkdir -p "$T/logs"; printf '%s\n' \
 '{"kind":"event","payload":{"instant":{"absolute":1},"kind":"testStarted","testID":"M.A\/f()\/x.swift:1:1"}}' \
 '{"kind":"event","payload":{"instant":{"absolute":3},"kind":"testEnded","testID":"M.A\/f()\/x.swift:1:1"}}' \
 '{"kind":"event","payload":{"instant":{"absolute":1},"kind":"testStarted","testID":"M.B\/g()\/x.swift:1:1"}}' \
 '{"kind":"event","payload":{"instant":{"absolute":9},"kind":"testEnded","testID":"M.B\/g()\/x.swift:1:1"}}' > "$T/logs/shard-0.jsonl"
DEST="$T/new.tsv" scripts/ci/update-durations.sh "$T/logs" > /dev/null || fail "update-durations.sh"
[ "$(grep -v '^#' "$T/new.tsv" | tr '\t\n' ', ')" = "M.B,8.0,1 M.A,2.0,1 " ] || fail "update-durations output: $(cat "$T/new.tsv")"

# p2-1 the quarantine (ci-flaky.txt): a() and d() are in it
printf '' > "$T/skip"; : > "$T/dur"; rm -f "$T"/rc-* "$T"/hang-* "$T"/out-*
printf 'A.S1/a()\nA.S1/b()\nA.S1/c()\nA.S2/d()\nA.S2/e()\n' > "$T/list"
printf '# q\n^A\\.S1/a\\(\\)  # run 111: slow\n^A\\.S2/d\\(\\)  # run 222: order\n' > "$T/flaky"
pt() { printf '✔ Test %s passed after 0.1 seconds.\n' "$@"; }
ft() { printf '✘ Test %s recorded an issue at x.swift:1:1: boom\n' "$@"; }
# (a) the required lane skips them: not in any --filter, passed as --skip, not counted
pass 2 > "$T/out-A.S1"; pass 1 > "$T/out-A.S2"
run; [ "$rc" = 0 ] || fail "required lane without the quarantine passes: $(cat "$T/err")"
grep -qF -- '--skip ^A\.S1/a\(\)' "$T/args" && grep -qF -- '--skip ^A\.S2/d\(\)' "$T/args" || fail "quarantine passed as --skip: $(cat "$T/args")"
! grep -qF -- '--filter ^A\.S1/a' "$T/args" && ! grep -qF -- '--filter ^A\.S2/d' "$T/args" || fail "no --filter for a quarantined test"
! grep -qx 'A.S1/a()' "$T/o/run.txt" && ! grep -qx 'A.S2/d()' "$T/o/run.txt" || fail "quarantined tests not in run.txt"
[ ! -e "$T/o/flaky-summary.md" ] || fail "the required lane writes no flaky summary"
# (b) CI_LANE=flaky runs only the entries, in 1 process; all pass on the 1st run
{ pt 'a()' 'd()'; pass 2; } > "$T/out-A.S2"
CI_LANE=flaky run; [ "$rc" = 0 ] || fail "quarantine lane passes: $(cat "$T/err")"
[ "$(wc -l < "$T/args")" -eq 1 ] || fail "one process when all pass: $(cat "$T/args")"
grep -qF -- '--filter ^A\.S1/a\(\)' "$T/args" && grep -qF -- '--filter ^A\.S2/d\(\)' "$T/args" || fail "quarantine lane filters its entries: $(cat "$T/args")"
! grep -qF -- '--filter ^A\.S1/b' "$T/args" && ! grep -qF -- '--filter ^A\.S1/ ' "$T/args" && ! grep -qF -- '--skip ' "$T/args" || fail "only the entries run: $(cat "$T/args")"
grep -q -- '--no-parallel' "$T/args" || fail "the quarantine lane is serial"
grep -qF '| `A.S1/a()` | passou na 1a |' "$T/o/flaky-summary.md" || fail "summary per test: $(cat "$T/o/flaky-summary.md")"
# (c) a() fails on the 1st run and passes on the 2nd: "passou na repeticao", exit 0; the re-run filters only a()
{ ft 'a()'; pt 'd()'; } > "$T/out-A.S2.1"; pt 'a()' > "$T/out-A.S1.2"
CI_LANE=flaky run; rm -f "$T"/out-*.[0-9]
[ "$rc" = 0 ] || fail "a retried pass exits 0: $(cat "$T/err")"
[ "$(wc -l < "$T/args")" -eq 2 ] || fail "one re-run: $(cat "$T/args")"
[ "$(sed -n 2p "$T/args" | grep -o -- '--filter [^ ]*' | tr '\n' ' ')" = '--filter ^A\.S1/a\(\) ' ] || fail "the re-run is only a(): $(cat "$T/args")"
grep -qF '| `A.S1/a()` | passou na repeticao |' "$T/o/flaky-summary.md" && grep -qF '| `A.S2/d()` | passou na 1a |' "$T/o/flaky-summary.md" || fail "retry reported: $(cat "$T/o/flaky-summary.md")"
# (d) d() fails every time: "falhou sempre", 3 runs, and the lane still exits 0
{ pt 'a()'; ft 'd()'; } > "$T/out-A.S2"; ft 'd()' > "$T/out-A.S2.2"; ft 'd()' > "$T/out-A.S2.3"
CI_LANE=flaky run; rm -f "$T"/out-*.[0-9]
[ "$rc" = 0 ] || fail "always failing is informative, exit 0: $(cat "$T/err")"
[ "$(wc -l < "$T/args")" -eq 3 ] || fail "1st run and 2 re-runs: $(cat "$T/args")"
grep -qF '| `A.S2/d()` | falhou sempre |' "$T/o/flaky-summary.md" || fail "always failed reported: $(cat "$T/o/flaky-summary.md")"
# a hang in the lane is killed by the watchdog and counts as a failure, still exit 0
: > "$T/out-A.S2"; touch "$T/hang-A.S2"; CI_SHARD_TIMEOUT=1 CI_LANE=flaky run; rm -f "$T/hang-A.S2"
[ "$rc" = 0 ] && grep -qF '| `A.S1/a()` | falhou sempre |' "$T/o/flaky-summary.md" || fail "hung lane: rc $rc $(cat "$T/o/flaky-summary.md" 2>/dev/null)"
# (e) an entry matching no test, or with no reason, fails in either lane, before running anything
printf '^A\\.S9/x\\(\\)  # run 333: gone\n' > "$T/flaky"
run; [ "$rc" != 0 ] || fail "stale quarantine entry fails the required lane"; grep -q "flaky: .* matches no test" "$T/err" || fail "says stale: $(cat "$T/err")"
[ ! -e "$T/args" ] || fail "nothing runs on a stale quarantine"
CI_LANE=flaky run; [ "$rc" != 0 ] || fail "stale quarantine entry fails the quarantine lane"
printf '^A\\.S1/a\\(\\)\n' > "$T/flaky"
CI_LANE=flaky run; [ "$rc" != 0 ] || fail "entry without reason fails the quarantine lane"; grep -q "no reason" "$T/err" || fail "says no reason"
printf '# the quarantine, empty\n' > "$T/flaky"

# p2-2 the final line with ━ (U+2501), a run with a known issue (run 46311838106 failed a shard that had passed)
printf '' > "$T/skip"; : > "$T/dur"; rm -f "$T"/rc-* "$T"/hang-* "$T"/out-* "$T"/events-*
printf 'A.S1/a()\nA.S1/b()\nA.S1/c()\nA.S2/d()\n' > "$T/list"
known() { printf '◇ Test run started.\n━ Test run with %s tests in 1 suite %s after 1.0 seconds with 1 known issue%s.\n' "$1" "$2" "${3:-}"; }
# (a) passed with a known issue, N as given: the shard passes and the run exits 0
ok; known 3 passed > "$T/out-A.S1"
run; [ "$rc" = 0 ] || fail "━ passed with a known issue must pass: $(cat "$T/err")"
grep -q "shard 0 ok: 3 testes" "$T/stdout" || fail "━ shard ok: $(cat "$T/stdout")"
# (b) failed with a known issue: still fails
ok; known 3 failed ' and 2 issues' > "$T/out-A.S1"
run; [ "$rc" = 1 ] || fail "━ failed must fail"; grep -qF "━ Test run with 3 tests in 1 suite failed" "$T/err" || fail "names the failed line: $(cat "$T/err")"
# (c) ━ with N other than given: fails
ok; known 2 passed > "$T/out-A.S1"
run; [ "$rc" = 1 ] || fail "━ with the wrong count must fail"; grep -q "ran 2 tests, expected 3" "$T/err" || fail "names the counts: $(cat "$T/err")"
# the quarantine lane reads ━ too: a test that passed with a known issue "passou na 1a"
printf '^A\\.S1/a\\(\\)  # run 444: known\n' > "$T/flaky"
printf '━ Test a() passed after 0.1 seconds with 1 known issue.\n' > "$T/out-A.S1"
CI_LANE=flaky run; grep -qF '| `A.S1/a()` | passou na 1a |' "$T/o/flaky-summary.md" || fail "━ in the quarantine lane: $(cat "$T/o/flaky-summary.md")"
printf '# the quarantine, empty\n' > "$T/flaky"
# (d) a big tests.tsv (5000 tests, well past the pipe buffer): summary.md is written, no exit 2, no "Broken pipe"
awk 'BEGIN { for (k = 1; k <= 5000; k++) {
    printf "{\"kind\":\"event\",\"payload\":{\"instant\":{\"absolute\":1},\"kind\":\"testStarted\",\"testID\":\"A.S1\\/t%d()\\/x.swift:1:1\"}}\n", k
    printf "{\"kind\":\"event\",\"payload\":{\"instant\":{\"absolute\":%d},\"kind\":\"testEnded\",\"testID\":\"A.S1\\/t%d()\\/x.swift:1:1\"}}\n", 1 + k, k } }' > "$T/events-A.S1"
ok; run; rm -f "$T/events-A.S1"
[ "$rc" = 0 ] || fail "a big run exits 0, not $rc: $(cat "$T/err")"
! grep -q 'Broken pipe' "$T/err" || fail "Broken pipe: $(cat "$T/err")"
[ "$(wc -l < "$T/o/tests.tsv")" -ge 200 ] || fail "tests.tsv is big: $(wc -l < "$T/o/tests.tsv")"
[ "$(grep -c '^| [0-9.]* | `A.S1/t' "$T/o/summary.md")" = 30 ] || fail "summary has the 30 slowest: $(cat "$T/o/summary.md")"
grep -qF '| 5000.0 | `A.S1/t5000()/x.swift:1:1` |' "$T/o/summary.md" || fail "slowest first: $(cat "$T/o/summary.md")"
# (e) the report fails on purpose (no writable tests.tsv or summary.md): the shards passed, so the run still exits 0
ok; rm -f "$T/args"; rm -rf "$T/o"; mkdir -p "$T/o/tests.tsv" "$T/o/summary.md"
set +e; OUT="$T/o" "$R" >"$T/stdout" 2>"$T/err"; rc=$?; set -e
[ "$rc" = 0 ] || fail "a failed report keeps the shards' verdict (0), got $rc: $(cat "$T/err")"
grep -q "the report .* failed; the verdict above stands" "$T/err" || fail "warns about the report: $(cat "$T/err")"
grep -q "all shards passed" "$T/stdout" || fail "still says all passed"
# and a failing shard with a failed report still fails (1)
echo 1 > "$T/rc-A.S2"; rm -rf "$T/o"; mkdir -p "$T/o/tests.tsv" "$T/o/summary.md"
set +e; OUT="$T/o" "$R" >"$T/stdout" 2>"$T/err"; rc=$?; set -e; rm -f "$T/rc-A.S2"
[ "$rc" = 1 ] || fail "a failed shard with a failed report exits 1, got $rc"

# p2-4 SHARD_INDEX: one shard per CI job, the same LPT split as a run without it
printf '' > "$T/skip"; printf '# the quarantine, empty\n' > "$T/flaky"; rm -f "$T"/rc-* "$T"/hang-* "$T"/out-* "$T"/events-*
printf 'B.Big/t()\nB.a/t()\nB.b/t()\nB.c/t()\nB.d/t()\nB.e/t()\n' > "$T/list"
printf '# suite\tseconds\ttests\nB.Big\t100\t1\nB.a\t40\t1\nB.b\t30\t1\nB.c\t20\t1\nB.d\t10\t1\nB.e\t5\t1\n' > "$T/dur"
for s in Big a b c d e; do pass 1 > "$T/out-B.$s"; done; pass 2 > "$T/out-B.e"; pass 2 > "$T/out-B.d"; pass 2 > "$T/out-B.c"
# (a) without SHARD_INDEX nothing changes: every shard runs, side by side, and the summary says so
SHARDS=4 run; [ "$rc" = 0 ] || fail "SHARDS=4 without SHARD_INDEX passes: $(cat "$T/err")"
[ "$(wc -l < "$T/args")" -eq 4 ] || fail "without SHARD_INDEX every shard runs: $(cat "$T/args")"
grep -q "all shards passed" "$T/stdout" || fail "says all passed: $(cat "$T/stdout")"
grep -q 'Shards rodados: todos os 4' "$T/o/summary.md" || fail "summary says all shards ran: $(cat "$T/o/summary.md")"
grep -F 'shard-1.jsonl' "$T/args" > "$T/args-all-1"; cp "$T/o/suites-1.txt" "$T/suites-all-1"
[ -s "$T/args-all-1" ] || fail "shard 1 ran in the full run: $(cat "$T/args")"
# (b) SHARD_INDEX=1: only shard 1, with the same suites and the same command as shard 1 of the full run
SHARD_INDEX=1 SHARDS=4 run; [ "$rc" = 0 ] || fail "SHARD_INDEX=1 passes: $(cat "$T/err")"
[ "$(wc -l < "$T/args")" -eq 1 ] || fail "SHARD_INDEX=1 runs one process: $(cat "$T/args")"
cmp -s "$T/args" "$T/args-all-1" || fail "SHARD_INDEX=1 runs what shard 1 ran: $(cat "$T/args") vs $(cat "$T/args-all-1")"
cmp -s "$T/o/suites-1.txt" "$T/suites-all-1" || fail "the same split: $(cat "$T/o/suites-1.txt")"
for f in "$T"/o/suites-[023].txt; do while IFS= read -r x; do
    ! grep -qF -- "--filter ^$(sed 's/\./\\./g' <<< "$x")/" "$T/args" || fail "suite $x of another shard ran"; done < "$f"; done
grep -q "shard 1 ok" "$T/stdout" && ! grep -q "shard [023] " "$T/stdout" "$T/err" || fail "only shard 1 is judged: $(cat "$T/stdout" "$T/err")"
grep -q "shard 1 of 4 passed" "$T/stdout" || fail "says which shard passed: $(cat "$T/stdout")"
grep -q 'Shard rodado: 1 de 4' "$T/o/summary.md" || fail "summary names the shard: $(cat "$T/o/summary.md")"
grep -q '^| 1 | ' "$T/o/summary.md" && ! grep -q '^| [023] | ' "$T/o/summary.md" || fail "summary has only shard 1: $(cat "$T/o/summary.md")"
# (c) the same count check: shard 1 running fewer tests than given still fails
n1=$(cat "$T/o/count-1.txt"); last1=$(tail -1 "$T/suites-all-1"); pass $((n1 + 1)) > "$T/out-$last1"
SHARD_INDEX=1 SHARDS=4 run; [ "$rc" = 1 ] || fail "a wrong count in the one shard fails"
grep -q "shard 1 FALHOU.*ran $((n1 + 1)) tests, expected $n1" "$T/err" || fail "names the counts: $(cat "$T/err")"
pass "$n1" > "$T/out-$last1"
# (d) out of range or not a number: exit 2, a clear message, nothing runs
for bad in 9 4 -1 x 1.5; do
    SHARD_INDEX=$bad SHARDS=4 run
    [ "$rc" = 2 ] || fail "SHARD_INDEX=$bad with SHARDS=4 exits 2, got $rc"
    grep -q "SHARD_INDEX must be an integer in 0..3 (SHARDS=4), got '$bad'" "$T/err" || fail "says why: $(cat "$T/err")"
    [ ! -e "$T/args" ] || fail "nothing runs with SHARD_INDEX=$bad"
done
SHARD_INDEX=0 SHARDS=abc run; [ "$rc" = 2 ] || fail "SHARDS not a number exits 2, got $rc"

# p2-4 update-durations.sh reads one artifact per job: test-logs-<shard>/shard-<shard>.jsonl, the flaky lane left out
rm -rf "$T/logs4"; mkdir -p "$T/logs4/test-logs-0" "$T/logs4/test-logs-3" "$T/logs4/tests-flaky"
cp "$T/logs/shard-0.jsonl" "$T/logs4/test-logs-0/shard-0.jsonl"
printf '%s\n' '{"kind":"event","payload":{"instant":{"absolute":1},"kind":"testStarted","testID":"M.C\/h()\/x.swift:1:1"}}' \
 '{"kind":"event","payload":{"instant":{"absolute":5},"kind":"testEnded","testID":"M.C\/h()\/x.swift:1:1"}}' > "$T/logs4/test-logs-3/shard-3.jsonl"
printf '%s\n' '{"kind":"event","payload":{"instant":{"absolute":1},"kind":"testStarted","testID":"M.Q\/q()\/x.swift:1:1"}}' \
 '{"kind":"event","payload":{"instant":{"absolute":99},"kind":"testEnded","testID":"M.Q\/q()\/x.swift:1:1"}}' > "$T/logs4/tests-flaky/shard-flaky-1.jsonl"
DEST="$T/new4.tsv" scripts/ci/update-durations.sh "$T/logs4" > /dev/null || fail "update-durations.sh on per-job artifacts"
[ "$(grep -v '^#' "$T/new4.tsv" | tr '\t\n' ', ')" = "M.B,8.0,1 M.C,4.0,1 M.A,2.0,1 " ] || fail "per-job jsonl merged: $(cat "$T/new4.tsv")"
# and from the small test-durations-<shard> artifacts (durations.tsv only), one per job
rm -rf "$T/dur4"; mkdir -p "$T/dur4/test-durations-0" "$T/dur4/test-durations-1"
printf '# suite\tseconds\ttests\nM.A\t2.0\t1\n' > "$T/dur4/test-durations-0/durations.tsv"
printf '# suite\tseconds\ttests\nM.B\t8.0\t3\n' > "$T/dur4/test-durations-1/durations.tsv"
DEST="$T/new5.tsv" scripts/ci/update-durations.sh "$T/dur4" > /dev/null || fail "update-durations.sh on per-job durations.tsv"
[ "$(grep -v '^#' "$T/new5.tsv" | tr '\t\n' ', ')" = "M.B,8.0,3 M.A,2.0,1 " ] || fail "per-job durations.tsv merged: $(cat "$T/new5.tsv")"

# an empty list (the build or discovery broke) fails
printf '' > "$T/skip"; : > "$T/list"
run; [ "$rc" = 1 ] || fail "no tests must fail"
echo "test-run-tests: ok"
