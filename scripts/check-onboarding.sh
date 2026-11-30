#!/usr/bin/env bash
# Checks of the AI onboarding (docs/superpowers/specs/onboarding/ob-*.md): scripts/check-onboarding.sh ob-1|ob-2|ob-3|ob-4
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?ob-1}"
pinned() {   # the spec's fixed test: an attempt that edits it fails
  local got; got=$(shasum -a 256 "$1" | cut -d' ' -f1)
  [ "$got" = "$2" ] || { echo "$1 foi alterado (a spec o fixa)" >&2; exit 1; }
}
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
case "$ID" in
  ob-1) pinned Tests/CollieCoreTests/AgentCatalogTests.swift 4cb45e4d8b4859c500348a62d948c00048e96477a87128e9245bf6d5fbb273d3
        [ -f Sources/CollieCore/AgentCatalog.swift ] || { echo "falta Sources/CollieCore/AgentCatalog.swift" >&2; exit 1; }
        ! grep -nE '\bProcess\(|FileManager|URLSession' Sources/CollieCore/AgentCatalog.swift || { echo "AgentCatalog deve ser puro" >&2; exit 1; }
        swift_min 7 --filter AgentCatalogTests ;;
  ob-2) pinned Tests/CollieDaemonKitTests/AgentInstallerTests.swift a48620f32bdd670565cf743b0332e280d2c8b0f12613548fd1032de482eecd6d
        A=Sources/CollieDaemonKit/Agents/AgentInstaller.swift C=Sources/CollieDaemonKit/AgentCommands.swift
        [ -f "$A" ] && [ -f "$C" ] || { echo "falta $A ou $C" >&2; exit 1; }
        for c in agents.status agents.install agents.cancel agents.which; do
          grep -E "name: \"$c\"" Sources/CollieProtocol/Commands.swift | grep -q "exposedToMCP: false" \
            || grep -A3 "name: \"$c\"" Sources/CollieProtocol/Commands.swift | grep -q "exposedToMCP: false" \
            || { echo "$c ausente ou exposto ao MCP" >&2; exit 1; }
        done
        grep -q "adminOnly" "$C" || { echo "$C não chama adminOnly" >&2; exit 1; }
        grep -q 'hasPrefix("agents.")' Sources/CollieDaemonKit/CommandRouter.swift || { echo "roteamento agents. ausente" >&2; exit 1; }
        ! grep -nE '\bProcess\(|sandbox-exec' "$A" || { echo "$A usa Process( ou sandbox-exec" >&2; exit 1; }
        n=$(grep -c "@Test" Tests/CollieDaemonKitTests/AgentCommandTests.swift 2>/dev/null || echo 0)
        [ "$n" -ge 2 ] || { echo "AgentCommandTests precisa de pelo menos 2 testes ($n)" >&2; exit 1; }
        swift_min 12 --filter AgentInstallerTests --filter AgentCommandTests --filter CommandsTests ;;
  ob-3) pinned Tests/CollieAppTests/OnboardingModelTests.swift 5583d3354c809814f471bc5b1889e2b96f325bd394df1d622202b9558191f1ab
        [ -f Sources/CollieApp/OnboardingModel.swift ] || { echo "falta Sources/CollieApp/OnboardingModel.swift" >&2; exit 1; }
        swift_min 8 --filter OnboardingModelTests ;;
  ob-4) pinned Tests/CollieAppTests/OnboardingFlowTests.swift f22edce84af4e1d6bfb9791e933499404f4afc28a93b04f2d9e33a5c734b35d4
        S=Sources/CollieApp/OnboardingSheet.swift A=Sources/CollieApp/CollieApp.swift
        [ -f "$S" ] || { echo "falta $S" >&2; exit 1; }
        grep -q "struct OnboardingSheet" "$S" && grep -q "client.spawn" "$S" && grep -qE "\.finish\(" "$S" && grep -qE "\.skip\(" "$S" \
          || { echo "$S sem OnboardingSheet, client.spawn, finish ou skip" >&2; exit 1; }
        grep -qE "case .*\bonboarding\b" "$A" && grep -q "OnboardingFlow.presentation" "$A" && grep -q "OnboardingSheet(" "$A" \
          || { echo "$A não apresenta o onboarding (case onboarding, OnboardingFlow.presentation, OnboardingSheet)" >&2; exit 1; }
        out=$(swift build --disable-sandbox --product CollieApp 2>&1) || { echo "$out" | grep -E "error:" | head -20 >&2; exit 1; }
        swift_min 6 --filter OnboardingFlowTests ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
