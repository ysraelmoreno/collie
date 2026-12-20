import Testing
import Foundation
@testable import CollieDaemonKit
import CollieScreen

/// FIX-G (watch 3 P23): `check --lines N` keeps the history a TUI's full redraws wipe off the grid. Claude's TUI clears
/// with `CSI 2J CSI 3J CSI H` and draws its frame again: the grid replay drops every row that scrolled off (3J), so
/// `check` had only the last screen. The lines above the screen now come from the stream, the screen from the grid.
@Suite struct CheckHistoryTests {
    private let rows = 24, cols = 80
    private func check(_ raw: String, lines: Int) -> [String] {
        let d = Data(raw.utf8)
        let out = CommandRouter.checkTail(d, evicted: false, lines: lines, rendered: ScreenRenderer.transcript(d, cols: cols, rows: rows)).text
        return out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
    /// 300 lines of content, scrolling; every 40 a full redraw of the screen (`clear` before it) and a spinner row
    /// updated in place at the bottom.
    private func tui(clear: String) -> String {
        var s = "", shown: [String] = []
        for i in 1...300 {
            let l = "content line \(i) of the answer"
            s += l + "\r\n"; shown.append(l)
            if i % 40 == 0 {
                s += clear + shown.suffix(rows - 2).joined(separator: "\r\n") + "\r\n"
                s += "\u{1B}[\(rows);1H\u{1B}[2K✻ Spinning… (\(i)s)\u{1B}[\(rows - 1);1H"
                s += "\u{1B}[\(rows);1H\u{1B}[2K✻ Channeling… (\(i + 1)s)\u{1B}[\(rows - 1);1H"
            }
        }
        return s
    }
    private func expectHistory(_ out: [String], _ label: String) {
        let content = out.compactMap { l in l.firstMatch(of: /^content line (\d+) of the answer$/).map { Int($0.1)! } }
        #expect(content.count >= 190, "\(label): \(content.count) content lines of \(out.count)")
        #expect(content == content.sorted() && Set(content).count == content.count, "\(label): out of order or repeated")
        #expect(content.last == 300, "\(label)")
    }

    @Test func linesNKeepsTheHistoryAcrossFullRedraws() {
        for (clear, label) in [("\u{1B}[2J\u{1B}[3J\u{1B}[H", "2J 3J H"), ("\u{1B}[3J\u{1B}[H\u{1B}[2J", "3J H 2J"), ("\u{1B}[H", "H rewrite"), ("\u{1B}[2J\u{1B}[H", "2J H")] {
            expectHistory(check(tui(clear: clear), lines: 200), label)
            // `--screen` is still the screen alone
            let screen = ScreenRenderer.render(Data(tui(clear: clear).utf8), cols: cols, rows: rows).split(separator: "\n", omittingEmptySubsequences: false)
            #expect(screen.count <= rows && screen.contains("content line 300 of the answer"), "\(label): \(screen.count) screen rows")
        }
    }
    @Test func aTuiOnTheAlternateScreenStillHasItsHistory() {
        let raw = (1...300).map { "content line \($0) of the answer\r\n" }.joined() + "\u{1B}[?1049h\u{1B}[H" + (277...300).map { "content line \($0) of the answer" }.joined(separator: "\r\n")
        expectHistory(check(raw, lines: 200), "1049h")
        #expect(check(raw, lines: 5) == (296...300).map { "content line \($0) of the answer" })
        // back on the main screen: the same history
        expectHistory(check(raw + "\u{1B}[?1049l", lines: 200), "1049l")
    }
    @Test func theScreenPartKeepsTheRedrawnWords() {
        // the last frame a diff redraw: the stream reads "limi s"; the grid (and so `check`) the whole word
        let raw = tui(clear: "\u{1B}[2J\u{1B}[3J\u{1B}[H") + "buffers limites here\r\n\u{1B}[1Abuffers limi\u{1B}[2Cs here"
        let out = check(raw, lines: 200)
        #expect(out.contains("buffers limites here") && !out.contains { $0.contains("limi s") }, "\(out.suffix(5))")
        expectHistory(out, "diff redraw")
    }
    @Test func aShortStreamIsTheGridAlone() {
        let out = check((1...10).map { "line \($0)" }.joined(separator: "\r\n"), lines: 200)
        #expect(out == (1...10).map { "line \($0)" })
    }
}

/// Each row: its kept cells skipped with `CSI n C`, the rest written, `CSI K` when the old row was longer.
fileprivate func frameDiff(_ a: [String], _ b: [String]) -> String {
    var s = ""
    for r in a.indices where a[r] != b[r] {
        let x = Array(a[r]), y = Array(b[r])
        s += "\u{1B}[\(r + 1);1H"
        var skip = 0
        for (c, ch) in y.enumerated() {
            if c < x.count, x[c] == ch { skip += 1; continue }
            if skip > 0 { s += "\u{1B}[\(skip)C"; skip = 0 }
            s += "\u{1B}[1m" + String(ch) + "\u{1B}[22m"
        }
        if x.count > y.count { s += (skip > 0 ? "\u{1B}[\(skip)C" : "") + "\u{1B}[K" }
    }
    return s
}
/// FIX-H (watch 3 P29, P30): Claude's fullscreen TUI on the alternate screen, each frame in a synchronized update drawn
/// as a diff of the one before (a row's kept cells skipped with cursor-forward), the conversation scrolled by the TUI
/// itself (rows rewritten one up), a spinner and a token counter under it. The history above the screen is the grid's
/// too: words whole, no spinner debris, each line once.
@Suite struct CheckFullscreenHistoryTests {
    private let rows = 24, cols = 80
    private static let templates = [
        "⏺ Confirmado: a cópia do projeto já tem o mapa conectado no seu canvas",
        "⏺ Conferido: a cópia do projeto já tem a lista conectada ao seu canvas",
        "  apaga tudo que não está no caminho, num fio só e as estatísticas",
        "  os últimos comandos levam à aba Comandos e ao mapa conectado",
    ]
    static func said(_ i: Int) -> String { "\(templates[i % templates.count]) #\(i)" }

    private func diff(_ a: [String], _ b: [String]) -> String { frameDiff(a, b) }
    private func frame(_ i: Int, header: Bool) -> [String] {
        var f = [String](repeating: "", count: rows)
        let top = header ? 1 : 0, body = rows - 4 - top
        if header { f[0] = "Claude Code · ~/projeto" }
        for (k, j) in (max(1, i - body + 1)...i).enumerated() { f[top + k] = Self.said(j) }
        f[rows - 3] = "✻ \(400 + i)"
        f[rows - 2] = "\(i)s · ↓ \(i * 3) tokens)"
        f[rows - 1] = "> "
        return f
    }
    private func claude(_ n: Int, header: Bool = false) -> String {
        var s = "\u{1B}[?1049h\u{1B}[2J\u{1B}[H", last = [String](repeating: "", count: rows)
        for i in 1...n {
            let f = frame(i, header: header)
            s += "\u{1B}[?2026h" + diff(last, f) + "\u{1B}[?2026l"
            last = f
        }
        return s
    }
    private func check(_ raw: String, lines: Int) -> [String] {
        let d = Data(raw.utf8)
        let out = CommandRouter.checkTail(d, evicted: false, lines: lines, rendered: ScreenRenderer.transcript(d, cols: cols, rows: rows)).text
        return out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    @Test func theHistoryKeepsTheWordsADiffRedrawSkipped() {
        for header in [false, true] {
            let said = check(claude(300, header: header), lines: 3000).filter { $0.contains("#") }
            let want = (1...300).map(Self.said)
            #expect(said == want, "header \(header): \(said.count) lines, first wrong: \(zip(said, want).first { $0 != $1 }.map { "\($0)" } ?? "-")")
        }
    }
    @Test func noSpinnerOrCounterDebrisInTheHistory() {
        for header in [false, true] {
            let bad = check(claude(300, header: header), lines: 3000).filter { $0.contains("✻") || $0.contains("tokens") || $0.hasPrefix(">") }
            #expect(bad.isEmpty, "header \(header): \(bad.prefix(5))")
        }
    }
    @Test func aLineRedrawnInEveryFrameIsThereOnce() {
        // said(100) is on the screen in 20 frames, the header in all 300
        for header in [false, true] {
            let out = check(claude(300, header: header), lines: 3000).filter { !$0.isEmpty }
            #expect(out.filter { $0 == Self.said(100) }.count == 1, "header \(header)")
            #expect(Set(out).count == out.count, "header \(header): \(out.count - Set(out).count) repeated")
        }
    }
    @Test func linesNIsNRealLines() {
        #expect(check(claude(300), lines: 200) == (101...300).map(Self.said))
        #expect(check(claude(300), lines: 5) == (296...300).map(Self.said))
    }
    @Test func theScreenIsTheLastFrame() {
        let screen = ScreenRenderer.render(Data(claude(300).utf8), cols: cols, rows: rows)
        #expect(screen == frame(300, header: false).joined(separator: "\n"), "\(screen)")
    }
}

/// FIX-J (watch 4 P32, P33, P34): Claude's live region (the tool status, the queued-message hint, the footer) is not
/// history, and a frame that did not move whole keeps the order of what it scrolled off: a row that vanished under rows
/// still on the screen goes to the history after them, not at the frame it vanished.
@Suite struct CheckChromeHistoryTests {
    private let rows = 24, cols = 80
    static let footer = "  ⏵⏵ auto mode on (shift+tab to cycle) · esc to interrupt · ← 6 agents"
    static let reply = [
        "  O rótulo dev.collie.daemon é o padrão do código.",
        "  Ele vale para o app instalado e para o de dev.",
        "  - A variável precisa estar no ambiente do app. Nesse caso,",
        "  feche o app, faça o setenv de novo e abra o app.",
    ] + (1...12).map { "  linha \($0) da resposta, antes do comando" }
    static let after = (1...40).map { "  depois \($0), a resposta continua" }

    /// The conversation's last rows above the live region, the TUI's own scroll.
    private func frame(_ convo: [String], live: [String]) -> [String] {
        let area = rows - live.count, shown = Array(convo.suffix(area))
        return shown + [String](repeating: "", count: area - shown.count) + live
    }
    /// Fullscreen, each frame a diff of the one before in a synchronized update.
    private func play(_ frames: [[String]]) -> String {
        var s = "\u{1B}[?1049h\u{1B}[2J\u{1B}[H", last = [String](repeating: "", count: rows)
        for f in frames { s += "\u{1B}[?2026h" + frameDiff(last, f) + "\u{1B}[?2026l"; last = f }
        return s
    }
    private func check(_ raw: String) -> [String] {
        let d = Data(raw.utf8)
        let out = CommandRouter.checkTail(d, evicted: false, lines: 3000, rendered: ScreenRenderer.transcript(d, cols: cols, rows: rows)).text
        return out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
    /// A tool block under the reply; then a frame that did not move whole (the reply re-rendered: a blank row after its
    /// 4th row) scrolls the first 3 rows off and replaces the block with its result; then the reply goes on.
    private func session(block: [String]) -> String {
        let a = frame(Self.reply, live: [""] + block + ["", Self.footer])
        let convo = Array(Self.reply[3...3]) + [""] + Self.reply[4...] + ["", "⏺ Ran 1 shell command"]
        return play([a] + (0...Self.after.count).map { frame(convo + Self.after.prefix($0), live: ["", "❯ ", Self.footer]) })
    }

    @Test func aStatusBlockDoesNotSplitTheReplyAndIsNotHistory() {
        let block = ["⏺ Running 1 shell command…", "  ⎿  $ cd /tmp; uptime | head -1", "     (ctrl+b to run in background)"]
        let out = check(session(block: block))
        let said = out.filter { !$0.isEmpty }
        #expect(Array(said.prefix(Self.reply.count + 1)) == Self.reply + ["⏺ Ran 1 shell command"], "\(said.prefix(20))")
        #expect(!out.contains { l in block.contains { l.contains($0.trimmingCharacters(in: .whitespaces)) } }, "\(out.prefix(25))")
        // the screen part still shows the live region
        #expect(out.last == Self.footer && out.filter { $0 == Self.footer }.count == 1)
    }
    @Test func rowsThatVanishedUnderTheReplyComeAfterIt() {
        // a real tool block (not chrome) collapsed in the frame that scrolled: it was below the reply, so it follows it
        let block = ["⏺ Bash(cd /tmp; uptime)", "  ⎿  10:00  up 3 days, 2 users"]
        let said = check(session(block: block)).filter { !$0.isEmpty }
        #expect(Array(said.prefix(Self.reply.count + 3)) == Self.reply + block + ["⏺ Ran 1 shell command"], "\(said.prefix(20))")
    }
    @Test func aReplacedFrameLeavesNoChromeOrOverstruckFooter() {
        let r = (1...10).map { "  resposta \($0) antes da troca" }, n = (1...20).map { "  tela nova \($0)" }
        let chrome = ["  Calling collie…", "  ⎿  Queued · ctrl+enter to send now", "❯ Press up to edit queued messages",
                      "  [CAVEMAN]ode on (shift+tab to cycle) · ← 6 agents", "  3 shells"]
        let out = check(play([frame(r, live: [""] + chrome), frame(n, live: ["", "❯ ", Self.footer])]))
        #expect(out.filter { !$0.isEmpty } == r + n + [Self.footer], "\(out)")
    }
    @Test func theChromeRule() {
        for l in ["⏺ Running 1 shell command…", "  Calling collie…", "  ⎿  Queued · ctrl+enter to send now", "❯ Press up to edit queued messages",
                  "     (ctrl+b to run in background)", Self.footer, "  [CAVEMAN]ode on (shift+tab to cycle) · ← 6 agents", "  3 shells",
                  "  ⏸ plan mode on", "  ✻ Wandering… (20s · esc to interrupt)"] {
            #expect(ScreenRenderer.isChrome(l), "\(l)")
        }
        for l in ["  feche o app, faça o setenv de novo e abra o app.", "⏺ Ran 1 shell command", "⏺ Bash(cd /tmp; uptime)",
                  "  Running the tests now, then the build", "  The 3 shells we open are closed…  and reopened", "  esc closes the panel"] {
            #expect(!ScreenRenderer.isChrome(l), "\(l)")
        }
    }

    /// P33: `claude --resume` clears the screen and prints the conversation again at the new width. The screen before it
    /// is the same text wrapped another way: it is not history (it was the lossy first copy), the reprint is.
    @Test func aReprintAfterAClearDropsTheOldWrapNotItsLines() {
        let earlier = (1...30).map { "earlier line \($0)" }
        let paragraphs = ["Dá para você fazer num terminal normal:", "", "launchctl kickstart -k gui/$(id -u)/dev.collie.daemon", "",
                          "Dois pontos:", "- Isso fecha todos os terminais que o app abriu e os reabre depois, com a sessão de cada um.",
                          "- A variável precisa estar no ambiente do app antes de ele abrir. Nesse caso, feche o app, faça o setenv de novo e abra o app."]
        func wrap(_ w: Int) -> [String] {
            paragraphs.flatMap { p -> [String] in
                guard !p.isEmpty else { return [""] }
                var out: [String] = [], cur = ""
                for word in p.split(separator: " ") {
                    if !cur.isEmpty, cur.count + 1 + word.count > w - 2 { out.append("  " + cur); cur = "" }
                    cur += (cur.isEmpty ? "" : " ") + word
                }
                return out + ["  " + cur]
            }
        }
        let old = wrap(50), new = wrap(76)
        let raw = (earlier + old).joined(separator: "\r\n") + "\r\n❯ " + "\u{1B}[2J\u{1B}[3J\u{1B}[H" + (earlier + new).joined(separator: "\r\n") + "\r\n❯ "
        let out = check(raw)
        let stale = Set(old).subtracting(new)
        #expect(!out.contains { stale.contains($0) }, "\(out.filter { stale.contains($0) })")
        // the reprint whole and in one piece: the command the user must run is there
        let at = out.firstIndex(of: new[0])
        #expect(at.map { Array(out[$0..<min(out.count, $0 + new.count)]) } == new, "\(out.suffix(new.count + 2))")
        #expect(out.filter { $0 == "  launchctl kickstart -k gui/$(id -u)/dev.collie.daemon" }.count == 1)
    }
    /// P35 and P32 on a long answer: paragraphs streamed under a changing live region, a tool block in the middle (its
    /// status while it runs), the view scrolled back twice (the `Jump to bottom` overlay written over a content row), the
    /// last time at the end. The history is the answer once, in order, with no overlay and no chrome.
    @Test func aLongAnswerScrolledBackIsInTheHistoryOnceInOrder() {
        var convo = ["  (resumo primeiro…)", ""]
        for p in 1...9 {
            convo += (1...6).map { "  parágrafo \(p), linha \($0): o texto segue sem repetir" } + [""]
            if p == 4 { convo += ["⏺ Bash(collie summon w4-throwaway --model haiku)", "  ⎿  collie: 'summon' is Shepherd-only; ask whoever summoned you", ""] }
        }
        convo += ["  Uma decisão sua: sigo com o w4-throwaway ou paro aqui?"]
        let tool = convo.firstIndex { $0.hasPrefix("⏺ Bash") }!
        let running = ["⏺ Running 1 shell command…", "  ⎿  $ collie summon w4-throwaway --model haiku", "     (ctrl+b to run in background)", "", Self.footer]
        func scrolled(_ k: Int, back: Int) -> [String] {
            var f = frame(Array(convo.prefix(k - back)), live: ["", "❯ ", Self.footer])
            var row = Array(f[rows - 5].padding(toLength: 60, withPad: " ", startingAt: 0))
            row.replaceSubrange(20..<44, with: "Jump to bottom (click) ↓")
            f[rows - 5] = String(row)
            return f
        }
        var frames: [[String]] = []
        for k in 1...convo.count {
            frames.append(frame(Array(convo.prefix(k)), live: (tool - 3..<tool).contains(k) ? running : ["", "❯ ", Self.footer]))
            if k == 60 { frames += [scrolled(k, back: 15), scrolled(k, back: 30), scrolled(k, back: 8)] }
        }
        frames += [scrolled(convo.count, back: 20)]
        let out = check(play(frames))
        #expect(!out.contains { $0.contains("Jump to bottom") || $0.contains("Running") || $0.contains("ctrl+b") }, "\(out.filter { $0.contains("Jump") })")
        #expect(out.filter { !$0.isEmpty } == convo.filter { !$0.isEmpty } + [Self.footer], "\(out.count) lines; first wrong: \(zip(out.filter { !$0.isEmpty }, convo.filter { !$0.isEmpty }).first { $0 != $1 }.map { "\($0)" } ?? "-")")
    }
    /// Dedupe drops a redraw, not a line said twice: the same line a screenful apart is there twice.
    @Test func theSameLineFarApartIsKeptTwice() {
        let convo = (1...100).map { $0 == 10 || $0 == 90 ? "  ok, feito." : "  passo \($0) do plano" }
        let out = check(play((1...convo.count).map { frame(Array(convo.prefix($0)), live: ["", "❯ ", Self.footer]) }))
        #expect(out.filter { $0 == "  ok, feito." }.count == 2, "\(out.count)")
        #expect(out.filter { $0.hasPrefix("  passo ") }.count == 98)
    }
}
