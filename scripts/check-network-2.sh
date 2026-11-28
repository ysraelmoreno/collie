#!/usr/bin/env bash
# Checks of the network wave 2 (docs/superpowers/specs/network-2/n*.md): scripts/check-network-2.sh n1|n2|n3|n4|n5|n6|n7|n8|n9|n10|n11|n12|n13|n14|n15|n16|n17|n18|n19|n20
# Each check first requires its suite to exist (a --filter that matches no test passes by itself), then a minimum test count.
set -euo pipefail
cd "$(dirname "$0")/.."
ID="${1:?n1|n2|n3|n4|n5|n6|n7|n8|n9|n10|n11|n12|n13|n14|n15|n16|n17|n18|n19|n20}"
suite() { grep -rq "struct $1" Tests || { echo "falta a suíte $1 (spec ${ID})" >&2; exit 1; }; }
need() { grep -rq "$1" "$2" 2>/dev/null || { echo "falta '$1' em $2 (spec ${ID})" >&2; exit 1; }; }
swift_min() {
  local min=$1; shift
  local out; out=$(swift test --disable-sandbox --skip MemoryEventEmissionTests "$@" 2>&1) || { echo "$out" | tail -40 >&2; exit 1; }
  local n; n=$(echo "$out" | sed -nE 's/.*Test run with ([0-9]+) tests.*passed.*/\1/p' | tail -1)
  [ "${n:-0}" -ge "$min" ] || { echo "${n:-0} testes, a spec pede pelo menos $min" >&2; exit 1; }
}
OLD="--filter NetworkServiceTests --filter NetworkSetupTests --filter NetworkMitmTests --filter RuleStoreTests --filter NetworkRuleApprovalTests --filter MapRuleTests --filter FlowStoreTests --filter AddonProtocolTests"
case "$ID" in
  n1) suite NetworkTargetTests; need "enum NetTarget" Sources/CollieNetwork/NetTarget.swift; need '"network.targets"' Sources/CollieProtocol/Commands.swift
      swift_min 20 --filter NetworkTargetTests $OLD ;;
  n2) suite NetworkSimulatorTests; need "SimulatorNetworkSetup" Sources/CollieDaemonKit/Network/SimulatorNetworkSetup.swift
      if grep -rn 'networksetup' Tests/CollieDaemonKitTests/NetworkSimulatorTests.swift | grep -vE 'fake|Fake|stub|Stub|//' >&2; then echo "teste nao pode chamar networksetup real (spec n2)" >&2; exit 1; fi
      swift_min 22 --filter NetworkSimulatorTests --filter NetworkTargetTests $OLD ;;
  n3) suite NetworkTerminalTests; need "HTTPS_PROXY" Sources/CollieDaemonKit; need "NODE_EXTRA_CA_CERTS" Sources/CollieDaemonKit
      swift_min 26 --filter NetworkTerminalTests --filter NetworkTargetTests $OLD ;;
  n4) suite NetworkRemoteRuleTests; need "remote" Sources/CollieNetwork/MapRule.swift; need "collie_target" Sources/CollieNetwork/AddonScript.swift
      swift_min 24 --filter NetworkRemoteRuleTests --filter NetworkTerminalTests $OLD ;;
  n5) suite NetworkHostTests; need '"admin.network.attach-host"' Sources/CollieProtocol/Commands.swift; need "allow_hosts" Sources/CollieDaemonKit/Network
      swift_min 30 --filter NetworkHostTests --filter NetworkSimulatorTests --filter NetworkTerminalTests $OLD ;;
  n6) suite NetworkPanelTargetTests
      swift_min 12 --filter NetworkPanelTargetTests --filter NetworkPanelTests --filter NetworkTargetTests ;;
  n7) suite NetworkReviewFixTests; need "pendingDetach" Sources/CollieDaemonKit/Network/NetworkService.swift
      swift_min 40 --filter NetworkReviewFixTests --filter NetworkTargetTests --filter NetworkSimulatorTests --filter NetworkTerminalTests --filter NetworkRemoteRuleTests --filter NetworkHostTests --filter NetworkPanelTargetTests $OLD ;;
  n8) suite NetworkReviewFixTests; need "pendingDetach" Sources/CollieDaemonKit/Network/NetworkService.swift
      if grep -nE 'Task\.yield' Tests/CollieDaemonKitTests/NetworkReviewFixTests.swift >&2; then echo "NetworkReviewFixTests nao pode esperar por Task.yield fixo (spec n8)" >&2; exit 1; fi
      swift_min 48 --filter NetworkReviewFixTests --filter NetworkTargetTests --filter NetworkSimulatorTests --filter NetworkTerminalTests --filter NetworkRemoteRuleTests --filter NetworkHostTests --filter NetworkPanelTargetTests $OLD ;;
  n9) suite NetworkReviewFixTests
      if grep -nE 'Task\.yield' Tests/CollieDaemonKitTests/NetworkReviewFixTests.swift >&2; then echo "teste nao pode esperar por Task.yield fixo (spec n9)" >&2; exit 1; fi
      swift_min 36 --filter NetworkReviewFixTests --filter NetworkTargetTests --filter NetworkSimulatorTests --filter NetworkTerminalTests --filter NetworkRemoteRuleTests --filter NetworkHostTests --filter NetworkPanelTargetTests $OLD ;;
  n10) suite NetworkHostMigrationTests; need "pendingDetach" Sources/CollieDaemonKit/Network/NetworkService.swift
      swift_min 56 --filter NetworkHostMigrationTests --filter NetworkReviewFixTests --filter NetworkTargetTests --filter NetworkSimulatorTests --filter NetworkTerminalTests --filter NetworkRemoteRuleTests --filter NetworkHostTests --filter NetworkPanelTargetTests $OLD ;;
  n11) suite NetworkHostRuleVisibilityTests
      swift_min 50 --filter NetworkHostRuleVisibilityTests --filter NetworkReviewFixTests --filter NetworkTerminalTests --filter NetworkHostTests --filter NetworkHostMigrationTests $OLD ;;
  n12) suite NetworkSystemProxyStageTests; need "pendingDetach" Sources/CollieDaemonKit/Network/NetworkService.swift
      swift_min 62 --filter NetworkSystemProxyStageTests --filter NetworkHostMigrationTests --filter NetworkReviewFixTests --filter NetworkSimulatorTests --filter NetworkHostTests $OLD ;;
  n13) suite NetworkHostRuleVisibilityTests; suite NetworkRuleCreatorVisibilityTests
      swift_min 58 --filter NetworkRuleCreatorVisibilityTests --filter NetworkHostRuleVisibilityTests --filter NetworkReviewFixTests --filter NetworkTerminalTests --filter NetworkHostTests --filter NetworkHostMigrationTests $OLD ;;
  n14) suite NetworkSystemProxyStageTests; suite NetworkProxyNeverDeadTests; need "pendingDetach" Sources/CollieDaemonKit/Network/NetworkService.swift
      if grep -nE 'try\? *d\.detach|try\? *await *d\.detach' Sources/CollieDaemonKit/Network/NetworkService.swift >&2; then echo "rollback nao pode engolir o erro do detach (spec n14)" >&2; exit 1; fi
      swift_min 70 --filter NetworkProxyNeverDeadTests --filter NetworkSystemProxyStageTests --filter NetworkHostMigrationTests --filter NetworkReviewFixTests --filter NetworkSimulatorTests --filter NetworkHostTests $OLD ;;
  n15) suite NetworkFromFlowSecretsTests; suite NetworkRuleCreatorVisibilityTests
      swift_min 64 --filter NetworkFromFlowSecretsTests --filter NetworkRuleCreatorVisibilityTests --filter NetworkHostRuleVisibilityTests --filter NetworkReviewFixTests --filter NetworkTerminalTests --filter NetworkHostTests --filter NetworkHostMigrationTests $OLD ;;
  n16) suite NetworkHostTrustRollbackTests; suite NetworkProxyNeverDeadTests
      swift_min 76 --filter NetworkHostTrustRollbackTests --filter NetworkProxyNeverDeadTests --filter NetworkSystemProxyStageTests --filter NetworkHostMigrationTests --filter NetworkReviewFixTests --filter NetworkSimulatorTests --filter NetworkHostTests $OLD ;;
  n17) suite NetworkMaskCoverageTests; suite NetworkFromFlowSecretsTests
      swift_min 72 --filter NetworkMaskCoverageTests --filter NetworkFromFlowSecretsTests --filter NetworkRuleCreatorVisibilityTests --filter NetworkHostRuleVisibilityTests --filter NetworkReviewFixTests --filter NetworkTerminalTests --filter NetworkHostTests --filter NetworkHostMigrationTests $OLD ;;
  n18) suite NetworkHostCaRetryTests; suite NetworkHostTrustRollbackTests
      need "pendingForget" Sources/CollieDaemonKit/Network/NetworkService.swift
      swift_min 90 --filter NetworkHostCaRetryTests --filter NetworkHostTrustRollbackTests --filter NetworkProxyNeverDeadTests --filter NetworkSystemProxyStageTests --filter NetworkHostMigrationTests --filter NetworkReviewFixTests --filter NetworkSimulatorTests --filter NetworkHostTests $OLD ;;
  n19) suite NetworkFromFlowShapeOnlyTests; suite NetworkFromFlowSecretsTests
      swift_min 72 --filter NetworkFromFlowShapeOnlyTests --filter NetworkFromFlowSecretsTests --filter NetworkRuleCreatorVisibilityTests --filter NetworkHostRuleVisibilityTests --filter NetworkReviewFixTests --filter NetworkTerminalTests --filter NetworkHostTests --filter NetworkHostMigrationTests $OLD ;;
  n20) suite NetworkShapeOnlyHardeningTests; suite NetworkFromFlowShapeOnlyTests
      swift_min 80 --filter NetworkShapeOnlyHardeningTests --filter NetworkFromFlowShapeOnlyTests --filter NetworkFromFlowSecretsTests --filter NetworkRuleCreatorVisibilityTests --filter NetworkHostRuleVisibilityTests --filter NetworkReviewFixTests --filter NetworkTerminalTests --filter NetworkHostTests --filter NetworkHostMigrationTests $OLD ;;
  *) echo "tarefa desconhecida: $ID" >&2; exit 2 ;;
esac
