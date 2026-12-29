import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieScreen
import CollieTerminal
@testable import CollieDaemonKit

/// Reproduction of "several Cursor agents asked at once stay `working` for ever": N simulated cursor-agent TUIs with
/// different boot times, asked in parallel by one coordinator, and one TUI asked three times in a row.
@Suite struct CursorParallelAskTests {
    /// A multi-turn Cursor TUI: boots for `boot` seconds (typeahead wiped), draws its bar, then for each non-empty line
    /// repaints a working frame (`ctrl+c to stop`) and a final idle frame with `answer:<line>`.
    private static func tui(boot: Double) -> String { """
    printf '[model: composer-2.5]\\n'
    sleep \(boot)
    stty -icanon min 0 time 0; cat >/dev/null; stty icanon
    stty -echo
    printf '\\033[2J\\033[H  Cursor Agent v2026.12.15\\n\\n\\n  → Plan, search, build anything\\n\\n  Composer 2.5\\n'
    while IFS= read -r x; do
      [ -z "$x" ] && continue
      i=0; while [ $i -lt 8 ]; do
        printf '\\033[2J\\033[H   \\n  %s\\n   \\n\\n  working\\n\\n  → Add a follow-up ctrl+c to stop\\n\\n  Composer 2.5\\n' "$x"; sleep 0.1; i=$((i+1)); done
      printf '\\033[2J\\033[H   \\n  %s\\n   \\n\\n  answer:%s\\n\\n  → Add a follow-up\\n\\n  Composer 2.5\\n' "$x" "$x"
    done
    """ }

    private func limits() -> AskLimits {
        var l = AskLimits.production
        l.idleQuiet = .seconds(1); l.submitConfirm = .milliseconds(200); l.echoMax = .milliseconds(300)
        return l
    }

    private func attach(_ asks: AskCoordinator, name: String, boot: Double) async throws -> UUID {
        let rec = TerminalRecord(id: UUID(), name: name, preset: .cursor, command: nil, cwd: "/tmp", isShepherd: false, paddockId: nil, projectRoot: nil)
        let sb = ScrollbackBuffer(spillURL: nil)
        let p = try PTYProcess(spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", Self.tui(boot: boot)], environment: [:], cwd: "/tmp"), scrollback: sb)
        await asks.attach(rec, process: p, scrollback: sb)
        return rec.id
    }

    /// Six TUIs with staggered boots, six asks fired in the same instant: every one is answered with its own text.
    @Test func sixCursorsAskedAtOnceAllAnswer() async throws {
        let asks = AskCoordinator(limits: limits(), screenRenderer: ScreenRenderer.render)
        let boots = [0.2, 0.5, 0.9, 1.3, 1.7, 2.2]
        var ids: [UUID] = []
        for (i, b) in boots.enumerated() { ids.append(try await attach(asks, name: "c\(i)", boot: b)) }
        let sender = UUID()
        let results = await withTaskGroup(of: (Int, String).self) { g in
            for (i, id) in ids.enumerated() {
                g.addTask {
                    do {
                        let r = try await asks.ask(from: sender, to: id, prompt: "task-\(i)", raw: false, timeout: .seconds(60))
                        return (i, r.output)
                    } catch { return (i, "ERROR \(error)") }
                }
            }
            var out: [Int: String] = [:]
            for await (i, o) in g { out[i] = o }
            return out
        }
        for i in boots.indices { #expect(results[i]?.contains("answer:") == true && results[i]?.contains("task-\(i)") == true, "c\(i): \(results[i] ?? "nil")") }
        for id in ids { #expect(!(await asks.isBusy(id)), "terminal still busy after its ask was answered") }
    }

    /// Seconds an ask to a booted Cursor takes with `heldMax` 4 s, after `prepare` ran on its terminal.
    private func timed(_ prepare: @Sendable (AskCoordinator, UUID) async -> Void) async throws -> Double {
        var l = limits(); l.heldMax = .seconds(4)
        let asks = AskCoordinator(limits: l, screenRenderer: ScreenRenderer.render)
        let id = try await attach(asks, name: "h", boot: 0.2)
        await prepare(asks, id)   // the ask waits for the input bar by itself
        let t0 = ContinuousClock.now
        _ = try await asks.ask(from: UUID(), to: id, prompt: "hooked", raw: false, timeout: .seconds(60))
        let d = ContinuousClock.now - t0
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    /// A stale `preToolUse` (its post never came) before the ask: held by design up to `heldMax`, then released.
    @Test func aToolWithoutItsPostHoldsTheAskUpToHeldMax() async throws {
        let s = try await timed { a, id in await a.cursorTool(id, running: true) }
        print("HOOKTEST stale-pre elapsed=\(s)")
        #expect(s >= 3.5 && s < 15, "\(s)")
    }

    /// Real Cursor turns send more `preToolUse` than `postToolUse` (parallel reads). Counting them held a turn for 10
    /// minutes with the screen idle (seen live: `collie diagnose` showed one tool running 165 s after the last output).
    /// The last event wins: a `post` after unbalanced pres releases the turn.
    @Test func unbalancedPresAndOnePostDoNotHoldTheTurn() async throws {
        let s = try await timed { a, id in
            await a.cursorTool(id, running: true); await a.cursorTool(id, running: true); await a.cursorTool(id, running: false)
        }
        #expect(s < 3.5, "still held after \(s) s")
    }

    /// A rotation hands the fresh session the last request it was asked: the coordinator keeps it. A notice typed into
    /// the terminal (an injected line) is not a request and never replaces it.
    @Test func theLastAskIsKeptForARotationAndAnInjectedLineDoesNotReplaceIt() async throws {
        let asks = AskCoordinator(limits: limits(), screenRenderer: ScreenRenderer.render)
        let id = try await attach(asks, name: "h", boot: 0.2)
        #expect(await asks.lastRequestText(id) == nil)
        _ = try await asks.ask(from: UUID(), to: id, prompt: "review the router", raw: false, timeout: .seconds(60))
        #expect(await asks.lastRequestText(id)?.hasPrefix("review the router") == true)
        try await asks.inject(to: id, prompt: "[collie] a notice", afterQuiet: true)
        #expect(await asks.lastRequestText(id)?.hasPrefix("review the router") == true)
    }

    /// One TUI, three asks queued at once, then a fourth after they ended: each answered, none left in flight.
    @Test func threeQueuedAsksOnOneCursorAnswerInOrder() async throws {
        let asks = AskCoordinator(limits: limits(), screenRenderer: ScreenRenderer.render)
        let id = try await attach(asks, name: "q", boot: 0.3)
        let sender = UUID()
        let results = await withTaskGroup(of: (Int, String).self) { g in
            for i in 0..<3 {
                g.addTask {
                    do { return (i, try await asks.ask(from: sender, to: id, prompt: "job-\(i)", raw: false, timeout: .seconds(60)).output) }
                    catch { return (i, "ERROR \(error)") }
                }
            }
            var out: [Int: String] = [:]
            for await (i, o) in g { out[i] = o }
            return out
        }
        for i in 0..<3 { #expect(results[i]?.contains("answer:") == true, "job-\(i): \(results[i] ?? "nil")") }
        let last = try await asks.ask(from: sender, to: id, prompt: "job-last", raw: false, timeout: .seconds(60))
        #expect(last.output.contains("job-last"), "\(last.output)")
        #expect(!(await asks.isBusy(id)))
    }
}
