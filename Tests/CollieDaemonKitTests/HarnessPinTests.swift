import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hb1 (docs/superpowers/specs/harness2/hb1.md, B1 of rev-h): the agent does not loosen its own rule by moving HEAD.
/// The paddock's base (`HarnessPin`) applies unless HEAD's read is at least as strict; only `harness.adopt` (admin) loosens.

private let base = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" } ],
                               "protect": ["scripts/ci/**"] } } }
"""
private let advisory = base.replacingOccurrences(of: #""mode": "block""#, with: #""mode": "advisory""#)
private let ruleRemoved = #"{ "version": 1, "smoke": "echo smoke", "harness": { "guardrails": { "protect": ["scripts/ci/**"] } } }"#
private let noHarness = #"{ "version": 1, "smoke": "echo smoke" }"#
private let stricter = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" },
                                         { "match": "rm -rf*", "mode": "block" } ],
                               "protect": ["scripts/ci/**", "docs/**"] } } }
"""

private func cfg(_ text: String) throws -> ProjectWorkConfig {
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return ok.config
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private let sha = String(repeating: "a", count: 40), sha2 = String(repeating: "b", count: 40)
private let pin = HarnessPin.Pin(head: sha, data: Data(base.utf8))
/// HEAD read with `text` committed at `sha2`.
private func head(_ text: String) throws -> (HarnessHook.Loaded, String?, Data?) { (.file(try cfg(text)), sha2, Data(text.utf8)) }
private func effective(_ h: (HarnessHook.Loaded, String?, Data?), pin p: HarnessPin.Pin? = pin) -> (loaded: HarnessHook.Loaded, sha: String?, save: HarnessPin.Pin?) {
    HarnessPin.effective(h.0, sha: h.1, data: h.2, pin: p)
}
private func tool(_ name: String, _ input: [String: String]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["session_id": "s", "tool_name": name, "tool_input": input])
}
private func pretool(_ payload: Data, _ l: HarnessHook.Loaded) async -> HarnessHook.Reply {
    var s = HarnessHook.Session()
    return await HarnessHook.pretool(payload: payload, loaded: l, loopRunning: false, root: "/repo", session: &s, ask: { _ in nil })
}
private func denied(_ r: HarnessHook.Reply, _ text: String) -> Bool { if case .deny(let m) = r { m.contains(text) } else { false } }

private func git(_ args: [String], _ dir: URL) async throws {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
}
private func string(_ r: Response, _ k: String) -> String? { if case .object(let o)? = r.result, case .string(let s)? = o[k] { s } else { nil } }

/// A repository with `base` committed and two shell terminals in it (the second one a worker, spawned later by `body`).
private func rig(_ body: (URL, Daemon, Paths, _ spawn: (String) async throws -> (String, String)) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    try await commit("collie-work.json", base, in: repo)
    try await withDaemon { d, p in
        try await body(repo, d, p) { name in
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                              args: ["name": .string(name), "preset": .string("shell"), "cwd": .string(repo.path)]))
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
            return (id, try await tokenOf(d, id))
        }
    }
}
private func explain(_ p: Paths, _ t: (String, String), _ command: String = "git push origin main") async throws -> Response {
    try await send(p, Request(id: "e", terminalId: t.0, token: t.1, command: "harness.explain", args: ["command": .string(command)]))
}

@Suite struct HarnessPinTests {
    // MARK: pure

    @Test func aLooserHeadKeepsTheBase() async throws {
        for loose in [advisory, ruleRemoved, noHarness] {
            let e = effective(try head(loose))
            #expect(e.loaded == .pinned(try cfg(base), warning: HarnessPin.looser) && e.save == nil && e.sha == sha, "\(loose)")
            let r = await pretool(tool("Bash", ["command": "git push origin main"]), e.loaded)
            #expect(denied(r, "push é do dono") && denied(r, "mais frouxa"), "\(r)")
        }
    }

    @Test func noFileUnreadableOrNoCommitKeepTheBase() async throws {
        for h: (HarnessHook.Loaded, String?, Data?) in [(.file(nil), sha2, nil), (.unreadable("JSON inválido"), sha2, nil), (.file(nil), nil, nil)] {
            let e = effective(h)
            #expect(e.loaded == .pinned(try cfg(base), warning: HarnessPin.looser) && e.save == nil, "\(h)")
            #expect(denied(await pretool(tool("Bash", ["command": "git push"]), e.loaded), "push é do dono"))
        }
    }

    @Test func aStricterHeadIsAdoptedAndBecomesTheBase() throws {
        let e = effective(try head(stricter))
        #expect(e.loaded == .file(try cfg(stricter)) && e.sha == sha2)
        #expect(e.save == HarnessPin.Pin(head: sha2, data: Data(stricter.utf8)))
        // a mode raised is stricter too
        let asked = HarnessPin.Pin(head: sha, data: Data(base.replacingOccurrences(of: #""mode": "block""#, with: #""mode": "ask""#).utf8))
        #expect(effective(try head(base), pin: asked).save == HarnessPin.Pin(head: sha2, data: Data(base.utf8)))
        // the same file again writes nothing
        #expect(effective(try head(base)).save == nil)
    }

    @Test func theFirstReadableHarnessBecomesTheBaseAndNoneAllows() async throws {
        let first = effective(try head(base), pin: nil)
        #expect(first.loaded == .file(try cfg(base)) && first.save == HarnessPin.Pin(head: sha2, data: Data(base.utf8)))
        let none = effective(try head(noHarness), pin: nil)
        #expect(none.save == nil)
        #expect(await pretool(tool("Bash", ["command": "git push"]), none.loaded) == .none)
        #expect(effective((.file(nil), nil, nil), pin: nil).loaded == .file(nil))
    }

    @Test func strictnessComparesRulesModesAndNamedChecks() throws {
        let gate = #"{ "version": 1, "gate": "make check", "harness": { "commit": { "run": "gate", "mode": "block" } } }"#
        #expect(try cfg(gate).isAtLeastAsStrict(as: cfg(gate)))
        #expect(!(try cfg(gate.replacingOccurrences(of: "make check", with: "true")).isAtLeastAsStrict(as: cfg(gate))))
        #expect(!(try cfg(gate.replacingOccurrences(of: "block", with: "advisory")).isAtLeastAsStrict(as: cfg(gate))))
        #expect(try cfg(stricter).isAtLeastAsStrict(as: cfg(base)))
        #expect(!(try cfg(base).isAtLeastAsStrict(as: cfg(stricter))))   // protect and deny must be supersets
        #expect(try cfg(noHarness).isAtLeastAsStrict(as: cfg(noHarness)))
    }

    @Test func collieWorkJsonAndDotCollieAreProtectedByDefault() async throws {
        let l = HarnessHook.Loaded.file(try cfg(#"{ "version": 1, "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "advisory" } ] } } }"#))
        #expect(denied(await pretool(tool("Edit", ["file_path": "/repo/collie-work.json"]), l), "protect 'collie-work.json'"))
        #expect(denied(await pretool(tool("Write", ["file_path": ".collie/briefs/x.md"]), l), ".collie/**"))
        #expect(denied(await pretool(tool("Bash", ["command": "echo '{}' > collie-work.json"]), l), "protect 'collie-work.json'"))
        #expect(denied(await pretool(tool("Bash", ["command": "sed -i '' s/block/advisory/ collie-work.json"]), l), "protect 'collie-work.json'"))
        // a write target it cannot see fails closed even with no `protect` in the file
        if case .deny = await pretool(tool("Bash", ["command": "echo x > $F"]), l) {} else { Issue.record("escrita dinâmica passou") }
        #expect(await pretool(tool("Edit", ["file_path": "/repo/Sources/a.swift"]), l) == .none)
    }

    @Test func theGitHooksApplyTheBase() async throws {
        let gate = try cfg(#"{ "version": 1, "gate": "false", "harness": { "commit": { "run": "gate", "mode": "block" } } }"#)
        let o = await HarnessGitHooks.decide(.preCommit, loaded: .pinned(gate, warning: HarnessPin.looser), loopRunning: false,
                                             run: { _, _ in HarnessHook.Ran(ok: false, output: "falhou") }, ask: { _ in nil })
        #expect(o.exit == 1, "\(o)")
    }

    // MARK: the daemon

    @Test func movingHeadDoesNotLoosenTheRule() async throws {
        try await rig { repo, _, p, spawn in
            let t = try await spawn("T")
            #expect(string(try await explain(p, t), "mode") == "block")   // the first read pins the base
            // a looser file committed, then the commit that put the harness reverted, then an orphan branch
            try await commit("collie-work.json", advisory, in: repo)
            var e = try await explain(p, t)
            #expect(string(e, "mode") == "block" && (string(e, "output") ?? "").contains("mais frouxa"), "\(e)")
            try await git(["revert", "--no-edit", "HEAD"], repo)
            try await git(["rm", "-q", "collie-work.json"], repo)
            try await git(["commit", "-qm", "sem harness"], repo)
            #expect(string(try await explain(p, t), "mode") == "block")
            try await commit("collie-work.json", "{ isto não é json", in: repo)
            #expect(string(try await explain(p, t), "mode") == "block")
            try await git(["switch", "-q", "--orphan", "x"], repo)
            e = try await explain(p, t)
            #expect(string(e, "mode") == "block", "\(e)")
            let c = try await send(p, Request(id: "c", terminalId: t.0, token: t.1, command: "work.config", args: [:]))
            #expect((string(c, "output") ?? "").contains("mais frouxa"), "\(c)")
        }
    }

    @Test func aSummonedWorkerReadsTheSameBase() async throws {
        try await rig { repo, _, p, spawn in
            let t = try await spawn("T")
            #expect(string(try await explain(p, t), "mode") == "block")
            try await commit("collie-work.json", noHarness, in: repo)
            let worker = try await spawn("W")   // its first read comes after the loosening commit
            let e = try await explain(p, worker)
            #expect(string(e, "mode") == "block" && (string(e, "output") ?? "").contains("mais frouxa"), "\(e)")
        }
    }

    @Test func adoptIsTheAdminsAloneAndSwapsTheBase() async throws {
        try await rig { repo, d, p, spawn in
            let t = try await spawn("T")
            #expect(string(try await explain(p, t), "mode") == "block")
            try await commit("collie-work.json", advisory, in: repo)
            let byTerminal = try await send(p, Request(id: "a", terminalId: t.0, token: t.1, command: "harness.adopt", args: ["terminal": .string(t.0)]))
            #expect(!byTerminal.ok && byTerminal.error?.code == .unauthorized, "\(byTerminal)")
            #expect(string(try await explain(p, t), "mode") == "block")
            let byAdmin = try await send(p, Request(id: "a", token: d.adminToken, command: "harness.adopt", args: ["terminal": .string(t.0)]))
            #expect(byAdmin.ok, "\(byAdmin)")
            let e = try await explain(p, t)
            #expect(string(e, "mode") == "advisory" && !(string(e, "output") ?? "").contains("mais frouxa"), "\(e)")
        }
    }
}
