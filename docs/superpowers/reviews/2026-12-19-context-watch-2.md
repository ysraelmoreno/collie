# Context layer watch, round 2 (issue #26), bundle from main a432eae6, 2026-12-19

Watcher `ctx-watch2`, read only, from the `collie` paddock. Sources: the `collie` CLI and MCP only. Round 1:
`2026-12-19-context-watch.md` (P1-P6). Contract D6-D9: `specs/2026-12-18-context-layer-contract.md`.

Bundle: `/Applications/Collie.app/Contents/Helpers/collied` mtime 2026-12-19 17:39:50, after `a432eae6`
(17:24:07, FIX-E). `collie --version` still does not exist (`unknown command: --version`), build inferred from mtime.

## Rounds

| Round | Time (-03) | What changed |
|---|---|---|
| 1 | 18:30-18:40 | P1-P6 rechecked; loop approved by the owner (Collie Main screen: "Aprovação recebida. O laço roda agora", 6:32 PM); probe not visible from this paddock (P7), asked Collie Main for a leash or relay (ask `01d1a2a3`) |
| 2 | 18:45-18:50 | Collie Main relays (ask `83ae2670`): A done in 1 counted attempt after 1 uncounted prompt retry, B attempt 1 running, C open; `contextPacket` 468 tok per attempt prompt; `promptRetry 1/2` after "target not accepting input 10s". P1 1h window, P3 5 vs 40 rechecked; P13 found |
| 3 | 18:55-19:02 | read from Collie Main's screen (`check --screen`, the only window this paddock has): B attempt 2 carries the failure reason "in three places"; B's attempt 1 failure was by design (marker re-armed after the check's first two runs); a real turn end took 15 min (`ctx-stall` investigating); two prompt defects noted (P15, P16) |
| 4 | 19:05-19:35 | 2h stats: `rotations {contextSize: 1}` (not from the probe, see check 3); still waiting for C; Collie Main relay `b31d3981` with the journal facts (Loop section) |

## Checks

| # | Check | Expected | Observed | Verdict |
|---|---|---|---|---|
| P1 | `memory stats` has `context` block | wraps, bytes, gets, tokens by channel x agent x model, rotations | `context`: entries 57, wraps 5 (`check` 5), bytesIn 979 976 → bytesOut 108 686, `gets {}`, `readBack 0`, `rotations {}`, budgetDrops 0, `injectedTokens` keyed `channel·agent·model` | OK (keys `…·claude·?`: model unknown for 9 230 commandOutput + 9 210 memory + 3 280 orientation tokens, see P9) |
| P2 | `result get --layer full --bytes a:b` pages a big output completely | pages tile the text | `check 'Collie Main' --lines 3000` → `r-0a242545`; full layer 58 766 B; `--bytes 1:5880` → "bytes 1-5880 of 58766; next: --bytes 5881:11760"; next page "bytes 5881-11761 …; next: --bytes 11762:17641" | OK (page start can split a UTF-8 char: page 2 begins `��`, P8) |
| P3 | `check --lines` changes output | N lines | `--lines 10` → 11 lines / 123 B; `--lines 200` → 183 lines / 6 001 B; omission line counts bytes ("20 lines omitted (168 bytes)") | OK (spinner fragments still one per line, P10) |
| P4 | `memory dream --dry-run` accepted | gate numbers | accepted, 1.3 s; gate FAILED: 0 days, 0 attempts, 0 works, 0 failures; "Dry run: nothing was queued" | OK |
| P5 | `memory stats --since 24h` < 30 s, 3 runs | < 30 s | 16.7 s, 3.2 s, 2.2 s (round 1: timeout, 26 s, 23 s) | OK |
| P6 | MCP `state_show` wording after D9 | no per-project key | "Your work's state: goal, decisions, … Always on" | OK |
| 1 | Attempt prompt carries goal/check/rules; attempt 2 of B carries the reason | packet + failure reason | per Collie Main (screen 7:01 PM): "A tentativa 2 da tarefa B já recebe o motivo da falha em três lugares"; but the prompt does not say the earlier patch was discarded, and the earlier report reads "check passa" right under "check failed" | OK for the reason; P15, P16. Watcher did not read the prompt itself (P7) |
| 6 | Turn end detected promptly | seconds | A: `turnEnded 'hook 34s'`; B#1: agent done 18:34, `turnEnded` 18:49:28 as `timeout: background shell idle 910s` | PROBLEM (P17) |
| P1b | `result get` after wrap is counted | gets per ref | 1h window: wraps 2, `gets {r-0a242545: 2, r-0cd7ad8f: 2}`, readBack 2: this watcher's own reads, exact | OK |
| P3b | `check --lines 5` vs `--lines 40` | differ, no "0 lines omitted" | 6 lines / 517 B vs 41 lines / 3 505 B; "0 lines omitted" in neither | OK (text loses characters, P13) |
| 2 | Packet sections, `contextPacket` size, minimal fallback | journal event | relayed: `contextPacket` 468 tokens per attempt prompt; sections and fallback not seen yet | OK for size (A 468, B#1 501 tok); sections and fallback not seen by the watcher |
| 5 | Prompt delivery | prompt accepted first time | relayed: task A had one `promptRetry 1/2` after "target not accepting input 10s", not counted as an attempt | WATCH (P14) |
| 3 | Rotation checked/skipped | `contextRotation` counters | probe journal: no `contextRotation` (relayed); `memory stats --since 2h` `rotations {contextSize: 1}`, from some other session, no reason/terminal in the block | OK (no rotation loop); P18 |
| 4 | Cost: attempts/task, tokens/task, time/attempt | vs 77.8% first try, ~1.3 attempts | not visible (P7); `work usage` in this paddock: last 3 closed works "tokens: no number" | PENDING |

## Loop (relayed by Collie Main, ask `b31d3981`; this paddock cannot read the probe, P7)

| Task | Attempt | Packet | Turn end | Result |
|---|---|---|---|---|
| A | 1 (+1 uncounted `promptRetry 1/2`, "target not accepting input 10s") | `contextPacket` 468 tok | `hook 34s` | done |
| B | 1 | `contextPacket` 501 tok | 18:49:28, `timeout: background shell idle 910s` (agent done 18:34) | check failed exit 1 at 18:49:29, by design (marker `/private/tmp/ctx-probe-marker` removed 18:35:35) |
| B | 2 (started 18:49:31) | ? | ? | committed `58e20e87` |
| C | — | — | — | open at 19:35 |

Attempt 2 of B (read by `probe-shepherd` from the agent's transcript) carries the reason in three layers:
1. work state: "Failed: Task B ... attempt 1/3: check failed (exit 1)";
2. "The previous attempt failed: check failed (exit 1)" + "Its report (done): ... check-b passes (marker already existed...)";
3. "The last failure, in full: [loop 61b87669] ... check-b: first run fails by design. Cause: the check wants b.txt to
   contain exactly the word beta (lowercase)."

Verdict: the failure reason reaches the next prompt. This is the "repeat stupid errors" fix working live.

## Problems

7. **P7, the watcher cannot see the probe loop (major for this watch).** `ctx-probe` is its own paddock;
   from the `collie` paddock `collie list --all` and MCP `list {all}` show only this paddock's terminals,
   `work status --all` → "No active work", `work status --terminal probe-shepherd` → "Terminal 'probe-shepherd' not
   found", `check probe-shepherd` → "No connection". `--all` means "every work you can see", and a sibling paddock
   is not seen. A watcher from the factory paddock cannot watch a probe in a throwaway paddock without a leash.
   Fix (setup): leash the attempt terminals to the watcher or start the watcher inside `ctx-probe`.
8. **P8, `--bytes` page start can split a multibyte character (minor).** Page 2 of `r-0a242545` begins `��`;
   the end is extended to a char boundary (11 761 for an asked 11 760) but the start is not snapped back.
   Fix: snap `a` down to the char start too (or report `a` as the snapped value).
9. **P9, model is `?` on most injected tokens (minor).** `commandOutput·claude·?` 9 230, `memory·claude·?` 9 210,
   `orientation·claude·?` 3 280 vs 2 047/2 048 with a model. Per-model comparison (the weak-agent question) needs it.
10. **P10, PTY noise still fills `check` (minor-major for cost).** The full layer of `r-0a242545` (58 766 B) is mostly
    spinner and redraw debris on their own lines: `✶`, `✳`, `✢`, `Spinning…`, `Channeling…`, `15s · ↓ 798 t kens)`,
    single letters (`✢ C n`). CheckText drops whole spinner frames but not these fragments. The tail of a 200-line
    `check` is ~25 lines of this.
11. **P11, `check --screen` writes NUL where a blank cell is (minor-major).** Saved output has NULs in the first 8 KB
    (tools call it binary); stripping them glues words ("Normal:owatcherestáocioso"), so the NULs are the spaces.
    Fix: render empty cells as U+0020 in the screen text.
12. **P12, `work usage` has no numbers for today's works (minor, maybe pre-existing).** `ctx-fix-e`, `release-notes`,
    `ctx-native-1`: "tokens: no number".
13. **P13, `check` text drops characters inside words (major: content corrupted, not just noise).**
    `check 'Collie Main' --lines 5` / `--lines 40`: " buffers limi s, amostrador abaixo de 1% d  um núcleo",
    "se o collied c ir ou travar" (limites, de, cair). Likely CheckText applying a cursor move or a redraw as a
    blank, or the spinner filter eating cells. An agent reading `check` gets wrong words. Fix: build `check` text from
    the rendered screen model (as `--screen` does) for the visible part, or treat in-line cursor moves as overwrite,
    never as erase; add a test with a Claude TUI capture.
14. **P14, first prompt to a fresh attempt terminal can bounce (minor, relayed).** Task A: "target not accepting
    input 10s" → `promptRetry 1/2`, then accepted. Handled (not counted), but each bounce costs ~10 s per attempt.
    Watch whether it repeats for B and C.
15. **P15, retry prompt does not say the earlier patch was discarded (minor, relayed).** Attempt 2 of B gets the reason
    but not "your earlier change is gone, start from the base"; an agent may assume its edit is still there.
16. **P16, earlier attempt report contradicts the check (minor-major, relayed).** The carried report reads "check
    passa" right below "check failed": the agent's own claim beats the daemon's fact in the prompt. Fix: when the
    check failed, drop or mark the agent's success claim ("claimed: … / check: failed").
17. **P17, turn end seen 15 min late (major for loop time, relayed).** One attempt's real turn end took 15 min to be
    detected; with 3 trivial tasks this dominates wall time. Under investigation by `ctx-stall`.
18. **P18, `rotations` in `memory stats` has no source (minor).** `{contextSize: 1}` in 2h while the probe saw none;
    the block cannot say which terminal or session kind (loop/summon act, interactive only warns, D8). Add
    `bySessionKind` and the terminal.
19. **P19, packet tokens are not in `context.injectedTokens` (minor).** Channels are commandOutput, memory,
    orientation, rules; the 468/501-token packets show only in the journal. Add a `packet` channel so the
    per-model cost of the packet is comparable.
