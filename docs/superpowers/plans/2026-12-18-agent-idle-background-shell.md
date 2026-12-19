# Agents never sit idle on a background shell — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** An agent that ends its turn while a background shell runs is never left idle: in a loop (factory step) its turn is not judged until the shell ends and it was told to continue; outside a loop the daemon nudges it, and a shell stuck for too long is reported and, in a loop, ends the turn as an environment failure.

**Architecture:** One pure parser reads Claude Code's footer (`N shell(s)`) from the latest frame. `WorkLoop.talk` uses it through a new `LoopHost.backgroundShells(_:)` before returning `.turnEnded`. A small `IdleWatch` in the router covers leashed agents outside loops (the 2026-12-18 case: a worker idle 5 h on a hung `swift test`).

**Tech Stack:** Swift 6, swift-testing, CollieDaemonKit.

**Spec:** this file. Incident: worker `fab-v1-model` ended its turn at 4:30 saying "waiting for the background run"; footer still showed `· 1 shell` at 9:31; nobody woke it.

## Global Constraints

- Run only new/changed tests: `swift test --disable-sandbox --filter '<Suites>'`. Never the full suite.
- Claude agents only (preset `claude`); other presets: parser returns nil and nothing changes.
- Fixed values (constants, no config): poll 30 s; stuck threshold 20 min idle with a shell; max 2 nudges per stuck episode; max 3 "continue" re-asks per loop turn.
- Copy pt-BR + en via `tr(pt, en)`.
- Workers: detached HEAD, Edit/Write only, push `HEAD:refs/heads/<branch>`.

## Review Focus

- Footer with no shell segment, or an old frame further up the scrollback mentioning shells → nil/0, never a false positive from history.
- Agent working (badge `.working`) with a shell → never nudged.
- Shell ends and the agent wakes by itself (harness notification works) → no duplicate nudge: nudge only if still idle 60 s after the count dropped to 0.
- Loop turn timeout still caps everything: waiting for a shell never extends past the turn's `timeout`.
- Agent dismissed or terminal gone while watched → watch entry dropped, no crash, no notice.

---

### Task 1: Read background shells from the footer

**Files:**
- Modify: `Sources/CollieDaemonKit/AskCoordinator.swift` (next to `cursorIsWorking`)
- Modify: `Sources/CollieDaemonKit/Work/WorkLoop.swift` (`LoopHost` protocol) and its router implementation (next to `usageLimit(_:)`), plus test fakes implementing `LoopHost`
- Test: `Tests/CollieDaemonKitTests/BackgroundShellsTests.swift`

**Interfaces:**
- Produces: `static func backgroundShells(_ lines: [String]) -> Int` on `AskCoordinator` — looks only at the last 10 non-empty lines (same window as `cursorIsWorking`), matches `(\d+) shells?\b`, returns the largest match, 0 if none.
- Produces: `func backgroundShells(_ agent: UUID) async -> Int?` on `LoopHost` — nil when the agent is gone or not a Claude terminal; else the parser on `ApprovalTracker.lines(t.scrollback, 10)`. Fakes default to `0`.

- [ ] **Step 1: Failing tests:** `footerOneShell` (`"  ⏵⏵ auto mode on · 1 shell · ← 6 agents · ↓ to manage"` → 1); `doneLineStillRunning` (`"✻ Churned for 7m 13s · done 3:12 AM · 1 shell still running"` → 1); `twoShells` (`"· 2 shells"` → 2); `noShell` (`"  ⏵⏵ auto mode on · ← 6 agents"` → 0); `oldFrameIgnored` (a `1 shell` line followed by 10 newer non-empty lines without it → 0).
- [ ] **Step 2:** `--filter BackgroundShellsTests` → FAIL; implement; → PASS.
- [ ] **Step 3:** Add `backgroundShells` to `LoopHost`, router impl, fakes; `--filter 'BackgroundShellsTests|WorkLoop'` → PASS.
- [ ] **Step 4:** Commit `feat(daemon): read a Claude agent's background shells from its footer`, push `idle-watch/task1`.

### Task 2: A loop turn is not judged while a shell runs

**Files:**
- Modify: `Sources/CollieDaemonKit/Work/WorkLoop.swift` (`talk`)
- Test: `Tests/CollieDaemonKitTests/WorkLoopBackgroundShellTests.swift` (fake `LoopHost` scripting `backgroundShells` and `ask`)

**Interfaces:**
- Consumes: `LoopHost.backgroundShells(_:)` (Task 1).
- Produces: in `talk`, after `host.ask` returns, while `backgroundShells(agent) ?? 0 > 0`: poll every `poll` (tests pass a short one). When it drops to 0: re-ask with `WorkLoop.shellDonePrompt` ("Seu comando em segundo plano terminou. Leia o resultado e continue a tarefa; não encerre o turno esperando aviso." / "Your background command finished. Read its result and carry on; do not end the turn waiting for a notice."), up to 3 times per `talk`; the last reply is the turn's `.turnEnded`. If the shell is still there 20 min after the turn ended, or the turn's `timeout` is reached first: return `.turnTimedOut("timeout: background shell idle")` — `fabCause` already maps a `timeout…` detail to `.env` (#20), so the step is redone without counting an attempt.
- Constants: `static let shellPollMax: Duration = .seconds(30)`, `shellStuck: Duration = .seconds(1200)`, `shellReasks = 3`.

- [ ] **Step 1: Failing tests:** `turnWithShellWaitsThenReasks` (shells 1,1,0 → second ask sent with `shellDonePrompt`, result is its reply); `turnWithoutShellUnchanged` (one ask only); `stuckShellIsTimeout` (shells always 1, `shellStuck` shrunk via init/test seam → `.turnTimedOut` whose message starts with `timeout`); `reasksCapped` (agent ends every re-ask with a new shell → at most 3 re-asks).
- [ ] **Step 2:** FAIL → implement → `--filter 'WorkLoopBackgroundShellTests|WorkLoop|RouterFabHostTests'` PASS.
- [ ] **Step 3:** Commit `feat(loop): wait for a background shell before judging a turn`, push `idle-watch/task2`.

### Task 3: IdleWatch for leashed agents outside a loop

**Files:**
- Create: `Sources/CollieDaemonKit/IdleWatch.swift`
- Modify: `Sources/CollieDaemonKit/CommandRouter.swift` (start it with the router; use `asks.inject(..., afterQuiet: true)` and the `turnNotices`/`flushTurnNotices` path for the Shepherd line)
- Test: `Tests/CollieDaemonKitTests/IdleWatchTests.swift`

**Interfaces:**
- Produces: `struct IdleWatch` (pure state machine) with `mutating func tick(now: ContinuousClock.Instant, agents: [IdleWatch.Seen]) -> [IdleWatch.Action]`; `Seen {id: UUID, working: Bool, shells: Int, inLoop: Bool}`; `Action = .nudgeDone(UUID) | .nudgeStuck(UUID) | .tellShepherd(UUID, minutes: Int)`.
- Rules per agent (skip `inLoop` — Task 2 owns those — and `working`):
  - shells went from >0 to 0 and the agent is still idle 60 s later → `.nudgeDone` once (prompt = `WorkLoop.shellDonePrompt`).
  - idle with shells > 0 for 20 min → `.nudgeStuck` ("Seu comando em segundo plano roda há 20 min sem você olhar. Confira a saída; se travou, pare-o e rode em primeiro plano com timeout." / en); again after another 20 min; after the 2nd → `.tellShepherd(id, minutes:)` once per episode, line `[collie] <name> está ocioso há <m> min com um comando em segundo plano (collie check <name>)`.
  - agent working again or shells back to 0 and nudged → episode reset; agent gone → entry removed.
- Router loop: every 30 s, `Seen` for terminals with `summonedBy != nil`, Claude preset; `inLoop` = terminal is a loop/factory agent (the same check `fabWorkerGrant`/loops use).

- [ ] **Step 1: Failing tests (pure, injected clock):** `shellEndsWhileIdleNudgesOnce`; `shellEndsAndAgentWakesNoNudge`; `stuckTwentyMinutesNudges`; `secondStuckThenShepherdOnce`; `workingNeverNudged`; `inLoopSkipped`; `goneAgentDropped`.
- [ ] **Step 2:** FAIL → implement → PASS.
- [ ] **Step 3:** Wire into the router; `--filter 'IdleWatchTests|BackgroundShellsTests'` PASS; `swift build` ok.
- [ ] **Step 4:** Docs: a paragraph in `docs/referencia.md` (agents/loops): background shells, nudges, 20-min stuck rule, env failure in loops.
- [ ] **Step 5:** Commit `feat(daemon): wake agents left idle on a background shell`, push `idle-watch/task3`.
