import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// h3: `work.config` shows the committed harness and `harness.explain` tells which rule a command hits
/// (docs/superpowers/specs/harness/h3.md). Every call goes through a terminal's token: the agent's route.

private let harnessFile = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "turnEnd": { "run": "areas", "mode": "ask" },
    "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" } ],
                    "protect": ["scripts/ci/**"],
                    "requireBefore": [ { "match": "git commit*", "check": "smoke" } ] } } }
"""

/// A repository (with `collie-work.json` committed when `file` is given) and a shell terminal in it; each call of
/// what the body gets sends `command` with `args` from that terminal, with its own token.
private func rig(_ file: String?, _ body: (URL, (String, [String: JSONValue]) async throws -> Response) async throws -> Void) async throws {
    let repo = try await makeRepo()
    defer { try? FileManager.default.removeItem(at: repo) }
    if let file { try await commit("collie-work.json", file, in: repo) }
    try await withDaemon { d, p in
        let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                          args: ["name": .string("T"), "preset": .string("shell"), "cwd": .string(repo.path)]))
        guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
        let token = try await tokenOf(d, id)
        try await body(repo) { command, args in try await send(p, Request(id: "c", terminalId: id, token: token, command: command, args: args)) }
    }
}
private func field(_ r: Response, _ k: String) -> JSONValue? { if case .object(let o)? = r.result { o[k] } else { nil } }
private func string(_ r: Response, _ k: String) -> String? { if case .string(let s)? = field(r, k) { s } else { nil } }
private func explain(_ call: (String, [String: JSONValue]) async throws -> Response, _ command: String) async throws -> Response {
    try await call("harness.explain", ["command": .string(command)])
}

@Suite struct HarnessCommandTests {
    // MARK: work.config

    @Test func workConfigListsTheCommittedHarness() async throws {
        try await rig(harnessFile) { _, call in
            let r = try await call("work.config", [:])
            #expect(r.ok, "\(r)")
            let out = string(r, "output") ?? ""
            #expect(out.contains("harness (versão commitada em"))
            #expect(out.contains("deny 'git push*': block (push é do dono)"))
            #expect(out.contains("requireBefore 'git commit*': rode smoke antes"))
            #expect(out.contains("turnEnd: areas (ask, 120 s)"))
            #expect(out.contains("protect: scripts/ci/**"))
            #expect(out.contains("PreToolUse do Claude e do Cursor") && !out.contains("vêm depois"))   // hb6 m4
            guard case .object(let h)? = field(r, "harness"), case .object(let g)? = h["guardrails"] else { Issue.record("sem harness: \(r)"); return }
            #expect(g["protect"] == .array([.string("scripts/ci/**")]))
        }
    }

    @Test func workConfigOmitsHarnessWhenTheFileHasNone() async throws {
        try await rig(#"{"version": 1, "gate": "echo g"}"#) { _, call in
            let r = try await call("work.config", [:])
            #expect(r.ok, "\(r)")
            #expect(field(r, "harness") == nil)
            #expect(!(string(r, "output") ?? "").contains("harness"))
        }
    }

    @Test func workConfigUsesTheCommitNotTheDirtyTree() async throws {
        try await rig(harnessFile) { repo, call in
            // the tree loosens the rule without committing: the committed one is what is shown
            let loose = harnessFile.replacingOccurrences(of: #""mode": "block""#, with: #""mode": "advisory""#)
            try loose.write(to: repo.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
            let r = try await call("work.config", [:])
            #expect(r.ok, "\(r)")
            #expect((string(r, "output") ?? "").contains("deny 'git push*': block"))
            #expect(!(string(r, "output") ?? "").contains("deny 'git push*': advisory"))
            let e = try await explain(call, "git push origin main")
            #expect(string(e, "mode") == "block", "\(e)")
        }
    }

    @Test func workConfigWithoutTreeFileStillShowsTheCommittedHarness() async throws {
        try await rig(harnessFile) { repo, call in
            try FileManager.default.removeItem(at: repo.appendingPathComponent("collie-work.json"))
            let r = try await call("work.config", [:])
            #expect(r.ok, "\(r)")
            #expect((string(r, "output") ?? "").hasPrefix(CommandRouter.noWorkConfig))
            #expect(field(r, "harness") != nil)
        }
    }

    // MARK: harness.explain

    @Test func explainGivesRuleModeAndMessage() async throws {
        try await rig(harnessFile) { _, call in
            let r = try await explain(call, "git push origin main")
            #expect(r.ok, "\(r)")
            #expect(string(r, "mode") == "block")
            #expect(string(r, "rule") == "guardrails.deny 'git push*'")
            #expect(string(r, "message") == "push é do dono")
            #expect(string(r, "command") == "git push origin main")
        }
    }

    @Test func commandWithoutRuleIsAllow() async throws {
        try await rig(harnessFile) { _, call in
            let r = try await explain(call, "git status")
            #expect(r.ok, "\(r)")
            #expect(string(r, "mode") == "allow")
            #expect(field(r, "rule") == nil && field(r, "message") == nil)
            #expect(field(r, "requires") == .array([]))
        }
    }

    @Test func explainSaysWhichCheckRequireBeforeAsks() async throws {
        try await rig(harnessFile) { _, call in
            let r = try await explain(call, "git commit -m x")
            #expect(r.ok, "\(r)")
            #expect(field(r, "requires") == .array([.string("smoke")]))
            #expect(string(r, "mode") == "block")
            #expect(string(r, "message") == "rode `collie harness check smoke` antes")
            #expect((string(r, "output") ?? "").contains("requireBefore exige: smoke"))
        }
    }

    @Test func controlCharactersAreCleanedFromTheAnswer() async throws {
        try await rig(harnessFile) { _, call in
            let r = try await explain(call, "git push\u{07} origin \u{1B}[31mmain\u{202E}")
            #expect(r.ok, "\(r)")
            #expect(string(r, "mode") == "block")   // unparsable or matched, never allowed
            for k in ["command", "output", "rule", "message"] {
                let s = string(r, k) ?? ""
                #expect(!s.unicodeScalars.contains { $0 != "\n" && (CharacterSet.controlCharacters.contains($0) || $0 == "\u{202E}") }, "\(k): \(s)")
            }
        }
    }

    @Test func builtInRulesApplyWithoutHarness() async throws {
        try await rig(nil) { _, call in
            let r = try await explain(call, "git commit --no-verify -m x")
            #expect(r.ok, "\(r)")
            #expect(string(r, "mode") == "block")
            #expect(string(r, "rule") == "embutida noVerify")
            #expect((string(r, "output") ?? "").contains("nenhuma harness"))
        }
    }

    @Test func explainRunsNothing() async throws {
        try await rig(harnessFile) { repo, call in
            let marker = repo.appendingPathComponent("ran")
            let r = try await explain(call, "touch \(marker.path) && git push")
            #expect(r.ok && string(r, "mode") == "block", "\(r)")
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }

    // MARK: the command

    @Test func explainIsTheOnlyHarnessCommandAndAnyTerminalMayCallIt() throws {
        let spec = try #require(Commands.spec("harness.explain"))
        #expect(spec.exposedToMCP && !spec.shepherdOnly && spec.params.map(\.name) == ["command", "terminal"])
        // no agent command writes the harness: explain, h5's git hook and doctor read; hb5's check only records evidence;
        // hb1's adopt is the app's (admin) alone; i1's init is the owner's CLI alone (the router refuses it)
        #expect(Commands.all.map(\.name).filter { $0.lowercased().contains("harness") }.sorted()
                == ["harness.adopt", "harness.check", "harness.doctor", "harness.explain", "harness.git", "harness.init"])
        #expect(Commands.spec("harness.adopt")?.exposedToMCP == false)
        let r = try ArgvParser.parse(["harness", "explain", "git push origin main"])
        #expect(r.command == "harness.explain" && r.args["command"] == .string("git push origin main"))
    }
}
