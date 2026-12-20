# Debug Mode design (issue #27)

Source of truth: https://github.com/ysraelmoreno/collie/issues/27 (copied 2026-12-19). Owner chose approach A (in-daemon probes + ring buffers).


Add a **Debug Mode** to Collie's dev builds: one place to watch the engines work, trace why something behaved the way it did, and see what each part costs in CPU and memory. Today we debug by reading logs we do not have, running ad-hoc `ps`, and guessing from `collie events` and `memory stats`. When a loop stalls, a daemon call times out under load, or a context engine does something odd, there is no single view that shows the cause.

It is a **developer tool**: off in release builds, opt-in in dev builds, read-only by default, and it never changes what the engines do.

## Why now

- The context layer (#26) added several engines (output envelope, state, task packet, rotation, dreaming). Verifying them in real use needed a watcher terminal that could not read the daemon's metrics, `ps`, or logs (`Operation not permitted`).
- Under load (four builds at once) the daemon answered `summon`/`ask` with `timed out waiting for daemon`, and nothing told us where the time went.
- `metrics/context.jsonl` is written but has no reader; `contextRotation` events are emitted but not counted anywhere.
- The daemon has no structured logging: `os.Logger` appears in four app files and nowhere in `collied`.

## Goals

1. See the engines run: commands in flight, the loop's attempt machine, session lifecycle, memory injection, context wraps, rotation, consolidation and dreaming.
2. Trace one thing end to end: a command, an attempt, a terminal, a memory injection, from request to result, with timings.
3. Measure cost: CPU, resident memory, threads, file descriptors and disk growth per process and per subsystem; queue depths; slow commands.
4. Keep it cheap: sampling and ring buffers in memory, nothing written unless asked.
5. Make it reproducible: export a bundle (snapshot + recent trace) that can be attached to a bug.

## Non-goals

- Not a production telemetry or analytics system. Nothing leaves the machine.
- Not a profiler replacement. It points at the subsystem; Instruments does the deep dive.
- ~~No agent-facing surface: agents never see or call debug commands.~~ Superseded by the owner (2026-12-19): agents read, record and export Debug Mode in internal builds, see [Debug Mode for agents (internal)](#debug-mode-for-agents-internal).

## Anti-goals (this would be a failure even if it works)

- Debug Mode slows the daemon enough to change the behavior being debugged.
- Debug data leaks prompts, memory text, tokens, or file contents into logs or exports without being redacted.
- A release build ships the debug surface enabled or reachable.

## Proposed structure

```mermaid
flowchart LR
  subgraph Daemon["collied (dev build, DEBUG or COLLIE_DEBUG=1)"]
    direction TB
    CR["CommandRouter"] --> PROBE
    WL["WorkLoop / AttemptMachine"] --> PROBE
    SES["Sessions / PTY / rotation"] --> PROBE
    MEM["Memory, consolidation, dreaming"] --> PROBE
    CTX["Context engines<br/>wrap, state, packet"] --> PROBE
    PROBE["Probes<br/>(spans, counters, gauges)"] --> RING["Ring buffers<br/>(bounded, in memory)"]
    SAMP["Sampler (1 Hz)<br/>CPU, RSS, threads, fds,<br/>queue depths"] --> RING
    RING --> DBG["debug.* commands<br/>(admin only, read only)"]
    RING --> OSL["os.Logger + signposts<br/>(Instruments)"]
  end
  DBG --> PANEL["Debug panel in the app<br/>(dev builds only)"]
  DBG --> CLI["collie debug ..."]
  DBG --> EXP["Export bundle<br/>(redacted .zip)"]
  OSL --> INS["Instruments"]
```

### Layers

| Layer | What | Notes |
|---|---|---|
| **Probes** | Spans around commands, attempts, hooks, curator jobs; counters (wraps, rotations, memory injections); gauges (queue depth, terminals, results stored). | A span is `start, end, name, parent, fields`. Behind one cheap check; compiled to nothing in release. |
| **Sampler** | Once per second: daemon CPU %, resident memory, threads, open file descriptors, child processes (terminals) by terminal id, disk size of `results/`, `state/`, `attempts/`, `metrics/`, `memory/`. | Needs the right to read the support root and process info: grant it to the daemon, not to terminals. |
| **Ring buffers** | Last N spans, last N events, last M samples. Bounded by count and bytes. | Nothing on disk unless `debug.record` is on. |
| **Surface** | `collie debug` (CLI), an app Debug panel, optional `os_signpost` for Instruments. | Admin token only, same gate as other app-only commands. |
| **Export** | One redacted archive: build info, switches and env, last samples, last spans, config, versions. | Redaction rules below. |

### Views (the panel and the CLI show the same data)

1. **Overview:** daemon CPU / RSS / threads / fds sparkline, terminals count, queue depths, slowest commands in the last minute.
2. **Commands:** a live table: command, caller (terminal or app), duration, bytes in/out, result (ok, wrapped, error). Click to open the span tree.
3. **Loop:** per work, the attempt machine: phase, attempt number, prompt size, packet sections used, state size, rotation checks and outcomes, check results and durations.
4. **Sessions:** per terminal: preset, model, uptime, turns, tool calls, PTY bytes, context size, last rotation advice.
5. **Memory and context:** injection per session (tokens, budget drops), wraps and `result get` follow-ups, result store size and evictions, dreaming gate status.
6. **Resources:** CPU and memory per subsystem and per child process, disk growth, with the threshold that triggered a warning.
7. **Trace:** the span tree for one command or attempt, with a timeline.

### CLI sketch

```
collie debug status                  # on/off, ring sizes, sampler rate
collie debug top [--by cpu|mem|time] # live process and subsystem table
collie debug spans [--since 5m] [--name loop.*] [--slow 500ms]
collie debug trace <span-id>         # one span tree
collie debug samples [--since 10m]   # CPU/RSS/threads/fds series
collie debug record on|off [--to file]
collie debug export [--redact] [--out path]
```

## Security and privacy

- **Dev only:** the whole surface is compiled in under `#if DEBUG`, or enabled only when `collied` starts with `COLLIE_DEBUG=1` in a build flagged as dev. A release bundle never answers `debug.*`.
- **Admin or any terminal (internal builds):** the user's admin token keeps its peer check (never from inside a terminal); a terminal calls with its own token. A terminal's `--out` is only a new file name in the daemon's debug folder. See [Debug Mode for agents (internal)](#debug-mode-for-agents-internal).
- **Redaction by default:** spans carry sizes, ids and names, not text. Prompts, memory bodies, file contents, tokens and environment values are never recorded; the export redacts paths under the home folder and drops `COLLIE_TOKEN`-like values.
- **Read-only:** no debug command changes engine behavior. A separate, explicit `debug.inject` (force a rotation, drop a ref) is out of scope here.

## Performance budget

- Probes cost one branch when off, and under 5 µs per span when on.
- The sampler must stay under 1% of one core.
- Ring buffers are capped (default 2 MB total); a full buffer drops the oldest entries and counts the drops.
- A test must prove that turning Debug Mode on does not change command results (byte-identical answers).

## Approaches considered

| Approach | Trade-off | Verdict |
|---|---|---|
| **A. In-daemon probes + ring buffers, surfaced by `debug.*`, app panel and CLI** | One source of truth, works headless and in the app, small overhead, we control redaction. Needs probe points in each engine. | **Recommended** |
| B. Only `os.Logger` + signposts, use Console and Instruments | Zero new surface, great for deep dives. No in-app view, no export, hard for agents and CI to read. | Keep as a complement (the OSLog sink in A) |
| C. A separate sidecar process that attaches to `collied` | Zero overhead in the daemon, can survive a crash. Needs process access rights, duplicates state, much more to build. | Later, if the in-daemon cost is too high |

## Rollout plan

1. **Probes and ring buffers:** span API, counters, gauges, one place that holds them; wire `CommandRouter`, `WorkLoop`/`AttemptMachine`, sessions and the context engines. Tests prove the answers are unchanged.
2. **Sampler:** CPU, RSS, threads, fds, child processes, directory sizes; the right grants for the daemon.
3. **Surface:** `debug.*` commands and `collie debug` CLI; admin gate; `COLLIE_DEBUG` and `#if DEBUG`.
4. **Panel:** the app's Debug panel (dev builds), with Overview, Commands, Loop, Sessions, Memory and context, Resources, Trace.
5. **Export and OSLog sink:** the redacted bundle; `os.Logger` plus signposts for Instruments.
6. **Use it:** re-run the context-layer watch with it, and fix whatever it exposes first (the `memory stats` latency near the 30 s timeout is the first suspect).

## Acceptance criteria

- With Debug Mode on, I can answer "why was this command slow?" and "what did the loop do in attempt 2?" without reading source.
- CPU, resident memory, threads and fds of `collied` and each terminal's process tree are visible live and exportable.
- Wraps, rotations, memory injections and dreaming status are countable (closes the "no reader for `context.jsonl`" gap).
- Turning it on or off does not change any command result; overhead stays inside the budget above.
- A release bundle has no `debug.*` surface; a test asserts it.
- The export contains no prompt text, memory text, tokens or home-folder paths.

## Open questions

1. Is a panel in the app required for v1, or is the CLI plus export enough to start?
2. Which resource numbers matter most to you: per terminal, per engine, or the daemon as a whole?
3. Should `collie debug record` write a file that can be replayed later, or is live view plus export enough?

## Debug Mode for agents (internal)

Added 2026-12-19 by the owner's decision: continuous, automated improvement of Collie needs agents to measure it themselves. Everything here exists only in a `COLLIE_INTERNAL` build whose `collied` started with `COLLIE_DEBUG=1`; a distributed build answers `Unknown command` and lists no debug tool.

**Who may call.** Any Collie terminal (watchers included), with its own token, as well as the user. No other admin command changed. A terminal's `--out` (record, export) is a new file name in the daemon's private `debug/` folder: letters, digits, `. _ -`, no path, no leading dot, never over a file or through a link, written 0600. The user may still give an absolute path. Command spans name the calling terminal; a record's header has `startedBy`, an export's `exportedBy` (`admin` or `terminal:<name>`).

**Order to use the tools** (MCP names; the CLI is `collie debug <verb>`):

1. `debug_why`: start here. At most 12 lines: the daemon's bottleneck, the agent's turn wait (reported apart: the agent's time, not the daemon's), the 3 slowest spans, abnormal waits, deep queues, growing RSS or fds. Each item ends with `[<span id>]`.
2. `debug_trace <id>`: open one of those ids as a tree.
3. Only if needed: `debug_spans` (filter by `name`, `since`, `slow`), `debug_top` (processes and subsystems now), `debug_samples` (the 1 Hz series), `debug_status` (on or paused, ring fill and drops).
4. To measure a run: `debug_record start` … `debug_record stop`. To pause the probes: `debug_record off` / `on`.

**The `why` schema** (`--json`, or `json: true` over MCP): `schema: "collie.debug.why"`, `version: 1`, then `windowS`, `spans`, `bottleneck` (`span, id, command, commandId, ms, totalMs, workMs, engine, unbroken`, or null), `slowestCommand` (`name, id, ms`, when there is no bottleneck), `wait` (`span, id, ms, workMs`, or null), `slowest` (≤ 3 × `name, id, ms, agoS`), `waits` (≤ 10 × `kind, name, id, ms`; kind `turn` over 60 s, `gitWait` over 2 s, `shell`), `queues` (`name, value`), `resources` (`rssFrom, rssTo, fdsFrom, fdsTo, growing`, or null). Every key is always present. Fields are only ever added; a change of meaning bumps `version`. The source of truth is the doc comment on `DebugWhy` (CollieCore), pinned by `DebugWhyTests.jsonSchemaIsStable`.

**Limits.** Read answers over the output budget come back as summary + ref, like other large reads (`collie result get <ref>`). One record at a time (a second `start` is a conflict); a record stops at `--max-mb` (default 64, at most 1024) or `--ttl` (default 1 h, at most 24 h). The rings hold about 2 MB (20 000 spans, an hour of samples) and drop the oldest. Everything written is redacted: names, sizes, durations and ids only; never prompt text, file contents, tokens, user names, emails or home paths.

**Export a bundle for a bug.** `collie debug export --out bug-<issue>.jsonl` (or `debug_export` with `out`) writes the rings now, with the build info and the names of the `COLLIE_*` switches, to `<support>/debug/bug-<issue>.jsonl`. Attach that file. A sandboxed agent cannot read the support folder: give the file's path to the user.

**Did my change make Collie slower?** Before the change: `collie debug baseline save before-<topic>` (or `debug_baseline` with `action: save`). It keeps a redacted summary of the last 10 minutes (p95 per command, RSS, fds, the 5 slowest spans) in `<support>/debug/baseline-<name>.json`. After the change and the same workload: `collie debug baseline diff before-<topic>`. The verdict is `slower` when a command's p95 rose by 25 % and 50 ms, RSS by 20 % and 32 MB, or fds by 25 % and 20; `--json` gives `collie.debug.baseline.diff` version 1 (`slower`, `changes`, `then`, `now`). Compare like with like: a daemon restart between the two empties the rings.
