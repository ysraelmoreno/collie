import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieTerminal
@testable import CollieDaemonKit

/// DX backlog 16: a prompt written while Claude is mid-turn is queued by Claude (no UserPromptSubmit until that turn
/// ends): not "did not submit", and the running turn's Stop is not its reply.
@Suite struct BusyClaudeSubmitTests {
    /// `written`: each write to the agent (a prompt's paste is written once it is in flight).
    private func start(_ asks: AskCoordinator, inTurn: Bool = true, written: AsyncStream<String>.Continuation? = nil) async throws -> UUID {
        let rec = TerminalRecord(id: UUID(), name: "w", preset: .claude, command: nil, cwd: "/tmp", isShepherd: false, paddockId: nil, projectRoot: nil)
        let sb = ScrollbackBuffer(spillURL: nil)
        let p = try PTYProcess(spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", "printf '\\033[?2004h'; exec cat"], environment: [:], cwd: "/tmp"),
                               scrollback: sb)
        await asks.attach(rec, process: p, scrollback: sb)
        if let written { let prev = p.onWrite; p.onWrite = { o, d in written.yield(String(decoding: d, as: UTF8.self)); prev?(o, d) } }
        await asks.sessionHooked(rec.id)
        if inTurn { await asks.promptSubmitted(rec.id) }   // the user's own prompt: a turn is running
        return rec.id
    }

    @Test func promptQueuedDuringATurnIsNotReportedUnsubmitted() async throws {
        let asks = AskCoordinator(idleQuietSeconds: 1, submitConfirmSeconds: 0.2)
        let id = try await start(asks)
        let t = Task { try await asks.inject(to: id, prompt: "hi") }
        try await Task.sleep(for: .seconds(3))   // past submitConfirm and the echo's working window: the agent quiet
        #expect(await asks.isBusy(id))
        await asks.turnCompleted(terminal: id, message: "the user's turn")
        await asks.promptSubmitted(id)   // Claude sends the queued prompt
        try await t.value
    }

    @Test func runningTurnsStopIsNotTheAsksReply() async throws {
        let asks = AskCoordinator(idleQuietSeconds: 1, submitConfirmSeconds: 0.2)
        let id = try await start(asks)
        let t = Task { try await asks.ask(from: UUID(), to: id, prompt: "question", raw: false, timeout: .seconds(10)) }
        while !(await asks.isBusy(id)) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(500))   // written
        await asks.turnCompleted(terminal: id, message: "the user's turn")
        try await Task.sleep(for: .milliseconds(300))
        await asks.promptSubmitted(id)
        try await Task.sleep(for: .milliseconds(300))
        await asks.turnCompleted(terminal: id, message: "the answer")
        #expect(try await t.value.output == "the answer")
    }

    /// ctx-probe stall: a prompt typed into an idle Claude whose turn is short and whose UserPromptSubmit reaches a slow
    /// daemon after its Stop. That Stop can only be this prompt's turn: it is the ask's reply, and the late submit does
    /// not make the next prompt look mid-turn (its own Stop is its reply).
    @Test func idleAgentsStopBeforeItsLateSubmitIsTheReply() async throws {
        let asks = AskCoordinator(idleQuietSeconds: 1, submitConfirmSeconds: 0.2)
        let (writes, written) = AsyncStream<String>.makeStream()
        var w = writes.makeAsyncIterator()
        func pasted(_ text: String) async { while let d = await w.next(), !d.contains(text) {} }
        let id = try await start(asks, inTurn: false, written: written)
        // pasted: in flight and awaiting its submit; its Stop comes before the hook
        let t = Task { try await asks.ask(from: UUID(), to: id, prompt: "question", raw: false, timeout: .seconds(5)) }
        await pasted("question")
        await asks.turnCompleted(terminal: id, message: "the answer")
        #expect(try await t.value.output == "the answer")
        await asks.promptSubmitted(id)   // the late UserPromptSubmit of that turn
        let next = Task { try await asks.ask(from: UUID(), to: id, prompt: "again", raw: false, timeout: .seconds(5)) }
        await pasted("again")
        await asks.promptSubmitted(id)
        await asks.turnCompleted(terminal: id, message: "the second answer")
        #expect(try await next.value.output == "the second answer")
    }

    @Test func notSubmittedAfterTheTurnEndsStillFails() async throws {
        let asks = AskCoordinator(idleQuietSeconds: 1, submitConfirmSeconds: 0.2)
        let id = try await start(asks)
        let t = Task { try await asks.inject(to: id, prompt: "hi") }
        try await Task.sleep(for: .milliseconds(800))
        await asks.turnCompleted(terminal: id, message: "the user's turn")
        do { try await t.value; Issue.record("delivered") }
        catch let e as ProtocolError { #expect(e.code == .unavailable && e.message.contains("did not submit"), "\(e)") }
    }
}
