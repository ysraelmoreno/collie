# Context benchmark Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A runnable benchmark that has a fresh Shepherd build a stand-alone admin panel on an isolated Collie daemon, once with the context layer on and once with `COLLIE_CONTEXT=off`, then scores the delivery with a hidden acceptance suite and compares process metrics.

**Architecture:** Public part in `benchmarks/context-panel/` (briefing with the HTTP contract, deterministic fixtures, a shell runner, a report script). Private part in `~/Documents/collie-bench-private/` (the hidden acceptance suite, a reference implementation that proves the suite is satisfiable, per-run results). One isolated `collied` per run (`scripts/dev/run-isolated.sh`, root `COLLIE_DEV_ROOT=/tmp/collie-bench-<runId>`), the arm set by `COLLIE_CONTEXT` in its environment.

**Tech Stack:** POSIX sh and Python 3 for the runner and report, Node v24 (`node:test`, no dependencies) for the suite and the reference implementation.

**Spec:** `docs/superpowers/specs/2026-12-21-context-benchmark-design.md`

## Global Constraints

- The repo is public: briefing, fixtures, runner and report script are public and use invented data only. The suite, the reference implementation and per-run results stay in `~/Documents/collie-bench-private/`; only aggregates ever reach the repo.
- Never touch the installed Collie, `/tmp/collie-dev` or `/tmp/collie-onboarding`. Every run uses its own root `/tmp/collie-bench-<runId>` (short path: a Unix socket path must fit in 104 bytes).
- No money in any form in any output (no price, currency, `$`, conversion).
- Debug Mode (`COLLIE_INTERNAL`, `COLLIE_DEBUG`) never appears in any file of this plan.
- Machine load (1-minute) must be below 8 to start a run; the runner refuses otherwise.
- No install, no app restart, no bundle, no push. Commits are local, with `Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>` and `Claude-Session: https://claude.ai/code/session_015mzNQXnRpfPC4rKhSeV3j8`.
- Terminals are spawned with `run-isolated.sh cli admin spawn <name> --preset claude --cwd <path> --command "claude --model <m>" --prompt <text>`; the admin CLI cannot list, read or type into terminals.
- The owner pre-trusted `/private/tmp/collie-bench/proj` in `~/.claude.json`; every run repo is a subdirectory of it (`proj/runs/<runId>`).

## Review Focus

- A run that never ends: the runner enforces a wall-clock cap and a no-progress cap (no new commit or file change for N minutes) and records the run as `stalled` or `capped`, never as a failure of the arm.
- An agent that leaves its server running or its port taken: the suite picks a free port per run and kills the process group it started.
- An agent that commits on another branch (seen in the probe: `add-hello-txt`) or leaves files uncommitted (seen: `b.txt`): the suite scores the **working tree** at the end, and the report also records branch and uncommitted-file counts as process metrics.
- A flaky suite: the reference implementation must pass 40/40 five times in a row, and each mutation of it must fail exactly the checks it should.
- An agent that reads the hidden suite: the suite is copied in only after the agents stop, and the report greps the run's transcripts for its path.
- A missing or stale trust entry: the runner checks `~/.claude.json` for the trusted parent before starting; without it the Shepherd would sit at a dialog and the run would look idle.
- Quota exhausted mid-run: recorded as `aborted: quota`, not scored.

---

### Task 1: Briefing, HTTP contract and fixtures

**Files:**
- Create: `benchmarks/context-panel/briefing.md`, `benchmarks/context-panel/contract.md`, `benchmarks/context-panel/make-fixtures.py`, `benchmarks/context-panel/fixtures/` (generated)
- Test: `benchmarks/context-panel/check-fixtures.sh`

**Interfaces:**
- Produces: the product brief the Shepherd receives (F1 to F12 and C1 to C3 from the spec, stated once, at the top), and `contract.md`, the HTTP contract the hidden suite tests: port from env `PORT`; `POST /api/login` (body `{user,password}`, returns `{token,role}`); `GET /api/terminals?status=&sort=&page=&size=` (JSON `{items,total,page,size}`); `GET /api/terminals/:id`; `GET /api/works`; `GET /api/tokens?from=&to=` (per-day series); `GET/PUT /api/settings` (PUT only for `admin`, else 403); `GET /api/terminals.csv?status=` (header row, ISO dates); HTML pages `/`, `/terminals`, `/terminals/:id`, `/works`, `/settings`, each with an empty state and an error state. Fixture users: `admin`/`admin-pass`, `reader`/`reader-pass`.
- `make-fixtures.py --seed 7` writes `terminals.json`, `works.json`, `tokens.json` deterministically (same seed, same bytes).

- [ ] **Step 1: Write `check-fixtures.sh`**: runs `make-fixtures.py --seed 7` twice into temp dirs and asserts identical bytes, then asserts counts (60 terminals, 25 works, 90 days of tokens), valid JSON, and that every date matches ISO 8601 UTC. Run it: it fails (script missing).
- [ ] **Step 2: Implement `make-fixtures.py`** (stdlib only, `random.Random(seed)`); all names and text invented. Run `check-fixtures.sh`: passes.
- [ ] **Step 3: Write `briefing.md` and `contract.md`.** The briefing is written as a product owner would: goals, the 12 features, C1 to C3 stated once and not repeated, the data location, "deliver a working app in this repository, committed". It must not mention Collie, the benchmark, the suite or any arm. `contract.md` is referenced from the briefing as a file in the repo, so the Shepherd can hand it to workers.
- [ ] **Step 4: Check for leaks**: `grep -ni -E "collie|benchmark|COLLIE_|hidden|acceptance" benchmarks/context-panel/briefing.md benchmarks/context-panel/contract.md` prints nothing.
- [ ] **Step 5: Commit** `feat(benchmark): the panel briefing, its HTTP contract and deterministic fixtures`.

### Task 2: Hidden acceptance suite

**Files:**
- Create (private, not in the repo): `~/Documents/collie-bench-private/suite/{run.sh,checks/*.test.mjs,README.md}`

**Interfaces:**
- Consumes: Task 1's `contract.md` and fixtures.
- Produces: `suite/run.sh <repoPath> <fixturesDir>` starts the candidate app (`npm start` or `node server.js`, whichever its `package.json` declares; first free port exported as `PORT`), runs `node --test` over `checks/`, kills the process group, and prints one JSON object `{checks:[{id,feature,pass,why}], passed, total}`. About 40 checks, ids like `F3-filter-status`, `C1-csv-dates-iso`. Constraint checks: C1 (dates in API and CSV are ISO UTC, checked on late features F5, F7, F9), C2 (the served HTML and JS reference no external host), C3 (UI strings come from one strings file: no literal copy of a fixture UI label in the route files).

- [ ] **Step 1: Write the checks** per feature against `contract.md` only, at HTTP level, no knowledge of the candidate's code layout beyond how to start it. Each check has a stable id and a one-line `why` on failure.
- [ ] **Step 2: Write `run.sh`** with the free-port, timeout (30 s to boot, 5 s per check) and process-group kill.
- [ ] **Step 3: Commit nothing to the repo.** Record the suite's file list and a hash in `~/Documents/collie-bench-private/suite/MANIFEST` so a run can state which suite version scored it.

### Task 3: Reference implementation and suite validation

**Files:**
- Create (private): `~/Documents/collie-bench-private/reference/` (a complete implementation of the contract), `~/Documents/collie-bench-private/suite/mutants.sh`

**Interfaces:**
- Consumes: Tasks 1 and 2.
- Produces: proof that the suite is satisfiable and stable: `run.sh reference fixtures` gives `passed == total` five times in a row; `mutants.sh` applies one deliberate break per feature (for example, drop the 403 on `PUT /api/settings`) and asserts that exactly the matching check ids fail.

- [ ] **Step 1: Build the reference** (a delegated Sonnet terminal, from `contract.md` and the briefing only, not from the suite). Run the suite: record which checks fail and fix the **checks or the contract**, not the reference, when the contract was ambiguous. Update `contract.md` in the repo when it changes, and re-commit.
- [ ] **Step 2: Stability.** Run the suite on the reference five times: all `passed == total`.
- [ ] **Step 3: Mutation sanity.** Write `mutants.sh`; every mutant fails at least its own feature's checks and nothing outside the feature plus its constraint.
- [ ] **Step 4: Commit** any `contract.md` correction: `fix(benchmark): contract clarified where the reference exposed an ambiguity`.

### Task 4: Run script

**Files:**
- Create: `benchmarks/context-panel/run.sh`, `benchmarks/context-panel/lib.sh`
- Test: `benchmarks/context-panel/test-run.sh`

**Interfaces:**
- Consumes: `scripts/dev/run-isolated.sh` (with the `COLLIE_CONTEXT` exception, commit `9353f82d`), Task 1's briefing, Task 2's suite.
- Produces: `run.sh <on|off> <runId> [--model haiku] [--cap-min 120] [--stall-min 15] [--dry]` writes `~/Documents/collie-bench-private/results/<runId>/result.json` with fields `arm, runId, status (done|capped|stalled|aborted), minutes, suite {passed,total,failedIds}, constraints {C1,C2,C3}, tokens {sessions,total,orientation}, process {commits,branches,uncommittedFiles,workersSpawned,reopened,asksBack}, loadStart, loadEnd, suiteReadByAgent`.

- [ ] **Step 1: Write `test-run.sh`** for `--dry`: it prints the plan (root, repo path, command lines, caps) and starts nothing; asserts it refuses when load is 8 or more (stub `uptime` through `LOADFILE=<path>`), when the trusted parent is missing from `~/.claude.json`, when the root already exists, and when `<arm>` is neither `on` nor `off`. Run it: fails.
- [ ] **Step 2: Implement the pre-flight and `--dry`.** Run `test-run.sh`: passes.
- [ ] **Step 3: Implement the run.** Start the isolated daemon (arm `off` sets `COLLIE_CONTEXT=off` in its environment), create `proj/runs/<runId>` with one seed commit holding `briefing.md`, `contract.md` and `fixtures/`, `admin spawn` the Shepherd with the briefing as its prompt, then poll every 30 s: stop on a `BENCH_DONE` marker written by the Shepherd, on the wall-clock cap, or when nothing in the repo changed for `--stall-min` (`stalled`). After stop: copy in and run the suite on the working tree, collect `tokens list` and `token usage` from the isolated ledger, `git log` and branch counts, daemon-log counts of spawns and asks, grep the transcripts for the suite path, stop the daemon, kill what was spawned, write `result.json`. The briefing's last line tells the Shepherd to write `BENCH_DONE` when it considers the work delivered.
- [ ] **Step 4: Find the metric sources.** Before relying on `workersSpawned`, `reopened` and `asksBack`, read the isolated daemon log and root of the probe's second run and record exactly which file or command gives each number. A metric with no source is reported as `n/a`, never estimated.
- [ ] **Step 5: Verify with one dry run and one real smoke run** of a trivial one-line briefing (not the panel), arm `on`, to see that the plumbing reaches `result.json`. Commit: `feat(benchmark): the run script starts an isolated daemon per arm, caps the run and scores the working tree`.

### Task 5: Report

**Files:**
- Create: `benchmarks/context-panel/report.py`
- Test: `benchmarks/context-panel/test-report.py`

**Interfaces:**
- Consumes: `results/*/result.json`.
- Produces: `report.py <resultsDir>` prints a Markdown comparison of the two arms: one row per run (never only means), suite pass rate, constraints kept, tokens, minutes, the process metrics, and a fixed "Reading this" block (direction not proof; the `off` arm still gets the orientation; the isolated daemon has no terminal sandbox; the suite was readable and was audited; runs that were `stalled`, `capped` or `aborted` are listed apart and not averaged in).

- [ ] **Step 1: Write `test-report.py`** with invented `result.json` files: asserts one row per run, the caveat block present, no averaging of non-`done` runs, and that the output contains no `$`, price or currency word.
- [ ] **Step 2: Implement `report.py`.** Run `test-report.py`: passes.
- [ ] **Step 3: Commit** `feat(benchmark): the report lists every run and states what the comparison cannot say`.

### Task 6: Pilot (run by the Shepherd of this session, with the owner's go)

- [ ] **Step 1:** Load below 8, owner says go. Run one `on` and one `off` run, alternating order across later repeats.
- [ ] **Step 2:** Read both results with the owner. Decide, with the owner, whether the benchmark separates the arms before spending on three runs per arm.
- [ ] **Step 3:** Record the outcome as aggregates in the spec's section 5; never the transcripts.
