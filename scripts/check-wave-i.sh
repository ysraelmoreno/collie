#!/usr/bin/env bash
# Checks of the wave i, factory trust (docs/superpowers/specs/wave-i/i*.md): scripts/check-wave-i.sh i1|i2|i3|i4|i5|i6
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
# i5 never skips MemoryEventEmissionTests (that is what it fixes); the others keep the skip until i5 is closed.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?i1|i2|i3|i4|i5|i6}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
count() {   # swift test output on stdin -> N of the last "Test run with N tests ... passed"
  sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1
}
swift_min() {
  local suite=$1 min=$2; shift 2
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests --filter "$suite" "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | count)
  [ "${n:-0}" -ge "$min" ] || { echo "$suite: ${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  i1) suite HarnessInitTests
      swift_min HarnessInitTests 14 --filter HarnessConfigTests --filter HarnessCommandTests --filter CommandsTests ;;
  i2) suite FactoryVerificationTests
      swift_min FactoryVerificationTests 14 --filter FactoryDoctorTests --filter FactoryProfileTests --filter RatchetTests ;;
  i3) suite FactoryBaitRunTests
      swift_min FactoryBaitRunTests 12 --filter FactoryBaitTests --filter FactoryDoctorTests --filter FactoryVerificationTests --filter RatchetTests ;;
  i4) suite FactoryGateLayerTests
      [ -x scripts/ci/gate-tests.sh ] && [ -f scripts/ci/gate-filters.txt ] || { echo "falta scripts/ci/gate-tests.sh ou gate-filters.txt (spec i4)" >&2; exit 1; }
      grep -q 'scripts/ci/gate-tests.sh' collie-work.json || { echo "o gate do collie-work.json não cita scripts/ci/gate-tests.sh" >&2; exit 1; }
      scripts/ci/test-gate-tests.sh
      scripts/ci/lint.sh && scripts/ci/check-architecture.sh
      swift_min FactoryGateLayerTests 5 --filter FactoryDoctorTests --filter FactoryProfileTests ;;
  i5) # red until withEnv has the guard; then the 4 tests must pass WITHOUT --skip, inside the loop's sandbox
      grep -q 'canSandbox' Tests/CollieDaemonKitTests/MemoryObservabilityTests.swift || { echo "withEnv de MemoryObservabilityTests não tem a guarda canSandbox (spec i5)" >&2; exit 1; }
      suite MemoryEventEmissionTests
      tests=$(awk '/struct MemoryEventEmissionTests/{f=1} f&&/@Test/{n++} END{print n+0}' Tests/CollieDaemonKitTests/MemoryObservabilityTests.swift)
      [ "$tests" -ge 4 ] || { echo "MemoryEventEmissionTests tem $tests @Test; eram 4 (nenhum pode sair)" >&2; exit 1; }
      ! grep -nE 'disabled|\.enabled\(if' <(awk '/struct MemoryEventEmissionTests/{f=1} f' Tests/CollieDaemonKitTests/MemoryObservabilityTests.swift) >/dev/null || { echo "MemoryEventEmissionTests não pode ser desligada" >&2; exit 1; }
      out=$(swift test --disable-sandbox --filter MemoryEventEmissionTests --filter MemoryObservabilityTests 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
      n=$(echo "$out" | count)
      [ "${n:-0}" -ge 4 ] || { echo "MemoryEventEmissionTests: ${n:-0} testes passaram, a spec pede pelo menos 4" >&2; exit 1; }
      ;;
  i6) echo "i6: nada a fazer (spec fecha como 'nada a fazer'; sem check)"; exit 0 ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
