import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieScreen
import CollieTerminal
@testable import CollieDaemonKit

/// cursor-agent pauses at boot (Collie's `[model: …]` line, then loading) and wipes what was typed before its TUI drew.
/// A Cursor is ready only once its input bar is on screen (forced after `readyMax`), and a prompt the screen does not
/// show after its Enters is pasted once more, then fails `didNotSubmit` (never a silent "submitted").
@Suite struct CursorReadyTests {
    private let l = AskLimits.production
    private let t0 = ContinuousClock.now
    private func at(_ s: Double) -> ContinuousClock.Instant { t0.advanced(by: .seconds(s)) }
    /// The clock is the instants passed in: no wait.
    private func ready(_ now: Double, out: Double?, cursor: Bool = true, bar: Bool = false, paste: Bool = false) -> Bool {
        AskCoordinator.isReady(now: at(now), attachedAt: t0, lastOutputAt: out.map(at), claudeTUI: false, pasteEnabled: paste,
                               sessionHooked: false, cursorTUI: cursor, inputBar: bar, limits: l)
    }

    @Test func aQuietBootIsNotReady() {
        #expect(!ready(0.4, out: 0.0))   // the `[model: …]` line, then 300 ms quiet: today's gate typed here
        #expect(!ready(9.9, out: 0.0))
        #expect(!ready(1.6, out: 1.5, bar: true))   // the bar is being drawn: not quiet yet
        #expect(ready(1.9, out: 1.5, bar: true))
        #expect(ready(0.5, out: 0.1, paste: true))   // bracketed paste on is an input too
    }

    @Test func noBarEverIsForcedAtReadyMax() {
        #expect(l.readyMax == .seconds(10))
        #expect(!ready(9.99, out: 9.0) && ready(10.0, out: 9.9))
    }

    @Test func otherTerminalsKeepTheQuietGate() {
        #expect(ready(0.4, out: 0.0, cursor: false))
    }

    @Test func theInputBarIsTheArrowLineOrThePlaceholder() {
        #expect(!AskCoordinator.cursorInputDrawn(["[model: composer-2.5]", "Cursor Agent v2026.12.15", "Loading…"]))
        #expect(AskCoordinator.cursorInputDrawn(["  Cursor Agent v2026.12.15", "  → Plan, search, build anything", "  Composer 2.5"]))
        #expect(AskCoordinator.cursorInputDrawn(["  → Add a follow-up"]))
        #expect(AskCoordinator.cursorInputDrawn(["Plan, search, build anything"]))
    }

    @Test func theScreenSaysWhereThePromptIs() throws {
        let text = "[collie] pedido de A (ask 1a2b): conte os arquivos"
        let fresh = "  Cursor Agent v2026.12.15\n\n  → Plan, search, build anything\n\n  Composer 2.5 · 0%\n  /tmp"
        #expect(AskCoordinator.cursorInput(screen: fresh, text: text) == .lost)
        let stuck = "  Cursor Agent v2026.12.15\n\n  → [Pasted text #1 +1 lines]\n\n  Composer 2.5"
        #expect(AskCoordinator.cursorInput(screen: stuck, text: text) == .inBox)
        let typed = "  Cursor Agent v2026.12.15\n\n  → [collie] pedido de A (ask 1a2b): conte\n\n  Composer 2.5"
        #expect(AskCoordinator.cursorInput(screen: typed, text: text) == .inBox)
        let echoed = "   \n  [collie] pedido de A (ask 1a2b): conte os arquivos\n   \n\n  610\n\n  → Add a follow-up\n\n  Composer 2.5"
        #expect(AskCoordinator.cursorInput(screen: echoed, text: text) == .accepted)
        // a long answer scrolled the echo off: the bar asks for a follow-up, a turn ran
        let cut = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Fixtures/cursor-screen/cut.txt"), encoding: .utf8)
        #expect(AskCoordinator.cursorInput(screen: cut, text: text) == .accepted)
    }
}

@Suite struct CursorBootInputTests {
    private final class Writes: @unchecked Sendable {
        private let lock = NSLock(); private var all: [String] = []
        func add(_ d: Data) { lock.withLock { all.append(String(decoding: d, as: UTF8.self)) } }
        var chunks: [String] { lock.withLock { all } }
    }

    private static let prompt = "conte os arquivos Swift em Sources"

    /// A Cursor TUI: draws its frame (banner, input bar with the placeholder, footer), takes one non-empty line (an
    /// Enter on an empty bar does nothing), then shows it as its turn's echo, an answer and the follow-up bar.
    private static let tui = """
    stty -echo
    printf '\\033[2J\\033[H  Cursor Agent v2026.12.15\\n\\n\\n  → Plan, search, build anything\\n\\n  Composer 2.5\\n'
    while IFS= read -r x; [ -z "$x" ]; do :; done
    printf '\\033[2J\\033[H   \\n  %s\\n   \\n\\n  answer:%s\\n\\n  → Add a follow-up\\n\\n  Composer 2.5\\n' "$x" "$x"
    exec sleep 999
    """

    /// cursor-agent's boot: Collie's model line, 1.5 s of quiet output, then whatever was typed is wiped and the TUI draws.
    private static let boot = """
    printf '[model: composer-2.5]\\n'
    sleep 1.5
    stty -icanon min 0 time 0; cat >/dev/null; stty icanon
    """ + "\n" + tui

    private func start(_ script: String, readyMax: Duration = AskLimits.production.readyMax) async throws -> (AskCoordinator, UUID, Writes) {
        var l = AskLimits.production
        l.idleQuiet = .seconds(1); l.submitConfirm = .milliseconds(200); l.echoMax = .milliseconds(300); l.readyMax = readyMax
        let asks = AskCoordinator(limits: l, screenRenderer: ScreenRenderer.render)
        let rec = TerminalRecord(id: UUID(), name: "c", preset: .cursor, command: nil, cwd: "/tmp", isShepherd: false, paddockId: nil, projectRoot: nil)
        let sb = ScrollbackBuffer(spillURL: nil)
        let p = try PTYProcess(spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", script], environment: [:], cwd: "/tmp"), scrollback: sb)
        await asks.attach(rec, process: p, scrollback: sb)
        let w = Writes(), prev = p.onWrite
        p.onWrite = { o, d in w.add(d); prev?(o, d) }
        return (asks, rec.id, w)
    }

    private func pastes(_ w: Writes) -> Int { w.chunks.filter { $0.contains(Self.prompt) }.count }

    /// The TUI draws after 1.5 s of quiet output (today's gate typed at 300 ms, and the draw wiped it): the prompt is
    /// typed once, after the bar, and the ask is answered.
    @Test func aPromptToABootingCursorWaitsForItsBar() async throws {
        let (asks, id, w) = try await start(Self.boot)
        let r = try await asks.ask(from: UUID(), to: id, prompt: Self.prompt, raw: false, timeout: .seconds(30))
        #expect(r.source == .idle && r.output.contains("answer:" + Self.prompt), "\(r.output)")
        #expect(pastes(w) == 1, "\(w.chunks)")
    }

    /// Forced ready mid-boot (`readyMax` short), the prompt is wiped: the screen shows it nowhere, so it is pasted once
    /// more and the ask is still answered.
    @Test func aPromptWipedAtBootIsPastedOnceMore() async throws {
        let (asks, id, w) = try await start(Self.boot, readyMax: .milliseconds(500))
        let r = try await asks.ask(from: UUID(), to: id, prompt: Self.prompt, raw: false, timeout: .seconds(30))
        #expect(r.source == .idle && r.output.contains("answer:" + Self.prompt), "\(r.output)")
        #expect(pastes(w) == 2, "\(w.chunks)")
        #expect(await asks.submitRetried(id))
    }

    /// A Cursor that swallows every prompt: pasted twice, then the ask fails `didNotSubmit` with the diagnosis.
    @Test func aPromptLostTwiceFailsLoudly() async throws {
        let (asks, id, w) = try await start("stty -echo; printf '  → Plan, search, build anything\\n'; exec cat >/dev/null")
        do { _ = try await asks.ask(from: UUID(), to: id, prompt: Self.prompt, raw: false, timeout: .seconds(30)); Issue.record("answered") }
        catch { #expect(error.code == .unavailable && error.message.contains(ErrorTag.didNotSubmit) && error.message.contains("diagnosis:"), "\(error)") }
        #expect(pastes(w) == 2, "\(w.chunks)")
        #expect(!(await asks.isBusy(id)))
    }

    /// The bar still holds the prompt after the Enters: not pasted again (it would be typed twice), the ask fails.
    @Test func aPromptStuckInTheBarFailsWithoutAnotherPaste() async throws {
        let script = "stty raw -echo; printf '  → Plan, search, build anything\\r\\n'; dd bs=1 count=1 >/dev/null 2>&1; "
            + "printf '  → [Pasted text #1 +1 lines]\\r\\n'; exec cat >/dev/null"
        let (asks, id, w) = try await start(script)
        do { _ = try await asks.ask(from: UUID(), to: id, prompt: Self.prompt, raw: false, timeout: .seconds(30)); Issue.record("answered") }
        catch { #expect(error.code == .unavailable && error.message.contains(ErrorTag.didNotSubmit), "\(error)") }
        #expect(pastes(w) == 1, "\(w.chunks)")
    }
}
