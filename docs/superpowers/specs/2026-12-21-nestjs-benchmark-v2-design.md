# NestJS benchmark v2: a larger job with a requirement change

Date: 2026-12-21. Status: draft for the owner's approval. Builds on `2026-12-21-nestjs-benchmark-design.md`.

## Why a v2

Round 1 (Tasklane, 6 modules, 199 hidden checks, Sonnet, n=1 per arm) gave:

| arm | suite | time | tokens (transcripts) |
|---|---|---|---|
| C, one terminal (nest-c3) | 199/199 | 6.1 min | 1.23 M |
| S2, Shepherd with up to 6 summoned terminals (nest-s2) | 199/199 | 9.0 min | 10.11 M |

S2 reached real parallelism (6 helpers alive at once, 7 merges, 0 conflicts) and still did not beat one terminal: the job fits in one session, so the fixed cost of a team (orientation, contract and code reading per terminal, interface commit, integration) is larger than what parallelism saves. The owner's hypothesis is about the case where one terminal's context is the limit. v1 never reached that case. v2 is built to reach it, or to show that it does not.

## Hypothesis (owner's, to validate or refute)

A Shepherd that delegates with specific context and smaller scopes beats a single terminal on quality and cost on a job big enough, and changing enough, to strain one context. We report the result whatever it is.

Pre-registered reading (fixed now, before any v2 run):
- Quality: the hidden suite pass count, regression checks of phase 1 included, plus the static measures.
- Time: wall minutes per phase and in total.
- Cost: tokens summed over all sessions of the run, from the transcripts, the same way for every arm.
- "Supported" = S has quality at least equal to C **and** either total time at most 0.6 x C **or** total tokens at most C. "Refuted" = C is equal or better on quality, time and tokens. Anything else = "mixed", reported with the numbers, no new verdict invented.

## The job

Same product, Tasklane, same starting point, two phases in the same repository.

**Phase 1 (v1.1): the existing six modules plus four new ones.** Contract `contract.md` gets four new sections, written the same way as the old ones (routes, shapes, status codes, order of checks, check ids):
- `labels`: per-project labels; attach and detach on tasks; filter tasks by label.
- `notifications`: created on task assignment, on a comment on a task you own or are assigned to, and on a mention (`@email`) in a comment; list, mark read, count unread.
- `audit`: every write on every module records who, what, when and the before/after of the changed fields; admin-only paged read with filters.
- `search`: one endpoint over projects, tasks and comments with the same visibility rules as the module endpoints.
Target: about 10 modules, about 70 behaviours more than v1, about 300 hidden checks in total, and cross-module dependencies on purpose (audit and notifications hook into every write; search reads three modules).

**Phase 2 (the change request): multi-tenancy.** Delivered after phase 1 is declared done (see Delivery). Contract becomes v2:
- New `organizations` module. Every user, project, task, comment, label, notification and audit entry belongs to one organization.
- Roles become per organization: `owner`, `admin`, `member`. Today's `admin` maps to `admin`; the first user of an organization is `owner`.
- Login takes an organization slug; the token carries it. Every endpoint is scoped to the token's organization. Reading or writing another organization's resource answers 404, never 403. Reports, search, audit and notification lists are per organization.
- Compatibility: the seed creates one default organization, so every phase-1 check still applies unchanged to it (these are the regression checks). New checks cover isolation, the new role, org-level reports and a user in two organizations.
Target: about 80 new checks, and every module's code and tests change. This is the part a single context must hold and rewrite end to end, and the part a Shepherd can fan out per module against one shared interface.

## Delivery of phase 2, per arm

The change request is a short message, identical for every arm, handed over only after the arm's phase 1 is committed and its `BENCH_DONE` exists.
- C: the same Claude session gets the message (`claude --continue`-style or an injected prompt; the builder checks which one the CLI really supports and records it). The context that built phase 1 is still there, which is the realistic case and the harder one for a single terminal.
- S (and A if run): the Shepherd gets it as a typed `collie ask` from the harness. Collie's memory, the per-work handoff and the helpers' own sessions are what carry phase 1 forward; the Shepherd may reuse or re-summon helpers (cap 6 alive at once, 12 in total).
Phase 2 is timed from the moment the message is delivered to the moment `BENCH_DONE2` exists.

## What is measured

Per phase and total: hidden suite by group (phase-1 checks, new-module checks, tenancy checks, regression of phase 1 after phase 2), tsc, eslint, the agent's own tests and coverage, complexity, boundaries, constraints C1 and C2, wall minutes, tokens (transcripts of every session of the run, ledger beside), and for S: helpers summoned, peak concurrent, merges and conflicts, typed asks. Also record: whether the single session compacted or restarted its context (count of compaction events in its transcript), since that is the mechanism the hypothesis is about.

## Arms and first round

C and S, Sonnet, one run each, machine quiet (load under 4 before each start, each run on its own, C and S back to back on the same day). A (the loop) is not part of round 1: it was shown to serialize and it is not the delegation the owner wants measured. Repeat to n=3 only if the first round is "mixed".

## Parts to build

1. Contract: v1.1 sections (labels, notifications, audit, search) and the v2 delta, with ambiguities listed in a section "Not specified" and decided by the main agent, as in v1.
2. Reference solution for phase 1 and phase 2 (private, never in the repo) passing every check, to prove the contract is satisfiable and to calibrate time.
3. Hidden suite: extend the runner with the new modules (about 100 checks), the tenancy checks (about 80) and a regression group; mutation-test the new checks like v1 (target: at least 90% of mutants caught, survivors listed with a reason).
4. Seed: unchanged toolchain; briefing gets a phase-1 text and a separate phase-2 text; contract file for phase 1 is v1.1, replaced by v2 at delivery.
5. Tooling: two-phase run in `run.sh` (target `nestjs-v2`), result.json with per-phase fields, report-nest.py with per-phase columns, the change message delivery for C and for S, compaction count for the single session.
6. Preflight and dry runs for both arms, byte-pinned like round 1.

## Risks and how they are handled

- A single terminal may still win: possible and acceptable; that is a result. The design only guarantees the job is big enough to give the hypothesis a fair chance.
- Time of six parallel `claude` processes on this machine: load rose to 11 in S2. Mitigation: quiet machine before each start, load recorded start and end, and the reading of time is flagged if the load at the end is above 8.
- The reference solution and the suite are written by agents from the contract; ambiguities are decided by the main agent (not by the builders) and recorded in one file, the same for both arms.
- Cost: a v2 run is several times a v1 run in tokens. Round 1 is two runs.
- No money values anywhere in the report, only tokens and minutes.

## Out of scope

Blind quality judge, arm B (brake off), n above 1 in round 1, any push or release.
