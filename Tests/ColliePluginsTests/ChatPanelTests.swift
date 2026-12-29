import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private let termA = UUID(), termB = UUID()

private func entry(_ id: String, _ kind: String, _ text: String, tool: String? = nil, state: String? = nil) -> JSONValue {
    var o: [String: JSONValue] = ["id": .string(id), "kind": .string(kind), "text": .string(text)]
    if let tool { o["tool"] = .string(tool) }
    if let state { o["state"] = .string(state) }
    return .object(o)
}

/// A daemon that answers `terminal.chat.list` and `terminal.chat` from what a test sets, and remembers the calls.
private actor Fake {
    var calls: [(String, [String: JSONValue])] = []
    var reads: [UUID: [JSONValue]] = [:]
    var settled: [String: JSONValue] = [:]
    var next = "n1", now: String? = "idle", reset = false
    var failure: ProtocolError?
    var hold: [UUID: CheckedContinuation<Void, Never>] = [:], holding: Set<UUID> = []
    var listed: [UUID] = [termA, termB]
    var arrived: Set<UUID> = [], arrivalWaiter: (UUID, CheckedContinuation<Void, Never>)?
    func set(listed: [UUID]) { self.listed = listed }
    /// Returns once a read of `t` reached the daemon.
    func waitArrival(of t: UUID) async {
        if arrived.contains(t) { return }
        await withCheckedContinuation { arrivalWaiter = (t, $0) }
    }
    func set(_ t: UUID, _ e: [JSONValue]) { reads[t] = e }
    func set(next: String, now: String?, reset: Bool = false, settled: [String: JSONValue] = [:]) {
        self.next = next; self.now = now; self.reset = reset; self.settled = settled
    }
    func set(failure: ProtocolError?) { self.failure = failure }
    func holdReads(of t: UUID) { holding.insert(t) }
    func release(_ t: UUID) { holding.remove(t); hold.removeValue(forKey: t)?.resume() }

    func handle(_ c: String, _ a: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((c, a))
        if let failure { throw failure }
        switch c {
        case "terminal.chat.list":
            return .array(listed.map { .object(["id": .string($0.uuidString.lowercased()), "name": .string($0 == termA ? "A" : "B")]) })
        case "terminal.chat":
            guard case .string(let s)? = a["terminal"], let t = UUID(uuidString: s) else { return .object([:]) }
            arrived.insert(t)
            if let w = arrivalWaiter, w.0 == t { arrivalWaiter = nil; w.1.resume() }
            if holding.contains(t) { await withCheckedContinuation { hold[t] = $0 } }
            var o: [String: JSONValue] = ["entries": .array(reads[t] ?? []), "settled": .object(settled), "next": .string(next), "reset": .bool(reset)]
            if let now { o["now"] = .string(now) }
            return .object(o)
        default: return .object([:])
        }
    }
    func readCalls() -> [[String: JSONValue]] { calls.filter { $0.0 == "terminal.chat" }.map(\.1) }
}

@MainActor private func make(window: Duration = .milliseconds(10)) -> (ChatPanelModel, Fake) {
    let f = Fake()
    return (ChatPanelModel(call: { c, a throws(ProtocolError) in try await f.handle(c, a) }, window: window), f)
}

private func changed(_ t: UUID) -> JSONValue { .object(["terminal": .string(t.uuidString.lowercased())]) }

@MainActor @Suite(.pt) struct ChatPanelTests {
    @Test func refreshListsTheTerminalsAndOpensTheFirstOne() async {
        let (m, f) = make()
        await f.set(termA, [entry("a#0", "user", "oi"), entry("a#1", "assistant", "olá")])
        await m.refresh()
        #expect(m.terminals.map(\.name) == ["A", "B"] && m.selected == termA && m.selectedName == "A")
        #expect(m.entries.map(\.text) == ["oi", "olá"] && m.now == "idle")
        #expect(await f.readCalls().first?["lines"] == .number(Double(ChatPanelModel.firstRead)))
    }

    @Test func aLaterReadAsksOnlyForWhatCameAfterTheLastOneAndKeepsWhatItAlreadyHas() async {
        let (m, f) = make()
        await f.set(termA, [entry("a#0", "user", "oi")])
        await m.refresh()
        await f.set(termA, [entry("a#0", "user", "oi"), entry("a#1", "assistant", "olá")])   // an overlap must not duplicate
        await f.set(next: "n2", now: "thinking 3s")
        await m.reload()
        #expect(m.entries.map(\.id) == ["a#0", "a#1"] && m.now == "thinking 3s")
        #expect(await f.readCalls().last?["since"] == .string("n1"))
    }

    @Test func aToolIsSettledByALaterRead() async {
        let (m, f) = make()
        await f.set(termA, [entry("tool:t1", "tool", "", tool: "Bash", state: "running")])
        await m.refresh()
        #expect(m.entries.first?.state == .running)
        await f.set(termA, [])
        await f.set(next: "n2", now: "idle", settled: ["t1": .string("ok")])
        await m.reload()
        #expect(m.entries.first?.state == .ok)
    }

    @Test func aReplacedTranscriptStartsOver() async {
        let (m, f) = make()
        await f.set(termA, [entry("a#0", "user", "velho")])
        await m.refresh()
        await f.set(termA, [entry("b#0", "user", "novo")])
        await f.set(next: "n9", now: "idle", reset: true)
        await m.reload()
        #expect(m.entries.map(\.text) == ["novo"])
    }

    @Test func choosingAnotherTerminalClearsAndReadsFromScratch() async {
        let (m, f) = make()
        await f.set(termA, [entry("a#0", "user", "do A")]); await f.set(termB, [entry("b#0", "user", "do B")])
        await m.refresh()
        await m.select(termB)
        #expect(m.selected == termB && m.entries.map(\.text) == ["do B"])
        #expect(await f.readCalls().last?["since"] == nil)   // a new terminal is read whole, not from A's cursor
    }

    @Test func aReadThatLandsAfterAnotherChoiceIsDropped() async {
        let (m, f) = make()
        await f.set(termA, [entry("a#0", "user", "do A")]); await f.set(termB, [entry("b#0", "user", "do B")])
        await f.holdReads(of: termA)
        let slow = Task { await m.select(termA) }
        await f.waitArrival(of: termA)   // A's read is in flight
        await m.select(termB)
        await f.release(termA)
        await slow.value
        #expect(m.selected == termB && m.entries.map(\.text) == ["do B"])
    }

    @Test func onlyTheSelectedTerminalsEventRefreshes() async {
        let (m, f) = make()
        await f.set(termA, [entry("a#0", "user", "oi")])
        await m.refresh()
        let before = await f.readCalls().count
        await m.handleEvent("chat.changed", changed(termB))
        await m.handleEvent("work.changed", changed(termA))
        await m.handleEvent("chat.changed", .string("x"))
        #expect(await f.readCalls().count == before)
        await f.set(next: "n2", now: "idle")
        await m.handleEvent("chat.changed", changed(termA))
        #expect(await f.readCalls().count == before + 1)
    }

    @Test func aTerminalThatLeftTheListDropsTheSelectionAndTheFirstOneTakesOver() async {
        let (m, f) = make()
        await f.set(termA, [entry("a#0", "user", "do A")]); await f.set(termB, [entry("b#0", "user", "do B")])
        await m.refresh()
        await m.select(termB)
        await f.set(listed: [termA])   // B was closed
        await m.refresh()
        #expect(m.selected == termA && m.entries.map(\.text) == ["do A"])
    }

    @Test func aFailureIsShownAndKeepsWhatWasRead() async {
        let (m, f) = make()
        await f.set(termA, [entry("a#0", "user", "oi")])
        await m.refresh()
        await f.set(failure: ProtocolError(code: .invalidArgs, message: "terminal.chat reads only Claude terminals"))
        await m.reload()
        #expect(m.error == "Só terminais Claude têm conversa estruturada." && m.entries.count == 1)
    }

    @Test func theConversationIsCapped() {
        let (m, _) = make()
        let many = (0..<(ChatPanelModel.cap + 5)).map { i in
            ChatEntry(id: "e\(i)", kind: .user, text: "\(i)", tool: nil, label: nil, state: nil, at: nil)
        }
        m.apply(.init(entries: many, settled: nil, next: "n", now: nil, reset: nil, note: nil), fromScratch: true)
        #expect(m.entries.count == ChatPanelModel.cap && m.entries.first?.id == "e5")
    }

    @Test func theStateReadsAsWords() {
        #expect(ChatPanelModel.nowText("idle") == "ocioso")
        #expect(ChatPanelModel.nowText("thinking 12s") == "pensando 12s")
        #expect(ChatPanelModel.nowText("running Bash 4s") == "rodando Bash 4s")
        #expect(ChatPanelModel.nowText(nil) == nil)
    }
}
