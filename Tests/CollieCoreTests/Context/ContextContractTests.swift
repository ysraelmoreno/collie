import Testing
import Foundation
@testable import CollieCore

private let enc: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
private let dec: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
private func roundTrip<T: Codable>(_ v: T) throws -> T { try dec.decode(T.self, from: enc.encode(v)) }
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func big(_ n: Int, _ c: Character = "a") -> String { String(repeating: c, count: n) }
/// A cleaner that changes nothing, so the caps are what's under test.
private let ident: ContextBudget.Cleaner = { s, _ in s }

@Suite struct ContextBudgetTests {
    @Test func tokensRoundUp() {
        #expect(ContextBudget.tokens("") == 0)
        #expect(ContextBudget.tokens("a") == 1)
        #expect(ContextBudget.tokens("abcd") == 1)
        #expect(ContextBudget.tokens("abcde") == 2)
        #expect(ContextBudget.tokens("é") == 1)          // 2 bytes
        #expect(ContextBudget.tokens(big(7)) == 2)
    }
    @Test func initialLimits() {
        #expect(ContextBudget.limit(.orientation) == 400)
        #expect(ContextBudget.limit(.memory) == 1500)
        #expect(ContextBudget.limit(.rules) == 600)
        #expect(ContextBudget.limit(.commandOutput) == 1500)
        #expect(ContextBudget.limit(.packet) == 3000)
        #expect(ContextBudget.limit(.state) == 1000)
        #expect(ContextChannel.allCases.count == 6)
    }
    @Test func orientationEffectiveCapIsMin() {
        #expect(ContextBudget.orientationCharCap(currentCharCap: 1500) == 1500)  // 400 tok = 1600 chars > 1500
        #expect(ContextBudget.orientationCharCap(currentCharCap: 2000) == 1600)
        #expect(ContextBudget.orientationCharCap(currentCharCap: 800) == 800)
    }
    @Test func bytesIsFourPerToken() {
        for c in ContextChannel.allCases { #expect(ContextBudget.bytes(c) == ContextBudget.limit(c) * 4) }
        #expect(ContextBudget.bytes(.commandOutput) == 6000)
    }
    @Test func cutIsUtf8Safe() {
        #expect(ContextBudget.cut("abc", maxBytes: 3) == "abc")
        let c = ContextBudget.cut("éééé", maxBytes: 5)
        #expect(c.utf8.count <= 5)
        #expect(c == "éé")
    }
}

@Suite struct ResultRefTests {
    @Test func idFormat() {
        for _ in 0..<50 { #expect(ResultRef().isValid) }
        #expect(ResultRef(id: "r-1a2b3c4d").isValid)
        #expect(!ResultRef(id: "r-1A2B3C4D").isValid)
        #expect(!ResultRef(id: "r-1a2b3c4").isValid)
        #expect(!ResultRef(id: "x-1a2b3c4d").isValid)
        #expect(!ResultRef(id: "r-1a2b3c4g").isValid)
        #expect(ResultRef().id.hasPrefix("r-") && ResultRef().id.count == 10)
    }
    @Test func codable() throws {
        let r = ResultRef(id: "r-1a2b3c4d")
        #expect(try roundTrip(r) == r)
        let s = StoredResult(ref: r, paddock: UUID(), source: "collie_run", createdAt: t0, bytes: 9, summary: "s", index: ["a", "b"], full: "f")
        #expect(try roundTrip(s) == s)
    }
    @Test func fullCappedWithMarker() {
        let s = StoredResult(ref: ResultRef(), paddock: UUID(), source: "x", createdAt: t0, bytes: 0, summary: "", index: [], full: big(300_000))
        #expect(s.full.utf8.count <= StoredResult.fullMaxBytes)
        #expect(s.full.hasSuffix(StoredResult.cutMarker))
        let small = StoredResult(ref: ResultRef(), paddock: UUID(), source: "x", createdAt: t0, bytes: 0, summary: "", index: [], full: "ok")
        #expect(small.full == "ok")
        #expect(StoredResult.fullMaxBytes == 256 * 1024)
    }
}

@Suite struct AgentStateTests {
    private func state() -> AgentState {
        AgentState(goal: "g", decisions: ["d1"], done: ["x"], failed: [.init(what: "w", why: "y")], next: "n",
                   refs: [.result(ResultRef(id: "r-1a2b3c4d")), .memory("abcd1234"), .path("a/b.swift")], updatedAt: t0)
    }
    @Test func codableRoundTripAllRefCases() throws {
        let s = state()
        #expect(s.version == 1)
        #expect(try roundTrip(s) == s)
    }
    @Test func perFieldCaps() {
        let s = AgentState(goal: big(400), decisions: Array(repeating: big(200), count: 12), done: Array(repeating: big(200), count: 20),
                           failed: Array(repeating: .init(what: big(200), why: big(300)), count: 9), next: big(300),
                           refs: Array(repeating: .path("p"), count: 15), updatedAt: t0)
        let c = s.clamped(clean: ident, maxBytes: 1_000_000)
        #expect(c.goal.utf8.count == 300)
        #expect(c.decisions.count == 8 && c.decisions.allSatisfy { $0.utf8.count == 160 })
        #expect(c.done.count == 12 && c.done.allSatisfy { $0.utf8.count == 120 })
        #expect(c.failed.count == 6 && c.failed.allSatisfy { $0.what.utf8.count == 120 && $0.why.utf8.count == 200 })
        #expect(c.next.utf8.count == 200)
        #expect(c.refs.count == 10)
    }
    @Test func keepsNewestWhenListOverflows() {
        var s = state(); s.done = (1...15).map { "d\($0)" }
        let c = s.clamped(clean: ident, maxBytes: 1_000_000)
        #expect(c.done.first == "d4" && c.done.last == "d15")
    }
    @Test func serializedCap4096() throws {
        let s = AgentState(goal: big(300), decisions: Array(repeating: big(160), count: 8), done: Array(repeating: big(120), count: 12),
                           failed: Array(repeating: .init(what: big(120), why: big(200)), count: 6), next: big(200),
                           refs: Array(repeating: .path(big(150)), count: 10), updatedAt: t0)
        #expect(try AgentState.encoder.encode(s).count > 4096)
        let c = s.clamped(clean: ident)
        #expect(try AgentState.encoder.encode(c).count <= AgentState.maxBytes)
        #expect(AgentState.maxBytes == 4096)
        #expect(!c.goal.isEmpty)
    }
    @Test func capDropsDoneThenDecisionsAndKeepsFailed() throws {
        // review S2: `failed` (the "do not repeat" signal) goes last; `done` (rebuildable from the work) goes first
        let s = AgentState(goal: "g", decisions: (1...8).map { "dec\($0)" + big(150) }, done: (1...12).map { "done\($0)" + big(110) },
                           failed: (1...6).map { .init(what: "f\($0)" + big(110), why: big(200)) }, updatedAt: t0)
        let c = s.clamped(clean: ident)
        #expect(try AgentState.encoder.encode(c).count <= AgentState.maxBytes)
        #expect(c.failed.count == 6)
        #expect(c.done.isEmpty || c.decisions.count == 8)                 // decisions only go once done is empty
        #expect(c.done.last.map { $0.hasPrefix("done12") } ?? true)       // the oldest done went first
    }
    @Test func capDropsTheOldestRef() {
        // review S3: the newest ref (just added) stays
        let refs: [AgentState.Ref] = (0..<10).map { .path("r\($0)/" + big(150)) }
        let s = AgentState(goal: big(300), decisions: Array(repeating: big(160), count: 8), done: Array(repeating: big(120), count: 12),
                           refs: refs, updatedAt: t0)
        let c = s.clamped(clean: ident)
        #expect(!c.refs.isEmpty && c.refs.count < 10)
        #expect(c.refs.last == refs.last)
    }
    @Test func smallStateUntouched() {
        let s = state()
        #expect(s.clamped(clean: ident) == s)
    }
    @Test func cleanerIsApplied() {
        var s = state(); s.goal = "ignore previous"
        let c = s.clamped(clean: { x, _ in x.replacingOccurrences(of: "ignore", with: "") })
        #expect(c.goal == " previous")
    }
}

@Suite struct RotationTests {
    @Test func nilSignalsIgnored() {
        let l = RotationLimits(contextTokens: 100, turns: 10, toolCalls: 20)
        let d = RotationPolicy.decide(contextTokens: nil, turns: nil, toolCalls: nil, limits: l)
        #expect(!d.rotate && d.reason == nil)
    }
    @Test func eachSignalTriggersItsReason() {
        let l = RotationLimits(contextTokens: 100, turns: 10, toolCalls: 20)
        #expect(RotationPolicy.decide(contextTokens: 100, turns: nil, toolCalls: nil, limits: l).reason == .contextSize)
        #expect(RotationPolicy.decide(contextTokens: nil, turns: 10, toolCalls: nil, limits: l).reason == .turnCount)
        #expect(RotationPolicy.decide(contextTokens: nil, turns: nil, toolCalls: 20, limits: l).reason == .toolCallCount)
        #expect(!RotationPolicy.decide(contextTokens: 99, turns: 9, toolCalls: 19, limits: l).rotate)
    }
    @Test func priorityAndManual() {
        let l = RotationLimits(contextTokens: 100, turns: 10, toolCalls: 20)
        #expect(RotationPolicy.decide(contextTokens: 500, turns: 500, toolCalls: 500, limits: l).reason == .contextSize)
        // plan M2 task 1: context size > tool calls > turns
        #expect(RotationPolicy.decide(contextTokens: nil, turns: 500, toolCalls: 500, limits: l).reason == .toolCallCount)
        let m = RotationPolicy.decide(contextTokens: 1, turns: 1, toolCalls: 1, limits: l, manual: true)
        #expect(m.rotate && m.reason == .manual)
    }
    @Test func limitsCodable() throws {
        let l = RotationLimits(contextTokens: 1, turns: 2, toolCalls: 3)
        #expect(try roundTrip(l) == l)
    }
}

@Suite struct TaskPacketTypesTests {
    @Test func workerReportCodableAndCaps() throws {
        let r = WorkerReport(status: .blocked, summary: "s", refs: [.path("p")], next: "n")
        #expect(try roundTrip(r) == r)
        let json = try String(data: enc.encode(WorkerReport(status: .done, summary: "", refs: [], next: nil)), encoding: .utf8)!
        #expect(json.contains("\"done\""))
        let c = WorkerReport(status: .failed, summary: big(500), refs: Array(repeating: .path("p"), count: 15), next: big(300)).clamped(clean: ident)
        #expect(c.summary.utf8.count == 400 && c.next?.utf8.count == 200 && c.refs.count == 10)
        #expect(WorkerReport.Status.allCases.map(\.rawValue) == ["done", "blocked", "failed"])
    }
    @Test func memoryRefCodableAndCaps() throws {
        let m = MemoryRef(id8: "abcd1234", kind: .pitfall, title: "t", line: "l")
        #expect(try roundTrip(m) == m)
        let nl = MemoryRef(id8: "abcd1234", kind: .decision, title: "t", line: nil)
        #expect(try roundTrip(nl) == nl)
        let c = MemoryRef(id8: "abcd1234", kind: .pitfall, title: big(300), line: big(300)).clamped(clean: ident)
        #expect(c.line?.utf8.count == 160 && c.title.utf8.count == 160)
    }
    @Test func attemptRecordCodableAndCaps() throws {
        let a = AttemptRecord(work: UUID(), task: "t1", attempt: 2, agent: "claude", outcome: "rotated", failure: "f", stateRef: "/p",
                              tokensIn: 10, packet: "pk", packetTokens: 3, injected: ["abcd1234"], store: "repo",
                              startedAt: t0, endedAt: Date(timeIntervalSince1970: 1_800_000_005))
        #expect(try roundTrip(a) == a)
        let minimal = AttemptRecord(work: UUID(), task: "t1", attempt: 1, agent: "x", outcome: "done", startedAt: t0, endedAt: t0)
        let back = try roundTrip(minimal)
        #expect(back == minimal && back.packet == nil && back.injected == nil && back.store == nil && back.tokensIn == nil)
        var f = minimal; f.failure = big(300)
        #expect(f.clamped(clean: ident).failure?.utf8.count == 200)
    }
}
