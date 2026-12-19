import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func withStore(_ body: (StateStore, URL) throws -> Void) rethrows {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sst-\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(StateStore(root: dir), dir)
}
private func mode(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int) ?? -1 }

/// Module 2, task 3: `<root>/state/<work id>.json`.
@Suite struct StateStoreTests {
    @Test func savesAndLoadsWithPrivateModes() throws {
        try withStore { store, root in
            let w = UUID()
            let s = AgentState(goal: "g", done: ["a"], next: "n", refs: [.memory("abcd1234")], updatedAt: t0)
            #expect(store.save(s, work: w))
            let url = store.file(work: w)
            #expect(url.path == root.appendingPathComponent("state/\(w.uuidString.lowercased()).json").path)
            #expect(mode(url.path) == 0o600)
            #expect(mode(url.deletingLastPathComponent().path) == 0o700)
            #expect(store.load(work: w) == s)
        }
    }

    @Test func badFilesReadAsNil() throws {
        try withStore { store, _ in
            let w = UUID(), url = store.file(work: w)
            #expect(store.load(work: w) == nil)                                     // no file
            Handoff.write("not json", to: url)
            #expect(store.load(work: w) == nil)
            Handoff.write(#"{"version":2,"goal":"g","decisions":[],"done":[],"failed":[],"next":"","refs":[],"updatedAt":"2027-01-15T08:00:00Z"}"#, to: url)
            #expect(store.load(work: w) == nil)                                     // another version
            Handoff.write(#"{"version":1,"goal":""# + String(repeating: "a", count: 9000) + #"","decisions":[],"done":[],"failed":[],"next":"","refs":[],"updatedAt":"2027-01-15T08:00:00Z"}"#, to: url)
            #expect(store.load(work: w) == nil)                                     // over 8 KiB
            Handoff.write(#"{"version":1,"goal":"a\nb","decisions":[],"done":[],"failed":[],"next":"","refs":[{"kind":"path","value":"../x"}],"updatedAt":"2027-01-15T08:00:00Z"}"#, to: url)
            let s = try #require(store.load(work: w))                               // hand-edited: cleaned again on load
            #expect(s.goal == "a b" && s.refs.isEmpty)
        }
    }

    @Test func saveCleansAndCaps() throws {
        try withStore { store, _ in
            let w = UUID()
            store.save(AgentState(goal: String(repeating: "x", count: 1000) + "\n", updatedAt: t0), work: w)
            let s = try #require(store.load(work: w))
            #expect(s.goal.utf8.count <= AgentState.goalMax && !s.goal.contains("\n"))
        }
    }

    @Test func updateNeverOverwritesAnUnreadableFile() throws {
        // review S4: absent starts empty; unreadable is moved aside to `<id>.json.bad`, never overwritten
        try withStore { store, _ in
            let w = UUID(), url = store.file(work: w)
            let newer = #"{"version":2,"goal":"keep me","decisions":[],"done":[],"failed":[],"next":"","refs":[],"updatedAt":"2027-01-15T08:00:00Z"}"#
            Handoff.write(newer, to: url)
            #expect(store.update(work: w, now: t0) { $0.done.append("a") })
            let bad = url.appendingPathExtension("bad")
            let moved = try String(contentsOf: bad, encoding: .utf8), now = try #require(store.load(work: w))
            #expect(moved == newer && now.done == ["a"])
            let absent = UUID()                                                     // no file: no `.bad`
            #expect(store.update(work: absent, now: t0) { $0.goal = "g" })
            #expect(!FileManager.default.fileExists(atPath: store.file(work: absent).appendingPathExtension("bad").path))
        }
    }

    @Test func concurrentUpdatesKeepEveryField() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sst-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(root: dir), w = UUID()
        await withTaskGroup(of: Void.self) { g in
            for i in 0..<8 { g.addTask { store.update(work: w, now: t0) { $0.done.append("d\(i)") } } }
        }
        let s = try #require(store.load(work: w))
        #expect(Set(s.done) == Set((0..<8).map { "d\($0)" }))
        #expect(s.updatedAt == t0)
    }
}
