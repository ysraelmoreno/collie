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
        let r = try s.put(text: "x", source: "check", paddock: p)
        let dir = root.appendingPathComponent("results/\(p.uuidString)")
        #expect(perms(dir) == 0o700)
        #expect(perms(dir.appendingPathComponent("\(r.ref.id).json")) == 0o600)
    }
    @Test func the201stEvictsTheFirstWhichAnswersExpired() throws {
        let root = tmp(), p = UUID()
        var first: String?
        for i in 0..<201 {
            let r = try store(root, at: at(Double(i))).put(text: "n\(i)", source: "check", paddock: p)
            if i == 0 { first = r.ref.id }
        }
        let s = store(root, at: at(300))
        guard case .expired = s.get(first!, paddock: p) else { Issue.record("expected expired"); return }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("results/\(p.uuidString)").path)
        #expect(files.filter { $0.hasSuffix(".json") }.count == 200)
    }
    @Test func eightDayOldResultIsExpired() throws {
        let root = tmp(), p = UUID()
        let r = try store(root, at: t0).put(text: "old", source: "check", paddock: p)
        let day = 86_400.0
        #expect(found(store(root, at: at(6 * day)).get(r.ref.id, paddock: p)) != nil)
        guard case .expired = store(root, at: at(8 * day)).get(r.ref.id, paddock: p) else { Issue.record("expected expired"); return }
    }
    @Test func eightDayOldResultIsSweptOnTheNextPut() throws {
        let root = tmp(), p = UUID()
        let old = try store(root, at: t0).put(text: "old", source: "check", paddock: p)
        let later = at(8 * 86_400)
        _ = try store(root, at: later).put(text: "new", source: "check", paddock: p)
        let dir = root.appendingPathComponent("results/\(p.uuidString)")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(old.ref.id).json").path))
        guard case .expired = store(root, at: later).get(old.ref.id, paddock: p) else { Issue.record("expected expired"); return }
    }
    @Test func tombstonesFadeAfter30Days() throws {
        let root = tmp(), p = UUID()
        let old = try store(root, at: t0).put(text: "old", source: "check", paddock: p)
        let d8 = at(8 * 86_400)
        _ = try store(root, at: d8).put(text: "new", source: "check", paddock: p)   // sweeps, leaves a tombstone
        let d50 = at(39 * 86_400)   // 31 days after d8
        _ = try store(root, at: d50).put(text: "newer", source: "check", paddock: p)
        guard case .notFound = store(root, at: d50).get(old.ref.id, paddock: p) else { Issue.record("expected notFound"); return }
    }
    @Test func anotherPaddockNeverSeesIt() throws {
        let root = tmp(), p = UUID(), other = UUID(), s = store(root, at: t0)
        let r = try s.put(text: "secret", source: "check", paddock: p)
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
        let r = try s.put(text: String(repeating: "abcdefghi\n", count: 40_000), source: "check", paddock: p)
        #expect(r.full.utf8.count <= StoredResult.fullMaxBytes && r.full.hasSuffix(StoredResult.cutMarker))
        #expect(r.bytes == 400_000)
    }
}
