# Context layer: review fix plan (issue #26)

Five independent reviews of `8123e045..7b8781d4` (four Claude, one Codex) sit next to this file as
`2026-12-19-context-review-{loop,router,state,dream,codex}.md`. This plan assigns every finding to one fixer, by file
ownership, so the fixers do not collide. Goal behind it: the `context.*` switches become ON by default for every
project, so each finding that bites "when on" is a blocker for that flip.

Rules for every fixer: tests first for each fix; only `--filter` runs, never the full suite; take the machine-wide lock
(`mkdir /private/tmp/claude-501/s/229671156073/scratchpad/ctx-test.lock`, release in a `trap`, run from a script file)
before any `swift test`; no `Date + interval` in tests (injectable clock); `scripts/ci/lint.sh --tests` and
`scripts/ci/check-architecture.sh` must pass; commit nothing outside your files; do not install, bundle or push.
Behavior with the switch OFF stays byte-identical.

## FIX-A: loop side (owns WorkLoop.swift, WorkLoopLanes.swift, StateRecorder.swift, PacketBuilder.swift, WorkLoopCommands.swift, AgentState+Render.swift)

- loop L1 (blocker, security): never call `loopFileDefaults` (bare `git status`) from inside the loop. Read the
  `context` switches once at `work run`, from the config already parsed, and carry them on the loop state. `stateRef`
  and `packetEnabled` need no git. Also fixes state S7 (switch flips mid-loop, ~12 git spawns per attempt).
- loop L2: lanes log the `AttemptRecord` and `recordState` only after integration (`finish` = done, `refuse` =
  failed/deferred plus state failure, `release` = nothing). Keep what the record needs on `Passed`.
- loop L6: `r.spent` accumulates across prompt retries; `r.packet = nil` at the top of `attemptPrompt`.
- loop L7: the packet size goes on the journal event, not in a work note (200-note cap).
- state S5: the attempt prompt renders state filtered to the current task's failures and without `next` (or labelled
  "another task: do not start"). Full state stays for handoff and advice. Add `render(forTask:)` in
  `AgentState+Render.swift`; FIX-B2 does not touch that file.
- loop-codex: packet lookup under lanes keys memory/store on the paddock repo, not the lane path.

## FIX-B: pure types and handoff (owns AgentState.swift, StateStore.swift, Handoff.swift, TaskPacket.swift, SliceScope.swift, Rotation.swift, ResultRef types)

- state S1 (major): handoff puts the state after tasks and memory, with its own sub-budget (~1500 B), and drops
  `Done:` from the state there (the task list has it). Deferred tasks and `## New memory` must survive.
- state S2 (major): clamp order drops `done` oldest first, then `decisions`, then `failed` last.
- state S3: `refs` clamp removes the oldest (`removeFirst`).
- state S4 (major): `StateStore.update` tells absent from unreadable; unreadable is renamed `<id>.json.bad` (or refused
  and logged), never overwritten.
- state S10: `Rotation.decide` order `contextSize > toolCallCount > turnCount`.
- loop L3 (major): `rules` in `TaskPacket` is a fixed section like goal/check, counted before the optional ones, never cut.
- loop L4 (major): `SliceScope` matches the task id as a whole token, prefers a title match, falls back to the whole
  spec when ambiguous. Fixture with ids `1`, `2`, `3`.

## FIX-C: output, results, reports (owns OutputLayers.swift, OutputWrap.swift, ResultStore.swift, ResultCommands.swift, ReportCommands.swift, ContextMetrics.swift, MCPServer.swift sandbox binding, RunOverflow.swift)

- router R1 (major): `check` keeps the TAIL (per-source tail summary mode), not the head.
- router R2 (major): non-`output` results are encoded pretty-printed (one key per line) before layering; cap bytes in
  the ranged branch of `fullLayer`.
- router R3 (major): array results keep their data (`items` sibling) AND `collie_run` sandbox calls send `json: true`
  (D3 for machine callers). `b.filter` must keep working.
- router R4 (major): dedupe identical text (hash in the id or lookup), pin refs named in a state/report, separate small
  quota for polled sources (`check`, `events`).
- router R5: delete `results/<paddock>/` on paddock delete; sweep all `results/*` at daemon start or lifecycle tick.
- router R6: store the creating terminal on `StoredResult`; gated sources (`check`, lot reach) check it on `get`. Do
  not persist `check` output beyond the creator's own read.
- router R7: `ReportCommands.loopAttempt` finds the task by lane/terminal, not by title.
- state S9: `metrics/context.jsonl` rotates/caps (N MB, keep one old file).

## FIX-D: memory, dreaming, rotation advice (owns Context/Dream*.swift, DreamGather.swift, UnifiedIndex.swift, MemoryDigest.swift, MemoryCommands.swift, LifecyclePass.swift, MemoryCleanup.swift, RotationDriver.swift, TurnCounters.swift, ContextAdvice.swift, StateCommands.swift, PluginHookCommand.swift)

- dream D1 (major): `dreamIfDue` enforces `DreamReadiness` in code, using the same data path as `--dry-run`
  (`DreamGather.gather`), plus a `DreamScheduleTests` case "not ready -> 0 queued". Fixes D3 (window) too.
- dream D2 (major): `readAttempts` sorts by mtime newest first, skips files older than the window, budget per store.
- dream D4: marks re-read and merged before save (`today = max`, union `seen`, newest `last`) or slots taken before the first `await`.
- dream D5: dream proposals get a TTL (14 days, then `discarded`, restorable) and a cap of open `sonho` proposals per store.
- dream D6: undo of a `sonho` row refuses once the created record is no longer `proposed`.
- dream D7: dream/procedure record `subject` comes from the title slug, never from the curator output.
- dream D8: `UnifiedIndex` resolves symlinks on root and files (symlinked `docs`), fixture test.
- dream D9: `attempts(root:)` reuses the capped reader.
- dream D10: `memory.dream` in `memoryReads`.
- rotation (codex, state S6, major): wire C5 as ADVICE ONLY: end-of-turn/tool counters and PTY bytes feed
  `RotationPolicy` in `ContextAdvice` for Cursor/Codex (no kill, no restart), emit the `contextRotation` metric. Fix
  the `TurnCounters` doc. Drop nothing the contract promises.
- state S8: `state set/show`, advice and handoff read the switches with one helper and the same root/folder rule.

## After the fixes (owner: Shepherd)

Switch defaults flip to ON in `ContextConfig` (`budget`, `state`, `packet`; per-project `false` still turns one off).
`dream` flips to ON only because D1 puts the readiness gate in code. Then merge to main and bundle.
