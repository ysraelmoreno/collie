import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day = 86_400.0

private func rec(_ work: UUID, _ n: Int, _ outcome: String = "failed", failure: String? = nil, agent: String = "claude",
                 ageDays: Double = 1, stateRef: String? = nil) -> AttemptRecord {
    let end = Date(timeIntervalSince1970: 1_800_000_000 - ageDays * day), began = Date(timeIntervalSince1970: 1_800_000_000 - ageDays * day - 60)
    return AttemptRecord(work: work, task: "t", attempt: n, agent: agent, outcome: outcome, failure: failure, stateRef: stateRef,
                         startedAt: began, endedAt: end)
}

private func state(_ done: [String]) -> AgentState {
    var s = AgentState(updatedAt: now); s.done = done; return s
}

/// Module 4, tasks 2-4: phase 1, no model.
@Suite struct DreamGatherTests {
    let w1 = UUID(), w2 = UUID(), w3 = UUID()

    // MARK: task 2

    @Test func failuresAcrossWorks() {
        let all = [rec(w1, 1, failure: "check: error at src/a.swift:12 after 31s"), rec(w1, 2, failure: "check: error at src/b.swift:99 after 7s"),
                   rec(w2, 1, failure: "check: error at lib/c.swift:3 after 2s", agent: "cursor"), rec(w2, 2, failure: "check: error at x/d.swift:4 after 5s")]
        let out = DreamGather.failures(all, now: now)
        #expect(out.count == 1)
        #expect(out[0].kind == .pitfall && out[0].works == 2 && out[0].attempts == 4)
        #expect(out[0].agents == ["claude", "cursor"] && out[0].samples.count == 3)
        #expect(out[0].signature == "check: error at <path> after #s")
    }

    @Test func oneWorkIsNotEnough() {
        let all = (1...5).map { rec(w1, $0, failure: "check: boom") }
        #expect(DreamGather.failures(all, now: now).isEmpty)
    }

    @Test func twoAttemptsAreNotEnough() {
        #expect(DreamGather.failures([rec(w1, 1, failure: "boom"), rec(w2, 1, failure: "boom")], now: now).isEmpty)
    }

    @Test func deferredAndRotatedIgnored() {
        let all = [rec(w1, 1, "deferred", failure: "boom"), rec(w1, 2, "rotated", failure: "boom"), rec(w2, 1, "deferred", failure: "boom"),
                   rec(w2, 2, "rotated", failure: "boom"), rec(w2, 3, "done", failure: "boom")]
        #expect(DreamGather.failures(all, now: now).isEmpty)
    }

    @Test func windowCut() {
        let all = [rec(w1, 1, failure: "boom"), rec(w1, 2, failure: "boom", ageDays: 31), rec(w2, 1, failure: "boom", ageDays: 45), rec(w2, 2, failure: "boom")]
        #expect(DreamGather.failures(all, now: now).isEmpty)   // only 2 in the window
        let more = all + [rec(w2, 3, failure: "boom", ageDays: 29)]
        #expect(DreamGather.failures(more, now: now).first?.attempts == 3)
        #expect(DreamGather.window(all, now: now).count == 2)
    }

    @Test func orderedByWorksThenAttemptsAndCapped() {
        var all: [AttemptRecord] = []
        for w in [w1, w2, w3] { all += [rec(w, 1, failure: "big failure"), rec(w, 2, failure: "big failure")] }
        for n in 1...6 { all.append(rec(w1, n + 10, failure: "loud failure")); all.append(rec(w2, n + 10, failure: "loud failure")) }
        for s in ["alpha", "beta", "gamma"] { all += [rec(w1, 30, failure: s), rec(w2, 30, failure: s), rec(w3, 30, failure: s)] }
        let out = DreamGather.failures(all, now: now)
        #expect(out.count == DreamLimits.jobsPerRun)
        #expect(out[0].signature == "big failure" && out[0].works == 3)   // 3 works, 6 attempts beats the others
        #expect(DreamGather.failureGroups(all, now: now).count > DreamLimits.jobsPerRun)
    }

    @Test func damagedLineSkippedAndDirectoryRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dream-read-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = rec(w1, 1, failure: "boom"), b = rec(w1, 2, failure: "bam")
        try (a.line()! + "\n{\"work\":\"torn\n" + b.line()! + "\n").write(to: dir.appendingPathComponent("\(w1.uuidString.lowercased()).jsonl"), atomically: true, encoding: .utf8)
        try "not a log".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        #expect(DreamGather.readAttempts(dir: dir) == [a, b])
        #expect(DreamGather.readAttempts(dir: dir.appendingPathComponent("missing")).isEmpty)
    }

    @Test func linksAreNeverFollowed() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dream-link-\(UUID().uuidString.prefix(8))")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("dream-out-\(UUID().uuidString.prefix(8)).jsonl")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: outside) }
        try (rec(w1, 1, failure: "secret").line()! + "\n").write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link.jsonl"), withDestinationURL: outside)
        #expect(DreamGather.readAttempts(dir: dir).isEmpty)
    }

    @Test func readCapKeepsTheNewestEnd() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dream-cap-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rs = (1...40).map { rec(w1, $0, failure: "line \($0)") }
        try (rs.map { $0.line()! }.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        let got = DreamGather.readAttempts(dir: dir, maxBytes: 2_000)
        #expect(!got.isEmpty && got.count < 40 && got.last == rs.last)
    }

    /// D2: newest file (mtime) first, a file untouched for the window skipped, and another store's files cost this store nothing.
    @Test func newestFilesFirstWindowedAndBudgetPerStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dream-order-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ name: String, _ store: String, failure: String, ageDays: Double) throws -> AttemptRecord {
            var r = rec(UUID(), 1, failure: failure); r.store = store
            let url = dir.appendingPathComponent(name + ".jsonl")
            try (r.line()! + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000 - ageDays * day)], ofItemAtPath: url.path)
            return r
        }
        let old = try file("0-old", "a", failure: "old", ageDays: 40)        // name-first, but past the window
        let older = try file("1-older", "a", failure: "older", ageDays: 5)
        let newest = try file("f-newest", "a", failure: "newest", ageDays: 1)
        let other = try file("e-other", "b", failure: "other", ageDays: 0.5)  // another store, the newest of all
        let one = newest.line()!.utf8.count + 1
        #expect(DreamGather.readAttempts(dir: dir, store: "a", now: now) == [newest, older])
        #expect(DreamGather.readAttempts(dir: dir, now: now).contains(other) && !DreamGather.readAttempts(dir: dir, now: now).contains(old))
        // a budget of one line: the newest of store a, never spent on store b's file
        #expect(DreamGather.readAttempts(dir: dir, store: "a", now: now, maxBytes: one) == [newest])
        // no `now`: no window
        #expect(DreamGather.readAttempts(dir: dir, store: "a").contains(old))
    }

    @Test func attemptTextIsCleanedBeforeUse() {
        let all = (1...3).map { rec($0 == 3 ? w2 : w1, $0, failure: "boom \u{1B}[31mred\u{1B}[0m") }
        let out = DreamGather.failures(all, now: now)
        #expect(out.first.map { !$0.samples.joined().contains("\u{1B}") } == true)
    }

    // MARK: task 3

    private func pitfall(_ sig: String) -> DreamProposal { DreamProposal(kind: .pitfall, signature: sig, attempts: 3, works: 2) }

    @Test func coveredByActivePitfall() {
        let m = MemoryRecord(kind: .pitfall, subject: "swift build fails", title: "check: error at path after", body: "the check fails with an error at some path")
        let p = pitfall("check: error at <path> after #s")
        #expect(DreamGather.uncovered([p], memories: [m], seen: []).isEmpty)
        #expect(DreamGather.uncovered([p], memories: [], seen: []) == [p])
    }

    @Test func coveredByProposedAndDiscarded() {
        let p = pitfall("migration lock timeout on staging database")
        for s in [MemoryStatus.proposed, .discarded, .archived] {
            let m = MemoryRecord(kind: .pitfall, subject: "x", title: "migration lock timeout on staging database", status: s)
            #expect(DreamGather.uncovered([p], memories: [m], seen: []).isEmpty, "\(s)")
        }
        let old = MemoryRecord(kind: .pitfall, subject: "x", title: "migration lock timeout on staging database", status: .superseded)
        #expect(DreamGather.uncovered([p], memories: [old], seen: []) == [p])
    }

    @Test func otherKindOrTopicDoesNotCover() {
        let p = pitfall("migration lock timeout on staging database")
        let other = MemoryRecord(kind: .decision, subject: "x", title: "migration lock timeout on staging database")
        let unrelated = MemoryRecord(kind: .pitfall, subject: "y", title: "css grid gap collapses", body: "safari only")
        #expect(DreamGather.uncovered([p], memories: [other, unrelated], seen: []) == [p])
    }

    @Test func seenSignatureDoesNotComeBack() {
        let p = pitfall("check: boom #")
        #expect(DreamGather.uncovered([p], memories: [], seen: ["check: boom #"]).isEmpty)
        let proc = DreamProposal(kind: .procedure, signature: "a b c>d e f>g h i", attempts: 3, works: 3)
        #expect(DreamGather.uncovered([proc], memories: [], seen: ["a b c>d e f>g h i>j k l"]).isEmpty)   // part of one sent
        #expect(DreamGather.uncovered([proc], memories: [], seen: ["a b c>d e f"]).isEmpty)               // grows one sent
        #expect(DreamGather.uncovered([proc], memories: [], seen: ["x y z>d e f>q"]) == [proc])
    }

    // MARK: task 4

    private func states(_ table: [String: [String]]) -> (String) -> AgentState? { { table[$0].map(state) } }

    @Test func recurringDoneSteps() {
        let steps = ["write the failing test first", "implement the smallest change", "run the targeted suite now"]
        let all = [w1, w2, w3].map { rec($0, 1, "done", stateRef: "ref-\($0.uuidString)") }
        let table = Dictionary(uniqueKeysWithValues: [w1, w2, w3].map { ("ref-\($0.uuidString)", steps) })
        let out = DreamGather.procedures(all, states: states(table))
        #expect(out.count == 1 && out[0].kind == .procedure && out[0].works == 3 && out[0].attempts == 3)
        #expect(out[0].samples == steps)
    }

    @Test func belowThreshold() {
        let steps = ["write the failing test first", "implement the smallest change", "run the targeted suite now"]
        let all = [w1, w2].map { rec($0, 1, "done", stateRef: "ref-\($0.uuidString)") }
        let table = Dictionary(uniqueKeysWithValues: [w1, w2].map { ("ref-\($0.uuidString)", steps) })
        #expect(DreamGather.procedures(all, states: states(table)).isEmpty)
    }

    @Test func missingStateAndFailedAttemptsAreSkipped() {
        let steps = ["write the failing test first", "implement the smallest change", "run the targeted suite now"]
        let all = [rec(w1, 1, "done", stateRef: "ref1"), rec(w2, 1, "done", stateRef: "ref2"), rec(w3, 1, "done", stateRef: "gone"),
                   rec(UUID(), 1, "failed", stateRef: "ref1")]
        #expect(DreamGather.procedures(all, states: states(["ref1": steps, "ref2": steps])).isEmpty)   // 2 readable works
    }

    // MARK: whole phase and readiness

    @Test func gatherNumbersAndGate() {
        var all: [AttemptRecord] = []
        for (i, w) in (0..<8).map({ _ in UUID() }).enumerated() {
            all.append(rec(w, 1, failure: "check: error in <p>", agent: i.isMultiple(of: 2) ? "claude" : "cursor", ageDays: 20))
            all.append(rec(w, 2, failure: "other \(i % 3)", ageDays: 2))
            all.append(rec(w, 3, "done", ageDays: 1))
            all.append(rec(w, 4, "done", ageDays: 1))
        }
        let g = DreamGather.gather(all, memories: [], seen: [], now: now, states: { _ in nil })
        #expect(g.readiness.attempts == 32 && g.readiness.works == 8 && g.readiness.failed == 16 && g.readiness.agents == 2)
        #expect(g.readiness.days == 20 && g.readiness.signatures >= 1 && g.readiness.proposals >= 1)
        #expect(g.proposals.count <= DreamLimits.jobsPerRun)
        let covered = DreamGather.gather(all, memories: [MemoryRecord(kind: .pitfall, subject: "s", title: "check: error in <p>")], seen: [], now: now, states: { _ in nil })
        #expect(covered.readiness.covered >= 1 && covered.readiness.proposals < g.readiness.proposals)
    }

    @Test func emptyLogIsNotReady() {
        let g = DreamGather.gather([], memories: [], seen: [], now: now, states: { _ in nil })
        #expect(g.proposals.isEmpty && !g.readiness.ready && g.readiness.days == 0)
    }

    // MARK: the per-user switch (task 1, step 3)

    /// #26: on by default; missing or of a wrong type is nil (on) and is not written back; only an explicit false is off.
    @Test func dreamSwitchIsOnByDefaultAndOnlyExplicitFalseIsOff() throws {
        #expect(Curator.Config().dream == nil)
        let old = try JSONDecoder().decode(Curator.Config.self, from: Data(#"{"cap":5,"model":"haiku"}"#.utf8))
        #expect(old.dream == nil && old.cap == 5)
        #expect(!String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("dream"))
        let wrong = try JSONDecoder().decode(Curator.Config.self, from: Data(#"{"dream":"yes"}"#.utf8))
        #expect(wrong.dream == nil)
        let off = try JSONDecoder().decode(Curator.Config.self, from: Data(#"{"dream":false}"#.utf8))
        #expect(off.dream == false)
        #expect(try JSONDecoder().decode(Curator.Config.self, from: JSONEncoder().encode(off)).dream == false)
        let on = try JSONDecoder().decode(Curator.Config.self, from: Data(#"{"dream":true}"#.utf8))
        #expect(on.dream == true)
        let round = try JSONDecoder().decode(Curator.Config.self, from: JSONEncoder().encode(on))
        #expect(round.dream == true)
    }
}
