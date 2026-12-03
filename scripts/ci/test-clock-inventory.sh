#!/bin/bash
# Offline check of scripts/ci/clock-inventory.sh on a fabricated Tests/ tree (INVENTORY_ROOT): counts, order,
# idempotence, and totals equal to what scripts/ci/lint.sh counts on the same tree. Run: scripts/ci/test-clock-inventory.sh
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/../.."
INV="$PWD/scripts/ci/clock-inventory.sh"
LINT="$PWD/scripts/ci/lint.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$T/Tests/ModA" "$T/Tests/ModB" "$T/scripts/ci"
S='try? await Task.sleep(for: .milliseconds(10))'
printf 'import Testing\n@Suite(.serialized) struct SlowTests {\n  @Test(.timeLimit(.minutes(1))) func a() async { %s }\n  @Test func b() async { %s }\n}\n' "$S" "$S" > "$T/Tests/ModA/Slow.swift"
printf 'import Testing\n@Suite struct FastTests {\n  @Test func a() async { await waitFor(1) { true }; await waitFor(1) { true }\n    await waitFor(1) { true }\n    let d = Date().addingTimeInterval(5) }\n}\n' > "$T/Tests/ModA/Fast.swift"
printf 'import XCTest\nfinal class XTests: XCTestCase { func t() async { %s } }\nstruct YTests {}\n' "$S" > "$T/Tests/ModB/Two.swift"
printf 'struct Helper { func h() async { await until(1) { true } } }\n' > "$T/Tests/ModB/None.swift"
printf 'struct CleanTests { func c() {} }\n' > "$T/Tests/ModB/Clean.swift"
printf '# suite\tseconds\ttests  (baseline from CI run 1)\nModA.SlowTests\t50.0\t2\nModA.FastTests\t5.0\t1\nModB.XTests\t10.0\t1\nModB.YTests\t20.0\t1\nModB.CleanTests\t99.0\t1\n' > "$T/scripts/ci/test-durations.tsv"

OUT="$T/docs/ci-clock-inventory.md"
INVENTORY_ROOT="$T" "$INV" >/dev/null
[ -f "$OUT" ] || fail "no output at docs/ci-clock-inventory.md"
cp "$OUT" "$T/first"
INVENTORY_ROOT="$T" "$INV" >/dev/null
cmp -s "$T/first" "$OUT" || fail "two runs differ: $(diff "$T/first" "$OUT")"

# order: seconds desc; a file with no pattern (Clean, 99 s) is left out
grep '^| Tests/' "$OUT" | cut -d'|' -f2 | tr -d ' ' > "$T/order"
printf 'Tests/ModA/Slow.swift\nTests/ModB/Two.swift\nTests/ModA/Fast.swift\nTests/ModB/None.swift\n' > "$T/want"
cmp -s "$T/order" "$T/want" || fail "order: $(tr '\n' ' ' < "$T/order")"

# counts per pattern (columns in lint.sh order: test-sleep test-poll test-timelimit test-date)
grep -qx '| Tests/ModA/Slow.swift | SlowTests | 50.0 | 2 | 0 | 1 | 0 | 3 |' "$OUT" || fail "Slow row: $(grep Slow "$OUT")"
grep -qx '| Tests/ModB/Two.swift | XTests, YTests | 30.0 | 1 | 0 | 0 | 0 | 1 |' "$OUT" || fail "Two row: $(grep Two "$OUT")"
grep -qx '| Tests/ModA/Fast.swift | FastTests | 5.0 | 0 | 2 | 0 | 1 | 3 |' "$OUT" || fail "Fast row (waitFor counts lines, like lint): $(grep Fast "$OUT")"
grep -qx '| Tests/ModB/None.swift | — | 0.0 | 0 | 1 | 0 | 0 | 1 |' "$OUT" || fail "None row: $(grep None "$OUT")"

# totals equal lint.sh's own count of the same tree (its one-time baseline writer, on the fabricated root)
LINT_ROOT="$T" "$LINT" --init-test-baseline >/dev/null
awk '{s[$1]+=$3} END{for(k in s) print "| "k" | "s[k]" |"}' "$T/scripts/ci/test-time-baseline.txt" | sort > "$T/lint-tot"
grep -E '^\| test-[a-z]+ \| [0-9]+ \|$' "$OUT" | grep -v '| 0 |$' | sort > "$T/inv-tot"
cmp -s "$T/lint-tot" "$T/inv-tot" || fail "totals differ from lint.sh: lint=$(tr '\n' ' ' < "$T/lint-tot") inventory=$(tr '\n' ' ' < "$T/inv-tot")"
[ "$(wc -l < "$T/inv-tot")" -eq 4 ] || fail "expected 4 non-zero totals"

echo "test-clock-inventory ok"
