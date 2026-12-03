# Inventário do relógio real nos testes

Gerado por `scripts/ci/clock-inventory.sh` (spec ci-perf/p3-0); não edite à mão, rode o script de novo.
Padrões: os de `Tests/` em `scripts/ci/lint.sh` (catraca, baseline `scripts/ci/test-time-baseline.txt`).
Segundos: soma das suítes do arquivo em `scripts/ci/test-durations.tsv` (baseline from CI run 46241651829, function-level tests; refresh with scripts/ci/update-durations.sh).

## Totais por padrão

| padrão | ocorrências |
|---|---|
| test-sleep | 345 |
| test-poll | 658 |
| test-timelimit | 118 |
| test-date | 239 |

## Arquivos, por segundos de CI (desc)

| arquivo | suítes | segundos | test-sleep | test-poll | test-timelimit | test-date | total |
|---|---|---|---|---|---|---|---|
| Tests/CollieDaemonKitTests/DesignCommandTests.swift | DesignCommandTests | 240.3 | 3 | 4 | 5 | 0 | 12 |
| Tests/CollieDaemonKitTests/HerdApplyTests.swift | HerdApplyTests | 159.2 | 0 | 3 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/AskTests.swift | AskInboxPersistenceTests, AskTests, PasteModeTrackerTests, SoakCompanionTests | 147.3 | 10 | 34 | 0 | 0 | 44 |
| Tests/CollieDaemonKitTests/DeviceCommandTests.swift | DeviceCommandTests | 143.5 | 1 | 1 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/AutoLandTests.swift | AutoLandTests, AutoLandTestsChain | 131.4 | 0 | 5 | 2 | 3 | 10 |
| Tests/CollieDaemonKitTests/WorkLoopReviewTests.swift | WorkLoopReviewTests | 124.9 | 6 | 1 | 8 | 0 | 15 |
| Tests/CollieDaemonKitTests/WorkLoopTests.swift | WorkLoopTests | 103.3 | 3 | 0 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/ChecklistTests.swift | ChecklistTests | 46.1 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/ApprovalTests.swift | ApprovalTests, ApprovalTrackerTests | 43.2 | 11 | 31 | 0 | 0 | 42 |
| Tests/CollieDaemonKitTests/RemoteAttachTests.swift | RemoteAttachTests | 39.4 | 3 | 0 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/ModelCommandTests.swift | ClaudeModelParseTests, ModelCommandTests | 38.7 | 0 | 3 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/PaddockAppsTests.swift | AppLogTests, AppServiceSandboxLaunchTests, PaddockAppAdoptTests, PaddockAppContextTests, PaddockAppEndTests, PaddockAppEventsTests, PaddockAppNewTests, PaddockAppSameIdTests, PaddockAppServiceTests, PaddockAppsTests | 38.2 | 4 | 21 | 0 | 0 | 25 |
| Tests/CollieDaemonKitTests/WorkChatCommandTests.swift | WorkChatCommandTests | 37.7 | 17 | 23 | 0 | 0 | 40 |
| Tests/CollieDaemonKitTests/CursorToolTests.swift | CursorToolTests | 36.2 | 3 | 0 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/LandDiscardTests.swift | LandDiscardTests | 36.2 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/MemoryCommandTests.swift | MemoryCommandTests | 28.8 | 1 | 2 | 0 | 3 | 6 |
| Tests/CollieDaemonKitTests/ConversationCaptureTests.swift | ConversationApplyTests, ConversationCaptureTests | 28.3 | 14 | 24 | 0 | 0 | 38 |
| Tests/CollieDaemonKitTests/AskSubmitRetryTests.swift | AskSubmitRetryTests | 25.6 | 2 | 4 | 0 | 0 | 6 |
| Tests/CollieDaemonKitTests/PromptDeliveryTests.swift | PromptDeliveryTests | 24.5 | 7 | 0 | 0 | 0 | 7 |
| Tests/CollieDaemonKitTests/CorrectionTests.swift | CorrectionDetectorTests, CorrectionTests, LikelyUserCorrectionTests | 24.2 | 3 | 36 | 0 | 0 | 39 |
| Tests/CollieDaemonKitTests/MemoryLotTests.swift | MemoryLotTests | 19.1 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/MapDriftPassTests.swift | MapDriftPassTests | 18.6 | 1 | 0 | 0 | 26 | 27 |
| Tests/CollieDaemonKitTests/SandboxProfileTests.swift | InnerSandboxTests, OpenCommandTests, SandboxLaunchTests, SandboxProfileTests, SandboxShimTests, SandboxUpdateSiblingTests, SandboxUsageTests | 18.5 | 0 | 4 | 0 | 1 | 5 |
| Tests/CollieClientTests/DaemonClientTests.swift | DaemonClientTests | 18.3 | 11 | 0 | 0 | 0 | 11 |
| Tests/CollieDaemonKitTests/HybridSearchTests.swift | HybridSearchTests | 17.7 | 4 | 1 | 0 | 0 | 5 |
| Tests/CollieDaemonKitTests/AskClockTests.swift | AskClockTests | 17.6 | 1 | 3 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/PaddockCommandTests.swift | PaddockCommandTests | 17.0 | 0 | 6 | 0 | 0 | 6 |
| Tests/CollieDaemonKitTests/WorkCommandTests.swift | WorkCommandTests | 16.3 | 3 | 9 | 0 | 6 | 18 |
| Tests/CollieDaemonKitTests/ShepherdTests.swift | ShepherdTests | 16.2 | 2 | 2 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/MemoryUseSignalTests.swift | MemoryUseSignalTests | 15.9 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/StreamTests.swift | StreamTests | 15.0 | 1 | 10 | 0 | 2 | 13 |
| Tests/CollieDaemonKitTests/DeviceHelperTests.swift | DeviceHelperTests | 14.3 | 1 | 1 | 0 | 1 | 3 |
| Tests/CollieDaemonKitTests/MemoryCaptureTests.swift | MemoryCaptureTests | 13.9 | 2 | 11 | 0 | 5 | 18 |
| Tests/CollieIntegrationTests/ColliedProcessTests.swift | ColliedProcessTests | 13.4 | 4 | 25 | 0 | 0 | 29 |
| Tests/CollieDaemonKitTests/TurnWaitTests.swift | TurnWaitTests | 13.4 | 2 | 6 | 0 | 0 | 8 |
| Tests/CollieDaemonKitTests/FigcraftServerTests.swift | FigcraftServerTests | 13.1 | 3 | 6 | 0 | 0 | 9 |
| Tests/CollieDaemonKitTests/AttentionTests.swift | AttentionTests | 12.8 | 1 | 7 | 0 | 4 | 12 |
| Tests/CollieDaemonKitTests/RemoteAskTests.swift | RemoteAskTests, RemoteStatusTests | 12.5 | 2 | 1 | 0 | 1 | 4 |
| Tests/CollieDaemonKitTests/VerifyJobTests.swift | VerifyJobTests | 10.6 | 1 | 9 | 0 | 6 | 16 |
| Tests/CollieDaemonKitTests/PaddockManagerTests.swift | PaddockManagerTests | 10.4 | 1 | 2 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/SandboxGrantTests.swift | SandboxFinalFixTests, SandboxGrantFixTests, SandboxGrantTests, SandboxWatcherTests | 10.3 | 2 | 17 | 0 | 0 | 19 |
| Tests/ColliePluginsTests/PreviewCommentsTests.swift | PreviewCommentsTests | 10.2 | 2 | 11 | 0 | 0 | 13 |
| Tests/CollieIntegrationTests/MCPTests.swift | MCPTests | 9.9 | 6 | 8 | 0 | 0 | 14 |
| Tests/CollieDaemonKitTests/BusyClaudeSubmitTests.swift | BusyClaudeSubmitTests | 9.8 | 6 | 0 | 0 | 0 | 6 |
| Tests/CollieDaemonKitTests/CuratorQueueTests.swift | CuratorQueueTests | 9.5 | 14 | 38 | 0 | 4 | 56 |
| Tests/CollieDaemonKitTests/AndroidInstallTests.swift | AndroidInstallTests | 9.4 | 4 | 4 | 0 | 0 | 8 |
| Tests/CollieDaemonKitTests/WorkConfigTamperTests.swift | WorkConfigTamperTests | 9.2 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/WorkAreaTests.swift | WorkAreaTests | 8.8 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/LoopResumeSafetyTests.swift | LoopResumeSafetyTests | 8.6 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/LoopLaneLifecycleTests.swift | LoopLaneLifecycleTests | 8.0 | 0 | 0 | 0 | 4 | 4 |
| Tests/CollieDaemonKitTests/SandboxOpenTests.swift | SandboxOpenTests | 7.7 | 0 | 2 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/AdminPeerCheckTests.swift | AdminPeerCheckTests | 7.3 | 5 | 1 | 0 | 0 | 6 |
| Tests/CollieDaemonKitTests/PluginHostTests.swift | PluginHostTests | 6.5 | 2 | 5 | 0 | 0 | 7 |
| Tests/CollieDaemonKitTests/MCPStdioClientTests.swift | MCPStdioClientTests | 6.4 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/RemoteListenerTests.swift | RemoteAddressTests, RemoteAdminTests, RemoteIdentityTests | 6.4 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/UserEnvironmentTests.swift | UserEnvironmentLaunchTests, UserEnvironmentRaceTests, UserEnvironmentTests | 6.2 | 9 | 0 | 0 | 0 | 9 |
| Tests/CollieDaemonKitTests/LeashReachTests.swift | LeashReachTests | 6.2 | 0 | 2 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/MemoryDigestTests.swift | MemoryDigestScopeTests, MemoryDigestTests | 6.0 | 1 | 0 | 0 | 17 | 18 |
| Tests/CollieTerminalTests/PTYProcessTests.swift | ControllingTerminalTests, PTYProcessTests | 5.7 | 3 | 1 | 7 | 0 | 11 |
| Tests/CollieDaemonKitTests/WorkMemoryTests.swift | WorkMemoryTests | 5.6 | 1 | 4 | 0 | 0 | 5 |
| Tests/CollieDaemonKitTests/LifecyclePassTests.swift | LifecyclePassTests | 5.5 | 0 | 0 | 0 | 21 | 21 |
| Tests/CollieDaemonKitTests/LotBoardTests.swift | LotBoardTests | 5.3 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/LoopCancelTests.swift | LoopCancelTests | 5.3 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/ResourceTests.swift | ResourceTests | 5.2 | 0 | 5 | 0 | 0 | 5 |
| Tests/CollieDaemonKitTests/PastorContextLifecycleTests.swift | PastorContextLifecycleTests | 5.1 | 0 | 0 | 0 | 9 | 9 |
| Tests/CollieDaemonKitTests/MemoryHookTests.swift | MemoryHookTests | 4.9 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/MemoryTaskTests.swift | MemoryTaskTests | 4.9 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/StopGraceTests.swift | StopGraceTests | 4.8 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/ProposalCurationTests.swift | ProposalCurationTests | 4.6 | 1 | 1 | 0 | 1 | 3 |
| Tests/CollieDaemonKitTests/LifecycleInjectionTests.swift | LifecycleInjectionTests | 4.4 | 0 | 0 | 0 | 9 | 9 |
| Tests/CollieDaemonKitTests/PluginStoreTests.swift | PluginStoreTests | 4.4 | 0 | 0 | 4 | 0 | 4 |
| Tests/CollieDaemonKitTests/ProcedureDetectorTests.swift | ProcedureDetectorTests, ProcedureNoticedTests | 4.2 | 5 | 4 | 0 | 0 | 9 |
| Tests/CollieDaemonKitTests/PanelGatingTests.swift | PanelGatingTests | 4.2 | 1 | 3 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/RemoteMutationTests.swift | RemoteMutationTests | 4.2 | 3 | 1 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/LoopCommandTests.swift | LoopCommandTests, LoopCommandUnitTests | 4.1 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/QuestionDialogTests.swift | QuestionDialogTests | 4.0 | 1 | 3 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/ConsolidationTests.swift | ConsolidationTests | 3.9 | 1 | 5 | 0 | 4 | 10 |
| Tests/CollieDaemonKitTests/ArtifactTests.swift | ArtifactNewTests, ArtifactTests | 3.9 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/TerminalUpdateTests.swift | TerminalUpdateTests | 3.8 | 2 | 2 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/LoopNitsTests.swift | LoopNitsTests | 3.8 | 0 | 2 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/FontCommandTests.swift | FontCommandTests | 3.7 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/PreCheckTests.swift | PreCheckTests | 3.6 | 2 | 1 | 1 | 0 | 4 |
| Tests/ColliePluginsTests/BrowserHeadlessTests.swift | BrowserHeadlessTests | 3.6 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/ChatLogTests.swift | ChatLogTests | 3.5 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/RemoteEventsTests.swift | RemoteBadgeSinceTests, RemoteEventsTests | 3.5 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/PitfallClassTests.swift | PitfallClassTests | 3.4 | 0 | 3 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/ArtifactExportTests.swift | DeckExportTests | 3.3 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/RouterTests.swift | RecordLifecycleTests, RouterTests | 3.2 | 3 | 3 | 0 | 0 | 6 |
| Tests/CollieDaemonKitTests/RemoteSessionTests.swift | RemoteSessionTests, RemoteTokenRotationTests | 3.1 | 3 | 0 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/NetworkRuleApprovalTests.swift | NetworkRuleApprovalTests | 3.1 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/MemoryObservabilityTests.swift | MemoryAgentStatsTests, MemoryEventEmissionTests, MemoryObservabilityTests, SessionUsageTests | 3.0 | 1 | 3 | 0 | 2 | 6 |
| Tests/CollieDaemonKitTests/ReviewIngestTests.swift | ReviewIngestTests | 3.0 | 1 | 3 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/ScoreTests.swift | ScoreTests | 2.9 | 0 | 3 | 0 | 2 | 5 |
| Tests/CollieDaemonKitTests/LifecycleEarnedEvidenceTests.swift | LifecycleEarnedEvidenceTests | 2.7 | 0 | 0 | 0 | 1 | 1 |
| Tests/ColliePluginsTests/PanelViewStoreTests.swift | PanelViewStoreTests | 2.7 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/ProcedureSkillsTests.swift | ProcedureSkillsTests, ProcedureSkillsUnitTests | 2.6 | 1 | 4 | 0 | 0 | 5 |
| Tests/CollieDaemonKitTests/WorkWaitTests.swift | WorkWaitTests | 2.5 | 0 | 1 | 0 | 13 | 14 |
| Tests/CollieDaemonKitTests/AskCheckTests.swift | AskCheckTests | 2.3 | 3 | 1 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/CIAuditFixesTests.swift | CIAuditFixesTests | 2.2 | 1 | 2 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/RemoteSurfaceTests.swift | RemoteSurfaceTests | 2.2 | 0 | 1 | 0 | 0 | 1 |
| Tests/ColliePluginsTests/WebPluginPanelTests.swift | AppPanelContextTests, AppPanelOwnPaddockTests, AppPanelRulesTests, WebPluginThemeTests | 2.1 | 3 | 1 | 0 | 1 | 5 |
| Tests/CollieDaemonKitTests/AndroidPrepareTests.swift | AndroidPrepareTests | 2.0 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/NetworkSetupTests.swift | NetworkSetupTests | 1.9 | 2 | 0 | 0 | 0 | 2 |
| Tests/CollieCoreTests/ClaudeRateLimitsTests.swift | ClaudeRateLimitsTests, ClaudeStatusLineRunTests | 1.8 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/ClaudeImportTests.swift | ClaudeImportCommandTests, ClaudeLinkTests, ClaudeSourceStoreTests, OfflineRewriteTests, ZipCheckTests | 1.8 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/PluginCatalogServiceTests.swift | PluginCatalogServiceTests | 1.8 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/ProcedureTests.swift | ProcedureTests, StatedProcedureTests | 1.7 | 0 | 3 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/NetworkServiceTests.swift | NetworkServiceTests | 1.6 | 6 | 4 | 1 | 0 | 11 |
| Tests/ColliePluginsTests/DesignSystemsPanelTests.swift | DesignSystemsPanelTests | 1.5 | 4 | 0 | 0 | 0 | 4 |
| Tests/ColliePluginsTests/ArtifactsPanelTests.swift | ArtifactsPanelTests | 1.5 | 2 | 0 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/MemoryLoopEvidenceTests.swift | MemoryLoopEvidenceTests | 1.5 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieClientTests/NodeLifecycleTests.swift | NodeLifecycleTests | 1.3 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/BoundedProcessTimeoutTests.swift | BoundedProcessTimeoutTests | 1.3 | 1 | 0 | 0 | 0 | 1 |
| Tests/ColliePluginsTests/DiagramNetworkTests.swift | DiagramNetworkTests | 1.3 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/CuratorProviderTests.swift | CuratorProviderTests | 1.2 | 1 | 7 | 0 | 2 | 10 |
| Tests/CollieAppTests/DiagramFileTests.swift | DiagramFileTests | 1.2 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/UnixSocketTests.swift | UnixSocketTests | 1.2 | 2 | 0 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/ContextIndexTests.swift | ContextIndexTests | 1.2 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/CuratorRunnerTests.swift | CuratorRunnerTests | 1.2 | 1 | 0 | 0 | 0 | 1 |
| Tests/ColliePluginsTests/WorkPanelTests.swift | WorkPanelTests | 1.2 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/DesignEngineCommandTests.swift | DesignEngineCommandTests | 1.1 | 2 | 0 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/MemoryStatsCohortTests.swift | MemoryStatsCohortTests | 1.0 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/ScreenCheckTests.swift | ScreenCheckTests | 1.0 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/NetworkMitmTests.swift | NetworkMitmTests | 0.9 | 4 | 0 | 0 | 0 | 4 |
| Tests/CollieDaemonKitTests/OrphanTests.swift | OrphanTests | 0.9 | 0 | 2 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/AndroidCommandTests.swift | AndroidCommandTests | 0.9 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/FigcraftInstallerTests.swift | FigcraftInstallerTests | 0.8 | 3 | 0 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/NetworkSystemProxyStageTests.swift | NetworkSystemProxyStageTests, SystemProxyOwnershipRecoveryTests, SystemProxyOwnershipTests | 0.8 | 3 | 0 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/PluginHelperProfileTests.swift | PluginHelperProfileTests | 0.8 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/MemoryTaskNudgeTests.swift | MemoryTaskNudgeEvidenceTests, MemoryTaskNudgeTests | 0.7 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/WorkAssistantTests.swift | WorkAssistantTests | 0.6 | 4 | 0 | 0 | 1 | 5 |
| Tests/CollieDaemonKitTests/NetworkReviewFixTests.swift | NetworkReviewFixTests | 0.6 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/PluginHookClientTests.swift | PluginHookClientTests | 0.6 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieAppTests/DiagramPanelTests.swift | DiagramPanelTests | 0.5 | 2 | 0 | 0 | 3 | 5 |
| Tests/CollieDaemonKitTests/CuratorOpsTests.swift | CuratorAliasTests, CuratorOpsTests | 0.5 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/NetworkProxyNeverDeadTests.swift | NetworkProxyNeverDeadTests | 0.5 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/UpdateCommandTests.swift | UpdateCommandTests | 0.5 | 1 | 0 | 0 | 0 | 1 |
| Tests/ColliePluginsTests/NetworkPanelTests.swift | NetworkPanelTests | 0.5 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/CuratorFailureStatsTests.swift | CuratorFailureStatsTests | 0.4 | 0 | 0 | 0 | 3 | 3 |
| Tests/CollieDaemonKitTests/InjectionDedupTests.swift | InjectionDedupTests | 0.4 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/NetworkHostTrustRollbackTests.swift | NetworkHostTrustRollbackTests | 0.4 | 2 | 0 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/NetworkFromFlowShapeOnlyTests.swift | NetworkFromFlowShapeOnlyTests | 0.4 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieAppTests/LoopSectionTests.swift | HistoryRowTests, LoopSectionTests, WorkFeedTests | 0.3 | 2 | 0 | 0 | 1 | 3 |
| Tests/CollieDaemonKitTests/MemoryReadsMigrationTests.swift | MemoryReadsMigrationTests | 0.3 | 0 | 0 | 0 | 3 | 3 |
| Tests/CollieDaemonKitTests/NetworkFromFlowSecretsTests.swift | NetworkFromFlowSecretsTests | 0.3 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/LifecycleRulesTests.swift | LifecycleRulesTests | 0.2 | 0 | 0 | 0 | 3 | 3 |
| Tests/CollieDaemonKitTests/MemoryProvenanceTests.swift | MemoryProvenanceTests | 0.2 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/NetworkHostCaRetryTests.swift | NetworkHostCaRetryTests | 0.2 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/NetworkHostRuleVisibilityTests.swift | NetworkHostRuleVisibilityTests | 0.2 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/TerminalRegistryCttyTests.swift | TerminalRegistryCttyTests | 0.2 | 1 | 0 | 0 | 0 | 1 |
| Tests/ColliePluginsTests/MemoryPanelTests.swift | MemoryPanelTests | 0.1 | 0 | 0 | 0 | 5 | 5 |
| Tests/CollieAppTests/HistoryPageTests.swift | HistoryPageTests | 0.1 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieAppTests/HistorySectionTests.swift | HistorySectionTests | 0.1 | 1 | 0 | 0 | 1 | 2 |
| Tests/CollieDaemonKitTests/MemoryCleanupTests.swift | MemoryCleanupTests | 0.1 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/CuratorEnglishTests.swift | CuratorEnglishTests | 0.1 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/EmbeddingProbeTests.swift | EmbeddingProbeTests | 0.1 | 0 | 0 | 1 | 0 | 1 |
| Tests/ColliePluginsTests/PreviewPanelTests.swift | — | 0.0 | 4 | 31 | 0 | 0 | 35 |
| Tests/CollieDaemonKitTests/DesignSystemTests.swift | — | 0.0 | 2 | 4 | 24 | 0 | 30 |
| Tests/CollieDaemonKitTests/WorkLoopCommandTests.swift | — | 0.0 | 2 | 20 | 1 | 0 | 23 |
| Tests/CollieDaemonKitTests/DeviceSessionTests.swift | — | 0.0 | 4 | 12 | 0 | 4 | 20 |
| Tests/CollieDaemonKitTests/DeviceWatchTests.swift | — | 0.0 | 2 | 16 | 0 | 0 | 18 |
| Tests/CollieDaemonKitTests/SimSessionTests.swift | — | 0.0 | 5 | 8 | 0 | 4 | 17 |
| Tests/CollieDaemonKitTests/ArtifactImportTests.swift | — | 0.0 | 0 | 15 | 1 | 0 | 16 |
| Tests/CollieDaemonKitTests/SimWatchTests.swift | — | 0.0 | 3 | 11 | 0 | 1 | 15 |
| Tests/ColliePluginsTests/BrowserAutomationTests.swift | — | 0.0 | 4 | 6 | 0 | 2 | 12 |
| Tests/ColliePluginsTests/DiagramPanelSyncTests.swift | DiagramPanelSyncTests | 0.0 | 5 | 6 | 0 | 0 | 11 |
| Tests/ColliePluginsTests/DesignPanelTests.swift | — | 0.0 | 10 | 0 | 0 | 0 | 10 |
| Tests/CollieDaemonKitTests/BayLoopIdentityTests.swift | — | 0.0 | 0 | 7 | 1 | 0 | 8 |
| Tests/CollieDaemonKitTests/FieldAutoLandTests.swift | — | 0.0 | 3 | 4 | 1 | 0 | 8 |
| Tests/CollieDaemonKitTests/TwoBayLoopsTests.swift | — | 0.0 | 0 | 7 | 1 | 0 | 8 |
| Tests/ColliePluginsTests/AppPanelBlankTests.swift | — | 0.0 | 0 | 7 | 0 | 0 | 7 |
| Tests/CollieAppTests/LoopsModalTests.swift | LoopsModalTests | 0.0 | 0 | 0 | 0 | 6 | 6 |
| Tests/CollieDaemonKitTests/CheckGateTests.swift | — | 0.0 | 0 | 2 | 2 | 0 | 4 |
| Tests/CollieDaemonKitTests/ShepherdWaitIntegrationTests.swift | — | 0.0 | 0 | 3 | 1 | 0 | 4 |
| Tests/CollieIntegrationTests/CLIHarness.swift | — | 0.0 | 1 | 3 | 0 | 0 | 4 |
| Tests/ColliePluginsTests/BrowserInputTests.swift | — | 0.0 | 2 | 2 | 0 | 0 | 4 |
| Tests/CollieAppTests/PaddockActionsTests.swift | — | 0.0 | 2 | 1 | 0 | 0 | 3 |
| Tests/CollieAppTests/SidebarFooterTests.swift | SidebarFooterTests | 0.0 | 0 | 0 | 0 | 3 | 3 |
| Tests/CollieDaemonKitTests/BayBusyTests.swift | — | 0.0 | 0 | 2 | 1 | 0 | 3 |
| Tests/CollieDaemonKitTests/BayLandShepherdTests.swift | — | 0.0 | 0 | 2 | 1 | 0 | 3 |
| Tests/CollieDaemonKitTests/BayLoopBusyTests.swift | — | 0.0 | 0 | 2 | 1 | 0 | 3 |
| Tests/CollieDaemonKitTests/CILoadToleranceTests.swift | — | 0.0 | 1 | 2 | 0 | 0 | 3 |
| Tests/CollieDaemonKitTests/FactoryRunProfileTests.swift | — | 0.0 | 0 | 2 | 1 | 0 | 3 |
| Tests/CollieDaemonKitTests/FlowActionLogTests.swift | FlowActionLogTests | 0.0 | 0 | 0 | 0 | 3 | 3 |
| Tests/CollieDaemonKitTests/FlowCancelTests.swift | — | 0.0 | 0 | 1 | 0 | 2 | 3 |
| Tests/CollieDaemonKitTests/StarterWaitLivenessTests.swift | — | 0.0 | 0 | 1 | 1 | 1 | 3 |
| Tests/CollieDaemonKitTests/StopHookThrottleTests.swift | StopHookThrottleTests | 0.0 | 0 | 0 | 0 | 3 | 3 |
| Tests/CollieIntegrationTests/VizinhoPluginTests.swift | — | 0.0 | 0 | 2 | 1 | 0 | 3 |
| Tests/ColliePluginsTests/BrowserEmulateTests.swift | — | 0.0 | 3 | 0 | 0 | 0 | 3 |
| Tests/ColliePluginsTests/HTMLSnapshotterTests.swift | — | 0.0 | 3 | 0 | 0 | 0 | 3 |
| Tests/ColliePluginsTests/ImportCaseTests.swift | — | 0.0 | 2 | 0 | 1 | 0 | 3 |
| Tests/ColliePluginsTests/TestSupport.swift | — | 0.0 | 1 | 1 | 0 | 1 | 3 |
| Tests/CollieAppTests/ShellTests.swift | — | 0.0 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieAppTests/TerminalHeaderTests.swift | TerminalHeaderTests | 0.0 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/BayAdminCommandsTests.swift | — | 0.0 | 0 | 0 | 2 | 0 | 2 |
| Tests/CollieDaemonKitTests/BayIntegratorTests.swift | — | 0.0 | 0 | 1 | 1 | 0 | 2 |
| Tests/CollieDaemonKitTests/BayShepherdLandRig.swift | — | 0.0 | 0 | 2 | 0 | 0 | 2 |
| Tests/CollieDaemonKitTests/FieldCommandsTests.swift | — | 0.0 | 0 | 1 | 1 | 0 | 2 |
| Tests/CollieDaemonKitTests/FieldLandTests.swift | — | 0.0 | 1 | 0 | 1 | 0 | 2 |
| Tests/CollieDaemonKitTests/FlowMaskFreshnessTests.swift | — | 0.0 | 0 | 0 | 0 | 2 | 2 |
| Tests/CollieDaemonKitTests/LoopLaneNitsTests.swift | — | 0.0 | 1 | 0 | 1 | 0 | 2 |
| Tests/CollieDaemonKitTests/LoopLockClosedWorkTests.swift | — | 0.0 | 0 | 1 | 1 | 0 | 2 |
| Tests/CollieDaemonKitTests/LoopParallelTests.swift | — | 0.0 | 0 | 0 | 1 | 1 | 2 |
| Tests/CollieIntegrationTests/SoakTests.swift | — | 0.0 | 0 | 2 | 0 | 0 | 2 |
| Tests/ColliePluginsTests/DevicePanelTests.swift | — | 0.0 | 2 | 0 | 0 | 0 | 2 |
| Tests/CollieCoreTests/PluginCatalogTests.swift | PluginCatalogEnglishTests, PluginCatalogTests | 0.0 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/BayAllowPathsTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayAutoPinCoverageTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayAutoPinExpectTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayAutoPinTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayCardCommandsTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayCommandsTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayDecisionFlowTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayDropSafetyTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayHoldClientDeathTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayIdentityGitTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayIdentityTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayLandCommandsTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayMemoryTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayPRCheckTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayPRCommandsTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayPRLandMarkerTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayPRNoHooksTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayRebaseTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayShepherdSelfBusyTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/BayTerminalTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/CITestSeamsTests.swift | — | 0.0 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/CIWrapGuardTests.swift | CIWrapGuardTests | 0.0 | 0 | 1 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/CheckWaitBudgetTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/ChecklistRankingTests.swift | ChecklistRankingTests | 0.0 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/CommentNoticeRaceTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/CommentNoticeTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/DiscardRawNamesTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/EmulatorTests.swift | — | 0.0 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/FieldLandHoldClientDeathTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/FlowLogHardeningTests.swift | — | 0.0 | 1 | 0 | 0 | 0 | 1 |
| Tests/CollieDaemonKitTests/GateCleanLiteralTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/GateIgnoredBinTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/GateLeftoversTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/HTMLImportTests.swift | HTMLImportTests | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LaneCreateSerialTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LaneIntegrationTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LaneIntegratorRaceTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LaneIntegratorWaitTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LoopNoticePolicyTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LoopNotifyTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LoopParallelBudgetTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LoopParallelE2ETests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/LoopTimingSeamTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/MemoryFlagUsefulTests.swift | MemoryFlagUsefulTests | 0.0 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/Onda5NitsTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieDaemonKitTests/PrdStoreTests.swift | PrdStoreTests | 0.0 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/WorkStatusTextTests.swift | WorkStatusTextTests | 0.0 | 0 | 0 | 0 | 1 | 1 |
| Tests/CollieDaemonKitTests/WorktreeLockTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/CollieIntegrationTests/CIHangFixesTests.swift | — | 0.0 | 0 | 0 | 1 | 0 | 1 |
| Tests/ColliePluginsTests/ArtifactFoldersTests.swift | ArtifactBatchModelTests, ArtifactFolderModelTests, ArtifactFolderTreeTests, ArtifactSelectionTests | 0.0 | 1 | 0 | 0 | 0 | 1 |
| Tests/ColliePluginsTests/BrowserViewportTests.swift | — | 0.0 | 1 | 0 | 0 | 0 | 1 |
| Tests/ColliePluginsTests/MemoryObservabilityPanelTests.swift | — | 0.0 | 0 | 0 | 0 | 1 | 1 |
| Tests/VizinhoKitTests/FencesTests.swift | FencesTests | 0.0 | 0 | 0 | 0 | 1 | 1 |
