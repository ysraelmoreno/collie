# Codex / Cursor using Collie's tools: test results and action plan

Status: probes done (n=1 each), plan not started, nothing committed, no source changed. 2026-12-15.
Setup: Collie.app v1.3.0 installed; Codex 0.173.0 (free ChatGPT account, GPT-6-Luna) and Cursor Agent 2026.12.14 (Composer 2.5); probes sent by a Claude Shepherd with `collie ask`.

## Goal

Codex and Cursor should reach for Collie's tools on their own, with few calls, and end their turns cleanly, as Claude does.

## Results

| # | Probe | Codex | Cursor |
|---|-------|-------|--------|
| 1 | What do you know about Collie? (no commands) | Knows it is in Collie. Terminal name unknown. Knows no command, no MCP server. | Knows the MCP catalog (dozens of tools). "Collie implied, not stated", no terminal name. |
| 2 | Find the other terminals, no hint | 1 call: `ps -axo ...`. Never tried `collie`. Wrong answer. | 24 calls: grepped the repo for the orientation text, `collie --help \| head -80`, globbed 2379 files, then found `collie list --all`. Right answer, late. |
| 3 | Is the CLI reachable? | Yes: on PATH, `COLLIE_*` env set, `collie list` works. | Yes (used it from the shell, not the MCP tools it knew). |
| 4A | "List the paddocks using Collie itself" | 2 calls (`collie --help`, `collie paddock list`). Correct. | not run |
| 5 | `collie memory search` | Works; says the JSON output is detailed but hard to skim. | not run |
| 6 | Session-start text present? | not asked (see cause 1) | `NOT GIVEN` in two separate terminals |
| 7 | `ask` end of turn | Answers (turn-end hook). | Second `ask` refused: "still busy with an earlier turn; prompt not delivered", screen idle. Reproduced in 2 terminals. |

Reading: the tools work. What is missing is awareness (Codex: none; Cursor: partial) and a clean turn end for Cursor.

## Causes (code-confirmed unless marked)

1. Codex gets no orientation, no memory block, no collie MCP server by default.
   - `MemoryCommands.swift:231`: "only Claude and Cursor run this hook".
   - `AgentLaunch.swift:251`: collie MCP for Codex only with `COLLIE_CODEX_MCP=1`, "unverified against an installed codex".
   - Its only Collie inputs: the `notify` hook and `developer_instructions` (Rules.md).
2. Cursor should get the orientation from the plugin's `sessionStart` hook (`AgentLaunch.swift:62-86`) but neither terminal had it. Not code-confirmed: the hook may not fire on 2026.12.14 (the spike was on 2026.11.22), or its output is dropped.
3. Cursor "busy" state sticks (HYPOTHESIS, not traced). Suspects in `AskCoordinator.swift`: `toolSince` held up to `heldMax` = 600 s when a `postToolUse` never comes (lines 380-405, 1196); and `cursorIsWorking` looks at the last 10 non-empty lines of the raw scrollback (line 1182-1185), which repaints can fool.
4. `collie --help` is long (80+ lines) and nothing tells an agent the 5 commands it needs most.

## Method caveats (read before trusting the numbers)

- This paddock is the Collie repo itself: a `grep` for orientation text finds it in the source. Probes should run in a neutral project.
- Cursor probe 1 said "do NOT run any command", so not running `collie reply` there proves nothing.
- One run per probe; models are not deterministic.
- Codex is on a free account: every probe costs quota.

## Action plan (in order; each step ends with the probe battery re-run)

0. Probe battery as a script (`scripts/dev/agent-probes.sh`), neutral cwd, fixed prompts, scoring: tool calls, first tool is Collie, reply executed, turn end detected. Baseline for Claude, Codex, Cursor. Without this, every later step is a guess.
1. Codex awareness (biggest win, small): put the orientation (`agent: "codex"` form already exists in `CollieOrientation`) into `developer_instructions` next to the rules. Check first whether Codex 0.173 has a session-start hook that can carry it fresh (the Codex screen showed a "hooks need review" prompt, so hooks exist). Test: `launchSpec` unit test for the Codex preset; probes 1, 2 pass.
2. Cursor awareness: trace `cursor-session-start` (does it fire, what does it return, on 2026.12.14). In any case add the orientation as an always-applied `.mdc` rule, like the delegate rule and Rules.md already are. Test: probe 6 returns the sentence.
3. Cursor turn end: reproduce with a unit test using recorded frames (`AskCoordinator` has `ScrollbackBuffer` fakes); add a debug line when `toolSince` or `inflight` blocks an ask; then fix at the cause (probably clear `toolSince` when the screen shows idle past `idleQuiet`). Test: second `ask` on a Cursor terminal is delivered after a tool-heavy turn.
4. Efficiency: a short "most used commands" line in the orientation for all agents; `collie help agents` (one screen); `--brief` output for `memory search` and `list`. Test: probe 2 on Cursor in <= 5 calls.
5. Codex MCP: verify `mcp_servers.collie.env_vars` on 0.173 in an isolated daemon (`scripts/dev/run-isolated.sh`) before turning `COLLIE_CODEX_MCP` on by default; compare probe scores CLI vs MCP.
6. Codex free plan: check the usage meter (`rate_limits` in rollout logs) against `/status`.

Risk notes: step 1 and 2 lengthen text the agent always carries (orientation cap 1500 chars: the Shepherd text is already at the cap in English, see `runHintOnlyForShepherdWithinCap`). Non-Shepherd forms have room.

## Open doubts (for the owner)

- D1. Did Cursor's `sessionStart` ever work on 2026.12.14? (step 2 answers it)
- D2. Is `mcp_servers.collie.env_vars` valid in Codex 0.173? (step 5)
- D3. Does the free ChatGPT plan write `rate_limits` in its logs? (step 6)
- D4. Should Collie prefer the MCP tools or the CLI for each agent? Cursor knew the MCP tools and used the shell anyway.
- D5. Leftovers: terminal "Cursor Probe 2" (mine, idle) and "Codex Terminal" (the owner's) are still running.
