# `check` for Claude from the transcript: recon + design (2026-12-20, read only)

## 1. Who reads Claude's rendered screen text today, and what replaces it
| Consumer (file) | Reads from screen | Hook/transcript gives it? | Gap |
|---|---|---|---|
| `check` text/--lines (`CommandRouter.checkTail` :864; `ScreenRenderer.transcript` FIX-F/G/H/J ~140 l; `CheckText.clean` 99 l) | the whole reply history | **yes**: transcript user/assistant/tool_use/tool_result lines | daemon learns the path only at the 1st Stop (`conversations.transcripts`, ConversationCapture:292). Fix: the memory hook already gets `transcript` at SessionStart/UserPromptSubmit (MemoryCommands:240): store it there too, vetted by `TranscriptChunk.allowed` |
| `check --screen` (`screen()` :875, `ScreenRenderer.render`) | raw grid | n/a | stays as is, labelled debug; nothing parses it |
| `--since` | does not exist yet | transcript `uuid`/timestamp | new |
| footer `N shells` (`AskCoordinator.backgroundShells` :1218) → `IdleWatch.tick`, `WorkLoop.settleShells` (shellStuck 300 s / shellQuiet 120 s / "background shell idle"), `shellFooter` journal | `· 2 shells` in the last 10 lines | **yes**: Bash `tool_use.input.run_in_background` → `toolUseResult.backgroundTaskId`; ends with a user line `<task-notification>` carrying `task-id`/`tool-use-id`/`status` (origin.kind `task-notification`), or `TaskStop` | none. Makes shellQuiet's re-ask obsolete (#26 "Claude keeps a finished shell listed" cannot happen); keep shellStuck as a cap |
| `WorkLoop` lostScreen / P2 "agent's screen" note (:711, :771, `screenTail`) | last 20 screen lines | yes: last N `check` lines | swap source; same scrub |
| `submitDiagnosis` (AskCoordinator :1186) | last 6 lines | **no**: the unsent prompt sits in the TUI input box, never in the transcript | keep raw screen, debug only (it decides nothing) |
| M5.3 `usageLimit` (`UsageLimit.detect`, WorkLoopCommands:1266) | the usage-limit dialog | **unverified**: 0 of ~700 local transcripts hold `isApiErrorMessage`/`<synthetic>` | **no replacement proven**: keep screen detector |
| `AttentionDetector`/`ApprovalTracker` (approval dialogs) | dialog text | partly: `Notification` hook (permission_prompt) | trust-folder/login dialogs come before SessionStart: keep screen |
| Readiness P14 (`isReady` :768) | no text: bracketed-paste escape + SessionStart + quiet clock | already hook/bytes | none |
| ask/turn completion, `wait`, `lastTurn`, `noticeTurnEnded` (:913), rotation (RotationDriver:133) | none: Stop's `last_assistant_message` | already hook | none |
| `confirmSubmit` | none: UserPromptSubmit count + `lastOutputAt` | hook | none |
| memory curator | none: `TranscriptChunk.read` | transcript | none |
| `pollIdle`/`CursorScreen` (Cursor only, `!hookCapable`) | Cursor's grid | Cursor has a transcript (`TranscriptChunk` reads both formats) | out of scope now; same builder can serve it later |

So the only Claude **decisions** made on screen text are: background shells (replaced) and usage-limit/approval dialogs (TUI chrome, no transcript equivalent: keep).

## 2. Transcript semantics (measured on this folder's .jsonl, structure only)
- One line **per content block** (`thinking`, `text`, `tool_use`), same `message.id` on 1-7 lines; `stop_reason` `tool_use`/`end_turn`/null.
- **Not streamed**: blocks land when the message is flushed. Live sample: `call-started{name,toolUseId}` was written *before* the `thinking` + `tool_use` lines of that same message (file order ≠ timestamp order). A partial reply is never visible; a long text-only final answer appears just before Stop.
- Tool in flight = `tool_use` id with no `tool_result` yet (seen live). `call-started` marks its start (with a timestamp).
- Tool result: `user` line, `tool_result{tool_use_id,is_error}` + top-level `toolUseResult` (big: stdout etc.).
- Sub-agents: **not** in the main file (`isSidechain` 0 lines there); they go to `<session>/subagents/agent-*.jsonl`. Main file sees only `Agent` tool_use/result.
- Resume: `derived-from{sessions}` lines, 2 `sessionId`s in one file; no reprint of old text (P33 gone by construction).
- Compaction: `system/compact_boundary{compactMetadata}` + `user isCompactSummary` (`isVisibleInTranscriptOnly`); old lines stay.
- `/clear`: new session file; SessionStart(source=clear) brings the new `transcript_path`.
- Turn end: `system/stop_hook_summary` + `turn_duration` (not always written: one file had 2 `end_turn`, 0 `turn_duration`) → use the Stop hook, not this line.
- Noise to skip: ~25 bookkeeping types (`api-request*`, `attachment`, `data-flow-records`, `mode`, `queue-operation`, ...), `isMeta`, `<system-reminder>`, `<local-command-*>`.

## 3. Proposal
`ClaudeCheck.lines(url, maxLines, since:) -> [String]` (new, ~120 l, one file, CollieDaemonKit/Context), on `TranscriptChunk.lines` reading **backwards** from EOF in 256 KiB blocks until it has `maxLines` lines (17 MB file: no full read). Lines skipped before JSON parse if `"type":"` is one of the noise types (substring sniff; huge `toolUseResult` lines never parsed whole beyond `is_error`/`backgroundTaskId`, cap 1 MiB/line).
Output, oldest first:
- `› <user text>` (TranscriptChunk.clean: pasted bodies cut to 500, reminders out; task-notifications as `› [task <status>]`)
- assistant `text` verbatim, one output line per `\n`
- one marker per tool: `⏺ Bash(<first 80 chars of command/description>) ok|error|running 42s`; MCP tools by short name; `Agent(<description>)`; **no tool output** (opt-in `--tools` later only if asked)
- `— compacted —`, `— resumed —` single markers; thinking never shown.
Header line `now:` from hooks+transcript: `idle` (Stop seen after last UserPromptSubmit) | `thinking 12s` (turn open, no open tool) | `running Bash 42s` (open tool_use/call-started) | `+ 2 background shells`; plus `waiting approval` when Notification raised.
Flags: `--lines N` = N output lines (markers count 1); `--since <ref>` = after a transcript `uuid` the previous check returned in a `next:` footer (cheap, exact; no clocks); `--screen` = raw grid, unchanged, help says "debug, raw TUI". Envelope: text goes through `OutputLayers.wrap(source:"check")` as today (polled source, index/summary/full unchanged); summary = last lines.
Fallback: no vetted transcript yet (first seconds before SessionStart) → `now: starting` + empty body, **never** the screen.
Delete (Claude-only machinery; Codex keeps `transcript()`/`CheckText` because Codex has no transcript): `ScreenRenderer.isChrome`+`chromeHints`+`scrolledBack`+`chrome()` Claude rules (~35 l) and the P32/P34/P35 cases in `gone()` (~15 l); Claude cases of `CheckHistoryTests` (~170 of 289 l: statusBlock, rowsThatVanished, replacedFrame, theChromeRule, reprintAfterClear, scrolledBack); `AskCoordinator.backgroundShells(lines)`/`isInputLine` + `BackgroundShellsTests` (27 l) + `shellFooter` + shellQuiet branch (~40 l, rework `WorkLoopBackgroundShellTests` 141 l). If Codex is later dropped from history, all of FIX-F/G/H/J (~140 l) + `CheckText` (99 l) + 380 test lines go.

## 4. Risks and tests
Risks: (1) **flush lag**: a long final answer is invisible until its message ends; `check` mid-answer shows `thinking 40s`, not words — callers used to partial text see less (acceptable: no corrupt words). (2) **format drift**: transcript schema is undocumented and changes per Claude Code version (we saw ~25 types, `call-started` is new); parser must ignore unknown types and fail to "no transcript", tested on a pinned fixture set. (3) **path trust/lifecycle**: agent-controlled path, `/clear` and resume switch files, sandboxed terminals' projects dir differs; must reuse `TranscriptChunk.allowed` and refresh on every SessionStart/UserPromptSubmit. Also: usage-limit and approval dialogs stay screen-only; the sub-agent files are not shown (only the Agent marker).
Tests (Swift Testing, `scripts/dev/test-filter.sh`): golden synthetic transcripts in `Fixtures/transcripts/` (lorem text, structure copied from the real shapes above): `multiBlockMessage`, `toolInFlight`, `toolError`, `backgroundShellOpenThenNotified`, `compaction`, `resumeDerivedFrom`, `clearSwitchesFile`, `unknownTypesIgnored`, `hugeToolResultLineBounded`, `partialLastLineWaits`, `symlinkRefused`. Assert counts/shape (lines, markers, `now`), never real text.
P10/P11/P13/P32/P33/P34/P35 impossible by construction: no grid, no spinner, no frames; one test `noTuiGlyphEver` (no `✻ ⏵ ⎿ Jump to bottom` / NUL in any golden output) and `wordsAreByteExact` (assistant text in == lines out).
Speed: `checkLines200IsFast` on a generated 20 MB transcript, median of 20 runs ≤ 0.1 s (reverse read; today's grid replay of 1 MiB is the baseline to beat), plus `debug baseline save|diff` before/after.

## 5. Slices (plan style of 2026-12-20-token-cost-visualizer.md; each: failing tests → filter → implement → filter+lint → commit)
1. **Transcript path at session start**: `memory.hook` (SessionStart/UserPromptSubmit, claude) sets `conversations.transcripts[tid]` via `allowed`; tests `pathKnownBeforeFirstStop`, `clearReplacesPath`, `outsideProjectsRefused`. Commit `feat(check): know a Claude transcript from SessionStart`.
2. **ClaudeCheck builder** (pure: `[Data] lines → [String]` + reverse tail reader), all goldens + speed test. No wiring. `feat(check): render a Claude conversation from its transcript`.
3. **Wire `check`** for `preset == .claude`: router uses builder + `now:` header (hook state: last UserPromptSubmit/Stop/Notification + open tool ids); `--since`; `--screen` help says debug; Codex/Cursor unchanged. Tests in `ScreenCheckTests`/new `ClaudeCheckRouteTests`. `feat(check): Claude check reads the transcript, never the screen`.
4. **Background shells from the transcript**: `backgroundShells(id)` for Claude = open `backgroundTaskId`s; IdleWatch/settleShells unchanged API; drop shellQuiet re-ask + footer parsing; lostScreen/P2 note from `check` lines. Rework `WorkLoopBackgroundShellTests`, `IdleWatchTests`. `refactor(loop): background shells from the transcript`.
5. **Delete Claude chrome rules** in ScreenRenderer + their CheckHistory tests (Codex goldens stay green). `refactor(check): drop Claude chrome heuristics`.

## 6. Revision after the independent review (Codex, 2026-12-20; 4 blockers, 8 majors, 2 minors)

Decision of the owner: Claude's `check` comes only from the transcript; the interface is useless to us. The review changed the scope and the contract:

1. **Scope cut: the loop's shell rules stay on the screen footer for now.** The transcript gives a shell's start and end as messages that can be lost (silent exit, kill, compaction, resume). Slice 4 is deferred behind a feature gate and a real-loop validation (normal end, silent exit, kill, late or missing notification, resume, overlapping shells, lost hooks, transcript open set compared with the live footer). Usage-limit and trust/login dialogs also stay on the screen.
2. **Privacy (blocker 1):** every string taken from the transcript (user text, tool command prefix, markers) goes through `LotBoards.scrub(_, secrets:)` before it is cut or printed. Tests with secret-shaped fixtures in a user message and in a Bash command.
3. **`now:` is never inferred from an absent event:** states `idle | thinking | running <tool> | starting | unknown`. `idle` only after a Stop seen after the last UserPromptSubmit; no signal for longer than a bound gives `unknown`, never `idle`. Esc interruption, a queued prompt and a lost Stop are tests.
4. **Cursor:** `--since` is `(transcript identity, byte offset after a complete line)`, not a uuid (a message's uuid repeats on its block lines). A truncated or replaced file resets it, said in the output.
5. **Reverse reader:** opens with no-follow, validates the opened descriptor under the projects root, snapshots identity and size, bounds the line bytes, decodes only complete lines, reads UTF-8 across block boundaries, tolerates append during the read. Each hazard has a test.
6. **Transcript path:** vetted and stored at SessionStart and every applicable hook, rebuilt after a daemon restart; a transcript shared by two terminals after `--resume` is attributed by the terminal that last wrote its hook, documented.
7. **Unverified claims become fixtures:** a structural audit script (counts only) over real transcripts produces the golden shapes; lifecycle that is not provable is shown as unknown.
8. **Sub-agent files and compaction markers** are an explicit product choice: show a one-line boundary marker per event, hide sub-agent content, keep a count.

Slices now: 1 path at session start; 2 builder + reader with all hazards and goldens; 3 wire `check` for Claude with `now:`, `--since`, scrub; 4 (deferred, gated) shells; 5 delete the Claude chrome rules in the history path only after 3 is validated on the real daemon (`check --lines 200` median <= 0.1 s, P8-P13 and P32-P35 impossible by construction). Slice 5 does not touch the footer reads the loop uses.
