import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc7 (docs/superpowers/specs/harness3/hc7.md, the minors of `rev-h2`): a socket failure fails closed like a timeout (m1),
/// `commit.timeout` counts in `isAtLeastAsStrict` (m2), Cursor's Shell `cwd` (m3), the socket's frame (m4), `adopt --clear` (m5).
/// The socket is a fake `Sender` (no clock, no daemon) but for `adopt`, which runs on a test daemon.

private let env = ["COLLIE_SOCKET": "/nowhere.sock", "COLLIE_TERMINAL_ID": "t", "COLLIE_TOKEN": "k"]
private let blockTimeout = Double(HarnessHook.PretoolPolicy(ask: false, failClosed: true).clientTimeout)
private let askTimeout = Double(HarnessHook.PretoolPolicy(ask: true, failClosed: true).clientTimeout)
private let bash = Data(#"{"tool_name":"Bash","tool_input":{"command":"git status"}}"#.utf8)

private func failing(_ e: ProtocolError) -> HarnessHookClient.Sender { { _, _, _ throws(ProtocolError) in throw e } }
private let refused = ProtocolError(code: .daemonUnavailable, message: "daemon não está rodando (collied)")
private let eof = ProtocolError(code: .internal, message: "connection closed before reply")
private let bigFrame = ProtocolError(code: .invalidArgs, message: "request too large")

private func reply(_ send: @escaping HarnessHookClient.Sender, timeout: Double = blockTimeout, failClosed: Bool = true,
                   event: HarnessHook.Event = .pretool, payload: Data = bash) async -> HarnessHook.Reply {
    await HarnessHookClient.reply(event: event, payload: payload, env: env, timeout: timeout, failClosed: failClosed, send: send)
}

private func cfg(_ text: String) throws -> ProjectWorkConfig {
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return ok.config
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private func commitRule(_ timeout: Int?) -> String {
    let t = timeout.map { #", "timeout": \#($0)"# } ?? ""
    return #"{ "version": 1, "harness": { "commit": { "run": "scripts/c.sh", "mode": "block"\#(t) } } }"#
}

private let protectCI = #"{ "version": 1, "harness": { "guardrails": { "protect": ["scripts/ci/**"] } } }"#
private let withHarness = #"{ "version": 1, "smoke": "echo smoke", "harness": { "guardrails": { "deny": [ { "match": "git push*", "mode": "block" } ] } } }"#

@Suite struct HarnessMinors3Tests {
    // MARK: m1/m4: a socket failure with the harness on

    @Test func refusedConnectionWithABlockHarnessDenies() async {
        guard case .deny(let m) = await reply(failing(refused)) else { Issue.record("esperava deny"); return }
        #expect(m.contains(HarnessHookClient.noAnswerText))
    }

    @Test func eofWithABlockHarnessDenies() async {
        guard case .deny(let m) = await reply(failing(eof)) else { Issue.record("esperava deny"); return }
        #expect(m.contains(HarnessHookClient.noAnswerText))
    }

    @Test func aFrameTooLargeWithABlockHarnessDenies() async {
        // the daemon's own refusal comes as an error reply, not a throw
        let tooLarge: HarnessHookClient.Sender = { _, _, _ in Response(id: "", ok: false, error: bigFrame) }
        guard case .deny(let m) = await reply(tooLarge) else { Issue.record("esperava deny"); return }
        #expect(m.contains(HarnessHookClient.noAnswerText))
        guard case .deny = await reply(failing(bigFrame)) else { Issue.record("esperava deny (lançado)"); return }
    }

    @Test func aSocketFailureWithAnAskRuleAsks() async {
        for e in [refused, eof, bigFrame] {
            guard case .ask(let m) = await reply(failing(e), timeout: askTimeout) else { Issue.record("\(e.message): esperava ask"); continue }
            #expect(m.contains(HarnessHookClient.noAnswerText))
        }
        // the JSON of each agent: Claude's `ask`, Cursor's `ask`
        let r = HarnessHook.Reply.ask("x")
        #expect(r.json(.pretool)?.contains(#""permissionDecision":"ask""#) == true)
        #expect(HarnessHook.cursorPretoolJSON(r)?.contains(#""permission":"ask""#) == true)
        #expect(HarnessHook.Reply(kind: "ask", text: "x") == r)
    }

    @Test func aSocketFailureWithNoHarnessAllows() async {
        for e in [refused, eof, bigFrame] {
            #expect(await reply(failing(e), failClosed: false) == .none, "\(e.message)")
        }
        // a timeout is still the hb6 deny; and a non-PreToolUse event never fails closed
        #expect(await reply(failing(refused), event: .stop) == .none)
        guard case .deny(let m) = await reply(failing(ProtocolError(code: .timeout, message: "t"))) else { Issue.record("timeout"); return }
        #expect(m.contains("\(Int(blockTimeout)) s"))
    }

    @Test func aRequestOverTheFrameGoesCutToItsToolAndPath() async throws {
        // measured: valid JSON re-escapes at most 2x (`\\`, `"`, `/`), under the 4 MiB frame; raw control bytes (the hook
        // forwards stdin as is) escape to 6: 1 MiB of them is over it
        let head = #"{"tool_name":"Write","tool_input":{"file_path":"scripts/ci/x.sh","content":""#
        let payload = Data(head.utf8) + Data(repeating: 1, count: HarnessHook.maxPayload - 200) + Data(#""}}"#.utf8)
        #expect(payload.count <= HarnessHook.maxPayload)
        let sent = Sent()
        let spy: HarnessHookClient.Sender = { r, _, _ in
            if case .string(let p)? = r.args["payload"] { await sent.set(p) }
            return Response(id: r.id, ok: true, result: .object(["kind": .string("none")]))
        }
        _ = await reply(spy, payload: payload)
        let p = try #require(await sent.value)
        let o = try #require(try JSONSerialization.jsonObject(with: Data(p.utf8)) as? [String: Any])
        #expect(o[HarnessHook.oversizeKey] as? Bool == true)
        #expect((o["tool_input"] as? [String: Any])?["file_path"] as? String == "scripts/ci/x.sh")
        // and the cut Bash is refused with the limit's message
        var s = HarnessHook.Session()
        let cut = HarnessHook.oversized(head: Data(#"{"tool_name":"Bash","tool_input":{"command":"echo \#(String(repeating: "a", count: 100))"#.utf8))
        guard case .deny(let m) = await HarnessHook.pretool(payload: cut, loaded: .file(try cfg(protectCI)), loopRunning: false, root: "/repo",
                                                            session: &s, ask: { _ in nil }) else { Issue.record("esperava deny"); return }
        #expect(m == HarnessHook.tooLarge)
    }

    // MARK: m2

    @Test func aLongerCommitTimeoutIsLooserAndAShorterOrEqualOneIsAdopted() throws {
        let pin = try cfg(commitRule(60))
        #expect(!(try cfg(commitRule(120))).isAtLeastAsStrict(as: pin))
        #expect(!(try cfg(commitRule(nil))).isAtLeastAsStrict(as: pin))   // the default is the range's top
        #expect(try cfg(commitRule(60)).isAtLeastAsStrict(as: pin))
        #expect(try cfg(commitRule(30)).isAtLeastAsStrict(as: pin))
        #expect(try cfg(commitRule(30)).harness?.commit?.timeout == 30)
        #expect(try cfg(commitRule(nil)).harness?.commit?.timeout == HarnessConfig.timeoutRange.upperBound)
        if case .success = ProjectWorkConfig.parse(Data(commitRule(0).utf8)) { Issue.record("timeout 0 aceito") }
    }

    @Test func thePreCommitRunsWithTheCommitsTimeout() async throws {
        let seen = Sent()
        let o = await HarnessGitHooks.decide(.preCommit, loaded: .file(try cfg(commitRule(42))), loopRunning: false, remote: nil, refs: [],
                                             checkPassed: { _ in false }, run: { _, t in await seen.set("\(t)"); return HarnessHook.Ran(ok: true, output: "") },
                                             ask: { _ in nil })
        #expect(o == .pass)
        #expect(await seen.value == "42")
    }

    // MARK: m3

    @Test func cursorsShellCwdResolvesARelativeProtectedPath() async throws {
        let l = HarnessHook.Loaded.file(try cfg(protectCI))
        func pre(_ input: [String: String]) async throws -> HarnessHook.Reply {
            let p = try JSONSerialization.data(withJSONObject: ["session_id": "s", "tool_name": "Shell", "tool_input": input])
            var s = HarnessHook.Session()
            return await HarnessHook.cursorPretool(payload: p, loaded: l, loopRunning: false, root: "/repo", session: &s, ask: { _ in nil })
        }
        guard case .deny = try await pre(["command": "rm ci/a.sh", "working_directory": "/repo/scripts"]) else { Issue.record("esperava deny"); return }
        guard case .deny = try await pre(["command": "rm ci/a.sh", "cwd": "/repo/scripts"]) else { Issue.record("esperava deny (cwd)"); return }
        #expect(try await pre(["command": "rm ci/a.sh"]) == .none)   // from the root: not protected
    }

    // MARK: m5

    @Test func adoptOfACommitWithNoHarnessIsRefusedAndClearDeletesThePin() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await commit("collie-work.json", withHarness, in: repo)
        try await withDaemon { d, p in
            func admin(_ c: String, _ a: [String: JSONValue]) async throws -> Response { try await send(p, Request(id: "a", token: d.adminToken, command: c, args: a)) }
            let r = try await admin("admin.spawn", ["name": .string("T"), "preset": .string("shell"), "cwd": .string(repo.path)])
            guard case .object(let o)? = r.result, case .string(let tid)? = o["id"] else { Issue.record("\(r)"); return }
            let tok = try await tokenOf(d, tid)
            func mode() async throws -> String? {
                let e = try await send(p, Request(id: "e", terminalId: tid, token: tok, command: "harness.explain", args: ["command": .string("git push origin main")]))
                if case .object(let o)? = e.result, case .string(let s)? = o["mode"] { return s }
                return nil
            }
            #expect(try await mode() == "block")   // pinned
            let t = try #require(await d.router.ws.terminals.first { $0.id.uuidString == tid })
            let f = HarnessPin.file(HarnessPin.key(t, root: ProjectRoot.resolve(cwd: t.cwd, paddock: nil)), daemonRoot: p.root)
            #expect(HarnessPin.load(f) != nil)

            try await commit("collie-work.json", #"{ "version": 1, "smoke": "echo smoke" }"#, in: repo)
            let a = try await admin("harness.adopt", ["terminal": .string(tid)])
            #expect(!a.ok && (a.error?.message ?? "").contains(HarnessPin.noHarness), "\(a)")
            #expect(HarnessPin.load(f) != nil)
            #expect(try await mode() == "block")

            // `clear` by a terminal: the admin's alone
            let byTerminal = try await send(p, Request(id: "a", terminalId: tid, token: tok, command: "harness.adopt", args: ["terminal": .string(tid), "clear": .bool(true)]))
            #expect(!byTerminal.ok && byTerminal.error?.code == .unauthorized)
            #expect(HarnessPin.load(f) != nil)

            let c = try await admin("harness.adopt", ["terminal": .string(tid), "clear": .bool(true)])
            #expect(c.ok, "\(c)")
            #expect(HarnessPin.load(f) == nil)
            #expect(try await mode() != "block")   // HEAD has no harness and nothing pins it any more
        }
    }
}

private actor Sent {
    var value: String?
    func set(_ v: String) { value = v }
}
