import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

@Suite struct ResultStoreTests {
    private func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("collie-results-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    /// An instant `s` seconds after `t0`, built from the epoch (the injected clock), not from a Date plus an interval.
    private func at(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + s) }
    private func store(_ root: URL, at d: Date) -> ResultStore { ResultStore(root: root, now: { d }) }
    private func perms(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
    private func found(_ g: ResultStore.Got) -> StoredResult? { if case .found(let r) = g { r } else { nil } }

    @Test func roundTrip() throws {
        let root = tmp(), p = UUID(), s = store(root, at: t0)
        let text = (1...200).map { "line \($0) of the output" }.joined(separator: "\n")
        let put = try s.put(text: text, source: "collie_run", paddock: p)
        #expect(put.ref.isValid && put.paddock == p && put.source == "collie_run")
        #expect(put.bytes == text.utf8.count && put.full == text)
        let got = try #require(found(s.get(put.ref.id, paddock: p)))
        #expect(got == put)
        #expect(got.summary.utf8.count <= ContextBudget.bytes(.commandOutput))
    }
    @Test func filesAreOwnerOnly() throws {
        let root = tmp(), p = UUID(), s = store(root, at: t0)
        let r = try s.put(text: "x", source: "lot.board", paddock: p)
        let dir = root.appendingPathComponent("results/\(p.uuidString)")
        #expect(perms(dir) == 0o700)
        #expect(perms(dir.appendingPathComponent("\(r.ref.id).json")) == 0o600)
    }
    @Test func the201stEvictsTheFirstWhichAnswersExpired() throws {
        let root = tmp(), p = UUID()
        var first: String?
        for i in 0..<201 {
            let r = try store(root, at: at(Double(i))).put(text: "n\(i)", source: "lot.board", paddock: p)
            if i == 0 { first = r.ref.id }
        }
        let s = store(root, at: at(300))
        guard case .expired = s.get(first!, paddock: p) else { Issue.record("expected expired"); return }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("results/\(p.uuidString)").path)
        #expect(files.filter { $0.hasSuffix(".json") }.count == 200)
    }
    @Test func eightDayOldResultIsExpired() throws {
        let root = tmp(), p = UUID()
        let r = try store(root, at: t0).put(text: "old", source: "lot.board", paddock: p)
        let day = 86_400.0
        #expect(found(store(root, at: at(6 * day)).get(r.ref.id, paddock: p)) != nil)
        guard case .expired = store(root, at: at(8 * day)).get(r.ref.id, paddock: p) else { Issue.record("expected expired"); return }
    }
    @Test func eightDayOldResultIsSweptOnTheNextPut() throws {
        let root = tmp(), p = UUID()
        let old = try store(root, at: t0).put(text: "old", source: "lot.board", paddock: p)
        let later = at(8 * 86_400)
        _ = try store(root, at: later).put(text: "new", source: "lot.board", paddock: p)
        let dir = root.appendingPathComponent("results/\(p.uuidString)")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(old.ref.id).json").path))
        guard case .expired = store(root, at: later).get(old.ref.id, paddock: p) else { Issue.record("expected expired"); return }
    }
    @Test func tombstonesFadeAfter30Days() throws {
        let root = tmp(), p = UUID()
        let old = try store(root, at: t0).put(text: "old", source: "lot.board", paddock: p)
        let d8 = at(8 * 86_400)
        _ = try store(root, at: d8).put(text: "new", source: "lot.board", paddock: p)   // sweeps, leaves a tombstone
        let d50 = at(39 * 86_400)   // 31 days after d8
        _ = try store(root, at: d50).put(text: "newer", source: "lot.board", paddock: p)
        guard case .notFound = store(root, at: d50).get(old.ref.id, paddock: p) else { Issue.record("expected notFound"); return }
    }
    @Test func anotherPaddockNeverSeesIt() throws {
        let root = tmp(), p = UUID(), other = UUID(), s = store(root, at: t0)
        let r = try s.put(text: "secret", source: "lot.board", paddock: p)
        guard case .notFound = s.get(r.ref.id, paddock: other) else { Issue.record("expected notFound"); return }
        guard case .notFound = s.get("r-00000000", paddock: p) else { Issue.record("expected notFound"); return }
    }
    @Test func forgedIdsNeverBuildAPath() throws {
        let root = tmp(), p = UUID(), s = store(root, at: t0)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("results"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: root.appendingPathComponent("x.json"))
        for bad in ["../../x", "../x", "r-../x", "r-1A2B3C4D", "r-1a2b3c4", "", "r-1a2b3c4d/../../x"] {
            guard case .notFound = s.get(bad, paddock: p) else { Issue.record("expected notFound for \(bad)"); return }
        }
    }
    @Test func storedTextIsSanitisedButKeepsLines() throws {
        let root = tmp(), p = UUID(), s = store(root, at: t0)
        let r = try s.put(text: "# T\u{202E}itle\nline\u{1B}[31m two\nsource of \u{200B}it", source: "co\u{202E}llie_run\nx", paddock: p)
        for t in [r.full, r.summary, r.index.joined(), r.source] {
            #expect(!t.unicodeScalars.contains { $0.properties.generalCategory == .format || $0.value == 0x1B })
        }
        #expect(!r.source.contains("\n"))
        #expect(r.full.split(separator: "\n").count == 3)
    }
    @Test func bigOutputIsCappedWithMarker() throws {
        let root = tmp(), p = UUID(), s = store(root, at: t0)
        let r = try s.put(text: String(repeating: "abcdefghi\n", count: 40_000), source: "lot.board", paddock: p)
        #expect(r.full.utf8.count <= StoredResult.fullMaxBytes && r.full.hasSuffix(StoredResult.cutMarker))
        #expect(r.bytes == 400_000)
    }

    // R4: the same text from the same source is one result, not two.
    @Test func identicalTextIsStoredOnce() throws {
        let root = tmp(), p = UUID()
        let a = try store(root, at: t0).put(text: "same", source: "lot.board", paddock: p)
        let b = try store(root, at: at(10)).put(text: "same", source: "lot.board", paddock: p)
        let c = try store(root, at: at(20)).put(text: "other", source: "lot.board", paddock: p)
        #expect(a.ref == b.ref && a.ref != c.ref)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("results/\(p.uuidString)").path)
        #expect(files.filter { $0.hasSuffix(".json") }.count == 2)
    }
    // R4: polled reads (`check`, `events`) have their own small quota and never push out the rest.
    @Test func polledReadsHaveTheirOwnQuota() throws {
        let root = tmp(), p = UUID()
        let kept = try store(root, at: t0).put(text: "board", source: "lot.board", paddock: p)
        for i in 0..<(ResultStore.maxPolled + 20) { _ = try store(root, at: at(Double(i + 1))).put(text: "poll \(i)", source: "events", paddock: p) }
        let s = store(root, at: at(500))
        #expect(found(s.get(kept.ref.id, paddock: p)) != nil)
        let polled = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("results/\(p.uuidString)/poll").path)
        #expect(polled.filter { $0.hasSuffix(".json") }.count == ResultStore.maxPolled)
    }
    // R4: a ref named in a state or a report survives the count cap.
    @Test func aRefNamedInAStateOrAReportIsPinned() throws {
        let root = tmp(), p = UUID(), fm = FileManager.default
        let inState = try store(root, at: t0).put(text: "s", source: "lot.board", paddock: p)
        let inReport = try store(root, at: at(1)).put(text: "r", source: "lot.board", paddock: p)
        let plain = try store(root, at: at(2)).put(text: "p", source: "lot.board", paddock: p)
        try fm.createDirectory(at: root.appendingPathComponent("state"), withIntermediateDirectories: true)
        try Data(#"{"refs":[{"result":{"id":"\#(inState.ref.id)"}}]}"#.utf8).write(to: root.appendingPathComponent("state/\(UUID().uuidString.lowercased()).json"))
        let w = root.appendingPathComponent("attempts/\(UUID().uuidString.lowercased())")
        try fm.createDirectory(at: w, withIntermediateDirectories: true)
        try Data(#"{"refs":["\#(inReport.ref.id)"]}"#.utf8).write(to: w.appendingPathComponent("t.1.report.json"))
        for i in 0..<ResultStore.maxCount { _ = try store(root, at: at(Double(10 + i))).put(text: "n\(i)", source: "lot.board", paddock: p) }
        let s = store(root, at: at(1000))
        #expect(found(s.get(inState.ref.id, paddock: p)) != nil)
        #expect(found(s.get(inReport.ref.id, paddock: p)) != nil)
        guard case .expired = s.get(plain.ref.id, paddock: p) else { Issue.record("an unpinned old one goes"); return }
    }
    // R6: a gated read (`check`) is the creator's only: any other terminal reads "not found".
    @Test func aGatedResultIsTheCreatorsOnly() throws {
        let root = tmp(), p = UUID(), me = UUID(), other = UUID(), s = store(root, at: t0)
        let r = try s.put(text: "scrollback with a secret", source: "check", paddock: p, creator: me)
        #expect(found(s.get(r.ref.id, paddock: p, caller: me)) != nil)
        guard case .notFound = s.get(r.ref.id, paddock: p, caller: other) else { Issue.record("expected notFound"); return }
        guard case .notFound = s.get(r.ref.id, paddock: p, caller: nil) else { Issue.record("expected notFound"); return }
        let open = try s.put(text: "plain", source: "lot.board", paddock: p)
        #expect(found(s.get(open.ref.id, paddock: p, caller: other)) != nil)
        // the same text checked by another terminal is another result
        #expect(try s.put(text: "scrollback with a secret", source: "check", paddock: p, creator: other).ref != r.ref)
    }
    // R5: a deleted paddock's results go; an idle paddock is swept too (at most once an hour).
    @Test func sweepAllRemovesGonePaddocksAndAgesTheRest() throws {
        let root = tmp(), live = UUID(), gone = UUID(), fm = FileManager.default
        let old = try store(root, at: t0).put(text: "old", source: "lot.board", paddock: live)
        _ = try store(root, at: t0).put(text: "x", source: "lot.board", paddock: gone)
        try fm.createDirectory(at: root.appendingPathComponent("results/not-a-uuid"), withIntermediateDirectories: true)
        let d8 = at(8 * 86_400)
        store(root, at: d8).sweepAll(known: [live])
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("results/\(gone.uuidString)").path))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("results/not-a-uuid").path))   // not a paddock's: left alone
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("results/\(live.uuidString)/\(old.ref.id).json").path))
        // within the hour a second sweep does nothing; past it, it runs
        let again = UUID()
        _ = try store(root, at: d8).put(text: "y", source: "lot.board", paddock: again)
        store(root, at: at(8 * 86_400 + 60)).sweepAll(known: [live])
        #expect(fm.fileExists(atPath: root.appendingPathComponent("results/\(again.uuidString)").path))
        store(root, at: at(8 * 86_400 + 3_700)).sweepAll(known: [live])
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("results/\(again.uuidString)").path))
    }
}
