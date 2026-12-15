import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures")

/// A fake `claude` on the agents' PATH (never the real one): `prelude` runs first (by `$COLLIE_TERMINAL_NAME`), then the
/// fake agent. The launch shell skips the login profile, so path_helper can't put a real claude ahead of it.
/// `hooks` (rv-2): the fake sends what a hooked Claude's SessionStart and UserPromptSubmit send (`COLLIE_FAKE_CLAUDE_HOOKS`),
/// the proof of submit rv-1 asks of a Claude; off, it is a Claude whose hooks never run ("papel não entregue").
struct FakeAgents {   // also SandboxRootsTests, ReviewSubmitHardeningTests
    let dir = URL(fileURLWithPath: "/tmp/collie-pt-\(UUID().uuidString.prefix(8))")
    var claude: URL { dir.appendingPathComponent("bin/claude") }
    init(_ prelude: String = "", hooks: Bool = true) throws {
        let bin = dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        func script(_ url: URL, _ body: String) throws {
            try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try script(bin.appendingPathComponent("claude"), prelude + (hooks ? "\nexport COLLIE_FAKE_CLAUDE_HOOKS=1" : "") + "\nprintf '\\033[?2004h'\nexec '\(fixtures.appendingPathComponent("fake-agent.sh").path)'")
        try script(dir.appendingPathComponent("sh"), #"if [ "$1" = "-lc" ]; then exec /bin/sh -c "$2"; fi; exec /bin/sh "$@""#)
    }
    func configure(_ c: inout DaemonConfig) {
        c.shell = dir.appendingPathComponent("sh").path
        Self.path(&c, dir.appendingPathComponent("bin").path + ":/usr/bin:/bin")
    }
    static func path(_ c: inout DaemonConfig, _ path: String) {
        c.captureUserEnv = true
        c.envRunner = { _, _, _, _ in Data((UserEnvironment.marker + "\0PATH=\(path)\0").utf8) }
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private struct Term { var id: String; var token: String }
private struct State: Equatable { var terminals: [TerminalRecord]; var connections: [Connection]; var paddocks: [Paddock]; var panels: [Panel] }

private func snapshot(_ d: Daemon, _ p: Paths) async throws -> WorkspaceSnapshot {
    let r = try await send(p, Request(id: "s", token: d.adminToken, command: "ui.snapshot"))
    return try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(r.result))
}
private func state(_ d: Daemon, _ p: Paths) async throws -> State {
    let s = try await snapshot(d, p)
    return State(terminals: s.terminals, connections: s.connections, paddocks: s.paddocks, panels: s.panels)
}
private func apply(_ d: Daemon, _ p: Paths, _ args: [String: JSONValue]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: "herd.apply", args: args), timeoutSeconds: 120)
}
private func term(_ d: Daemon, _ p: Paths, _ name: String, shepherd: Bool = false) async throws -> Term {
    let r = try await send(p, Request(id: "x", token: d.adminToken, command: "admin.spawn",
        args: ["name": .string(name), "preset": .string("shell"), "cwd": .string("/tmp"), "shepherd": .bool(shepherd)]), timeoutSeconds: 60)
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    return Term(id: id, token: try await tokenOf(d, id))
}
private func call(_ p: Paths, _ t: Term, _ cmd: String, _ args: [String: JSONValue]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "m", terminalId: t.id, token: t.token, command: cmd, args: args), to: p.socket, timeoutSeconds: 120)
}
private func pairs(_ s: State) -> Set<Set<String>> {
    let names = Dictionary(uniqueKeysWithValues: s.terminals.map { ($0.id, $0.name) } + s.panels.map { ($0.id, $0.name) })
    return Set(s.connections.map { Set([names[$0.a] ?? "?", names[$0.b] ?? "?"]) })
}
private let bug = Herd.factory.first { $0.id == "investigar-bug" }!
private let fullstack = Herd.factory.first { $0.id == "feature-fullstack" }!

@Suite(.serialized, .daemonPt) struct HerdApplyTests {
    @Test func appliesFactoryBugScore() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.ok, "\(r)")
            let s = try await state(d, p)
            #expect(s.terminals.map(\.name).sorted() == ["x-investigador", "x-pastor", "x-testes"])
            #expect(s.terminals.filter(\.isShepherd).map(\.name) == ["x-pastor"])
            #expect(pairs(s) == [["x-pastor", "x-investigador"], ["x-pastor", "x-testes"]])
            #expect(s.paddocks.isEmpty && s.panels.isEmpty)
            for t in bug.terminals {
                let rec = try #require(s.terminals.first { $0.name == "x-\(t.key)" })
                let role = String(try #require(t.role).prefix(30))
                #expect(await waitFor(20) { await d.scrollbackText(rec.id).contains("answer:" + role) }, "role of \(rec.name)")
            }
        }
    }

    @Test func preflightCreatesNothing() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        let repo = try await makeRepo()
        try await withDaemon(configure: fx.configure) { d, p in
            #expect(try await send(p, Request(id: "f", token: d.adminToken, command: "paddock.create",
                                              args: ["name": .string("y"), "repo": .string(repo.path)]), timeoutSeconds: 60).ok)
            // the spawn's terminal event recomputes y's status (working → idle, async, git under load): settle it first,
            // or the flip lands between `before` and a later snapshot
            _ = try await term(d, p, "x-testes")
            let settled = await waitFor(60) { (try? await state(d, p))?.paddocks.first?.status == .idle }
            let shown = (try? await state(d, p).paddocks.map(\.status)) ?? []
            #expect(settled, "paddock y did not turn idle after the spawn: \(shown)")
            #expect(try await GitRunner.run(["branch", "collie/w"], in: repo).status == 0)   // a stale paddock branch
            let before = try await state(d, p)
            let cases: [([String: JSONValue], String)] = [
                (["name": .string("x"), "cwd": .string("/tmp")], "o nome x-testes já está em uso"),
                (["name": .string("y"), "cwd": .string(repo.path), "paddock": .bool(true)], "o cercado y já existe"),
                (["name": .string("z"), "cwd": .string("/nonexistent-collie")], "não existe"),
                (["name": .string("w"), "cwd": .string(repo.path), "paddock": .bool(true)], "a branch collie/w já existe"),
                (["name": .string("z"), "cwd": .string("/tmp"), "paddock": .string("sim")], "paddock deve ser true ou false"),
            ]
            for (args, msg) in cases {
                let r = try await apply(d, p, args.merging(["id": .string("investigar-bug")]) { a, _ in a })
                #expect(r.error?.code == .invalidArgs && r.error?.message.contains(msg) == true, "\(r)")
                #expect(try await state(d, p) == before)
            }
        }
        // no claude on the agents' PATH
        try await withDaemon(configure: { FakeAgents.path(&$0, "/usr/bin:/bin") }) { d, p in
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.error == ProtocolError(code: .invalidArgs, message: "claude não encontrado"), "\(r)")
            #expect(try await state(d, p).terminals.isEmpty)
        }
    }

    @Test func rollbackOnAgentTimeout() async throws {
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-testes) exec sleep 600;; esac"#); defer { fx.cleanup() }
        try await withDaemon(configure: { fx.configure(&$0); $0.herdReady = .seconds(6) }) { d, p in
            let keep = try await term(d, p, "keep")
            let before = try await state(d, p)
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.error == ProtocolError(code: .timeout, message: "terminal x-testes não ficou pronto em 6 s"), "\(r)")
            #expect(try await state(d, p) == before)
            #expect(await d.process(UUID(uuidString: keep.id)!)?.isRunning == true)
        }
    }

    @Test func rollbackOnPanelFailure() async throws {
        // no figcraft bundled: the design panel can't open, after the paddock, terminals and leashes were made.
        // No hooks (rv-2): it fails before any role, and a hooked SessionStart opens the memory cache in the paddock
        // (.collie/cache, ignored), which the rollback keeps the paddock for (left to the owner, see rv-2's Resultado)
        let fx = try FakeAgents(hooks: false); defer { fx.cleanup() }
        let repo = try await makeRepo()
        try await withDaemon(configure: fx.configure) { d, p in
            let r = try await apply(d, p, ["id": .string("feature-fullstack"), "name": .string("x"), "cwd": .string(repo.path)])
            #expect(r.error?.message.hasPrefix("painel x-design:") == true, "\(r)")
            let s = try await state(d, p)
            #expect(s.terminals.isEmpty && s.connections.isEmpty && s.panels.isEmpty && s.paddocks.isEmpty, "\(s)")
            #expect(try await GitRunner.run(["show-ref", "--verify", "--quiet", "refs/heads/collie/x"], in: repo).status != 0)
            #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent(".collie/paddocks/x").path))
        }
    }

    @Test func rollbackKeepsPaddockWithCommits() async throws {
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-testes) git commit -q --allow-empty -m wip >/dev/null 2>&1; exec sleep 600;; esac"#)
        defer { fx.cleanup() }
        let repo = try await makeRepo()
        try await withDaemon(configure: { fx.configure(&$0); $0.herdReady = .seconds(6) }) { d, p in
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string(repo.path), "paddock": .bool(true)])
            #expect(r.error?.code == .timeout && r.error?.message.contains("cercado x mantido: tem commits") == true, "\(r)")
            let s = try await state(d, p)
            #expect(s.paddocks.map(\.name) == ["x"] && s.terminals.isEmpty && s.connections.isEmpty, "\(s)")
        }
    }

    @Test func rollbackKeepsPaddockWithUncommittedWork() async throws {
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-testes) echo wip > scratch.txt; exec sleep 600;; esac"#)
        defer { fx.cleanup() }
        let repo = try await makeRepo()
        try await withDaemon(configure: { fx.configure(&$0); $0.herdReady = .seconds(6) }) { d, p in
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string(repo.path), "paddock": .bool(true)])
            #expect(r.error?.code == .timeout && r.error?.message.contains("cercado x mantido: tem alterações") == true, "\(r)")
            let s = try await state(d, p)
            #expect(s.paddocks.map(\.name) == ["x"] && s.terminals.isEmpty, "\(s)")
            #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent(".collie/paddocks/x/scratch.txt").path))
        }
    }

    @Test func rollbackKeepsPaddockWithIgnoredFiles() async throws {
        // an ignored file (build output, .env) is work too: the paddock stays
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-testes) printf 'out/\n' >> "$(git rev-parse --git-common-dir)/info/exclude"; mkdir -p out; echo x > out/b; exec sleep 600;; esac"#)
        defer { fx.cleanup() }
        let repo = try await makeRepo()
        try await withDaemon(configure: { fx.configure(&$0); $0.herdReady = .seconds(6) }) { d, p in
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string(repo.path), "paddock": .bool(true)])
            #expect(r.error?.code == .timeout && r.error?.message.contains("cercado x mantido: tem alterações") == true, "\(r)")
            #expect(try await state(d, p).paddocks.map(\.name) == ["x"])
            #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent(".collie/paddocks/x/out/b").path))
        }
    }

    @Test func rollbackOnApprovalPrompt() async throws {
        // stdin goes to a file: anything typed into it is recorded
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-testes) printf 'Do you trust the files in this folder? (y/n) '; exec cat > "$(dirname "$0")/testes.in";; esac"#)
        defer { fx.cleanup() }
        let input = fx.dir.appendingPathComponent("bin/testes.in")
        try await withDaemon(configure: fx.configure) { d, p in
            let before = try await state(d, p)
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.error?.message.hasPrefix("terminal x-testes está pedindo aprovação; papel não entregue") == true, "\(r)")
            #expect(try await state(d, p) == before)
            let typed = (try? String(contentsOf: input, encoding: .utf8)) ?? ""
            #expect(!typed.contains("teste"), "\(typed)")
        }
    }

    /// R10 at the role's write: a `custom` terminal at a y/n prompt (shown at once, or drawn right after the user's key,
    /// inside the input window) never gets its role typed; the apply fails in Portuguese and rolls back.
    @Test func herdRoleRefusedAtApprovalPrompt() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        let input = fx.dir.appendingPathComponent("typed.in")
        let role = "papel secreto do terminal"
        func herd(_ id: String, _ script: String) -> JSONValue {
            let pt = Herd(id: id, name: id, terminals: [HerdTerminal(key: "a", preset: .custom, command: script, role: role)])
            return .string(String(decoding: try! HerdFormat.encode(pt), as: UTF8.self))
        }
        try await withDaemon(configure: fx.configure) { d, p in
            func admin(_ cmd: String, _ a: [String: JSONValue]) async throws -> Response {
                try await send(p, Request(id: "i", token: d.adminToken, command: cmd, args: a), timeoutSeconds: 30)
            }
            let refused = "terminal t-a está pedindo aprovação; papel não entregue"
            let before = try await state(d, p)

            // the prompt is on screen before the role
            #expect(try await admin("herd.import", ["text": herd("ja", "printf 'Proceed? (y/n) '; exec cat > '\(input.path)'")]).ok)
            let r = try await apply(d, p, ["id": .string("ja"), "name": .string("t"), "cwd": .string("/tmp")])
            #expect(r.error == ProtocolError(code: .unavailable, message: refused), "\(r)")
            #expect(try await state(d, p) == before)
            #expect(!((try? String(contentsOf: input, encoding: .utf8)) ?? "").contains(role))

            // silent until the user's key, then the prompt: drawn inside the key's window, not scanned when the role comes
            try? FileManager.default.removeItem(at: input)
            #expect(try await admin("herd.import", ["text": herd("depois", "read k; printf 'Proceed? (y/n) '; exec cat > '\(input.path)'")]).ok)
            let asks = await d.router.asks, deferred = await asks.windowDeferrals
            async let late = apply(d, p, ["id": .string("depois"), "name": .string("t"), "cwd": .string("/tmp")])
            var id: UUID?
            #expect(await waitFor(30) {
                id = try? await state(d, p).terminals.first { $0.name == "t-a" }?.id
                guard let id else { return false }
                return await asks.approvalTracker(id) != nil
            })
            let c = try await StreamClient.open(Request(id: "k", token: d.adminToken, command: "ui.attach",
                                                        args: ["terminal": .string(try #require(id).uuidString)]), path: p.socket)
            try await c.send(.in(Data("x\n".utf8)))
            let r2 = try await late
            c.close()
            #expect(r2.error == ProtocolError(code: .unavailable, message: refused), "\(r2)")
            #expect(await asks.windowDeferrals > deferred)   // the role was issued inside the window, and held
            #expect(try await state(d, p) == before)
            #expect(!((try? String(contentsOf: input, encoding: .utf8)) ?? "").contains(role))
        }
    }

    @Test func exitedTerminalIsNamed() async throws {
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-testes) exit 0;; esac"#); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.error == ProtocolError(code: .notRunning, message: "terminal x-testes saiu"), "\(r)")
            #expect(try await state(d, p).terminals.isEmpty)
        }
    }

    @Test func shepherdApplyLeashesToApplier() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            let m = try await term(d, p, "M", shepherd: true)
            let r = try await call(p, m, "herd.apply", ["id": .string("investigar-bug"), "name": .string("x")])
            #expect(r.ok, "\(r)")
            let s = try await state(d, p)
            #expect(s.terminals.map(\.name).sorted() == ["M", "x-investigador", "x-testes"])
            #expect(s.terminals.filter(\.isShepherd).map(\.name) == ["M"])
            #expect(pairs(s) == [["M", "x-investigador"], ["M", "x-testes"]])
            #expect(s.terminals.allSatisfy { $0.cwd == ($0.name == "M" ? "/tmp" : "/private/tmp") })   // a Shepherd's: resolved as checked
            #expect(s.terminals.allSatisfy { $0.summonedBy == ($0.name == "M" ? nil : UUID(uuidString: m.id)) })   // like summon
            let other = try await call(p, m, "herd.apply", ["id": .string("investigar-bug"), "name": .string("y"), "cwd": .string("/")])
            #expect(other.error?.code == .invalidArgs, "\(other)")
            #expect(try await state(d, p) == s)
        }
    }

    /// A `shell` herd of two leashed Shepherds (`a`, `b`), imported as the app does.
    private func importTwoShepherds(_ d: Daemon, _ p: Paths) async throws {
        let pt = Herd(id: "dois", name: "Dois", terminals: [HerdTerminal(key: "a", preset: .shell, isShepherd: true),
                                                            HerdTerminal(key: "b", preset: .shell, isShepherd: true)], leashes: [["a", "b"]])
        let json = JSONValue.string(String(decoding: try HerdFormat.encode(pt), as: UTF8.self))
        #expect(try await send(p, Request(id: "i", token: d.adminToken, command: "herd.import", args: ["text": json])).ok)
    }

    @Test func appliesTwoShepherds() async throws {
        try await withDaemon { d, p in
            try await importTwoShepherds(d, p)
            let r = try await apply(d, p, ["id": .string("dois"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.ok, "\(r)")
            let s = try await state(d, p)
            #expect(s.terminals.filter(\.isShepherd).count == 2)
            #expect(s.terminals.allSatisfy { $0.summonedBy == nil })   // the app marked both
            #expect(pairs(s) == [["x-a", "x-b"]])
        }
    }

    /// Applied by a Shepherd: it plays the first one; every other Shepherd of the herd is its sub-Shepherd.
    @Test func shepherdApplyCountsSubShepherds() async throws {
        try await withDaemon { d, p in
            try await importTwoShepherds(d, p)
            let m = try await term(d, p, "M", shepherd: true)
            let r = try await call(p, m, "herd.apply", ["id": .string("dois"), "name": .string("x")])
            guard case .object(let o)? = r.result, case .array(let w)? = o["warnings"] else { Issue.record("\(r)"); return }
            #expect(w.contains(.string("a é o próprio M: não recebeu regras, contexto nem prompt")), "\(w)")
            let s = try await state(d, p)
            let b = try #require(s.terminals.first { $0.name == "x-b" })
            #expect(b.isShepherd && b.summonedBy == UUID(uuidString: m.id), "\(b)")
            #expect(pairs(s) == [["M", "x-b"]])
        }
    }

    /// A Shepherd gains no power by applying: the sub-Shepherd limits of `summon` hold, and nothing is created past them.
    @Test func shepherdApplyKeepsSubShepherdLimits() async throws {
        try await withDaemon { d, p in
            try await importTwoShepherds(d, p)
            func summon(_ by: Term, _ name: String, shepherd: Bool) async throws -> Term {
                let r = try await call(p, by, "summon", ["name": .string(name), "preset": .string("shell"), "shepherd": .bool(shepherd)])
                #expect(r.ok, "\(r)")
                let id = try #require(try await state(d, p).terminals.first { $0.name == name }?.id).uuidString
                return Term(id: id, token: try await tokenOf(d, id))
            }
            let m = try await term(d, p, "M", shepherd: true)
            let sub = try await summon(m, "s1", shepherd: true), deep = try await summon(sub, "s2", shepherd: true)

            var before = try await state(d, p)
            let tooDeep = try await call(p, deep, "herd.apply", ["id": .string("dois"), "name": .string("x")])
            #expect(tooDeep.error?.code == .invalidArgs && tooDeep.error?.message.contains("profundidade 2") == true, "\(tooDeep)")
            #expect(try await state(d, p) == before)

            for i in 1...5 { _ = try await summon(sub, "c\(i)", shepherd: false) }   // with s2: 6, the ceiling
            before = try await state(d, p)
            let tooMany = try await call(p, sub, "herd.apply", ["id": .string("dois"), "name": .string("x")])
            #expect(tooMany.error?.code == .invalidArgs && tooMany.error?.message.contains("no máximo 6 terminais") == true, "\(tooMany)")
            #expect(try await state(d, p) == before)
        }
    }

    private func importHerd(_ d: Daemon, _ p: Paths, _ pt: Herd) async throws {
        let json = JSONValue.string(String(decoding: try HerdFormat.encode(pt), as: UTF8.self))
        #expect(try await send(p, Request(id: "i", token: d.adminToken, command: "herd.import", args: ["text": json])).ok)
    }

    private func summon(_ d: Daemon, _ p: Paths, _ by: Term, _ name: String, shepherd: Bool = false) async throws -> Term {
        let r = try await call(p, by, "summon", ["name": .string(name), "preset": .string("shell"), "shepherd": .bool(shepherd)])
        #expect(r.ok, "\(r)")
        let id = try #require(try await state(d, p).terminals.first { $0.name == name }?.id).uuidString
        return Term(id: id, token: try await tokenOf(d, id))
    }

    /// Three plain `shell` workers, no Shepherd.
    private let workers = Herd(id: "tres", name: "Tres", terminals: ["a", "b", "c"].map { HerdTerminal(key: $0, preset: .shell) })

    /// Everything a sub-Shepherd's apply creates counts toward its ceiling, and is recorded as summoned by it.
    @Test func subShepherdApplyCountsEveryTerminal() async throws {
        try await withDaemon { d, p in
            try await importHerd(d, p, workers)
            let m = try await term(d, p, "M", shepherd: true)
            let sub = try await summon(d, p, m, "s1", shepherd: true)
            for i in 1...4 { _ = try await summon(d, p, sub, "c\(i)") }
            let before = try await state(d, p)
            let over = try await call(p, sub, "herd.apply", ["id": .string("tres"), "name": .string("x")])
            #expect(over.error?.code == .invalidArgs && over.error?.message.contains("no máximo 6 terminais") == true, "\(over)")
            #expect(try await state(d, p) == before)

            #expect(try await call(p, sub, "dismiss", ["target": .string("c1")]).ok)
            let r = try await call(p, sub, "herd.apply", ["id": .string("tres"), "name": .string("x")])
            #expect(r.ok, "\(r)")
            let made = try await state(d, p).terminals.filter { $0.name.hasPrefix("x-") }
            #expect(made.count == 3 && made.allSatisfy { $0.summonedBy == UUID(uuidString: sub.id) }, "\(made)")
        }
    }

    @Test func subShepherdApplyMakesNoPaddock() async throws {
        try await withDaemon { d, p in
            try await importHerd(d, p, workers)
            let m = try await term(d, p, "M", shepherd: true)
            let sub = try await summon(d, p, m, "s1", shepherd: true)
            let before = try await state(d, p)
            let r = try await call(p, sub, "herd.apply", ["id": .string("tres"), "name": .string("x"), "paddock": .bool(true)])
            #expect(r.error?.code == .notShepherd && r.error?.message.contains("sem cercado novo") == true, "\(r)")
            #expect(try await state(d, p) == before)
        }
    }

    /// "You got no rules" is a note about a herd that was applied: a failed apply does not carry it.
    @Test func failedShepherdApplyDropsSelfWarning() async throws {
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-testes) exit 0;; esac"#); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            let m = try await term(d, p, "M", shepherd: true)
            let r = try await call(p, m, "herd.apply", ["id": .string("investigar-bug"), "name": .string("x")])
            #expect(r.error?.code == .notRunning && r.error?.message.contains("é o próprio") == false, "\(r)")
        }
    }

    /// A terminal of the herd that summoned others while the apply ran takes them with it in the rollback.
    @Test func rollbackDismissesSummoned() async throws {
        // `testes` leaves once the test says so, after `lider` has summoned
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-testes) while [ ! -f "$(dirname "$0")/go" ]; do sleep 0.1; done; exit 0;; esac"#)
        defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            try await importHerd(d, p, Herd(id: "lidera", name: "Lidera", terminals: [HerdTerminal(key: "lider", preset: .shell, isShepherd: true),
                                                                                      HerdTerminal(key: "testes", preset: .claude)]))
            let ev = try await StreamClient.open(Request(id: "e", token: d.adminToken, command: "ui.events"), path: p.socket)
            defer { ev.close() }
            async let applied = apply(d, p, ["id": .string("lidera"), "name": .string("x"), "cwd": .string("/tmp")])
            var spawned: [String: String] = [:]   // name → id
            while spawned["x-testes"] == nil, case .event(let e)? = try await ev.next(timeoutSeconds: 30) {
                if case .spawned(let t) = e { spawned[t.name] = t.id.uuidString }
            }
            let id = try #require(spawned["x-lider"])
            _ = try await summon(d, p, Term(id: id, token: try await tokenOf(d, id)), "neto")
            try Data().write(to: fx.dir.appendingPathComponent("bin/go"))
            let r = try await applied
            #expect(r.error?.code == .notRunning, "\(r)")
            let left = try await state(d, p).terminals.map(\.name)
            #expect(left.isEmpty, "\(left)")
        }
    }

    /// The herd's terminals become a lot named after the application; the applying Shepherd joins when it has no lot.
    @Test func herdApplyCreatesLot() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            let m = try await term(d, p, "M", shepherd: true)
            let r = try await call(p, m, "herd.apply", ["id": .string("investigar-bug"), "name": .string("x")])
            guard case .object(let o)? = r.result, case .object(let lot)? = o["lot"] else { Issue.record("\(r)"); return }
            #expect(lot["name"] == .string("x"))
            let s = try await snapshot(d, p)
            let l = try #require(s.lots.first)
            #expect(s.lots.count == 1 && l.goal == bug.summary)
            #expect(Set(l.members) == Set(s.terminals.map(\.id)))   // M, x-investigador, x-testes
            // a second application gets its own lot; the app's has no Shepherd to add
            #expect(try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("y"), "cwd": .string("/tmp")]).ok)
            let after = try await snapshot(d, p)
            let y = try #require(after.lots.first { $0.name == "y" })
            #expect(Set(y.members) == Set(after.terminals.filter { $0.name.hasPrefix("y-") }.map(\.id)) && y.members.count == 3)
            #expect(after.lots.first { $0.name == "x" }?.members.count == 3)
        }
    }

    @Test func changedSincePreviewIsRefused() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            func admin(_ cmd: String, _ a: [String: JSONValue]) async throws -> Response {
                try await send(p, Request(id: "i", token: d.adminToken, command: cmd, args: a), timeoutSeconds: 30)
            }
            var pt = Herd(id: "time", name: "Time", terminals: [HerdTerminal(key: "a", preset: .shell)])
            let json = { (x: Herd) in JSONValue.string(String(decoding: try! HerdFormat.encode(x), as: UTF8.self)) }
            #expect(try await admin("herd.import", ["text": json(pt)]).ok)
            let seen = HerdFormat.digest(pt)   // what the preview showed
            pt.terminals[0] = HerdTerminal(key: "a", preset: .custom, command: "echo mudou")   // rewritten after the preview
            #expect(try await admin("herd.import", ["text": json(pt), "replace": .bool(true)]).ok)
            let before = try await state(d, p)
            let r = try await apply(d, p, ["id": .string("time"), "name": .string("t"), "cwd": .string("/tmp"), "expect": .string(seen)])
            #expect(r.error?.code == .invalidArgs && r.error?.message.contains("o rebanho mudou desde a prévia") == true, "\(r)")
            #expect(try await state(d, p) == before)
            let ok = try await apply(d, p, ["id": .string("time"), "name": .string("t"), "cwd": .string("/tmp"),
                                            "expect": .string(HerdFormat.digest(pt))])
            #expect(ok.error?.message.contains("mudou desde a prévia") != true, "\(ok)")   // the current digest passes the check
        }
    }

    /// A saved herd still in the old format (an .orqpartitura renamed on start, contents untouched) previews and applies
    /// with the digest of what it decodes to; the file is never rewritten.
    @Test func legacyHerdFileAppliesWithItsPreviewDigest() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            let old = #"{"format":1,"id":"velho","name":"Velho","wantsFloor":false,"terminals":[{"key":"a","preset":"shell","isMaestro":false}],"cords":[]}"#
            let file = p.root.appendingPathComponent("herds/velho.collieherd")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(old.utf8).write(to: file)
            let got = try await send(p, Request(id: "g", token: d.adminToken, command: "herd.get", args: ["id": .string("velho")]))
            let seen = HerdFormat.digest(try JSONDecoder().decode(Herd.self, from: JSONEncoder().encode(try #require(got.result))))   // as HerdsModel does
            let r = try await apply(d, p, ["id": .string("velho"), "name": .string("v"), "cwd": .string("/tmp"), "expect": .string(seen)])
            #expect(r.ok, "\(r)")
            #expect(try String(contentsOf: file, encoding: .utf8) == old)
        }
    }

    /// R9: a herd's diagram `state{file}` goes through the same check as `panel.open --file`: outside the project is refused,
    /// and the apply rolls back.
    @Test func herdDiagramFileOutsideProjectRefused() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            let herd = #"{"format":1,"id":"diag","name":"Diag","summary":"","wantsPaddock":false,"terminals":[{"key":"a","preset":"shell","isShepherd":false}],"panels":[{"key":"d","pluginId":"diagram","placement":"dock.right","state":{"file":"../fora.drawio"}}],"leashes":[]}"#
            let file = p.root.appendingPathComponent("herds/diag.collieherd")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(herd.utf8).write(to: file)
            let r = try await apply(d, p, ["id": .string("diag"), "name": .string("v"), "cwd": .string("/tmp")])
            #expect(r.error?.code == .invalidArgs && r.error?.message.contains("dentro do projeto") == true, "\(r)")
            let s = try await state(d, p)
            #expect(s.panels.isEmpty && s.terminals.isEmpty, "\(s)")
        }
    }

    /// A herd file with one shell terminal that asks for a paddock (optionally on `folder`).
    private func folderHerd(_ p: Paths, folder: String?) throws {
        let f = folder.map { #","folder":"\#($0)""# } ?? ""
        let herd = #"{"format":1,"id":"pasta","name":"Pasta","summary":"","wantsPaddock":true\#(f),"terminals":[{"key":"a","preset":"shell","isShepherd":false}],"panels":[],"leashes":[]}"#
        let file = p.root.appendingPathComponent("herds/pasta.collieherd")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(herd.utf8).write(to: file)
    }

    /// No git: the paddock is a folder paddock on the pasture folder itself, and the reply says so.
    @Test func herdOnNonGitPastureMakesFolderPaddock() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-pasto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon { d, p in
            try folderHerd(p, folder: nil)
            let r = try await apply(d, p, ["id": .string("pasta"), "name": .string("v"), "cwd": .string(dir.path)])
            guard case .object(let o)? = r.result, case .array(let w)? = o["warnings"] else { Issue.record("\(r)"); return }
            #expect(w.contains(.string("sem git: o cercado usa a pasta do pasto, sem branch")), "\(w)")
            let s = try await state(d, p)
            let f = try #require(s.paddocks.first)
            #expect(f.isFolder && f.path == SignedAppCheck.realPath(dir) && s.terminals.allSatisfy { $0.paddockId == f.id && $0.cwd == f.path }, "\(s)")
        }
    }

    /// The herd's `folder`: a folder paddock there (git or not), within the pasture.
    @Test func herdFolderFieldMakesFolderPaddock() async throws {
        let repo = try await makeRepo()
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try await withDaemon { d, p in
            try folderHerd(p, folder: "..")
            let out = try await apply(d, p, ["id": .string("pasta"), "name": .string("v"), "cwd": .string(repo.path)])
            #expect(out.error?.message.contains("fora do projeto") == true, "\(out)")
            try folderHerd(p, folder: "sub")
            let r = try await apply(d, p, ["id": .string("pasta"), "name": .string("v"), "cwd": .string(repo.path)])
            #expect(r.ok, "\(r)")
            let f = try #require(try await state(d, p).paddocks.first)
            #expect(f.isFolder && f.path == SignedAppCheck.realPath(repo.appendingPathComponent("sub")), "\(f)")
            #expect(try await GitRunner.run(["show-ref", "--verify", "--quiet", "refs/heads/collie/v"], in: repo).status != 0)
        }
    }

    @Test func appAppliesOnThePaddockOnScreen() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        let repo = try await makeRepo()
        try await withDaemon(configure: fx.configure) { d, p in
            #expect(try await send(p, Request(id: "f", token: d.adminToken, command: "paddock.create",
                                              args: ["name": .string("y"), "repo": .string(repo.path)]), timeoutSeconds: 60).ok)
            let pt = Herd(id: "time", name: "Time", terminals: [HerdTerminal(key: "a", preset: .shell)],
                               panels: [HerdPanel(key: "web", pluginId: "browser")], leashes: [["a", "web"]])
            let json = JSONValue.string(String(decoding: try HerdFormat.encode(pt), as: UTF8.self))
            #expect(try await send(p, Request(id: "i", token: d.adminToken, command: "herd.import", args: ["text": json])).ok)
            let r = try await apply(d, p, ["id": .string("time"), "name": .string("t"), "onPaddock": .string("y")])   // no cwd: the paddock's
            #expect(r.ok, "\(r)")
            let s = try await state(d, p)
            let y = try #require(s.paddocks.first { $0.name == "y" })
            let t = try #require(s.terminals.first { $0.name == "t-a" })
            #expect(t.paddockId == y.id && t.cwd == y.path, "\(t)")
            #expect(s.panels.map(\.paddockId) == [y.id], "\(s.panels)")
            let bad = try await apply(d, p, ["id": .string("time"), "name": .string("u"), "cwd": .string("/tmp"), "onPaddock": .string("nope")])
            #expect(bad.error?.message.contains("cercado nope não existe") == true, "\(bad)")
            // a Shepherd applies on its own paddock only
            let m = try await term(d, p, "M", shepherd: true)
            let other = try await call(p, m, "herd.apply", ["id": .string("time"), "name": .string("v"), "onPaddock": .string("y")])
            #expect(other.error?.message.contains("só no seu próprio cercado") == true, "\(other)")
        }
    }

    @Test func terminalsCannotApply() async throws {
        try await withDaemon { d, p in
            let a = try await term(d, p, "A")
            let r = try await call(p, a, "herd.apply", ["id": .string("investigar-bug"), "name": .string("x")])
            #expect(r.error?.code == .notShepherd, "\(r)")
            #expect(try await state(d, p).terminals.map(\.name) == ["A"])
        }
    }

    /// The herd's context, then the terminal's; a terminal spawned again in the same record starts without it.
    @Test func contextReachesTheTerminal() async throws {
        try await withDaemon { d, p in
            try await importHerd(d, p, Herd(id: "ctx", name: "Ctx", terminals: [HerdTerminal(key: "a", preset: .shell, context: "MEU")], context: "GERAL"))
            let r = try await apply(d, p, ["id": .string("ctx"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.ok, "\(r)")
            let rec = try #require(try await state(d, p).terminals.first { $0.name == "x-a" })
            let text = await d.router.composedRules(rec)
            #expect(text?.contains("# Collie context\nGERAL\n\nMEU") == true, "\(String(describing: text))")

            let ev = try await StreamClient.open(Request(id: "e", token: d.adminToken, command: "ui.events"), path: p.socket)
            defer { ev.close() }
            let c = try await StreamClient.open(Request(id: "k", token: d.adminToken, command: "ui.attach",
                                                        args: ["terminal": .string(rec.id.uuidString)]), path: p.socket)
            defer { c.close() }
            try await c.send(.in(Data("exit\n".utf8)))
            var exited = false
            while !exited, case .event(let e)? = try await ev.next(timeoutSeconds: 30) { if case .exited(rec.id, _) = e { exited = true } }
            let again = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                args: ["name": .string("x-a"), "preset": .string("shell"), "cwd": .string("/tmp")]), timeoutSeconds: 60)
            #expect(again.ok, "\(again)")
            let new = try #require(try await state(d, p).terminals.first { $0.name == "x-a" })
            #expect(new.id == rec.id)
            #expect(await d.router.composedRules(new) == nil)
        }
    }

    /// Rules and context that would be cut at the launch are refused before anything is made.
    @Test func overTheCapCreatesNothing() async throws {
        try await withDaemon { d, p in
            let half = String(repeating: "x", count: 8600)
            try await importHerd(d, p, Herd(id: "big", name: "Big", terminals: [HerdTerminal(key: "a", preset: .shell, rules: half)], context: half))
            let before = try await state(d, p)
            let r = try await apply(d, p, ["id": .string("big"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.error?.code == .invalidArgs && r.error?.message.contains("passam de 16 KiB") == true, "\(r)")
            #expect(try await state(d, p) == before)
        }
    }

    private func withContext(_ id: String, preset: Preset = .shell, _ context: String) -> Herd {
        Herd(id: id, name: id, terminals: [HerdTerminal(key: "a", preset: preset, context: context)])
    }

    /// The cap counts the rules of the project the terminal will run in: the paddock's repo, not the cwd's.
    @Test func capCountsThePaddocksProjectRules() async throws {
        let repo = try await makeRepo()
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".collie"), withIntermediateDirectories: true)
        try String(repeating: "r\n", count: 8000).write(to: repo.appendingPathComponent(".collie/rules.md"), atomically: true, encoding: .utf8)
        try await withDaemon { d, p in
            #expect(try await send(p, Request(id: "f", token: d.adminToken, command: "paddock.create",
                                              args: ["name": .string("y"), "repo": .string(repo.path)]), timeoutSeconds: 60).ok)
            try await importHerd(d, p, withContext("ctx", String(repeating: "c", count: 2000)))
            let r = try await apply(d, p, ["id": .string("ctx"), "name": .string("x"), "cwd": .string("/tmp"), "onPaddock": .string("y")])
            #expect(r.error?.code == .invalidArgs && r.error?.message.contains("passam de 16 KiB") == true, "\(r)")
            #expect(try await state(d, p).terminals.isEmpty)
        }
    }

    /// A launch that fails leaves no rules or context behind for a terminal that never was.
    @Test func failedLaunchLeavesNoRulesFiles() async throws {
        try await withDaemon(configure: { $0.shell = "/nonexistent-collie-sh" }) { d, p in
            try await importHerd(d, p, withContext("ctx", "GERAL"))
            let r = try await apply(d, p, ["id": .string("ctx"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(!r.ok, "\(r)")
            let left = (try? FileManager.default.contentsOfDirectory(atPath: p.root.appendingPathComponent("rules/terminals").path)) ?? []
            #expect(left.isEmpty, "\(left)")
        }
    }

    @Test func unwritableContextFailsTheApply() async throws {
        try await withDaemon { d, p in
            try await importHerd(d, p, withContext("ctx", "GERAL"))
            try FileManager.default.createDirectory(at: p.root.appendingPathComponent("rules"), withIntermediateDirectories: true)
            try Data().write(to: p.root.appendingPathComponent("rules/terminals"))   // a file where the folder goes
            let r = try await apply(d, p, ["id": .string("ctx"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.error?.message.contains("contexto de x-a não foi gravado") == true, "\(r)")
            #expect(try await state(d, p).terminals.isEmpty)
        }
    }

    /// Cursor gets the context cut first at the session's start, and none with its memory off: the apply says so.
    @Test func cursorContextMayNotArrive() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        try FileManager.default.copyItem(at: fx.claude, to: fx.dir.appendingPathComponent("bin/cursor-agent"))
        let note = JSONValue.string("o contexto pode não chegar ao x-a (Cursor)")
        try await withDaemon(configure: fx.configure) { d, p in
            try await importHerd(d, p, withContext("curto", preset: .cursor, "curto"))
            try await importHerd(d, p, withContext("longo", preset: .cursor, String(repeating: "c", count: 3100)))
            func warnings(_ id: String) async throws -> [JSONValue] {
                let r = try await apply(d, p, ["id": .string(id), "name": .string("x"), "cwd": .string("/tmp")])
                guard case .object(let o)? = r.result, case .array(let w)? = o["warnings"] else { throw ProtocolError(code: .internal, message: "\(r)") }
                let x = try #require(try await state(d, p).terminals.first { $0.name == "x-a" })
                #expect(try await send(p, Request(id: "k", token: d.adminToken, command: "admin.kill", args: ["target": .string(x.name)])).ok)
                return w
            }
            #expect(try await !warnings("curto").contains(note))
            #expect(try await warnings("longo").contains(note))
            #expect(try await send(p, Request(id: "o", token: d.adminToken, command: "memory.cursor-mode", args: ["value": .string("off")])).ok)
            #expect(try await warnings("curto").contains(note))
        }
    }

    /// A project folder with `docs/c.md`, and a saved herd that cites it.
    private func fileHerd(_ d: Daemon, _ p: Paths) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-proj-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try Data("ANTES".utf8).write(to: dir.appendingPathComponent("docs/c.md"))
        let text = "name: Cita\ncontext: {file: docs/c.md}\nterminals:\n  a: {agent: shell}\n"
        #expect(try await send(p, Request(id: "i", token: d.adminToken, command: "herd.import", args: ["text": .string(text)])).ok)
        return dir
    }

    @Test func changedFileRefused() async throws {
        try await withDaemon { d, p in
            let dir = try await fileHerd(d, p); defer { try? FileManager.default.removeItem(at: dir) }
            let got = try await send(p, Request(id: "g", token: d.adminToken, command: "herd.get", args: ["id": .string("cita"), "cwd": .string(dir.path)]))
            let seen = try JSONDecoder().decode(Herd.self, from: JSONEncoder().encode(try #require(got.result, "\(got)")))
            #expect(seen.context == "ANTES")
            try Data("DEPOIS".utf8).write(to: dir.appendingPathComponent("docs/c.md"))
            let r = try await apply(d, p, ["id": .string("cita"), "name": .string("x"), "cwd": .string(dir.path), "expect": .string(HerdFormat.digest(seen))])
            #expect(r.error?.message.contains("o rebanho mudou desde a prévia") == true, "\(r)")
            #expect(try await state(d, p).terminals.isEmpty)
            // a herd that cites files is never applied unseen
            let unseen = try await apply(d, p, ["id": .string("cita"), "name": .string("x"), "cwd": .string(dir.path)])
            #expect(unseen.error?.message.contains("expect") == true, "\(unseen)")
            #expect(try await state(d, p).terminals.isEmpty)
            var now = seen; now.context = "DEPOIS"
            let ok = try await apply(d, p, ["id": .string("cita"), "name": .string("x"), "cwd": .string(dir.path), "expect": .string(HerdFormat.digest(now))])
            #expect(ok.ok, "\(ok)")
            let rec = try #require(try await state(d, p).terminals.first)
            #expect(await d.router.composedRules(rec)?.contains("# Collie context\nDEPOIS") == true)
        }
    }

    /// The content may have changed since a person last looked: a Shepherd neither reads nor applies such a herd.
    @Test func shepherdCannotApplyFiles() async throws {
        try await withDaemon { d, p in
            let dir = try await fileHerd(d, p); defer { try? FileManager.default.removeItem(at: dir) }
            let m = try await term(d, p, "M", shepherd: true)
            let before = try await state(d, p)
            let r = try await call(p, m, "herd.apply", ["id": .string("cita"), "name": .string("x")])
            #expect(r.error?.code == .unauthorized, "\(r)")
            #expect(try await call(p, m, "herd.get", ["id": .string("cita")]).error?.code == .unauthorized)
            #expect(try await state(d, p) == before)
        }
    }

    @Test func repoHerdIsAppliedAsPreviewed() async throws {
        try await withDaemon { d, p in
            let dir = try await fileHerd(d, p); defer { try? FileManager.default.removeItem(at: dir) }
            let herds = dir.appendingPathComponent(".collie/herds")
            try FileManager.default.createDirectory(at: herds, withIntermediateDirectories: true)
            try Data("name: Time\ncontext: {file: docs/c.md}\nterminals:\n  a: {agent: shell}\n".utf8).write(to: herds.appendingPathComponent("time.yaml"))
            let args: [String: JSONValue] = ["id": .string("time"), "source": .string("repo"), "cwd": .string(dir.path)]
            let got = try await send(p, Request(id: "g", token: d.adminToken, command: "herd.get", args: args))
            let seen = try JSONDecoder().decode(Herd.self, from: JSONEncoder().encode(try #require(got.result, "\(got)")))
            #expect(seen.context == "ANTES")
            guard case .object(let o)? = got.result else { Issue.record("\(got)"); return }
            let doc = try JSONDecoder().decode(HerdDoc.self, from: JSONEncoder().encode(try #require(o["doc"], "\(got)")))
            #expect(doc.usesFiles)   // the reference, not what it read
            let named = args.merging(["name": .string("x")]) { a, _ in a }
            let unseen = try await apply(d, p, named)   // no `expect`: nobody looked
            #expect(unseen.error?.code == .invalidArgs, "\(unseen)")
            #expect(try await state(d, p).terminals.isEmpty)
            let ok = try await apply(d, p, named.merging(["expect": .string(HerdFormat.digest(seen))]) { a, _ in a })
            #expect(ok.ok, "\(ok)")
            let rec = try #require(try await state(d, p).terminals.first)
            #expect(await d.router.composedRules(rec)?.contains("# Collie context\nANTES") == true)
        }
    }

    @Test func savedPreviewCarriesContext() {
        let preview = Herd(id: "x", name: "X", terminals: [HerdTerminal(key: "a", preset: .shell, context: "MEU")], context: "GERAL").preview
        guard case .object(let o) = preview, case .array(let ts)? = o["terminals"], case .object(let t)? = ts.first else { Issue.record("\(preview)"); return }
        #expect(o["context"] == .string("GERAL") && t["context"] == .string("MEU"))
    }

    @Test func appliedEventCarriesFrames() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        try await withDaemon(configure: fx.configure) { d, p in
            let ev = try await StreamClient.open(Request(id: "e", token: d.adminToken, command: "ui.events"), path: p.socket)
            defer { ev.close() }
            let r = try await apply(d, p, ["id": .string("investigar-bug"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.ok, "\(r)")
            let s = try await state(d, p)
            var got: (UUID?, UUID?, [String: HerdFrame])?
            while got == nil, case .event(let e)? = try await ev.next(timeoutSeconds: 30) {
                if case .herdApplied(let by, let anchor, let frames, nil) = e { got = (by, anchor, frames) }
            }
            let (by, anchor, frames) = try #require(got)
            #expect(by == nil && anchor == nil)
            #expect(frames.count == 3)
            for t in bug.terminals {
                let id = try #require(s.terminals.first { $0.name == "x-\(t.key)" }?.id)
                #expect(frames[id.uuidString] == t.frame)
            }
            guard case .object(let o)? = r.result, case .object(let f)? = o["frames"] else { Issue.record("\(r)"); return }
            #expect(f.count == 3)
        }
    }
}

/// The fake figcraft engine: serialized with the other design tests.
extension DesignCommandTests {
    @Test func herdAppliesWithPaddock() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        let fig = URL(fileURLWithPath: "/tmp/collie-fig-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: fig) }
        let bin = fig.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("figcraft-cli"),
                                                   withDestinationURL: fixtures.appendingPathComponent("fake-figcraft-mcp.py"))
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("figcraft-server"),
                                                   withDestinationURL: fixtures.appendingPathComponent("fake-figcraft-server.sh"))
        let log = fig.appendingPathComponent("calls.log")
        try Data().write(to: log)
        setenv("COLLIE_FAKE_FIG_LOG", log.path, 1)
        let repo = try await makeRepo()
        try await withDaemon(configure: { fx.configure(&$0); $0.figcraftDir = fig }) { d, p in
            let r = try await apply(d, p, ["id": .string("feature-fullstack"), "name": .string("x"), "cwd": .string(repo.path)])
            #expect(r.ok, "\(r)")
            let s = try await state(d, p)
            let f = try #require(s.paddocks.first)
            #expect(s.paddocks.map(\.name) == ["x"] && f.createdBy == nil)
            #expect(s.terminals.map(\.name).sorted() == ["x-backend", "x-interface", "x-pastor", "x-revisor"])
            #expect(s.terminals.allSatisfy { $0.paddockId == f.id && $0.cwd == f.path })
            #expect(s.panels.map(\.name).sorted() == ["x-design", "x-navegador"])
            #expect(s.panels.allSatisfy { $0.paddockId == f.id && $0.placement == .canvas })
            #expect(pairs(s) == [["x-pastor", "x-backend"], ["x-pastor", "x-interface"], ["x-pastor", "x-revisor"],
                                 ["x-interface", "x-design"], ["x-interface", "x-navegador"]])
        }
    }
}

extension DesignCommandTests {
    /// Herd `leashes` wire designers to a design panel (terminal key ↔ panel key), not to each other.
    @Test func herdLeashesDesignersToDesignPanel() async throws {
        let fx = try FakeAgents(); defer { fx.cleanup() }
        let fig = URL(fileURLWithPath: "/tmp/collie-fig-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: fig) }
        let bin = fig.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (n, f) in [("figcraft-cli", "fake-figcraft-mcp.py"), ("figcraft-server", "fake-figcraft-server.sh")] {
            try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent(n), withDestinationURL: fixtures.appendingPathComponent(f))
        }
        let log = fig.appendingPathComponent("calls.log")
        try Data().write(to: log)
        setenv("COLLIE_FAKE_FIG_LOG", log.path, 1)
        try await withDaemon(configure: { fx.configure(&$0); $0.figcraftDir = fig }) { d, p in
            let pt = Herd(id: "design-team", name: "Design", terminals: [HerdTerminal(key: "designer-1", preset: .shell), HerdTerminal(key: "designer-2", preset: .shell)],
                          panels: [HerdPanel(key: "design-1", pluginId: "design")], leashes: [["designer-1", "design-1"], ["design-1", "designer-2"]])
            let json = JSONValue.string(String(decoding: try HerdFormat.encode(pt), as: UTF8.self))
            #expect(try await send(p, Request(id: "i", token: d.adminToken, command: "herd.import", args: ["text": json])).ok)
            let r = try await apply(d, p, ["id": .string("design-team"), "name": .string("x"), "cwd": .string("/tmp")])
            #expect(r.ok, "\(r)")
            #expect(pairs(try await state(d, p)) == [["x-designer-1", "x-design-1"], ["x-designer-2", "x-design-1"]])
        }
    }

    @Test func herdRollbackKeepsDesignFile() async throws {
        let fig = URL(fileURLWithPath: "/tmp/collie-fig-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: fig) }
        let bin = fig.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("figcraft-cli"),
                                                   withDestinationURL: fixtures.appendingPathComponent("fake-figcraft-mcp.py"))
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("figcraft-server"),
                                                   withDestinationURL: fixtures.appendingPathComponent("fake-figcraft-server.sh"))
        let log = fig.appendingPathComponent("calls.log")
        try Data().write(to: log)
        setenv("COLLIE_FAKE_FIG_LOG", log.path, 1)
        // the revisor is ready, then (once the design panel talks to figcraft, after every pre-role check) asks for approval:
        // its role fails after the design file was created
        let fx = try FakeAgents(#"case "$COLLIE_TERMINAL_NAME" in *-revisor) echo ready; while [ ! -s '\#(log.path)' ]; do sleep 0.1; done; printf 'Do you trust the files in this folder? (y/n) '; exec cat > /dev/null;; esac"#)
        defer { fx.cleanup() }
        let repo = try await makeRepo()
        try await withDaemon(configure: { fx.configure(&$0); $0.figcraftDir = fig }) { d, p in
            let r = try await apply(d, p, ["id": .string("feature-fullstack"), "name": .string("x"), "cwd": .string(repo.path)])
            #expect(r.error?.message.contains("x-revisor está pedindo aprovação") == true, "\(r)")
            #expect(r.error?.message.contains("arquivo de design Feature mantido") == true, "\(r)")
            let s = try await state(d, p)
            #expect(s.terminals.isEmpty && s.panels.isEmpty, "\(s)")
        }
    }
}
