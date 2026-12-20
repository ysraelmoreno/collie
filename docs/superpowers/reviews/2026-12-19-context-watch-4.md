# Context layer watch, round 4 (issue #26), INTERNAL bundle from main 7044c477, 2026-12-19

Watcher `ctx-watch4`, read only, from the `collie` paddock. Sources: the `collie` CLI only. Predecessors:
`2026-12-19-context-watch-2.md` (P1-P22) and round 3 (P23-P31, scratchpad `context-watch-3.md`).

Bundle: `/Applications/Collie.app/Contents/Helpers/collied` mtime 2026-12-19 23:30:58, 10 min after `7044c477`
(23:21:06), so it holds FIX-H `dd61c53d`, P16 `635cb01c`, P22 `71ac7ae3`, P14 `91fc2b78`, item 5 `2e38761b`.
The daemon was restarted around 23:36 (COLLIE_DEBUG); Collie Main's session was resumed after it.

## Block 1: FIX-H (`dd61c53d`), `check` history

Reachable terminal: again only `Collie Main`. `Rule Claude Main Agent`, `Linux Main Creator`, `linux-builder`,
`linux-tester` → "No connection … Only the user can leash it to you"; own `ctx-watch4` → "No connection to
'ctx-watch4'". No fullscreen/alternate-screen terminal to compare, and I cannot tell which mode Collie Main runs in.
Collie Main was busy (running shell commands, "Running 1 shell command…") during the runs.

Load average 1 min 27.6-29.2 (5 min ~20.8), lower than round 3 (39-44).

| Call (`Collie Main`) | 5 runs, real s | Median | Output |
|---|---|---|---|
| `check --lines 200` | 0.30, 0.35, 0.51, 0.47, 0.69 | **0.47 s** | 91-96 lines / 5 010-5 484 B, not wrapped |
| `check --lines 3000` | 0.27, 0.27, 0.44, 0.53, 0.20 | **0.27 s** | 96 lines / 5 484 B, byte-identical to `--lines 200` (the whole history since the restart) |
| `check --screen` | 0.05, 0.28, 0.04, 0.06, 0.05 | **0.05 s** | 37 lines / 2 384 B, screen only |

| Check | Round 3 (FIX-G) | Now (FIX-H) | Verdict |
|---|---|---|---|
| Words intact (P29) | "já t m o mapa", "apaga udo" | every reply word whole: "Não consigo: o meu terminal roda num sandbox que bloqueia o launchctl (operation not permitted)", "O rótulo dev.collie.daemon é o padrão do código (DaemonLauncher.defaultLabel)" | **OK** |
| Spinner-only lines (P10/P29) | 13 ("✻ 410") | 0 (regex for bare spinner+digits, "t kens", "PreTo l", "thinking)"); only real status lines "✻ Baked for 12s · done 11:31 PM", "✻ Crunched for 22s · done 11:38 PM" | **OK** |
| Duplicates (P30) | 61% extra copies, one line 15× | 71 non-blank lines, 67 distinct; max 2× (the four 2× lines are explained by the resumed session, P33) | **OK** |
| NUL | 0 | 0 (`od -c`) in `--lines` and `--screen` | OK |
| `--screen` screen only | 37 lines | 37 lines | OK |
| Latency (P31) | median 0.95-1.39 s, tail 5.3 s at load ~40 | median 0.27-0.47 s, max 0.69 s at load ~29 | **OK** (well under 1 s) |

The history here is short (96 lines, the daemon restarted minutes before), so the wrap path and a long `--lines 3000`
could not be exercised; round 3's 57 KB case is not re-measured.

## Problems (P32+)

32. **P32, history interleaves fragments of different frames (MAJOR for readability).** In the part after the
    restart, one reply is cut by lines from the live area below it, in screen order of different moments:
    ```
      Dá para você fazer num terminal normal:
      launchctl kickstart -k gui/$(id -u)/dev.collie.daemon
      Calling collie…
      ⎿  Queued · ctrl+enter to send now
    ❯ Press up to edit queued messages
      O rótulo dev.collie.daemon é o padrão do código …
      …
      - A variável precisa estar … Nesse caso,
    ⏺ Running 1 shell command…
      ⎿  $ cd …; uptime | …
         (ctrl+b to run in background)
        feche o app, faça o setenv de novo e abra o app.
    ```
    The sentence "Nesse caso, feche o app" is split by a whole tool block, and a transient queued-message hint sits
    inside the reply. Likely cause (from the commit title "each line once", not read in code): rows are emitted once,
    in the order they first appear, while Claude's live region (spinner, tool call, queued input) sits between the
    growing reply and the prompt; a row that is first seen later is appended after rows that are below it on screen.
    Fix: emit a frame's rows only once they scroll above the live region (or when the turn ends), and drop the live
    region rows (`Running …`, `Queued ·`, `Press up to edit`, `(ctrl+b to run in background)`) from the history.
    Test: a capture where a reply streams while a tool runs; assert the reply's paragraph is contiguous.
33. **P33, the first part of the history drops lines, including the one command the user must run (MAJOR).** Lines
    1-17 (the same reply before the restart, wrapped at the old width ~118 columns) lack "Dá para você fazer num
    terminal normal:", "launchctl kickstart -k gui/$(id -u)/dev.collie.daemon", "Dois pontos:" and "- Isso fecha todos
    os terminais …", and every blank line. The copy after the resume (wrapped at ~130) has them. So the same reply is
    present twice (P30-like duplication across the resume) and the first copy is not faithful. An agent reading only
    the top would miss the command. Cause unknown from here (old-width rows vs new grid, or the stream path for the
    pre-restart bytes). Fix: after a resume/clear, keep one copy (the grid's), or mark the boundary
    ("— session resumed —") and do not filter rows of the older part.
34. **P34, overstruck status line (minor).** Line 18: `[CAVEMAN]ode on (shift+tab to cycle) · ← 6 agents`: the hook's
    "[CAVEMAN]" label written over "⏵⏵ auto mode on" at the start of the row; the grid keeps the leftover cells. On
    the current screen the same rows read "[CAVEMAN]" and "⏵⏵ auto mode on (shift+tab to cycle) · esc to interrupt ·
    ← 6 agents" on separate lines. Cosmetic, but it is a corrupted word in the history. Fix: drop the status/footer rows
    from the history part, as for the live region in P32.

## Blocks 3-4: P14 (`91fc2b78`) and item 5 (`2e38761b`): NOT MEASURED

`collie summon w4-throwaway --model haiku` → "collie: 'summon' is Shepherd-only; ask whoever summoned you (collie ask
<name> --no-wait) or the user to mark you as a Shepherd in the app" (0.17 s). Without a terminal of my own I cannot
time the first ask nor watch for an early empty reply. Asked Collie Main to summon `w4-throwaway` leashed to me, or
to run the probe itself and relay times.

## Block 1, second pass (23:47, Collie Main busy, history ~16 KB)

| Call | 5 runs, real s | Median | Output |
|---|---|---|---|
| `check --lines 200` | 0.49, 0.44, 0.44, 0.44, 0.43 | **0.44 s** | 76 lines / 6 010 B, wrapped: "… 142 lines omitted (10293 bytes)", footer `collie result get r-2ec01ca2` |
| `check --lines 3000` | 0.45, 0.46, 0.45, 0.44, 0.44 | **0.45 s** | same, 6 011 B |
| `check --screen` | 0.03, 0.03, 0.02, 0.02, 0.02 | **0.02 s** | 37 lines / 2 837 B |

Load 1 min 10.3-10.9. The wrap path for `check` works. Full layer `r-2ec01ca2`: 16 175 B, read with `--lines 1:400`
(cut at 5 840 B, "the rest: --bytes 5841:11720") then two `--bytes` pages. 142 lines > 40 chars, 123 distinct
(13% copies; round 3: 61%). Spinner debris: 0.

**P32 reproduced, worse on this reply** (Collie Main's 3-point proposal on opening the Debug Mode). In the history:
item 1's first two lines, then a line of item 2 ("(resumo primeiro, detalhe por result get). Hoje um agente teria de
ler uma tabela de spans crua e gastar tokens."), then `⎿ Queued · ctrl+enter to send now` / `❯ Press up to edit
queued messages`, then the rest of item 1, items 2-3, "Uma decisão sua …" **twice**, two lines of an unrelated tool
command (`ask $N "Reply with exactly: ok" --timeout 120 2>&1…`, `(ctrl+b to run in background)`), and only then the
final question. The "(resumo primeiro …)" line occurs **4×** in the full layer. The reply cannot be read in order.

35. **P35, the "Jump to bottom (click) ↓" overlay is baked into history rows (MAJOR, fullscreen mode).** Two lines:
    ```
      sobrescrito. BLOQUEIO blocos 3-4: summon é Shepher Jump to bottom (click) ↓  w4-throwaway conectado a mim (--connect
      /private/tmp/claude-501/s/229671156073/scratchpad/ Jump to bottom (click) ↓
    ```
    (original: "summon é Shepherd-only. Você pode summonar w4-throwaway …", "…/scratchpad/context-watch-4.md").
    "Jump to bottom" is Claude's fullscreen scroll hint, shown while the view is scrolled up (the owner scrolling the
    canvas terminal, I assume). So Collie Main runs on the alternate screen, and FIX-H's grid history copies rows
    while the view is scrolled, overlay included; text under it is lost, and the same rows also appear a second time
    clean (my prompt is 2× in the full layer). Fix: skip frames that show the scrolled-view hint (or whose bottom is
    not the live prompt), treat the hint row as UI. Test: a capture with a scroll-up frame; assert no
    "Jump to bottom" in history and the rows once.

## Block 5: memory latency (new)

At 23:42-23:43 (load 25), sequential: `memory stats --since 1h` rc=1 30.58 s, `memory stats --since 24h` rc=1
30.87 s, `memory list` rc=0 30.69 s, `memory search probe` rc=0 16.88 s. One minute later `memory stats --since 1h`
4.22, 2.46, 2.28 s, rc=0. Three ~30.6 s calls look like a 30 s client timeout on a stalled daemon (error text not
captured, my mistake). Same minute, Collie Main saw hooks "timed out waiting for daemon" in sequence.

36. **P36, daemon stalls ~30 s on memory reads under load (MAJOR, intermittent).** Round 3 had `memory stats`
    2-5 s. Not reproduced after. Suggested: the Debug panel's spans for 23:42-23:43 (owner only) show which lock or
    scan blocked; re-run with stderr to get the message.

## Blocks 3-4: relayed by Collie Main (its terminal history, 23:44)

Collie Main ran 3 summons (`w4-throwaway1..3`, `--preset claude`), each followed at once by `ask … "Reply with
exactly: ok" --timeout 120`: "Nos 3 terminais novos o erro 'not accepting input' sumiu, com respostas ok em 3–37 s
para summon e 18–25 s para ask". Judgement: **P14 OK 3/3** (no bounce). **Item 5 OK 3/3 by relay** (the real "ok",
no early empty reply). Limit: I did not see raw replies; 3 samples at load ~25 do not exclude a race; times include
boot and model, so they do not isolate the P14 gain.

## Block 2: P16 (`635cb01c`) and P22 (`71ac7ae3`): NOT MEASURED

Collie Main (23:52): proving them needs the loop in `ctx-probe`, with the owner's approval card, on the next bundle.
No facts relayed; open for round 5.

## Summary

| Item | Verdict |
|---|---|
| FIX-H words intact, no spinner lines, no 15× redraws | **OK** (0 broken words, 0 spinner lines, copies 61% → 13%) |
| FIX-H latency | **OK**: `--lines` median 0.27-0.47 s, max 0.69 s at load 29; 0.44 s at load 11; `--screen` 0.02-0.05 s |
| `--screen` screen only | OK, 37 lines |
| `check` wrap + `result get` | OK (`r-2ec01ca2`, 16 KB in 3 reads) |
| P14 first ask bounce | OK 3/3 (relayed) |
| Item 5 early empty reply | OK 3/3 (relayed) |
| P16, P22 | not measured (needs the probe loop) |
| New | P32 frame fragments interleaved (major), P33 lines lost before a resume (major), P34 overstruck footer (minor), P35 "Jump to bottom" in history (major), P36 30 s memory stall (major, intermittent) |

Collie Main gave P32-P35 to `ctx-fix-j` (23:52).

## Limits of this view

- One readable terminal (`Collie Main`, in fullscreen mode per P35); every other terminal "No connection", own
  terminal refused. No non-fullscreen Claude to compare, no second busy worker.
- Not a Shepherd: `summon` refused, so blocks 3-4 are Collie Main's numbers, not mine.
- `collie debug` is admin-only; P36's cause needs the owner's Debug panel.
- Histories were short (96 lines, then 16 KB) after the 23:36 restart; the 57 KB case of round 3 is not re-measured.
- `collie --version` still absent; the bundle content is inferred from mtime (23:30:58 > `7044c477` 23:21:06).
