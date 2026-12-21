# Context hardening, Phase 2 (engine parts the owner asked for now)

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox syntax.

**Goal:** per-work handoff, a task-aware query for loop retrieval, progressive disclosure of long memory bodies at session start, and a typed envelope for delegated `ask`.

**Architecture:** all three live in the daemon kit (`Handoff`, `PacketBuilder`/`WorkLoop` query, session-start memory text). None changes how `MemoryService.relevant`/`hits` rank, `MemoryRecall`, `MemoryEngine*` or the engine report.

**Spec:** `~/Documents/collie-audit/collie-context-engineering-audit.md` (private; do not copy text from it into the repo). Gaps: b-iso G6, c-mem G2, a-ctx progressive-disclosure row.

## Global Constraints

- Same as Phase 1 (`2026-12-21-context-hardening-phase1.md`): test-filter only (`COLLIE_BUILD_LOCK=... scripts/dev/test-filter.sh '<regex>'`), one commit per task with the two trailers, no push, no install, no bundle, `scripts/ci/lint.sh --tests` green, no sleeps in tests, repo is public (invented examples only).
- **Shadow week runs to 27/12.** Do NOT change the ranking or filtering inside `MemoryService.relevant`/`hits`, `MemoryRecall.swift`, `MemoryEngine*`, `MemoryEngineReport`, `CollieOrientation.swift`, rules text, `ContextBudget` limits.
- **Impact check first, every task.** Before editing, state in the task's commit body whether the change alters anything the shadow report measures (capture rate, recall latency, injected bytes of the old engine). If it does, STOP and report; do not commit that task.
- `COLLIE_CONTEXT=off` must leave the old behavior byte-identical for the new paths (add a test per task).

## Not in this phase (needs the owner)

Absolute relevance floor in `relevant` (moves the old engine's bytes, the gate baseline), the Codex retrieval line in the orientation, engine file/failure triggers, task-ranked memory index.

## Task 1: per-work handoff

**Files:** `Sources/CollieDaemonKit/Work/Handoff.swift`, `Sources/CollieDaemonKit/WorkCommands.swift:~486`, `Tests/CollieDaemonKitTests/HandoffTests.swift`.

- [ ] Test `twoWorksInOnePaddockKeepTwoHandoffs`: end two loops in one paddock; both `handoff/<paddock>/<work>.md` exist; `handoff/<paddock>.md` is the latest.
- [ ] Test `workHandoffNamesAWork`: `work.handoff` with a work id returns that work's file; with none, the latest plus a short list of the other works (id8 + title + end time).
- [ ] Test `shepherdDrivenWorkWritesAHandoffOnDone`: `work done` on a work with no loop writes its handoff (same bounded text, no state tail).
- [ ] Implement `Handoff.file(root:paddock:work:)` (0600 file in a 0700 dir, same `maxBytes`, same `Handoff.write`), keep the paddock file as the latest copy, extend `work.handoff` with an optional `--id`. Retention: keep the newest 20 per paddock.
- [ ] Commit: `feat(work): a handoff per work, not only the latest of the paddock`.

## Task 2: loop retrieval query from the task, not the packet boilerplate

**Files:** the place `WorkLoop.swift` (~1093) builds the hook/packet memory query, `PacketMemories.swift`, tests under `Tests/CollieDaemonKitTests/Context/`.

- [ ] Test `loopQueryUsesTaskTitleAndCheckNotPacketBoilerplate`: with a packet whose first 32 tokens are goal boilerplate, the query contains the task title and check words and none of the boilerplate words.
- [ ] Implement: query = task title + description + check command words (capped as today), instead of the packet's first 32 tokens. Do not touch `relevant`/`hits`; only the string passed to them.
- [ ] Impact check: the old engine now receives a different query in loops. Say so in the commit body (it affects loop attempts only, not interactive prompts).
- [ ] Commit: `fix(context): loop memory retrieval is queried with the task, not the packet header`.

## Task 3: progressive disclosure of long bodies at session start

**Files:** the session-start memory text builder in `MemoryCommands.swift`/`MemoryService.swift:~493-545`, tests `MemoryHookTests`, `MemoryContextTests`.

- [ ] Test `pinnedLongBodyIsShownAsFirstLinePlusPointer`: a pinned or long-term memory over `N` bytes (pick N from the current 4096 head budget, default 600) shows `[id8] title: first line... (collie memory get <id8>)`; under N it stays whole.
- [ ] Test `shortPinnedBodyIsUnchanged` and `engineOffOutputUnchanged`.
- [ ] Implement in the text builder only; ranking and selection unchanged.
- [ ] Impact check: this changes injected bytes of the session-start block. State the before/after bytes on 5 invented memories. If the shadow report counts these bytes for the old engine, STOP and report.
- [ ] Commit: `feat(context): long pinned memories show a first line and a pointer at session start`.

## Task 4: typed `ask` envelope and bounded, framed replies (delegation)

**Files:** `Sources/CollieDaemonKit/CommandRouter.swift` (case `"ask"`, ~684), `Sources/collie/CLI.swift` (ask flags), `Sources/CollieCore/Context/OutputLayers.swift` (`wrappableCommands`), `Sources/CollieDaemonKit/Context/OutputWrap.swift`, the MCP `ask` tool definition, tests `AskEnvelopeTests` (new) and `OutputWrapTests`.

**Interfaces:** `ask` gains optional `--objective`, `--constraints`, `--ref` (repeatable: file path, memory id8 or `result` id). With none of them the ask is exactly as today (free text, byte-identical). With any of them, `--objective` is required.

- [ ] Test `envelopeWithoutObjectiveIsRejected`: `--constraints` only returns a clear error naming `--objective`; nothing is sent to the target.
- [ ] Test `envelopeIsDeliveredAsLabeledSections`: the target receives `Objective:`, `Constraints:`, `References:` and a `Reply:` line asking for a short answer with detail left in a report; refs that are memory ids appear as id8 + title only (never a body), file paths as paths.
- [ ] Test `plainAskIsUnchanged` (also with `COLLIE_CONTEXT=off`: the envelope still works, the reply bounding below is skipped).
- [ ] Test `longReplyReturnsSummaryAndRef`: a reply over 1500 tokens returns the first 1500 tokens plus `result get <id> --layer full` hint; `result get` returns the whole text; `truncated` stays accurate.
- [ ] Test `replyIsFramedAsDataFromTheHelper`: the reply the Shepherd receives carries a header naming the helper and "unverified helper output", and instruction-like text inside it is neutralized (`MemoryService.neutralize`).
- [ ] Implement: compose the envelope in the router (one function, `AskEnvelope.compose(...)` in `CollieCore/Context`, pure, unit-tested); add `ask` to `wrappableCommands` with the existing layering (`OutputLayers`), do not add a second truncation path. The summoned helper's own orientation is not touched.
- [ ] Impact check: no memory ranking or injection path is involved; say so in the commit body.
- [ ] Commit: `feat(ask): a typed envelope for delegated asks, and bounded, framed replies`.

Review focus for task 4: an `--objective` containing newlines or a fake `Constraints:` header cannot forge a section; `--ref` to a path outside the paddock is shown as written but never read by the daemon; a blocking ask and `--no-wait` both return the bounded reply via `ask result`.

## Review Focus

- Two works ending at the same second keep two files.
- A work title with path characters never escapes `handoff/<paddock>/`.
- A task with an empty title or check still yields a non-empty query.
- A pinned body with multibyte characters is cut on a character boundary.
- `memory get` of a cut body returns the whole text, provenance rules intact.
