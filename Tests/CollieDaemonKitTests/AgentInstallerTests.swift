import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// ob-2 (docs/superpowers/specs/onboarding/ob-2.md): the daemon's agent CLI installer, with a fake PATH and a fake
/// runner (no process, no network, no brew). Fixed by the spec: the loop's check refuses an attempt that edits this file.

/// The fake PATH: binary name → path. A successful install adds the binary, as the real one would.
private final class FakePath: @unchecked Sendable {
    private let lock = NSLock()
    private var bins: [String: String]
    init(_ names: [String]) { bins = Dictionary(uniqueKeysWithValues: names.map { ($0, "/opt/homebrew/bin/\($0)") }) }
    func add(_ name: String) { lock.lock(); bins[name] = "/opt/homebrew/bin/\(name)"; lock.unlock() }
    func find(_ name: String) -> String? { lock.lock(); defer { lock.unlock() }; return bins[name] }
}

/// Holds an install until `open()`; a cancelled task leaves it at once (throwing, as a killed process).
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Error>] = []
    func open() {
        lock.lock(); opened = true; let w = waiters; waiters = []; lock.unlock()
        w.forEach { $0.resume() }
    }
    func wait() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if opened { lock.unlock(); c.resume(); return }
                waiters.append(c); lock.unlock()
            }
        } onCancel: {
            lock.lock(); let w = waiters; waiters = []; lock.unlock()
            w.forEach { $0.resume(throwing: CancellationError()) }
        }
    }
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(String, [String])] = []
    func add(_ e: String, _ a: [String]) { lock.lock(); list.append((e, a)); lock.unlock() }
    var installs: [(String, [String])] { lock.lock(); defer { lock.unlock() }; return list.filter { !$0.1.contains("--version") } }
}

private struct Rig {
    let path: FakePath, calls = Calls(), gate: Gate?
    var installStatus: Int32 = 0
    var installOutput = "==> Pouring\nok"

    init(_ names: [String], gate: Gate? = nil, installStatus: Int32 = 0, installOutput: String = "==> Pouring\nok") {
        path = FakePath(names); self.gate = gate; self.installStatus = installStatus; self.installOutput = installOutput
    }

    var installer: AgentInstaller {
        let path = path, calls = calls, gate = gate, status = installStatus, output = installOutput
        return AgentInstaller(
            env: { ["PATH": "/opt/homebrew/bin"] }, home: "/Users/x",
            locate: { name, _ in path.find(name) },
            runner: { exe, args, _, _ in
                calls.add(exe, args)
                if args == ["--version"] { return (0, "2.4.1 (Claude Code)\n") }
                if let gate { try await gate.wait() }
                if status == 0 {   // what the install puts in the PATH
                    for e in AgentCatalog.all where args.contains(where: { $0.contains(e.id) || $0.contains(e.bin) }) { path.add(e.bin) }
                    if args.contains("--cask"), args.contains("claude-code") { path.add("claude") }
                }
                return (status, output)
            })
    }
}

/// Reads `status()` until the job leaves `running` (bounded: a hung job fails the test instead of the suite).
private func finished(_ i: AgentInstaller) async -> AgentsStatus.Job? {
    for _ in 0..<20_000 {
        if let j = await i.status().job, j.phase != "running" { return j }
        await Task.yield()
    }
    return await i.status().job
}

private func code(_ body: () async throws -> Void) async -> ErrorCode? {
    do { try await body(); return nil } catch let e as ProtocolError { return e.code } catch { return .internal }
}

@Suite struct AgentInstallerTests {
    @Test func statusDetectsInstalledAndPlansBrew() async {
        let s = await Rig(["brew", "npm", "claude"]).installer.status()
        #expect(s.brew && s.npm)
        #expect(s.items.map(\.id) == ["claude", "codex", "cursor"])
        let claude = s.items[0], codex = s.items[1]
        #expect(claude.state == "ok" && claude.version == "2.4.1" && claude.path == "/opt/homebrew/bin/claude")
        #expect(codex.state == "missing" && codex.plan == "brew" && codex.command == "brew install codex")
        #expect(s.job == nil)
    }

    @Test func withoutBrewPlansScriptAndBlocksCodexWithoutNpm() async {
        let s = await Rig([]).installer.status()
        #expect(!s.brew && !s.npm)
        #expect(s.items[0].plan == "script" && s.items[0].command == "curl -fsSL https://claude.ai/install.sh | bash")
        #expect(s.items[1].state == "blocked" && s.items[1].plan == "blocked")
        let withNpm = await Rig(["npm"]).installer.status()
        #expect(withNpm.items[1].plan == "script" && withNpm.items[1].command == "npm install -g @openai/codex")
    }

    @Test func installRunsBrewArgvAndRelocates() async throws {
        let rig = Rig(["brew"]), i = rig.installer
        let job = try await i.start(id: "codex")
        #expect(job.id == "codex")
        let end = await finished(i)
        #expect(end?.phase == "done")
        #expect(rig.calls.installs.first?.0 == "/opt/homebrew/bin/brew")
        #expect(rig.calls.installs.first?.1 == ["install", "codex"])
        #expect(await i.status().items[1].state == "ok")
    }

    @Test func installWithoutBrewRunsTheScriptThroughBash() async throws {
        let rig = Rig([]), i = rig.installer
        _ = try await i.start(id: "claude")
        _ = await finished(i)
        #expect(rig.calls.installs.first?.0 == "/bin/bash")
        #expect(rig.calls.installs.first?.1 == ["-lc", "curl -fsSL https://claude.ai/install.sh | bash"])
    }

    @Test func secondInstallWhileRunningIsAConflict() async throws {
        let gate = Gate(), i = Rig(["brew"], gate: gate).installer
        _ = try await i.start(id: "codex")
        #expect(await code { _ = try await i.start(id: "cursor") } == .conflict)
        gate.open()
        #expect(await finished(i)?.phase == "done")
    }

    @Test func unknownIdAndBlockedPlanAreRefused() async {
        let i = Rig([]).installer
        #expect(await code { _ = try await i.start(id: "rm -rf /") } == .invalidArgs)
        #expect(await code { _ = try await i.start(id: "codex") } == .unavailable)
        #expect(await i.status().job == nil)
    }

    @Test func failedInstallKeepsTheErrorAndOutput() async throws {
        let i = Rig(["brew"], installStatus: 1, installOutput: "Error: boom").installer
        _ = try await i.start(id: "cursor")
        let end = await finished(i)
        #expect(end?.phase == "failed")
        #expect(end?.error?.isEmpty == false)
        #expect(end?.lines.contains { $0.contains("boom") } == true)
        #expect(await i.status().items[2].state == "missing")
    }

    @Test func outputKeepsOnlyTheLast40Lines() async throws {
        let out = (1...100).map { "line \($0)" }.joined(separator: "\n")
        let i = Rig(["brew"], installOutput: out).installer
        _ = try await i.start(id: "codex")
        let end = await finished(i)
        #expect((end?.lines.count ?? 99) <= 40)
        #expect(end?.lines.last == "line 100")
    }

    @Test func cancelEndsTheJobAsCancelled() async throws {
        let gate = Gate(), i = Rig(["brew"], gate: gate).installer
        _ = try await i.start(id: "codex")
        await i.cancel()
        #expect(await finished(i)?.phase == "cancelled")
        #expect(await i.status().items[1].state == "missing")
    }

    @Test func whichValidatesTheNameAndReadsTheVersion() async throws {
        let i = Rig(["gemini"]).installer
        for bad in ["../x", "a b", "a;b", "", ".."] {
            #expect(await code { _ = try await i.which(bin: bad) } == .invalidArgs, "\(bad)")
        }
        let found = try await i.which(bin: "gemini")
        #expect(found.found && found.path == "/opt/homebrew/bin/gemini" && found.version == "2.4.1")
        let missing = try await i.which(bin: "opencode")
        #expect(!missing.found && missing.path == nil)
    }
}
