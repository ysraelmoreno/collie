#!/bin/bash
# Offline check of scripts/ci/lint.sh on a fabricated tree (LINT_ROOT). Run: scripts/ci/test-lint.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
L="$PWD/scripts/ci/lint.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
export LINT_ROOT="$T"
mkdir -p "$T/Sources/A" "$T/scripts/ci"
: > "$T/scripts/ci/test-time-baseline.txt"   # the Tests/ ratchet starts empty; its own cases are at the end
printf 'func a() async {\n  try? await Task.sleep(for: .seconds(1))\n  let x = y as! Int\n}\n' > "$T/Sources/A/a.swift"
printf 'final class B: @unchecked Sendable {}\n' > "$T/Sources/A/b.swift"
run() { set +e; "$L" "$@" >"$T/out" 2>"$T/err"; rc=$?; set -e; }

# no baseline yet: everything is new -> fails; hand-written baseline equal to the tree -> passes
run; [ "$rc" = 1 ] || fail "no baseline should fail (rc=$rc)"
printf 'force Sources/A/a.swift 1\nsleep Sources/A/a.swift 1\nunsafe-concurrency Sources/A/b.swift 1\n' > "$T/scripts/ci/lint-baseline.txt"
run; [ "$rc" = 0 ] || fail "exact baseline should pass: $(cat "$T/err")"

# a new sleep in an existing file
printf 'func c() async { try? await Task.sleep(for: .seconds(2)) }\n' >> "$T/Sources/A/a.swift"
run; [ "$rc" = 1 ] || fail "new sleep should fail"
grep -q "regra 'sleep' em Sources/A/a.swift" "$T/err" || fail "message names rule and file"
grep -q "Sources/A/a.swift:" "$T/err" || fail "message names file:line"
grep -q "espere o evento" "$T/err" || fail "message names root cause"

# a new file outside the baseline
sed -i '' '$d' "$T/Sources/A/a.swift"
printf 'func d() { usleep(5) }\n' > "$T/Sources/A/new.swift"
run; [ "$rc" = 1 ] || fail "file outside baseline should fail"
grep -q "Sources/A/new.swift" "$T/err" || fail "names the new file"
# --update-baseline refuses to add
cp "$T/scripts/ci/lint-baseline.txt" "$T/before"
run --update-baseline; [ "$rc" = 1 ] || fail "update must refuse to add"
cmp -s "$T/before" "$T/scripts/ci/lint-baseline.txt" || fail "refused update wrote the baseline"
rm "$T/Sources/A/new.swift"

# below the baseline fails (ratchet), update lowers it, then passes
printf 'final class B {}\n' > "$T/Sources/A/b.swift"
run; [ "$rc" = 1 ] || fail "below baseline should fail"
grep -q -- "--update-baseline" "$T/err" || fail "tells to run --update-baseline"
run --update-baseline; [ "$rc" = 0 ] || fail "update should lower: $(cat "$T/err")"
! grep -q unsafe-concurrency "$T/scripts/ci/lint-baseline.txt" || fail "line not removed"
run; [ "$rc" = 0 ] || fail "after update should pass"

# feature-map: a panel not named in docs/feature-map.md fails (no baseline for it); naming it passes
mkdir -p "$T/Sources/ColliePlugins" "$T/docs"
printf 'struct FooPanel {}\n' > "$T/Sources/ColliePlugins/FooPanel.swift"
printf 'struct BarPanel {}\n' > "$T/Sources/ColliePlugins/BarPanel.swift"
mkdir -p "$T/Sources/CollieApp"
printf 'panels: ["BarPanel", "FooPanel"]\n' > "$T/Sources/CollieApp/FeatureTour.swift"   # the tour names both: only the feature map is under test
printf '# Mapa\n\n### Bar (`BarPanel`)\n' > "$T/docs/feature-map.md"
run; [ "$rc" = 1 ] || fail "panel missing from the feature map should fail"
grep -q "regra 'feature-map': Sources/ColliePlugins/FooPanel.swift" "$T/err" || fail "names the missing panel"
grep -q "docs/feature-map.md" "$T/err" || fail "says where to add it"
! grep -q "BarPanel" "$T/err" || fail "a named panel must not be reported"
run --update-baseline; run; [ "$rc" = 1 ] || fail "feature-map has no baseline"
rm "$T/docs/feature-map.md"
run; [ "$rc" = 1 ] || fail "no feature map at all should fail"
printf '### Bar (`BarPanel`)\n### Foo (`FooPanel`)\n' > "$T/docs/feature-map.md"
run; [ "$rc" = 0 ] || fail "all panels named should pass: $(cat "$T/err")"

# feature-tour: a panel not named in Sources/CollieApp/FeatureTour.swift fails (no baseline either); naming it passes
printf 'panels: ["BarPanel"]\n' > "$T/Sources/CollieApp/FeatureTour.swift"
run; [ "$rc" = 1 ] || fail "panel missing from the tour should fail"
grep -q "regra 'feature-tour': Sources/ColliePlugins/FooPanel.swift" "$T/err" || fail "names the panel the tour lacks"
grep -q "Sources/CollieApp/FeatureTour.swift" "$T/err" || fail "says where to add it"
! grep -q "BarPanel" "$T/err" || fail "a panel the tour names must not be reported"
! grep -q "regra 'feature-map'" "$T/err" || fail "the feature map is complete: only the tour rule fires"
run --update-baseline; run; [ "$rc" = 1 ] || fail "feature-tour has no baseline"
rm "$T/Sources/CollieApp/FeatureTour.swift"
run; [ "$rc" = 1 ] || fail "no tour table at all should fail"
grep -q "regra 'feature-tour': Sources/ColliePlugins/BarPanel.swift" "$T/err" || fail "names every panel when the table is missing"
printf 'panels: ["FooPanel", "BarPanel"]\n' > "$T/Sources/CollieApp/FeatureTour.swift"
run; [ "$rc" = 0 ] || fail "every panel named in the tour should pass: $(cat "$T/err")"

# --- Tests/ ratchet (test-* rules, scripts/ci/test-time-baseline.txt) ---
TB="$T/scripts/ci/test-time-baseline.txt"
mkdir -p "$T/Tests/X"
# (a) a new test file with Task.sleep fails with file:line and the cause
printf 'func t() async {\n  try? await Task.sleep(for: .seconds(1))\n}\n' > "$T/Tests/X/Novo.swift"
run --tests; [ "$rc" = 1 ] || fail "new test with Task.sleep should fail"
grep -q "regra 'test-sleep' em Tests/X/Novo.swift" "$T/err" || fail "names test-sleep and the file"
grep -q "Tests/X/Novo.swift:2:" "$T/err" || fail "names file:line"
grep -q "injete o relógio" "$T/err" || fail "names the root cause"
# (b) each rule fires on its own pattern
for c in 'waitFor(:test-poll' 'until(:test-poll' '.timeLimit(:test-timelimit' 'addingTimeInterval(:test-date'; do
  printf 'let x = %s1)\n' "${c%%:*}" > "$T/Tests/X/Novo.swift"
  run --tests; [ "$rc" = 1 ] || fail "${c%%:*} should fail"
  grep -q "regra '${c#*:}' em Tests/X/Novo.swift" "$T/err" || fail "${c%%:*} names ${c#*:}: $(cat "$T/err")"
done
# (c) a file in the baseline: same count passes, +1 fails, less asks for --update-baseline
printf 'let x = waitFor(1)\nlet y = waitFor(2)\n' > "$T/Tests/X/Novo.swift"
printf 'test-poll Tests/X/Novo.swift 2\n' > "$TB"
run --tests; [ "$rc" = 0 ] || fail "same count as the baseline should pass: $(cat "$T/err")"
printf 'let z = waitFor(3)\n' >> "$T/Tests/X/Novo.swift"
run --tests; [ "$rc" = 1 ] || fail "+1 over the baseline should fail"
grep -q "Tests/X/Novo.swift:3:" "$T/err" || fail "names the new line"
printf 'let x = waitFor(1)\n' > "$T/Tests/X/Novo.swift"
run --tests; [ "$rc" = 1 ] || fail "below the baseline should fail (ratchet)"
grep -q -- "--update-baseline" "$T/err" || fail "tells to run --update-baseline"
# (f) --update-baseline lowers the test baseline and never raises it
run --update-baseline; [ "$rc" = 0 ] || fail "update should lower: $(cat "$T/err")"
grep -qx "test-poll Tests/X/Novo.swift 1" "$TB" || fail "test baseline lowered to 1"
printf 'let x = waitFor(1)\nlet y = waitFor(2)\n' > "$T/Tests/X/Novo.swift"
cp "$TB" "$T/before"
run --update-baseline; [ "$rc" = 1 ] || fail "update must refuse to raise"
cmp -s "$T/before" "$TB" || fail "refused update wrote the test baseline"
printf 'let x = waitFor(1)\n' > "$T/Tests/X/Novo.swift"
# (d) --tests ignores Sources/; the full run does not
printf 'func s() { usleep(1) }\n' > "$T/Sources/A/bad.swift"
run --tests; [ "$rc" = 0 ] || fail "--tests must ignore Sources/: $(cat "$T/err")"
run; [ "$rc" = 1 ] || fail "full run sees the bad Sources/ file"
grep -q "Sources/A/bad.swift" "$T/err" || fail "full run names the Sources/ file"
rm "$T/Sources/A/bad.swift"
# (e) --init-test-baseline writes when missing, refuses when it exists
rm "$TB"
run --tests; [ "$rc" = 1 ] || fail "no test baseline should fail"
grep -q -- "--init-test-baseline" "$T/err" || fail "tells to run --init-test-baseline"
run --init-test-baseline; [ "$rc" = 0 ] || fail "init should write: $(cat "$T/err")"
grep -qx "test-poll Tests/X/Novo.swift 1" "$TB" || fail "init wrote the current count"
cp "$TB" "$T/before"
run --init-test-baseline; [ "$rc" = 1 ] || fail "init must refuse when the file exists"
cmp -s "$T/before" "$TB" || fail "refused init wrote the file"
run --tests; [ "$rc" = 0 ] || fail "after init --tests passes"
run; [ "$rc" = 0 ] || fail "after init the full run passes: $(cat "$T/err")"

# --no-raise: the baselines may only go down against a git ref (the harness runs it on commit; the baselines are not
# protected files, so lowering one is free)
G="$T/noraise"; mkdir -p "$G/scripts/ci"
printf 'sleep Sources/A/a.swift 2\n' > "$G/scripts/ci/lint-baseline.txt"
printf 'test-sleep Tests/T/t.swift 3\n' > "$G/scripts/ci/test-time-baseline.txt"
git -C "$G" init -q && git -C "$G" add -A && git -C "$G" -c user.name=t -c user.email=t@t commit -qm base
nr() { set +e; LINT_ROOT="$G" "$L" --no-raise "$@" >"$T/out" 2>"$T/err"; rc=$?; set -e; }
nr; [ "$rc" = 0 ] || fail "unchanged baselines must pass --no-raise: $(cat "$T/err")"
printf 'sleep Sources/A/a.swift 1\n' > "$G/scripts/ci/lint-baseline.txt"; : > "$G/scripts/ci/test-time-baseline.txt"
nr; [ "$rc" = 0 ] || fail "lowered or emptied baselines must pass --no-raise: $(cat "$T/err")"
printf 'sleep Sources/A/a.swift 3\n' > "$G/scripts/ci/lint-baseline.txt"
nr; [ "$rc" = 1 ] || fail "a higher count must fail --no-raise"
grep -q "lint-baseline.txt subiu" "$T/err" || fail "--no-raise names the raised baseline"
grep -q "sleep Sources/A/a.swift 3" "$T/err" || fail "--no-raise shows the raised line"
printf 'sleep Sources/A/a.swift 2\n' > "$G/scripts/ci/lint-baseline.txt"
printf 'test-sleep Tests/T/t.swift 3\ntest-poll Tests/T/u.swift 1\n' > "$G/scripts/ci/test-time-baseline.txt"
nr; [ "$rc" = 1 ] || fail "a new line must fail --no-raise"
grep -q "test-time-baseline.txt subiu" "$T/err" || fail "--no-raise names the test baseline"
nr nosuchref; [ "$rc" = 0 ] || fail "a missing ref is skipped, not failed"
grep -q "pulado" "$T/err" || fail "--no-raise says what it skipped"
echo "test-lint: ok"
