# Context layer watch (issue #26), installed bundle, 2026-12-19

Watcher, read only. Sources: the `collie` CLI and MCP of the running daemon only. The support root
(`~/Library/Application Support/Collie`) and `ps` are not readable from this terminal (`Operation not permitted`,
even with the shell sandbox off), so `metrics/context.jsonl`, `results/`, `state/`, `attempts/` sizes and daemon
CPU/RSS are UNKNOWN unless a command exposes them. Not worked around.

Bundle: `/Applications/Collie.app/Contents/Helpers/collied` mtime 2026-12-19 15:58:22, which is BEFORE commit
`3c4a0fda` (ContextEngine, 16:02:49). The installed daemon is most likely `05c634da` (defaults on), without the
`COLLIE_CONTEXT=off` brake. Whatever the watch finds is about that build.

## Rounds

| Round | Time (-03) | What changed |
|---|---|---|
| 1 | 16:05-16:20 | first pass |
| 2 | 16:21-16:25 | no loop, no new work; same bundle (mtime 15:58); stats 21 s; injection counters frozen (see check 18) |
| 3 | 16:31-16:33 | counters moved (+2 531 tokens, coverage 90.3%): check 18 OK; stats 5 s; still no loop, same bundle |
| 4 | 16:40-16:42 | 123 338 tokens / 43 sessions (≈ 2 870), coverage 90.4%, claude candidates 455, codex 0; no loop, same bundle, P2/P3 unchanged. **Stopped**: three rounds (2-4) with nothing new for loop/state/packet/attempts/dream to validate |

## Checks

| # | Check | Expected | Observed (round 1) | Verdict |
|---|---|---|---|---|
| 1 | `context.jsonl` (wraps, injected tokens per preset/model, `result get` after wrap) | readable via CLI/MCP | no CLI/MCP reads it; `memory stats` does not aggregate it; file not readable from a terminal | PROBLEM (P1) |
| 2 | Injected tokens/session, 24h | <= baseline 2 000-6 800 | 116 058 tokens / 43 sessions ≈ 2 700 (claude 42, codex 1) | OK |
| 3 | Coverage 24h | not lower than baseline (24h 95%, 30d 74%) | 89.9% (178/198) | OK (small drop vs 24h baseline, within noise) |
| 4 | Precision 24h | not lower | 8.7% loose (37/426), 386 unresolved; 7d trend 19.3% vs previous 30.2% | UNKNOWN (unresolved dominate; watch) |
| 5 | Loop runs (attempts, AgentState, packet) | active work to inspect | `work status --all`: no active work; last work 2026-12-17 (before install) | UNKNOWN (no loop ran) |
| 6 | `state show` | state or clean "no work" | `no active work in this terminal` | OK |
| 7 | `check` wrap keeps the TAIL (R1) | summary = newest output + footer | summary ends with newest lines, footer `… full: collie result get r-97f1467e` | OK |
| 8 | Wrapped `check`: rest reachable via `result get` | full layer pageable | raw output 155 KB on ONE line (0 `\n`); `--layer full` = tail 6 KB, `--lines 1:1` = head 6 KB, `--lines 2:2` = "has 1 lines": ~143 KB unreachable | PROBLEM (P2) |
| 9 | `check --lines N` | N lines | `--lines 40` and `--lines 2000` give the same 6 KB; the stream has no newlines, so `lines` means nothing; header `… 0 lines omitted` while 149 KB were cut | PROBLEM (P3) |
| 10 | `result get` unknown ref | `not found`, no leak | `collie: result not found` | OK |
| 11 | `memory dream --dryRun` | gate numbers | gate FAILED: 0 days, 0 attempts, 0 works, 0 failures; switch on; 6 s | OK (correct, no data yet) |
| 12 | `memory dream --dry-run` (as help text writes it) | accepted | `unknown flag --dry-run; memory dream takes --dryRun` | PROBLEM (P4) |
| 13 | `memory stats --since 24h` latency | < 30 s timeout | 1st call `timed out waiting for daemon` (30 s); then 26 s and 23 s | PROBLEM (P5) |
| 14 | Codex/Cursor candidates > 0 | > 0 (weak-agent goal) | codex 1 session, 0 candidates, 0 start injection; no cursor session in 24h | UNKNOWN (sample 1) |
| 15 | `contextRotation` events | counted somewhere | emitted to memory events (`ContextAdvice.swift:107`) but `memory stats` has no field for them | PROBLEM (P1) |
| 16 | Daemon CPU/RSS, dir growth, daemon log | measured | not readable from a terminal (ps empty, support root denied) | UNKNOWN |
| 18 | Injection counters move with live sessions | 13 active Claude terminals → new prompts/injections | 24h window moved 13.5 min, curator +3 runs, +4 provisional memories, but `injectedTokens` 116 058, sessions 43, prompts 198, coverage 89.9% byte-identical | OK (round 3: +2 531 tokens, prompts up, coverage 90.3%; agents were just quiet) |
| 17 | MCP text still says per-project switch | D9: no `collie-work.json` key | `state_show` description: "Needs context.state in collie-work.json" | PROBLEM (P6) |

## Problems

1. **P1, context metrics have no reader (major for this rollout).** `ContextMetrics.record` writes
   `<root>/metrics/context.jsonl` and `ContextAdvice` emits `contextRotation`, but nothing in the CLI/MCP reads either:
   `collie --json memory stats --since 24h` has `cost.injectedTokens` (total) and no `context`/`wraps`/`rotation`
   key. An agent or watcher cannot check wraps, `result get` after wrap, per-channel/agent/model tokens or rotations,
   which is what the baseline "Lacunas" table said M1/M2 would add. Fix: a `context` block in `memory stats`
   (wraps by source, bytes in/out, `result.get` hits per ref within N min of the wrap, injected per channel x agent x
   model, rotations by reason), or `collie context stats`.
2. **P2, one-line outputs make the stored full layer unreachable (major, breaks "nothing is lost").** Evidence:
   `collie --json check "Collie Main" --lines 2000` → `output` 155 177 B, 0 newlines. Text call wrapped to
   `r-97f1467e`. `collie result get r-97f1467e --layer full` → 6 001 B (tail + "… 1 lines in all; use --lines a:b");
   `--lines 1:1` → head 6 001 B "… cut; ask fewer lines"; `--lines 2:2` → "(the result has 1 lines)". The middle
   ~143 KB is stored but no call returns it; the hint "ask fewer lines" cannot help with one line. Fix: `fullLayer`
   pages by bytes when a line exceeds the cap (`--bytes a:b` or soft-wrap long lines into ~200 B pseudo-lines when
   building layers), and the index layer should then list offsets.
3. **P3, `check` stream lost its newlines (major for weak agents, maybe pre-existing).** `check --lines 40` and
   `--lines 2000` return the same text; summary begins `… 0 lines omitted` though ~149 KB were dropped. Spinner frames
   (`✻ Wandering…✶✳✢ 20· Wandering…`) and box-drawing table borders fill much of the 6 KB budget. Fix: keep `\n`/CR
   as line breaks in the PTY stream for `check`, count omitted bytes when there are no lines, drop spinner/redraw
   frames before the budget is applied (or default to `--screen`-like rendering for summaries).
4. **P4, `memory dream` help and flag disagree (minor).** Help: "--dry-run prints the data gate"; parser accepts
   only `--dryRun`. Fix: accept both (kebab alias) or fix the help.
5. **P5, `memory stats` near the 30 s timeout (minor-major).** 24h window: timeout once, then 26 s and 23 s. The
   baseline saw the 30d call time out once. With the context layer adding work on every response, watch this. Fix:
   cache/aggregate incrementally, or raise the client timeout for read-only stats.
6. **P6, stale per-project wording after D9 (minor).** MCP `state_show`: "Needs context.state in collie-work.json".
   Collie Main already flagged `CollieProtocol/Commands.swift:507/:515`; still in this bundle.

## Improvements

- **Context block in `memory stats`** (see P1): the only way to compare with the baseline on numbers, not by hand. M.
- **Byte paging for `result get`** (P2): small change in `fullLayer`; makes every wrapped one-liner (minified JSON,
  PTY stream) recoverable. S.
- **Strip TUI noise before wrapping `check`** (P3): spinners and redraws are tokens with no content; filtering them
  likely halves `check` cost for every agent. S-M.
- **Show the bundle commit in `collie`** (`--version` still missing, baseline noted it): the watch had to guess the
  build from file mtimes. S.

## Before / after (baseline 2026-12-18 vs this watch)

| Metric | Baseline | Now (24h, round 1) | Note |
|---|---|---|---|
| Coverage | 24h 95.0% · 30d 74.4% | 24h 89.9% → 90.4% | |
| Injected tokens/session | ≈ 2 000-6 800 (24h ≈ 2 100) | ≈ 2 700 → 2 870 (123 338 / 43, round 4) | not lower yet; most sessions began before install |
| Loop first try / attempts | 77.8% / ≈ 1.3 (18 tasks, Nov) | no loop run since install | UNKNOWN |
| Repeat errors | 30d 1/18 · 14d 1/8 | 24h 0/1 | |
| Codex/Cursor candidates | 0 | codex 0 (1 session) | unchanged |
| Precision (loose) | 24h 115.9% (edge) · 7d 23.3% | 24h 8.7% | 386/426 unresolved |
| Wraps / `result get` after wrap | not measured | not readable (P1) | |

## Verdict at stop (16:42)

- Validated live: memory injection (in baseline range), `check` wrap keeps the tail, ref store and paddock scoping,
  dream dry-run gate (correct "not ready").
- Not validated, no data: AgentState in the loop, packet prompt, failure reason carried to the next attempt, attempts
  log, rotation, budget drops, wraps/`result get` rates (P1: no reader). Needs a real `collie work run` on this bundle
  and a reader for `context.jsonl`.
- Bundle predates `3c4a0fda`: rerun this watch after the next install, with one loop run (≥ 3 tasks, one meant to
  fail once) to exercise state, packet and attempts.
- Top fixes: P2 (byte paging, nothing is lost), P1 (metrics reader), P3 (`check` newlines and spinner noise).
