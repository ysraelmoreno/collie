import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// h5: git's pre-commit/pre-push with the harness's `commit` and `requireBefore` (docs/superpowers/specs/harness/h5.md).
/// The dir and env in a temporary repository with real git; the decision pure (fake runner and asker).

private func config(_ harness: String) throws -> ProjectWorkConfig {
    let text = #"{ "version": 1, "gate": "scripts/gate.sh", "smoke": "echo smoke", "areas": { "core": "swift test --filter Core" }, "harness": "#
        + harness + " }"
    switch ProjectWorkConfig.parse(Data(text.utf8)) {
    case .success(let ok): return ok.config
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
private func loaded(_ harness: String) throws -> HarnessHook.Loaded { .file(try config(harness)) }

private actor Runs {
    var commands: [String] = []
    func add(_ c: String) { commands.append(c) }
}
/// Fails the commands in `failing`, passes the rest.
private func runner(_ runs: Runs, failing: Set<String> = [], output: String = "erro X") -> HarnessHook.Runner {
    { c, _ in await runs.add(c); return HarnessHook.Ran(ok: !failing.contains(c), output: failing.contains(c) ? output : "") }
}
private let noAsk: HarnessHook.Asker = { _ in nil }

private func tempDir() throws -> URL {
    let d = URL(fileURLWithPath: FileManager.default.temporaryDirectory.appendingPathComponent("hgh-\(UUID().uuidString)").path).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}
private func remove(_ d: URL) {
    if let e = FileManager.default.enumerator(atPath: d.path) {
        for case let p as String in e { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.appendingPathComponent(p).path) }
    }
    try? FileManager.default.removeItem(at: d)
}
private func mode(_ u: URL) throws -> Int { (try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1 }

/// `git args` in `dir` with `env` on top of ours.
private func git(_ args: [String], in dir: URL, env: [String: String] = [:]) throws -> (status: Int32, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = args
    p.currentDirectoryURL = dir
    p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }.merging(env) { $1 }
    p.standardOutput = pipe; p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

@Suite struct HarnessGitHooksTests {
    // MARK: the dir and the env

    @Test func theDirIsReadOnlyWithExecutableThinScripts() throws {
        let base = try tempDir()
        defer { remove(base) }
        let id = UUID()
        let d = try HarnessGitHooks.materialize(HarnessGitHooks.dir(id, root: base), collie: URL(fileURLWithPath: "/opt/collie it/collie"))
        #expect(d.path.hasPrefix(base.appendingPathComponent("sandbox/\(id.uuidString)").path))
        #expect(try mode(d) == 0o555)
        for h in HarnessGitHooks.Hook.allCases {
            let f = d.appendingPathComponent(h.rawValue)
            #expect(try mode(f) == 0o555)
            #expect(FileManager.default.isExecutableFile(atPath: f.path))
            let text = try String(contentsOf: f, encoding: .utf8)
            #expect(text.contains("exec '/opt/collie it/collie' harness git \(h.rawValue) --cwd \"$PWD\""), "\(text)")
            #expect(text.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.isEmpty }.count == 1, "thin: one line of its own")
        }
        #expect(!FileManager.default.isWritableFile(atPath: d.path))
        // a restart rewrites it in place
        try HarnessGitHooks.materialize(d, collie: URL(fileURLWithPath: "/opt/other"))
        #expect(try String(contentsOf: d.appendingPathComponent("pre-push"), encoding: .utf8).contains("'/opt/other' harness git pre-push --cwd \"$PWD\" --remote \"$1\" --url \"$2\""))
        #expect(HarnessGitHooks.doctor(d).isEmpty)
        // removed with the terminal
        SandboxLaunch.remove(id, root: base)
        #expect(!FileManager.default.fileExists(atPath: d.path))
    }

    @Test func hooksPathGoesByEnvAppendedToTheUsersList() {
        let d = URL(fileURLWithPath: "/root/sandbox/x/git-hooks")
        let e = HarnessGitHooks.environment(["PATH": "/bin"], hooks: d)
        #expect(e["GIT_CONFIG_COUNT"] == "1" && e["GIT_CONFIG_KEY_0"] == "core.hooksPath" && e["GIT_CONFIG_VALUE_0"] == d.path && e["PATH"] == "/bin")
        let u = HarnessGitHooks.environment(["GIT_CONFIG_COUNT": "2", "GIT_CONFIG_KEY_1": "core.hooksPath", "GIT_CONFIG_VALUE_1": "/mine"], hooks: d)
        #expect(u["GIT_CONFIG_COUNT"] == "3" && u["GIT_CONFIG_KEY_2"] == "core.hooksPath" && u["GIT_CONFIG_VALUE_2"] == d.path && u["GIT_CONFIG_VALUE_1"] == "/mine")
    }

    @Test func gitRunsTheHookByEnvAndNothingLandsInDotGit() async throws {
        let repo = try await makeRepo(), base = try tempDir()
        defer { try? FileManager.default.removeItem(at: repo); remove(base) }
        // a stand-in for the CLI: refuses like a `block` would
        let fake = base.appendingPathComponent("collie")
        try "#!/bin/sh\necho \"barrado: $*\" >&2\nexit 1\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let d = try HarnessGitHooks.materialize(HarnessGitHooks.dir(UUID(), root: base), collie: fake)
        let env = HarnessGitHooks.environment([:], hooks: d)
        let before = try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent(".git/hooks").path).sorted()
        let configBefore = try String(contentsOf: repo.appendingPathComponent(".git/config"), encoding: .utf8)

        let r = try git(["commit", "--allow-empty", "-m", "x"], in: repo, env: env)
        #expect(r.status != 0 && r.out.contains("barrado: harness git pre-commit --cwd /") && r.out.contains(repo.lastPathComponent), "\(r)")
        #expect(try git(["commit", "--allow-empty", "-m", "x"], in: repo).status == 0, "without the env: the repo's own (none)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent(".git/hooks").path).sorted() == before)
        #expect(try String(contentsOf: repo.appendingPathComponent(".git/config"), encoding: .utf8) == configBefore)
        #expect(!configBefore.contains("hooksPath"))
    }

    @Test func theRepositorysOwnHookIsFoundPastOurs() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        #expect(await HarnessGitHooks.ownHook(.preCommit, cwd: repo) == nil)
        let own = repo.appendingPathComponent(".git/hooks/pre-commit")
        try "#!/bin/sh\nexit 0\n".write(to: own, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: own.path)
        #expect(await HarnessGitHooks.ownHook(.preCommit, cwd: repo)?.resolvingSymlinksInPath().path == own.resolvingSymlinksInPath().path)
        // a local core.hooksPath (husky's): that dir
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".husky"), withIntermediateDirectories: true)
        let h = repo.appendingPathComponent(".husky/pre-push")
        try "#!/bin/sh\nexit 0\n".write(to: h, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: h.path)
        _ = try git(["config", "core.hooksPath", ".husky"], in: repo)
        #expect(await HarnessGitHooks.ownHook(.prePush, cwd: repo)?.resolvingSymlinksInPath().path == h.resolvingSymlinksInPath().path)
        #expect(await HarnessGitHooks.ownHook(.preCommit, cwd: repo) == nil)
    }

    // MARK: the decision

    @Test func commitBlockRefusesWithTheMessage() async throws {
        let runs = Runs()
        let o = await HarnessGitHooks.decide(.preCommit, loaded: try loaded(#"{ "commit": { "run": "gate", "mode": "block" } }"#),
                                             loopRunning: false, run: runner(runs, failing: ["scripts/gate.sh"], output: "teste Y quebrou"), ask: noAsk)
        #expect(o.exit != 0)
        #expect(o.message?.contains("harness.commit falhou (scripts/gate.sh)") == true && o.message?.contains("teste Y quebrou") == true, "\(o)")
        #expect(o.message?.contains("agente cooperativo") == true)
        #expect(await runs.commands == ["scripts/gate.sh"])
        // passing: exit 0, nothing said
        #expect(await HarnessGitHooks.decide(.preCommit, loaded: try loaded(#"{ "commit": { "run": "gate", "mode": "block" } }"#),
                                             loopRunning: false, run: runner(Runs()), ask: noAsk) == .pass)
    }

    @Test func commitAdvisoryLetsItThroughWithTheMessage() async throws {
        let o = await HarnessGitHooks.decide(.preCommit, loaded: try loaded(#"{ "commit": { "run": "scripts/lint.sh" } }"#),
                                             loopRunning: false, run: runner(Runs(), failing: ["scripts/lint.sh"]), ask: noAsk)
        #expect(o.exit == 0 && o.message?.contains("harness.commit falhou (scripts/lint.sh)") == true && o.message?.contains("erro X") == true, "\(o)")
    }

    @Test func commitAskOpensACardAndNoAnswerRefuses() async throws {
        let l = try loaded(#"{ "commit": { "run": "scripts/lint.sh", "mode": "ask" } }"#)
        let refused = await HarnessGitHooks.decide(.preCommit, loaded: l, loopRunning: false, run: runner(Runs(), failing: ["scripts/lint.sh"]), ask: noAsk)
        #expect(refused.exit == 1)
        let allowed = await HarnessGitHooks.decide(.preCommit, loaded: l, loopRunning: false, run: runner(Runs(), failing: ["scripts/lint.sh"]), ask: { m in m.contains("erro X") })
        #expect(allowed.exit == 0)
    }

    @Test func requireBeforeRefusesThePushUntilTheCheckPasses() async throws {
        let l = try loaded(#"{ "guardrails": { "requireBefore": [ { "match": "git push*", "check": "core" }, { "match": "git commit*", "check": "gate" } ] } }"#)
        let runs = Runs()
        let refused = await HarnessGitHooks.decide(.prePush, loaded: l, loopRunning: false, remote: "origin",
                                                   run: runner(runs, failing: ["swift test --filter Core"]), ask: noAsk)
        #expect(refused.exit != 0 && refused.message?.contains("o git push pede core antes") == true, "\(refused)")
        #expect(await runs.commands == ["swift test --filter Core"], "only the push's check, once")
        let passed = await HarnessGitHooks.decide(.prePush, loaded: l, loopRunning: false, remote: "origin", run: runner(Runs()), ask: noAsk)
        #expect(passed == .pass)
        // the commit hook never runs requireBefore (that is the PreToolUse's, on the command)
        #expect(await HarnessGitHooks.decide(.preCommit, loaded: l, loopRunning: false, run: runner(Runs(), failing: ["scripts/gate.sh"]), ask: noAsk) == .pass)
    }

    @Test func aRunningLoopOrNoHarnessIsExitZero() async throws {
        let l = try loaded(#"{ "commit": { "run": "gate", "mode": "block" }, "guardrails": { "requireBefore": [ { "match": "git push*", "check": "smoke" } ] } }"#)
        let runs = Runs(), failAll = runner(runs, failing: ["scripts/gate.sh", "echo smoke"])
        for h in HarnessGitHooks.Hook.allCases {
            #expect(await HarnessGitHooks.decide(h, loaded: l, loopRunning: true, run: failAll, ask: noAsk) == .pass)
            #expect(await HarnessGitHooks.decide(h, loaded: .file(nil), loopRunning: false, run: failAll, ask: noAsk) == .pass)
            let unreadable = await HarnessGitHooks.decide(h, loaded: .unreadable("JSON inválido"), loopRunning: false, run: failAll, ask: noAsk)
            #expect(unreadable.exit == 0 && unreadable.message?.contains("nada foi bloqueado") == true)
        }
        #expect(await runs.commands.isEmpty)
        let noHarness = try #require(try? ProjectWorkConfig.parse(Data(#"{ "version": 1, "gate": "false" }"#.utf8)).get().config)
        #expect(await HarnessGitHooks.decide(.preCommit, loaded: .file(noHarness), loopRunning: false, run: failAll, ask: noAsk) == .pass)
    }

    // MARK: the doctor

    @Test func doctorFlagsAMissingUnreadableOrWritableDir() throws {
        let base = try tempDir()
        defer { remove(base) }
        let d = HarnessGitHooks.dir(UUID(), root: base)
        #expect(HarnessGitHooks.doctor(d).first?.contains("não existe") == true)
        try HarnessGitHooks.materialize(d, collie: URL(fileURLWithPath: "/opt/collie"))
        #expect(HarnessGitHooks.doctor(d).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: d.path)
        let unreadable = HarnessGitHooks.doctor(d)
        #expect(unreadable.count == 1 && unreadable[0].contains("ilegível") && unreadable[0].contains("falha aberto"), "\(unreadable)")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.path)
        #expect(HarnessGitHooks.doctor(d).contains { $0.contains("gravável") })
    }

    // MARK: the daemon

    @Test func theDaemonGivesEachTerminalItsHooksAndAnswersTheHook() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try await commit("collie-work.json", #"{ "version": 1, "gate": "false", "harness": { "commit": { "run": "gate", "mode": "block" } } }"#, in: repo)
        // c9-2: since w3-1 the daemon makes the hooks only for an executable `collieExecutable`; testConfig's /tmp/collie is not one
        try await withDaemon(configure: { $0.collieExecutable = URL(fileURLWithPath: "/usr/bin/true") }) { d, p in
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                              args: ["name": .string("T"), "preset": .string("shell"), "cwd": .string(repo.path)]))
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { Issue.record("\(r)"); return }
            let token = try await tokenOf(d, id)
            let doctor = try await send(p, Request(id: "d", terminalId: id, token: token, command: "harness.doctor"))
            guard case .object(let dr)? = doctor.result else { Issue.record("\(doctor)"); return }
            #expect(dr["passed"] == .bool(true), "\(doctor)")
            let h = try await send(p, Request(id: "h", terminalId: id, token: token, command: "harness.git",
                                              args: ["hook": .string("pre-commit"), "cwd": .string(repo.path)]), timeoutSeconds: 60)
            guard case .object(let ho)? = h.result else { Issue.record("\(h)"); return }
            #expect(ho["exit"] == .number(1), "\(h)")
            // another repository (a test's temporary one): not this harness's
            let other = try await send(p, Request(id: "o", terminalId: id, token: token, command: "harness.git",
                                                  args: ["hook": .string("pre-commit"), "cwd": .string("/tmp")]), timeoutSeconds: 60)
            #expect(other.result == .object(["exit": .number(0)]), "\(other)")
        }
    }
}
