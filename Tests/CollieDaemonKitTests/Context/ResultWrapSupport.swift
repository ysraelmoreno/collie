import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Shared by ResultCommandsTests and OutputWrapTests: a daemon with two paddocks (`k`, `k2`, each a folder with its own
/// `collie-work.json`), a terminal in each, a pasture terminal (cwd a folder with the same retired key), and a lot
/// of A and B with big board posts so that `lot.board` is a read well above the `commandOutput` budget.
struct WrapTerm { var id: String; var token: String }

struct WrapEnv {
    var d: Daemon, p: Paths
    var a: WrapTerm        // paddock k
    var b: WrapTerm        // paddock k2
    var pasture: WrapTerm  // no paddock
}

func wrapAdmin(_ e: (d: Daemon, p: Paths), _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "x", token: e.d.adminToken, command: cmd, args: args), to: e.p.socket, timeoutSeconds: 60)
}
func wrapCall(_ e: WrapEnv, _ t: WrapTerm, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "m", terminalId: t.id, token: t.token, command: cmd, args: args), to: e.p.socket, timeoutSeconds: 60)
}
func wrapObj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { o } else { [:] } }
func wrapStr(_ v: JSONValue?) -> String? { if case .string(let s)? = v { s } else { nil } }

/// Writes the retired `{"context":{"budget":<projectKey>}}` in both paddock folders and the pasture folder: D9, the
/// daemon no longer reads it, so `false` must change nothing (the wrap is a fixed stage of the router).
func withWrapEnv(projectKey: Bool, _ body: (WrapEnv) async throws -> Void) async throws {
    let fm = FileManager.default
    func folder(_ n: String) throws -> URL {
        let u = fm.temporaryDirectory.appendingPathComponent("wrap-\(n)-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        try Data(#"{"context":{"budget":\#(projectKey)}}"#.utf8).write(to: u.appendingPathComponent("collie-work.json"))
        return u
    }
    let k = try folder("k"), k2 = try folder("k2"), past = try folder("p")
    defer { for u in [k, k2, past] { try? fm.removeItem(at: u) } }
    try await withDaemon { d, p in
        let e0 = (d: d, p: p)
        #expect(try await wrapAdmin(e0, "paddock.create", ["name": .string("k"), "folder": .string(k.path)]).ok)
        #expect(try await wrapAdmin(e0, "paddock.create", ["name": .string("k2"), "folder": .string(k2.path)]).ok)
        func spawn(_ name: String, _ extra: [String: JSONValue]) async throws -> WrapTerm {
            var args: [String: JSONValue] = ["name": .string(name), "preset": .string("shell")]
            args.merge(extra) { $1 }
            let r = try await wrapAdmin(e0, "admin.spawn", args)
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
            return WrapTerm(id: id, token: try await tokenOf(d, id))
        }
        let a = try await spawn("A", ["paddock": .string("k")]), b = try await spawn("B", ["paddock": .string("k2")])
        let pasture = try await spawn("P", ["cwd": .string(past.path)])
        let e = WrapEnv(d: d, p: p, a: a, b: b, pasture: pasture)
        #expect(try await wrapAdmin(e0, "lot.create", ["name": .string("L"), "members": .string("A,P")]).ok)
        for i in 0..<12 {
            let text = "post \(i): " + String(repeating: "board text with words ", count: 40)
            let r = try await wrapCall(e, a, "lot.post", ["kind": .string("status"), "text": .string(text)])
            #expect(r.ok, "\(r)")
        }
        try await body(e)
    }
}

func wrapMetricLines(_ p: Paths) -> [[String: Any]] {
    let raw = (try? String(contentsOf: p.root.appendingPathComponent("metrics/context.jsonl"), encoding: .utf8)) ?? ""
    return raw.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
}
