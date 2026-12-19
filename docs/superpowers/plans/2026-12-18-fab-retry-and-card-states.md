# Factory: retry a stuck item, failed steps and titles on the card — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** An item the factory deferred (budget, stop) or failed can be retried without renaming the flow; the loop card shows which steps failed and names subtasks by their plan title.

**Architecture:** Retry is a pure `FabMachine.retry` that keeps `passed` and re-advances, a `FabRunner.retry` that puts the item back in the queue, and a `fab.item.retry` command (app + the project's Shepherd) with a button in the app. The card's `failed` state and titles come only from data already persisted (`FabItemCursor`, `expanded`), so no new state file.

**Tech Stack:** Swift 6, swift-testing, CollieCore / CollieDaemonKit / CollieProtocol / ColliePlugins / CollieApp.

**Spec:** this file (decisions from the 2026-12-18 session: #14 stuck deferred by `budget.minutes`; card from #19 never shows `failed`; subtasks shown as `build.card-model`).

## Global Constraints

- Run only new/changed tests: `swift test --disable-sandbox --filter '<Suites>'`. Never the full suite.
- Old `state.json` must still decode: every new stored field is optional.
- Retry never touches the item's source (no GitHub comment/label) in this plan.
- Copy is pt-BR + en via `tr(pt, en)`, like the rest of `Fab*`.
- Workers: detached HEAD, edit with Edit/Write only, push `HEAD:refs/heads/<branch>`.

## Review Focus

- Retry of an item that is `running` or `done` → refused with a clear message, nothing changes.
- Retry while the flow is off/paused → item goes to `waiting`; it runs when the flow runs, not before.
- Retry of an item blocked before it had a bay (`cursor == nil`) → starts fresh from the first step.
- Old `expanded` in `state.json` (children without `title`) → card falls back to the step id.
- A step that failed once and is now running again (goto self) → shows `running`, not `failed`.

---

### Task 1: Retry in the machine, the runner and the command

**Files:**
- Modify: `Sources/CollieCore/FabMachine.swift` (next to `deferItem`)
- Modify: `Sources/CollieDaemonKit/Fab/FabRunner.swift` (next to `add`)
- Modify: `Sources/CollieDaemonKit/FabCommands.swift` (case `fab.item.retry`)
- Modify: `Sources/CollieProtocol/Commands.swift` (spec after `fab.resume`), `Tests/CollieProtocolTests/CommandsTests.swift` (table)
- Test: `Tests/CollieCoreTests/FabMachineRetryTests.swift`, `Tests/CollieDaemonKitTests/FabRetryTests.swift`

**Interfaces:**
- Produces: `public func retry(_ cursor: FabItemCursor) -> (FabItemCursor, [FabEffect])?` on `FabMachine` — nil unless `cursor.phase` is `.deferred` or `.failed`. Result: `phase = .running`, `passed` kept, `skipped` kept, `stage = [:]`, `blocked = nil`, `minutes = 0`, `failures = 0`, `loops = [:]`, `retries = nil`, `runs` kept; then the same `advance(&c, &fx)` that `start` uses, so ready steps whose needs passed get their effects.
- Produces: `func retry(_ flow: String, _ id: String) async -> Bool` on `FabRunner` — true only if the item exists and its phase is `.blocked` or `.failed`. With a cursor: replace it with `machine.retry(...)`'s cursor (if that returns nil, keep nil cursor → fresh start). Sets `phase = .waiting`, `note = nil`, `failure = nil`, appends event `"retry"`, then `schedule(flow)`. `drive` then resumes from the cursor via `resume(c, doc)` (already handles `.running` cursors).
- Produces: command `fab.item.retry {id (flow, positional), item (required), cwd?}` → `{item, phase}`; `shepherdOnly: true` (the app and the project's Shepherd), errors `invalidArgs` "o item '\(item)' não está parado" / "item '\(item)' is not stuck".

- [ ] **Step 1: Failing machine tests** in `FabMachineRetryTests`:
  - `retryDeferredKeepsPassedAndRestartsNext`: doc plan→build; run until plan passed and build running; send `.elapsed(limit)` → deferred; `retry` → `phase == .running`, `passed.contains("plan")`, `stage["build"] == .run`, `minutes == 0`, effects contain `.runTask("build")`.
  - `retryFailedResetsLoops`: item failed after loops exhausted → `retry` → `loops.isEmpty`, `failures == 0`, phase running.
  - `retryRunningIsNil` and `retryDoneIsNil`.
- [ ] **Step 2:** `swift test --disable-sandbox --filter FabMachineRetryTests` → FAIL (no `retry`).
- [ ] **Step 3:** Implement `FabMachine.retry`.
- [ ] **Step 4:** Same filter → PASS.
- [ ] **Step 5: Failing runner/command tests** in `FabRetryTests` (follow the fakes in `FabRunnerTests`):
  - `retryDeferredItemRunsAgainFromCursor`: budget-deferred item (phase `.blocked`, cursor `.deferred`) → `retry` true → item reaches `.done` with the plan step NOT run a second time (host call count for plan == 1).
  - `retryBlockedWithoutCursorStartsFresh`: item `.blocked`, cursor nil → `retry` true → phase `.waiting` then runs from first step.
  - `retryRefusesRunningAndDone`: returns false, state unchanged.
  - `retryWhilePausedWaits`: flow paused → item `.waiting`, not driven until `resume`.
  - `commandRetryUnknownItemIsInvalidArgs` via the router like `FabCommandsTests`.
- [ ] **Step 6:** `--filter 'FabRetryTests|FabMachineRetryTests|CommandsTests'` → FAIL, then implement runner + command + spec, then PASS.
- [ ] **Step 7:** Commit `feat(fab): retry a deferred or failed item without renaming the flow`, push `fab-next/task1`.

### Task 2: Failed state and plan titles on the loop card

**Files:**
- Modify: `Sources/CollieCore/` file defining `FabStep` (add `public var title: String?`, Codable optional, not in YAML keys)
- Modify: `Sources/CollieDaemonKit/Fab/FabExpand.swift` (set child `title = FabIntake.clean(t.title, max: 120)` where children are built from `FabPlanTask`)
- Modify: `Sources/CollieDaemonKit/Fab/FabHost.swift:578` `fabStepLines`
- Test: `Tests/CollieDaemonKitTests/FabStepLinesTests.swift` (or the suite that already tests `fabStepLines`, e.g. `RouterFabHostTests`)

**Interfaces:**
- Consumes: `FabItemCursor.passed/skipped/stage/runs/phase`.
- Produces: `fabStepLines` rule, in order: `passed` → `.passed`; `skipped` → `.skipped`; in `stage` → `.running`; `runs[id] ?? 0 > 0` → `.failed` (it ran, did not pass, is not running: a loop sent it back or the item stopped); else `.waiting`. Title: `s.title ?? s.id`.

- [ ] **Step 1: Failing tests:**
  - `stepThatRanAndIsNotRunningIsFailed`: cursor runs `["build.a": 1]`, stage empty, not passed → `.failed`.
  - `stepRunningAgainAfterFailIsRunning`: runs 2, stage `.run` → `.running`.
  - `childLineUsesPlanTitle`: expanded child with `title: "Modelo do card"` → line title `"Modelo do card"`.
  - `childWithoutTitleFallsBackToId`: decode an `expanded` JSON without `title` → title == id.
  - `expandSetsChildTitleFromPlan` in the existing FabExpand test suite.
- [ ] **Step 2:** `--filter '<those suites>'` → FAIL.
- [ ] **Step 3:** Implement title field, expand, `fabStepLines`.
- [ ] **Step 4:** Same filter plus `FabYAMLTests|LoopFloat` → PASS (title must not leak into YAML writer/validator).
- [ ] **Step 5:** Commit `feat(fab): the card shows failed steps and subtask titles`, push `fab-next/task2`.

### Task 3: "Tentar de novo" in the app

**Files:**
- Modify: `Sources/ColliePlugins/FabModel.swift` (`func retry(item: String) async`, calls `fab.item.retry` with the flow id and cwd it already uses for `fab.status`, then refreshes status)
- Modify: the CollieApp view that lists a flow's items (find the consumer of `FabModel` items)
- Test: `Tests/ColliePluginsTests/FabModelTests.swift` (or the existing FabModel suite)

**Interfaces:**
- Consumes: `fab.item.retry` from Task 1.

- [ ] **Step 1: Failing test** `retrySendsItemAndRefreshes`: fake client records `fab.item.retry` with `{id, item, cwd}` then a `fab.status` call.
- [ ] **Step 2:** FAIL → implement → PASS.
- [ ] **Step 3:** Button "Tentar de novo" / "Retry" shown only for items with phase `blocked` or `failed`; `swift build --product CollieApp` ok.
- [ ] **Step 4:** Docs: one paragraph in `docs/referencia.md` (fab section): retry, what it keeps (passed steps) and resets (budget, loops); card shows failed steps.
- [ ] **Step 5:** Commit `feat(app): retry a stuck factory item`, push `fab-next/task3`.
