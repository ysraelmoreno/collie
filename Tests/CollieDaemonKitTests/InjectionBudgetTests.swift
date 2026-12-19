import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private struct Term { var id: String; var token: String }
private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: String] = [:]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "x", token: d.adminToken, command: cmd, args: args.mapValues { .string($0) }),
                                    to: p.socket, timeoutSeconds: 60)
}
private func spawn(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL, _ extra: [String: String]) async throws -> Term {
    let r = try await admin(d, p, "admin.spawn", ["name": name, "cwd": cwd.path].merging(extra) { a, _ in a })
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    return Term(id: id, token: try await tokenOf(d, id, echo: extra["echo"] != "no"))
}
private func cursorTerm(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL) async throws -> Term {
    let bin = FileManager.default.temporaryDirectory.appendingPathComponent("fake-cursor-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let exe = bin.appendingPathComponent("cursor-agent")
    try "#!/bin/sh\necho T=$COLLIE_TOKEN\nexec sleep 120\n".write(to: exe, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
    var t = try await spawn(d, p, name, cwd: cwd, ["preset": "custom", "command": exe.path, "echo": "no"])
    t.token = try await tokenOf(d, t.id, echo: false)
    return t
}
private func shellTerm(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL) async throws -> Term {
    try await spawn(d, p, name, cwd: cwd, ["preset": "shell"])
}
private func start(_ p: Paths, _ t: Term) async throws -> String {
    let r = try await UnixSocketClient.send(Request(id: "m", terminalId: t.id, token: t.token, command: "memory.hookContext"), to: p.socket, timeoutSeconds: 60)
    if case .object(let o)? = r.result, case .string(let s)? = o["output"] { return s }
    return "<\(r)>"
}
private func put(_ s: RepoMemory, _ recs: [MemoryRecord]) async throws { try await s.run { m in for r in recs { _ = try m.store.save(r) } } }
private func filler(_ n: Int) -> [MemoryRecord] {
    (0..<n).map { MemoryRecord(kind: .decision, subject: "e\($0)", title: "Emulador \($0) trava o scrcpy açaí ção",
                               body: String(repeating: "emulador lento ção ", count: 12), pinned: $0 < 25, origin: "T (claude)") }
}
private func setMode(_ p: Paths, _ mode: String) throws {
    try FileManager.default.createDirectory(at: p.root, withIntermediateDirectories: true)
    try Data(#"{"cursorMemory":"\#(mode)"}"#.utf8).write(to: p.root.appendingPathComponent("preferences.json"))
}
private func setBudget(_ repo: URL, _ on: Bool?) throws {
    let f = repo.appendingPathComponent("collie-work.json")
    guard let on else { try? FileManager.default.removeItem(at: f); return }
    try Data(#"{"context":{"budget":\#(on)}}"#.utf8).write(to: f)
}
private func metrics(_ p: Paths) -> [[String: Any]] {
    guard let s = try? String(contentsOf: p.root.appendingPathComponent("metrics/context.jsonl"), encoding: .utf8) else { return [] }
    return s.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
}

/// M1 T9/T10: the SessionStart text is pruned only behind `context.budget`; the measurement always runs.
@Suite(.serialized) struct InjectionBudgetTests {
    @Test func budgetOffAndOnWithoutPruningAreByteIdentical() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let store = await d.router.memory.repo(for: repo.path)
            try await put(store, filler(40))
            let c = try await cursorTerm(d, p, "C", cwd: repo)   // Cursor default mode (start): no clock stamp, so the text is stable
            try setBudget(repo, nil)
            let none = try await start(p, c)
            try setBudget(repo, true)
            let on = try await start(p, c)
            #expect(none == on)   // #26: no file is on
            let s = try await shellTerm(d, p, "S", cwd: repo)   // not Cursor: 4096 B memory is under 6000 B, budget changes nothing
            try setBudget(repo, false)
            let sOff = try await start(p, s)
            try setBudget(repo, true)
            let sOn = try await start(p, s)
            #expect(sOff == sOn)
        }
    }

    @Test func cursorFullMemoryBlockCappedAt6000WhenOn() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let store = await d.router.memory.repo(for: repo.path)
            try await put(store, filler(80))
            try setMode(p, "full")
            let c = try await cursorTerm(d, p, "C", cwd: repo)
            try setBudget(repo, false)
            let off = try await start(p, c)
            try setBudget(repo, true)
            let on = try await start(p, c)
            let head = try #require(off.range(of: "\n\n")).upperBound
            #expect(off.utf8.count <= 9_000)
            #expect(on.utf8.count <= off.utf8.count, "the injected total never rises")
            let orientation = off[..<off.index(before: head)].utf8.count
            #expect(on.utf8.count - orientation <= ContextBudget.bytes(.memory) + 200, "\(on.utf8.count)")   // + the stamp line
        }
    }

    @Test func metricsAlwaysRecordedWithBudgetOnField() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let store = await d.router.memory.repo(for: repo.path)
            try await put(store, filler(10))
            let c = try await cursorTerm(d, p, "C", cwd: repo)
            try setBudget(repo, nil)
            let out = try await start(p, c)
            let ls = metrics(p).filter { $0["source"] as? String == "memory.hookContext" }
            let chans = Set(ls.compactMap { $0["channel"] as? String })
            #expect(chans == ["orientation", "memory", "rules"], "\(chans)")
            #expect(ls.allSatisfy { $0["budgetOn"] as? Bool == true && $0["agent"] as? String == "cursor" && $0["where"] != nil })   // no file: on (#26)
            let orient = try #require(ls.first { $0["channel"] as? String == "orientation" })
            #expect((orient["bytesOut"] as? Int ?? 0) > 0 && (orient["bytesOut"] as? Int ?? 0) <= out.utf8.count)
            let sum = ls.reduce(0) { $0 + ($1["bytesOut"] as? Int ?? 0) }
            #expect(sum <= out.utf8.count, "channels never exceed what the agent got")
            try setBudget(repo, true)
            _ = try await start(p, c)
            #expect(metrics(p).contains { $0["budgetOn"] as? Bool == true })
        }
    }

    @Test func orientationCapStaysTheCurrentOne() {
        #expect(CollieOrientation.limit == 1500)
        #expect(CollieOrientation.limit <= ContextBudget.limit(.orientation) * 4)
        let t = CollieOrientation.text(terminal: "t", isShepherd: true, paddock: "p", peers: (0..<30).map { "peer-\($0)-xxxxxxxxxxxxxxxxxxxx" },
                                       panels: [], morePanels: true, agent: "cursor", memoryTask: true, candidates: 3)
        #expect(t.count <= CollieOrientation.limit)
        #expect(ContextBudget.tokens(t) <= ContextBudget.limit(.orientation))   // ASCII fixture: 1500 chars = 375 tokens
    }
}
