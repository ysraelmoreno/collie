#!/usr/bin/env bash
# Checks of the embedded device screen/input slices (docs/superpowers/specs/device-embed/de-*.md): scripts/check-device-embed.sh de-1a|de-1b|de-2|de-3|de-4|de-6a|de-6b
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?de-1a|de-1b|de-2|de-3|de-4|de-6a|de-6b}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  de-1) suite SimHIDTests
        grep -q 'name: "collie-simhid"' Package.swift || { echo "falta o executableTarget collie-simhid" >&2; exit 1; }
        swift_min 10 --filter SimHIDTests ;;
  de-1a) suite SimHIDHelperTests
        grep -q 'name: "collie-simhid"' Package.swift || { echo "falta o executableTarget collie-simhid" >&2; exit 1; }
        swift_min 12 --filter SimHIDHelperTests ;;
  de-1b) suite SimHIDSessionTests
        swift_min 12 --filter SimHIDSessionTests ;;
  de-2) suite SimScreenTests
        grep -q 'CollieSimScreen.xpc' scripts/bundle-app.sh || { echo "bundle-app.sh nao monta CollieSimScreen.xpc" >&2; exit 1; }
        swift_min 8 --filter SimScreenTests ;;
  de-3) suite EmulatorGrpcTests
        [ -x scripts/gen-emulator-grpc.sh ] || { echo "falta scripts/gen-emulator-grpc.sh" >&2; exit 1; }
        grep -q 'grpc-swift' Package.swift || { echo "falta a dependencia grpc-swift" >&2; exit 1; }
        swift_min 10 --filter EmulatorGrpcTests ;;
  de-4) suite DeviceTransportTests
        swift_min 8 --filter DeviceTransportTests --filter SimHIDHelperTests --filter SimHIDSessionTests --filter EmulatorGrpcTests ;;
  de-6a) suite EmuScreenTests
        grep -q 'name: "CollieEmuScreen"' Package.swift || { echo "falta o executableTarget CollieEmuScreen" >&2; exit 1; }
        swift_min 12 --filter EmuScreenTests --filter EmulatorGrpcTests ;;
  de-6b) suite EmuPanelTests
        grep -q 'CollieEmuScreen.xpc' scripts/bundle-app.sh || { echo "bundle-app.sh nao monta CollieEmuScreen.xpc" >&2; exit 1; }
        swift_min 10 --filter EmuPanelTests --filter EmuScreenTests --filter SimScreenTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
