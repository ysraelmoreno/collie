import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// D9: `memory.doc-search --kind` is always available; the retired `context.packet: false` in `collie-work.json`
/// no longer empties it.
@Suite(.serialized, .daemonPt) struct DocSearchKindTests {
    @Test func specKindFindsTheRepoSpecWhateverTheProjectFileSays() async throws {
        let hits = try await search(engine: true)
        #expect(!hits.isEmpty)
    }
    /// The daemon's brake (`COLLIE_CONTEXT=off`, here the router's config): `--kind` answers `[]`.
    @Test func theBrakeAnswersAnEmptyList() async throws {
        let hits = try await search(engine: false)
        #expect(hits.isEmpty)
    }

    private func search(engine: Bool) async throws -> [JSONValue] {
        let repo = try await makeRepo()
        try Data(#"{"version":1,"context":{"packet":false}}"#.utf8).write(to: repo.appendingPathComponent(ProjectWorkConfig.fileName))
        let specs = repo.appendingPathComponent("docs/specs")
        try FileManager.default.createDirectory(at: specs, withIntermediateDirectories: true)
        try "# Zebrafish rotation\n\nThe zebrafish rotation plan says the daemon restarts the session.\n"
            .write(to: specs.appendingPathComponent("zebra.md"), atomically: true, encoding: .utf8)
        var hits: [JSONValue] = []
        try await withDaemon(configure: { $0.contextEngine = engine }) { d, p in
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                              args: ["name": .string("R"), "preset": .string("shell"), "cwd": .string(repo.path)]), timeoutSeconds: 60)
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
            let token = try await tokenOf(d, id)
            let found = try await send(p, Request(id: "q", terminalId: id, token: token, command: "memory.doc-search",
                                                  args: ["query": .string("zebrafish"), "kind": .string("spec")]), timeoutSeconds: 60)
            guard case .array(let h)? = found.result else { Issue.record("\(found)"); return }
            hits = h
        }
        return hits
    }
}
