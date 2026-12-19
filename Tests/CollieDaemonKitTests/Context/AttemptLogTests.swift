import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

private let old = Date(timeIntervalSince1970: 1_000_000_000)    // years before `now`: past the 30-day retention
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let recent = Date(timeIntervalSince1970: 1_799_999_000)  // minutes before `now`

private func record(_ work: UUID, _ task: String, _ n: Int, ended: Date = now, failure: String? = nil) -> AttemptRecord {
    AttemptRecord(work: work, task: task, attempt: n, agent: "claude", outcome: failure == nil ? "done" : "failed", failure: failure,
                  startedAt: ended, endedAt: ended)
}

/// Module 3, task 6: `<root>/attempts/<work id>.jsonl`.
@Suite struct AttemptLogTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("attempt-log-\(UUID().uuidString.prefix(8))")

    @Test func appendsLinesInOrderWithPrivateModes() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = AttemptLog(root: root), w = UUID()
        #expect(log.append(record(w, "a", 1, failure: "check failed (exit 1)"), now: now))
        #expect(log.append(record(w, "a", 2), now: now))
        let all = log.all(work: w)
        #expect(all.map(\.attempt) == [1, 2] && all.map(\.outcome) == ["failed", "done"])
        #expect(log.last(work: w, task: "a")?.attempt == 2 && log.last(work: w, task: "b") == nil)
        let url = log.file(work: w)
        #expect(url.lastPathComponent == w.uuidString.lowercased() + ".jsonl")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.split(separator: "\n").count == 2 && text.hasSuffix("\n"))
        let fm = FileManager.default
        #expect((try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) == 0o600)
        #expect((try fm.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int) == 0o700)
    }

    @Test func failureIsCleanedAndCapped() {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = AttemptLog(root: root), w = UUID()
        log.append(record(w, "a", 1, failure: "\u{1B}[31mred\u{1B}[0m " + String(repeating: "x", count: 400)), now: now)
        let f = log.all(work: w).first?.failure ?? ""
        #expect(f.utf8.count <= 200 && !f.contains("\u{1B}"))
    }

    @Test func prunesOnlyLinesPastTheRetention() {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = AttemptLog(root: root, maxLines: 3, pruneBytes: 0), w = UUID()
        for n in 1...3 { log.append(record(w, "a", n, ended: old), now: now) }
        for n in 4...5 { log.append(record(w, "a", n, ended: recent), now: now) }
        #expect(log.all(work: w).map(\.attempt) == [3, 4, 5])        // the 2 oldest went, the cap holds
        for n in 6...7 { log.append(record(w, "a", n, ended: recent), now: now) }
        #expect(log.all(work: w).map(\.attempt) == [4, 5, 6, 7])     // nothing young is ever pruned, even past the cap
    }

    @Test func noFileReadsEmpty() { #expect(AttemptLog(root: root).all(work: UUID()).isEmpty) }
}
