# Memory: agent-written memories, memory links and recall triggers — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The agent saves what should outlive a session (any prompt, by an intent rule), memories link to each other in a real graph, triggers recall the right decision, and the new engine is measured against the old one before it is ever turned on.

**Architecture:** The `.md` files stay the source of truth; the SQLite graph of engine e1–e5 is derived from them (`sync`) in every mode. Writing moves to an orientation rule plus a safety-net pass; recall gains one graph hop and a `quando` field; every delivery carries a stamp `{engine, moment, ids, bytes, ms}` so `memory.stats` and `MemoryQuality` compare the two engines pairwise.

**Tech Stack:** Swift (`CollieDaemonKit`, `CollieProtocol`, `collie` CLI/MCP), SQLite, Swift Testing, `scripts/dev/test-filter.sh`.

**Spec:** `docs/superpowers/specs/2026-12-20-memory-active-recall-design.md` (approved 2026-12-20; §10 holds the builder calls and the `on` gate). Engine: `docs/superpowers/specs/2026-12-11-memory-engine-design.md`.

## Global Constraints

- Branch `feat/memory-active-recall`, cut from `feat/factory-triage` HEAD. `feat/trust-roadmap` stays intact. Nothing is pushed, tagged or published.
- Engine mode default is `off`. With `off` the agent receives exactly what it receives today.
- A hook never waits for load. Recall and the safety-net pass run outside the hook path (enqueue in the hook, work in the daemon).
- Existing `.md` memories are never lost or altered; new fields are additive and optional.
- No phrase lists in code to decide what to save. The rule is an instruction to the agent.
- Real user memories and cases stay outside git (`~/Documents/collie-memory-eval/`). Only the executor and invented examples go in git.
- No Debug Mode text in any public document. UI and orientation texts are bilingual (pt/en) via `tr(...)`. No money anywhere.
- Tests: only changed or created suites, `COLLIE_BUILD_LOCK=<lock> scripts/dev/test-filter.sh '<regex>'`; never the full suite, never `swift build`/`swift test`. No sleeps and no `Date + interval` in tests. `scripts/ci/lint.sh --tests` and `scripts/ci/check-architecture.sh` pass. One terminal builds at a time.
- `context.budget` off must stay byte-identical to today **except** for the deliberate orientation rule of Task 4 (its golden is updated in that task and nowhere else).
- Commits end with `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>`.
- The `on` gate (owner decision): coverage ≥ 0.393, precision ≥ 0.30, silence ≥ 0.40, bytes per request ≤ today's, `recall` p95 ≤ 300 ms, capture rate ≥ 0.85 (revised by the owner on 2026-12-20: the measured baseline is 0.69, 65 of 94, so "2× the baseline" was unreachable).

## Review Focus

- A prompt that states a decision in any language, with no keyword: the agent is told to save; the safety-net pass proposes it if it did not.
- A new decision that contradicts an old one: the old is superseded, never two live opposites.
- A memory written before this change (no `links`, no `quando`): still read, listed and recalled unchanged.
- `sync` run twice, or on a store with a hand-edited `.md`: same graph, no duplicate edges, no crash.
- A trigger firing on an agent that exposes no edit/failure event: degrades silently to `start`/`query`, no error.
- A save with a bogus link id or a huge `quando`: rejected or truncated with a clear message, nothing half-written.
- The safety-net pass on a session with a secret in the transcript: the proposal never carries it (reuse the existing secret hiding).

---

### Task 1: Branch and bring the engine back (mode `off`)

**Files:**
- Modify: the tree via `git merge feat/trust-roadmap` into the new branch (conflicts expected around `MemoryService`, `CommandRouter`, `Commands.swift`).
- Test: the engine suites already on `feat/trust-roadmap` (`MemoryEngine*Tests`, `MemoryQualityTests`).

**Interfaces:**
- Produces: `memory.engine` (`status|mode|sync|links|recall|tick|state`), `MemoryQuality` and `scripts/check-memory-quality.sh` on the new branch; default mode `off`; the d2 commits (`53eb4cd8`, `a6559387`) are **not** wanted: exclude them (revert in the merge) since the dense loop is deferred.

- [ ] **Step 1:** Create `feat/memory-active-recall` from HEAD. Merge `feat/trust-roadmap`; resolve conflicts keeping both sides' intent. Revert the CollieDense/d2 files and their `Package.swift` dependency so the build does not need `swift-transformers`.
- [ ] **Step 2:** Run `COLLIE_BUILD_LOCK=… scripts/dev/test-filter.sh 'MemoryEngine|MemoryQuality|MemoryObservability|MemoryEventLog'`. Expected: all pass; `memory.engine status` reports `mode: off`.
- [ ] **Step 3:** Run `scripts/ci/lint.sh --tests` and `scripts/ci/check-architecture.sh`. Expected: pass. Commit the merge.

### Task 2: Delivery stamps and per-engine counters

**Files:**
- Modify: `Sources/CollieDaemonKit/Memory/MemoryEvents.swift` (the `injected`/`searched` events gain `engine`, `moment`, `ms`; ids and bytes already exist or are added), the `recordInjection` path in `MemoryCommands.swift`, `Sources/CollieDaemonKit/Memory/MemoryObservability.swift` (split by engine), the text renderer in the same file.
- Test: `Tests/CollieDaemonKitTests/MemoryObservabilityTests.swift`, `MemoryEventLogTests.swift`.

**Interfaces:**
- Produces: `MemoryEvent.engine: String?` (`"old"` | `"new"`, absent in old log lines), `MemoryEvent.moment: String?` (`start|edit|failure|query|prompt|compact`), `MemoryEvent.ms: Double?`; `MemoryObservability.Report.byEngine: [String: EngineCounters]` with `deliveries`, `bytes`, `silent`, `p50`, `p95`.

- [ ] **Step 1:** Write tests: an old log line (no new fields) still decodes; an `injected` event with `engine`/`moment`/`ms` round-trips; `compute` groups two engines' events into `byEngine` with the right counts and percentiles; text output shows one row per engine.
- [ ] **Step 2:** Run them to see the failures.
- [ ] **Step 3:** Add the optional fields to `MemoryEvent`; stamp every delivery (all injection sites, mode `off` stamps `old`); add `byEngine` and its text rows.
- [ ] **Step 4:** Run the suites, expect pass; lint; commit.

### Task 3: Baseline of the old engine, plus the capture-rate case set

**Files:**
- Modify: `MemoryQuality` (on this branch after Task 1) and `scripts/check-memory-quality.sh`; create `Tests/CollieDaemonKitTests/MemoryGateTests.swift`, `Sources/CollieDaemonKit/MemoryEngine/MemoryGate.swift`.
- Create: `docs/superpowers/specs/memory-eval-examples/cases.example.json` (invented examples only).

**Interfaces:**
- Produces: `MemoryGate.evaluate(old: Numbers, new: Numbers, baselineCapture: Double) -> Verdict` where `Numbers` has `precision, coverage, silence, bytesPerRequest, p95ms, captureRate` and `Verdict` lists each of the six criteria as pass/fail with the values. `MemoryQuality` gains a capture-rate case type: `{ said: [String], savedIds: [String] }` → rate.

- [ ] **Step 1:** Write `MemoryGateTests`: all six pass; each one failing alone fails the verdict; boundary values (0.393 exactly passes; 0.392 fails) — thresholds are the Global Constraints values.
- [ ] **Step 2:** Run to see failures; implement `MemoryGate` as a pure function.
- [ ] **Step 3:** Extend `MemoryQuality` with the capture-rate case; run the old engine on the real set from `~/Documents/collie-memory-eval/` (outside git) and print the baseline numbers. Record **only the numbers** in the spec's results section, never the cases.
- [ ] **Step 4:** Run `MemoryGateTests|MemoryQuality`; commit.

### Task 4: The saving rule, "guardei", and search-before-save

**Files:**
- Modify: `Sources/CollieDaemonKit/CollieOrientation.swift` (line near 133: the memory line), the `memory.save` handler in `MemoryCommands.swift` (the reply), the Cursor plugin text that carries the orientation if it has its own copy.
- Test: the orientation tests (byte-identity goldens) and a `memory.save` reply test.

**Interfaces:**
- Produces: orientation text with the intent rule (pt/en, tight and full variants), the instruction "search before saving; supersede on conflict", and `memory.save` replying `guardei: <title>` / `saved: <title>`.

- [ ] **Step 1:** Write the tests: the full and tight orientation contain the rule and stay within the tight budget; a `memory.save` reply starts with the `guardei:`/`saved:` line; the rule appears for `claude`, `codex` and `cursor` presets.
- [ ] **Step 2:** Run to see failures.
- [ ] **Step 3:** Write the rule (intent, not phrases: a decision, preference, constraint or "not like that" that should outlive the session; not task-local, not code-visible) and the reply line. Update the byte-identity golden for `context.budget` off in this task only.
- [ ] **Step 4:** Run the orientation and memory command suites; commit.

### Task 5: Safety-net pass that proposes what the agent did not save

**Files:**
- Create: `Sources/CollieDaemonKit/Memory/SessionSweep.swift`, `Tests/CollieDaemonKitTests/SessionSweepTests.swift`.
- Modify: the Claude Stop/session-end hook path (enqueue only), `MemoryLearning.swift` (reuse its extraction and the curator), the digest and card surfaces for proposals.

**Interfaces:**
- Consumes: `MemoryLearning` extraction, the existing secret hiding (`P2`), `undoDigest`.
- Produces: `SessionSweep.enqueue(session:transcript:)` (called by the hook, returns at once) and `SessionSweep.run() async -> [Proposal]` (daemon side); proposals appear in the digest as proposals, never as saved memories.

- [ ] **Step 1:** Write tests with a fake transcript: it yields a proposal for a stated decision with no matching saved memory; it yields none when the agent already saved it; a secret in the transcript never appears in a proposal; `enqueue` does no work inline (asserted with an injected queue spy).
- [ ] **Step 2:** Run to see failures; implement; the job runs off the hook and tolerates a curator timeout (the proposal is dropped, not retried in the hook).
- [ ] **Step 3:** Run `SessionSweep|MemoryLearning|MemoryDigest`; commit.

### Task 6: `links[]` and `quando` on save, and the graph edges

**Files:**
- Modify: `Sources/CollieProtocol/Commands.swift` (`memory.save` args), the save handler, `MemoryStore`/the `.md` front matter writer (additive keys), `Sources/CollieDaemonKit/MemoryEngine/MemoryGraph.swift` and `MemoryLinks.swift` (edge `relacionada`, the `quando` property), the CLI and MCP tool schemas.
- Test: `MemoryEngineGraphTests.swift`, a new `MemoryLinksSaveTests.swift`.

**Interfaces:**
- Produces: `memory.save` accepts `links: [{id, type, reason}]` (`type` ∈ `relacionada|substitui|contradiz|cita`; `reason` ≤ 160 chars) and `quando: String` (≤ 400 chars); `sync` derives edges from them and from ids cited in the text; front matter keys `links` and `quando` are optional.

- [ ] **Step 1:** Write tests: save with links writes front matter and `sync` produces the edges; `sync` twice yields identical edges; an unknown link id is rejected with a message and nothing is written; an old `.md` without the keys still syncs; `quando` over 400 chars is truncated with a notice.
- [ ] **Step 2:** Run to see failures; implement; keep the file format backward compatible.
- [ ] **Step 3:** Run the graph, links and save suites; commit.

### Task 7: One-time pass over the existing memories

**Files:**
- Modify: `MemoryEngineCommand.swift` (`memory.engine sync` gains `--backfill`), `MemoryLinks.swift`.
- Test: `MemoryEngineGraphTests.swift`.

**Interfaces:**
- Produces: `sync` links, **immediately**, only what is provable: ids cited in the text, shared files (`path`/cited paths) and existing `supersedes` records. Nothing is linked by guess; no proposals pass is built here.

- [ ] **Step 1:** Write tests on a fixture of 6 invented memories: cited id → `cites`; shared path → `about-file` to the same file node; recorded supersession → `supersedes`; two memories with only similar words → no edge.
- [ ] **Step 2:** Run to see failures; implement; the pass is idempotent and does not touch the `.md` files.
- [ ] **Step 3:** Run; commit. Report edges before and after on the real set (numbers only).

### Task 8: Recall follows one hop, matches `quando`, and the code-content trigger

**Files:**
- Modify: `Sources/CollieDaemonKit/MemoryEngine/MemoryRecall.swift`, `MemoryEngineDelivery.swift`, the edit-hook path that feeds the `edit` moment (adds the edit's content as a signal), the per-agent hook adapters.
- Test: `MemoryEngineAcceptanceTests.swift`, `MemoryEngineHookDeliveryTests.swift`, a new `MemoryRecallHopTests.swift`.

**Interfaces:**
- Produces: `recall` with `hop: 1`: a neighbour is delivered only if it passes the same relevance filter; `quando` is an extra own signal (words and the code pattern); the `edit` moment accepts `content`; an agent without edit or failure events yields no trigger error and falls back to `start`/`query`. Limits unchanged: 5 memories, 2 048 bytes, silence without an own signal. Push only high weight (design §10).

- [ ] **Step 1:** Write tests: a neighbour passes via the hop only when relevant; an unrelated neighbour is not delivered; an edit whose content matches a `quando` delivers that memory; the same edit on an agent with no edit event delivers nothing and does not throw; a memory without `quando` behaves as before; total bytes never exceed 2 048.
- [ ] **Step 2:** Run to see failures; implement; every delivery carries the Task 2 stamp with `engine: "new"` and its moment.
- [ ] **Step 3:** Run the three suites; commit. Check the hook latency with Debug internal (`memory.recall` span) that no hook waits on recall.

**What each agent exposes (checked 2026-12-20 in `AgentLaunch`'s hook files and the Cursor spike §11; the table also sits
above the hooks in `MemoryEngineDelivery.swift`):** Claude: prompt (`UserPromptSubmit`), edit and its content
(`PreToolUse` Edit/Write/MultiEdit/NotebookEdit), failure (`PostToolUseFailure`, `PostToolUse` exit code). Cursor: edit
and the whole file's content (`postToolUse` Write, after the write, only with "Memória no Cursor: completa"); no
per-prompt hook (`sessionStart` only), no failure (the spike recorded no failed Shell's payload). Codex: none (`notify`
at a turn's end only). Where the event is missing nothing fires and nothing fails; the agent keeps `start` where it has
a prompt hook and always `query`. **Push weight:** an active decision or feedback at any tier (a provisional one an agent
saved too), or a pitfall that is earned/long-term or whose provenance origin is the app (the owner wrote it); everything else only through `memory_search`/`memory.task`.

### Task 9: Shadow run and the gate report (no switch flipped)

**Files:**
- Create: `scripts/check-memory-gate.sh`.
- Modify: `scripts/check-memory-quality.sh` to print the six criteria through `MemoryGate`.

**Interfaces:**
- Consumes: Task 2 counters, Task 3 `MemoryGate` and baseline, Task 8 recall.

- [ ] **Step 0:** `MemoryGate` still encodes "capture ≥ 2× baseline": change it to capture ≥ 0.85 (comparison at three decimals), update `MemoryGateTests` (0.85 passes, 0.849 fails; the baseline-zero rule goes away) and commit, **before** the report below.
- [ ] **Step 1:** Run the quality executor on the real set with the new engine; run `shadow` on live use for a stretch the owner chooses; print the gate verdict (six criteria with values).
- [ ] **Step 2:** Write the numbers (not the cases) into the spec's results section and commit. **Do not set `mode on`**: the owner decides after reading the verdict.
- [ ] **Step 3:** If a criterion fails, record which, and stop: the dense embedding loop (design §9) is re-opened by the owner, not by this plan.
