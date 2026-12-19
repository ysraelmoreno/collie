import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Module 2, task 9: `state.set` / `state.show` act on the caller's own active work, behind `context.state`.
private struct Term { var id: String; var token: String; var uuid: UUID { UUID(uuidString: id)! } }

private func spawnIn(_ d: Daemon, _ p: Paths, _ name: String, cwd: URL) async throws -> Term {
    let args: [String: JSONValue] = ["name": .string(name), "preset": .string("shell"), "cwd": .string(cwd.path)]
    let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: args), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    return Term(id: id, token: try await tokenOf(d, id))
}
private func call(_ d: Daemon, _ p: Paths, _ t: Term?, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "c", terminalId: t?.id, token: t?.token ?? d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}
private func output(_ r: Response) -> String { if case .object(let o)? = r.result, case .string(let s)? = o["output"] { s } else { "<\(r)>" } }
private func config(_ dir: URL, state: Bool) throws {
    try Data((state ? #"{"version":1,"context":{"state":true}}"# : #"{"version":1}"#).utf8)
        .write(to: dir.appendingPathComponent(ProjectWorkConfig.fileName))
}
private func started(_ d: Daemon, _ p: Paths, state: Bool, name: String = "S") async throws -> (Term, URL, UUID) {
    let repo = try await makeRepo()
    try config(repo, state: state)
    let t = try await spawnIn(d, p, name, cwd: repo)
    #expect(try await call(d, p, t, "work.start", ["title": .string("W")]).ok)
    let w = try #require(try await d.router.work.active(terminal: t.uuid))
    return (t, repo, w.id)
}

@Suite(.serialized, .daemonPt) struct StateCommandTests {
    @Test func setThenShowRendersTheState() async throws {
        try await withDaemon { d, p in
            let (t, _, _) = try await started(d, p, state: true)
            #expect(try await call(d, p, t, "state.set", ["goal": .string("ship it"), "decision": .string("use X"),
                                                          "failed": .string("build::no linker"), "ref": .string("a1b2c3d4")]).ok)
            #expect(try await call(d, p, t, "state.set", ["decision": .string("and Y"), "next": .string("run tests")]).ok)
            let shown = output(try await call(d, p, t, "state.show"))
            for want in ["ship it", "use X", "and Y", "build: no linker", "run tests", "a1b2c3d4"] { #expect(shown.contains(want), "\(want) in \(shown)") }
        }
    }

    @Test func longTextIsCutNeverRefused() async throws {
        try await withDaemon { d, p in
            let (t, _, wid) = try await started(d, p, state: true)
            let r = try await call(d, p, t, "state.set", ["goal": .string(String(repeating: "g", count: 5000))])
            #expect(r.ok, "\(r)")
            let s = try #require(StateStore(root: p.root).load(work: wid))
            #expect(s.goal.utf8.count <= AgentState.goalMax)
        }
    }

    @Test func offAnswersDisabledAndWritesNothing() async throws {
        try await withDaemon { d, p in
            let (t, _, wid) = try await started(d, p, state: false)
            let r = try await call(d, p, t, "state.set", ["goal": .string("x")])
            #expect(r.ok && (output(r).contains("desligado") || output(r).contains("off")))
            let shown = output(try await call(d, p, t, "state.show"))
            #expect(shown.contains("off") || shown.contains("desligado"))
            #expect(!FileManager.default.fileExists(atPath: StateStore(root: p.root).file(work: wid).path))
            #expect(!FileManager.default.fileExists(atPath: p.root.appendingPathComponent("state").path))
        }
    }

    @Test func noActiveWorkIsNotFound() async throws {
        try await withDaemon { d, p in
            let repo = try await makeRepo(); try config(repo, state: true)
            let t = try await spawnIn(d, p, "N", cwd: repo)
            #expect(try await call(d, p, t, "state.show").error?.code == .notFound)
            #expect(try await call(d, p, nil, "state.show").error?.code == .notFound)   // admin has no work
        }
    }

    @Test func eachTerminalSeesOnlyItsOwnWorksState() async throws {
        try await withDaemon { d, p in
            let (a, _, _) = try await started(d, p, state: true)
            let (b, _, _) = try await started(d, p, state: true, name: "T")
            #expect(try await call(d, p, a, "state.set", ["goal": .string("only-a")]).ok)
            #expect(output(try await call(d, p, a, "state.show")).contains("only-a"))
            #expect(!output(try await call(d, p, b, "state.show")).contains("only-a"))
        }
    }

    @Test func emptySetIsRefused() async throws {
        try await withDaemon { d, p in
            let (t, _, _) = try await started(d, p, state: true)
            #expect(try await call(d, p, t, "state.set").error?.code == .invalidArgs)
        }
    }

    @Test func refKindsAreRecognised() {
        #expect(CommandRouter.stateRef("r-0123abcd") == .result(ResultRef(id: "r-0123abcd")))
        #expect(CommandRouter.stateRef("0123abcd") == .memory("0123abcd"))
        #expect(CommandRouter.stateRef("docs/x.md") == .path("docs/x.md"))
    }
}
