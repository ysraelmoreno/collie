# Token cost visualizer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. In this project the executors are Collie terminals (`collie summon`, same paddock), never Agent subagents.

**Goal:** Every Collie user can see, per session, how many tokens it spent, whether that is a lot for them, and whether Collie paid for itself.

**Architecture:** At the Claude Stop hook the daemon enqueues a read of the transcript's new part (off the hook path) and appends one counts-only line per API call to `<root>/metrics/tokens.jsonl`. Pure types turn the ledger plus `context.jsonl` into a session report and a Collie balance. A `tokens.report` command feeds the panel in the main window, `collie tokens` and an MCP tool.

**Tech Stack:** Swift (CollieDaemonKit, CollieProtocol, ColliePlugins, CollieApp), Swift Testing, JSONL.

**Spec:** `docs/superpowers/specs/2026-12-20-token-cost-visualizer-design.md` (decisions section: B ledger, panel in the main window, negative balance accepted, no money).

## Global Constraints

- Counts only: never prompt text, file contents, tool output text, names or paths in the ledger or any answer. `paddock` is the 8-hex hash `ContextMetrics.hash`.
- No money in any form: no price, currency, `$`, conversion or price table. The relative index is labelled "aproximação".
- The transcript path is agent-controlled: read it only through `TranscriptChunk.allowed(_:projectsDir:)`, never follow a symlink, cap one read at 8 MiB.
- The Stop hook never waits for a read: enqueue and return; a read error is silent (no hook error).
- Ledger file `<root>/metrics/tokens.jsonl`, rotation at 8 MiB into one `tokens.jsonl.1` (as `ContextMetrics.maxBytes`), entries older than 90 days dropped at rotation.
- Only Claude reports real usage (`src: "transcript"`); other agents get `nil` usage and show Collie's own numbers labelled "sem dados de uso do agente".
- Texts through `tr(pt, en)`; measured values solid, estimated values always tagged "estimado".
- Relative index weights, fixed: input 1, cacheWrite 1.25, cacheRead 0.1, output 5.
- Context window limit: `ModelWindows.limit(for:)` = 200_000 by default, 1_000_000 when the model id ends in `[1m]`, nil for an unknown agent.
- Comparison with the user's history needs at least 5 earlier sessions of the same agent and model, else "sem base ainda".
- Tests: only `scripts/dev/test-filter.sh` with the shared lock, never the full suite; no sleeps, no `Date + interval`; `scripts/ci/lint.sh --tests` and `scripts/ci/check-architecture.sh` pass.

## Review Focus

1. The same `message.id` appears on several transcript lines with identical `usage` (streaming): count it once.
2. A transcript shorter than the saved offset (rewritten or resumed): restart from 0 without duplicating ledger lines (dedupe by message id per session).
3. Sub-agent messages (`isSidechain: true`) and the parent session share a file: count them, flagged `sidechain`, never as a new session.
4. A session with no assistant message yet, or no Collie lines: empty state, not zeros that read as "free".
5. `COLLIE_CONTEXT=off`: the balance says "Collie sem camada de contexto", not an Added of 0.
6. One transcript line of 1 MiB (a huge tool_result) and a partial last line: no spike in memory, the partial line waits for the next read.

---

## File Structure

- `Sources/CollieDaemonKit/Tokens/TokenUsageReader.swift`: transcript to `TokenTurn` values.
- `Sources/CollieDaemonKit/Tokens/TokenLedger.swift`: append, rotation, retention, per-session offsets.
- `Sources/CollieDaemonKit/Tokens/TokenCapture.swift`: the queue and the Stop wiring.
- `Sources/CollieDaemonKit/Tokens/TokenBalance.swift`, `TokenReport.swift`: pure analysis.
- `Sources/CollieDaemonKit/Tokens/TokenCommands.swift`: `tokens.*` handlers.
- `Sources/CollieProtocol/Commands.swift`: the command specs. `Sources/collie/CLI.swift` and the MCP tool list.
- `Sources/ColliePlugins/TokensPanel.swift` + `TokensModel.swift`: the panel and its decoded model.
- `Tests/CollieDaemonKitTests/Tokens/*`, `Tests/ColliePluginsTests/TokensModelTests.swift`, fixtures in `Tests/.../Fixtures/transcripts/`.

---

### Task 1: TokenUsageReader

**Files:** Create `Sources/CollieDaemonKit/Tokens/TokenUsageReader.swift`; Test `Tests/CollieDaemonKitTests/Tokens/TokenUsageReaderTests.swift` with fixture transcripts (counts and ids only, no text) under `Tests/CollieDaemonKitTests/Fixtures/transcripts/`.

**Interfaces:**
- Produces: `struct TokenTurn: Codable, Equatable { var messageId: String; var at: Double; var model: String?; var input, output, cacheRead, cacheWrite: Int; var toolOut: Int; var userTurn: Int; var sidechain: Bool }` and `enum TokenUsageReader { static func read(_ url: URL, from offset: UInt64, seen: inout Set<String>, userTurn: inout Int) -> (turns: [TokenTurn], end: UInt64)? }`. nil: unreadable or over 8 MiB.

- [ ] **Step 1: Write the failing tests** in `TokenUsageReaderTests`: `streamedMessageCountsOnce` (two lines, same `message.id` and usage, one turn), `usageKeysMap` (`input_tokens`→input, `output_tokens`→output, `cache_read_input_tokens`→cacheRead, `cache_creation_input_tokens`→cacheWrite, `message.model`→model), `userPromptStartsANewTurn` (a `type:"user"` line that is not a tool_result raises `userTurn`), `toolResultIsNotATurnButCountsToolOut` (`toolOut` = bytes/4 of the tool_result content, no text kept), `sidechainIsFlagged`, `partialLastLineWaits` (`end` stops before it), `rewrittenFileRestartsAtZero`, `hugeLineIsBounded` (a 1 MiB line parses, memory not retained), `noTextEverCarried` (encode a turn and assert the JSON has no prompt text from the fixture).
- [ ] **Step 2: Run** `scripts/dev/test-filter.sh 'TokenUsageReaderTests'`; expect compile failure.
- [ ] **Step 3: Implement** `read` on top of `TranscriptChunk.lines(_:from:maxBytes:_:)` (it already handles the partial last line and `O_NOFOLLOW`), parsing each line with `JSONSerialization`; skip lines without `message.usage`.
- [ ] **Step 4: Run** the filter; expect pass. Then lint and architecture checks.
- [ ] **Step 5: Commit** `feat(tokens): read per-call usage from a Claude transcript`.

### Task 2: TokenLedger

**Files:** Create `Sources/CollieDaemonKit/Tokens/TokenLedger.swift`; Test `TokenLedgerTests.swift`.

**Interfaces:**
- Consumes: `TokenTurn`, `ContextMetrics.maxBytes`, `ContextMetrics.hash`.
- Produces: `struct LedgerEntry: Codable, Equatable { var at: Double; var session: String; var agent: String; var model: String?; var paddock: String; var turn: Int; var input, output, cacheRead, cacheWrite, window, toolOut: Int; var src: String; var sidechain: Bool }`; `actor TokenLedger { init(root: URL, now: @Sendable () -> Date); func append(_ entries: [LedgerEntry]); func entries(since: Date?) -> [LedgerEntry]; func offset(session: String) -> (offset: UInt64, userTurn: Int)?; func setOffset(session: String, offset: UInt64, userTurn: Int); func clear(); var paused: Bool { get; set } }`. `window` = input + cacheRead + cacheWrite of that call. Offsets live in `<root>/metrics/tokens-offsets.json`.

- [ ] **Step 1: Write failing tests**: `appendsOneLinePerEntry`, `rotatesAtMaxBytes` (one `.1` replaced), `dropsEntriesOlderThan90DaysAtRotation` (injected `now`), `pausedAppendsNothing`, `clearRemovesLedgerAndOffsets`, `offsetsSurviveReopen`, `sessionIsHashedNotRaw` (the raw session id never appears in the file).
- [ ] **Step 2: Run** the filter; expect failure.
- [ ] **Step 3: Implement** with the same append/rotate approach as `ContextMetrics` (reuse its helpers, do not copy them).
- [ ] **Step 4: Run** the filter; expect pass.
- [ ] **Step 5: Commit** `feat(tokens): counts-only token ledger with rotation and retention`.

### Task 3: TokenCapture and the Stop wiring

**Files:** Create `Sources/CollieDaemonKit/Tokens/TokenCapture.swift`; Modify `Sources/CollieDaemonKit/CommandRouter.swift` (the `turn.completed` case, one `Task { await tokenCapture.enqueue(...) }` line next to `conversationTurnEnded`), `Sources/CollieDaemonKit/Daemon.swift` (own the capture and ledger); Test `TokenCaptureTests.swift`.

**Interfaces:**
- Consumes: `TokenLedger`, `TokenUsageReader.read`, `TranscriptChunk.allowed`.
- Produces: `actor TokenCapture { init(ledger: TokenLedger, projectsDir: URL); func enqueue(session: String, transcript: String, agent: String, paddock: String?); func drain() async }`. One pending read per session (a second enqueue while one is pending coalesces). `drain` is for tests.

- [ ] **Step 1: Write failing tests**: `enqueueReturnsAtOnce` (the call does not read; the read happens in `drain`), `coalescesPerSession`, `readsOnlyTheNewPart` (second drain adds only new lines), `rejectedPathReadsNothing` (a path outside `projectsDir`, a symlink), `readErrorIsSilent`, `firstSightReadsTheWholeFile`, `pausedLedgerWritesNothing`, `stopHookDoesNotWait` (router level: `turn.completed` answers while the capture is blocked on a gate).
- [ ] **Step 2: Run** `TokenCaptureTests|CommandRouterTests`; expect failure.
- [ ] **Step 3: Implement** the actor with a per-session pending flag; `window` and `userTurn` come from the reader; `src: "transcript"`.
- [ ] **Step 4: Run** the same filter plus the hook suites that drive `turn.completed` (`AskCoordinatorTests|BusyClaudeSubmitTests`); expect pass.
- [ ] **Step 5: Commit** `feat(tokens): capture usage at the Stop hook, off the hook path`.

### Task 4: TokenBalance (Collie's balance)

**Files:** Create `Sources/CollieDaemonKit/Tokens/TokenBalance.swift`; Test `TokenBalanceTests.swift`.

**Interfaces:**
- Consumes: `[LedgerEntry]`, `[ContextMetrics.Entry]`, the journal's `[MemoryEvent]` (the `contextRotation` events the Context stats already read, `CommandRouter.contextStats`).
- Produces: `struct TokenBalance: Codable, Equatable { var added: Int; var cut: Int; var avoided: Int; var measuredNet: Int; var withEstimate: Int; var engineOff: Bool; var rotations: Int }` and `enum TokenBalanceMath { static func make(session: [LedgerEntry], context: [ContextMetrics.Entry], events: [MemoryEvent], ledger: [LedgerEntry]) -> TokenBalance }`. `added` = sum of `tokensOut` of the lines that are not outputs (injections, and `result.get` read-backs, so the cut is not inflated by them); `cut` = sum of `tokensIn - tokensOut` where `wrapped`; `measuredNet = cut - added`, never clamped; `engineOff` when any entry has `budgetOn == false`.
- `avoided` (estimate only, never in `measuredNet`) comes from Collie's rotations, not from the window: a Collie rotation restarts the agent, so it opens a NEW session on the same terminal. Per `contextRotation` event with `ok == true` of the session's terminal: `max(0, lastWindowBefore - firstWindowAfter) x callsOfTheNextSession`, main-thread calls only (sub-agents have their own window), where "before" is the terminal's last call before the event (it must be one of `session`) and "after" the first call of the next session of that terminal. A window drop inside a session (a /compact) adds 0; a rotation with no later session adds 0; one next session counts once; `withEstimate = measuredNet + avoided`; `rotations` = the rotations counted.
- For this, `LedgerEntry` gains `terminal: String` (`TokenLedger.terminalKey(_ id: UUID)`, the 8-hex `ContextMetrics.hash` of the terminal id, never the raw id; lines from before decode as ""), filled by `TokenCapture.enqueue(..., terminal:)` from the router's `tid`. `TokenLedger.sessionKey(raw:)` is the ledger key of a raw agent session id: callers (Task 6) hash with it.

- [ ] **Step 1: Write failing tests**: `measuredNetIsCutMinusAdded`, `readBackOfAWrapCountsAsAdded`, `windowDropWithoutARotationEventAvoidsNothing`, `rotationEventGivesTheEstimate` (`measuredNet` unchanged), `twoRotationsAdd`, `rotationWithNoLaterSessionAvoidsNothing`, `eventsOfAnotherTerminalOrSkippedAreIgnored`, `avoidedNeverNegative`, `sidechainWindowIsNotTheWindowBefore`, `negativeBalanceIsKept` (short session: net < 0, not clamped), `engineOffIsFlaggedNotZero`; in the ledger and capture suites `terminalIsHashedAndOldLinesDecode`, `entriesCarryTheTerminalsHash`.
- [ ] **Step 2: Run** the filter; expect failure.
- [ ] **Step 3: Implement** `make` as a pure function.
- [ ] **Step 4: Run** the filter; expect pass.
- [ ] **Step 5: Commit** `feat(tokens): Collie's balance, measured and estimated apart`.

### Task 5: TokenReport ("está cara?")

**Files:** Create `Sources/CollieDaemonKit/Tokens/TokenReport.swift`, `ModelWindows.swift`; Test `TokenReportTests.swift`.

**Interfaces:**
- Consumes: `[LedgerEntry]` (all sessions), `TokenBalance`.
- Produces: `struct SessionReport: Codable, Equatable { var schema: Int /* 1 */; var session, agent: String; var model: String?; var turns: Int; var totals: Totals; var relativeIndex: Double; var window: Int; var windowLimit: Int?; var windowFraction: Double?; var heaviest: [Heavy]; var cacheMisses: [Int]; var bigToolOutputs: [Int]; var comparison: Comparison; var balance: TokenBalance?; var usage: String /* "real" | "sem-dados" */ }`, `struct Comparison { var baseSessions: Int; var medianIndex: Double?; var ratio: Double?; var state: String /* "ok" | "sem-base" */ }`, `enum TokenReportMath { static func make(session: String, ledger: [LedgerEntry], context: [ContextMetrics.Entry], events: [MemoryEvent], now: Date) -> SessionReport?; static func list(ledger: [LedgerEntry]) -> [SessionSummary] }`.
- Rules: `relativeIndex` uses the Global Constraints weights; `heaviest` = top 3 calls by index; a cache miss is a call with `cacheWrite > 20_000` whose previous call ended more than 300 s earlier; a big tool output is `toolOut > 8_000`; `comparison.state == "sem-base"` below 5 earlier sessions of the same agent and model.

- [ ] **Step 1: Write failing tests**: `relativeIndexUsesTheFixedWeights`, `heaviestIsTopThree`, `cacheMissAfterAPause`, `noCacheMissWithoutAPause`, `comparisonNeedsFiveSessions` (4 earlier: `sem-base`; 5: median and ratio), `otherModelsDoNotCount`, `codexSessionHasNoUsage` (`usage == "sem-dados"`, balance still present), `emptySessionIsNil`, `windowFractionNilForUnknownModel`, `oneMillionContextSuffix`.
- [ ] **Step 2: Run** the filter; expect failure.
- [ ] **Step 3: Implement** the pure functions and `ModelWindows.limit(for:)`.
- [ ] **Step 4: Run** the filter; expect pass.
- [ ] **Step 5: Commit** `feat(tokens): session report, comparison with the user's own history`.

### Task 6: Commands, CLI and MCP tool

**Files:** Create `TokenCommands.swift`; Modify `Sources/CollieProtocol/Commands.swift` (specs `tokens.report`, `tokens.list`, `tokens.clear`, `tokens.pause`), `Sources/CollieDaemonKit/CommandRouter.swift` (dispatch), `Sources/collie/CLI.swift`, the MCP tool list; Test `TokenCommandsTests.swift`, `MCPTests`.

**Interfaces:**
- Produces: `tokens.report {session?, since?}` → `SessionReport` (the latest session when omitted), `tokens.list {limit?}` → `[SessionSummary]`, both readable by any terminal; `tokens.clear` and `tokens.pause {on: Bool}` admin only. CLI: `collie tokens [--session <name>] [--since <period>] [--json]`, `collie tokens list`. MCP tool `token_usage` (read only). `--json` is never wrapped by the output budget; the text form is summary first.

> Wave 1 facts (as built): the owner of capture and ledger is `lazy var tokenCapture` in `CommandRouter.swift` (the ledger is `tokenCapture.ledger`), not `Daemon.swift`. `tokens.clear` decision (lead's call): clear deletes the ledger lines but KEEPS the read offsets and the in-memory seen ids, so cleared history never comes back from a re-read; a restart after a clear rereads from the saved offsets, never from 0. Today `TokenLedger.clear()` also deletes `tokens-offsets.json`: change it to keep that file, with a test `clearKeepsOffsetsSoHistoryDoesNotReturn`.

- [ ] **Step 1: Write failing tests**: `reportJSONSchemaIsStable` (version 1, exact key set), `anyTerminalCanRead`, `clearAndPauseRefuseATerminal`, `pauseStopsTheLedger`, `unknownSessionIsAnError`, `textFormHasNoMoneyWord` (no `$`, "preço", "price", "USD", "R$"), `mcpListsTokenUsage` (and the tool list otherwise unchanged).
- [ ] **Step 2: Run** `TokenCommandsTests|MCPTests|CommandsTests`; expect failure.
- [ ] **Step 3: Implement** handlers and specs; update `docs/referencia.md` with the new commands.
- [ ] **Step 4: Run** the same filter; expect pass.
- [ ] **Step 5: Commit** `feat(tokens): collie tokens, token_usage tool, clear and pause`.

### Task 7: The panel in the main window

**Files:** Create `Sources/ColliePlugins/TokensModel.swift`, `TokensPanel.swift`; Modify `Sources/CollieApp/CollieApp.swift` (`PluginViews.register("tokens", TokensPanel.self)` beside memory, and the placement of the pane in the main window as in the approved preview `zz-internal-previews/tokens-main-window.html`), the plugin manifest that lists panels, `Sources/CollieApp/FeatureTour.swift` only if a tour card is wanted (skip otherwise); Test `Tests/CollieAppTests` or `ColliePluginsTests/TokensModelTests.swift`.

**Interfaces:**
- Consumes: `SessionReport`, `SessionSummary` decoded from `tokens.report` and `tokens.list`.
- Produces: `@MainActor final class TokensModel: ObservableObject { var sessions: [SessionSummary]; var selected: SessionReport?; func refresh() async; func select(_ session: String) async; func clearHistory() async; func setPaused(_ on: Bool) async }`, polled every 2 s while the pane is visible, stopped when hidden.

- [ ] **Step 1: Write failing tests** on the model only: `decodesReportV1`, `emptySessionShowsEmptyState`, `negativeBalanceKeepsItsSignAndExplains` (the explanation string is set when `measuredNet < 0` and the session is short), `estimatedValuesAreTagged`, `codexSessionShowsNoUsageLabel`, `pollingStopsWhenHidden`, `selectionSurvivesRefresh`, `noMoneyInAnyString` (all `tr` strings of the panel).
- [ ] **Step 2: Run** the filter; expect failure.
- [ ] **Step 3: Implement** the model, then the view following the preview: session list, three cards (Gasto, Janela, Saldo do Collie), stacked bars per turn with the injected slice and the rotation marker, "O que pesou" (click highlights the turn), "Comparada às suas últimas sessões", footer menu (apagar histórico, pausar captura) and the line "Tudo fica nesta máquina. Só contagens, nunca texto."; measured solid, estimated hatched with the "estimado" tag; pt and en through `tr`.
- [ ] **Step 4: Run** the filter; expect pass; build the app target.
- [ ] **Step 5: Commit** `feat(tokens): token panel in the main window`.

### Task 8: Public text

**Files:** Modify `CHANGELOG.md` (`### Highlights` with `[art: id]`), create `docs/whatsnew/unreleased/token-cost.art`, `docs/referencia.md` (user section), the feature map `docs/feature-map.md`; Test: `scripts/release-notes.sh` check and the `ArtScript` validator target.

- [ ] **Step 1: Write the Highlights entry** (pt and en, "Added" line too) and the `.art` drawing of the panel's three cards.
- [ ] **Step 2: Run** `scripts/release-notes.sh` on the unreleased section and the `collie-art` validator on the new file; expect ok.
- [ ] **Step 3: Commit** `docs(tokens): changelog highlight, art and reference for the token panel`.

### Task 9: Verify on the real daemon

Not a code task: a watcher terminal on the installed bundle, using one of the owner's real sessions.

- [ ] **Step 1:** compare the panel's totals for one session with the Claude `/status` and with a manual sum of the transcript `usage` (dedupe by message id); the difference must be under 1%.
- [ ] **Step 2:** measure the Stop hook with the capture on and off (the hook p95 must not rise by more than 5 ms) and the daemon's CPU while a long session is read the first time.
- [ ] **Step 3:** check a session with `COLLIE_CONTEXT=off`, a Codex session, a brand-new session, and `clear` and `pause`; confirm the ledger holds no text (`grep` it for a known phrase of the session).
- [ ] **Step 4:** write the report in `docs/superpowers/reviews/2026-12-20-tokens-watch.md`.
