import Foundation
import CollieCore
import CollieProtocol

/// Runs `executable args` with `env`, bounded by `timeout`; returns the exit status and the output (stdout and stderr
/// together). The daemon's is `AgentInstaller.run` (`BoundedProcess`: own process group, stdin /dev/null, the group
/// killed past the timeout or when the task is cancelled).
typealias AgentRunner = @Sendable (_ executable: String, _ args: [String], _ env: [String: String], _ timeout: Duration)
    async throws -> (status: Int32, output: String)

/// What `agents.status` returns (ob-2, docs/superpowers/specs/onboarding/ob-2.md).
/// Item `state`: `ok` (found), `missing` (installable: `plan` brew or script, `command` what runs), `blocked` (`command` is
/// the reason). Job `phase`: `running`, `done`, `failed` (`error` set), `cancelled`.
struct AgentsStatus: Codable, Sendable, Equatable {
    struct Item: Codable, Sendable, Equatable { var id, state: String; var version, path: String?; var plan, command: String }
    struct Job: Codable, Sendable, Equatable { var id, phase: String; var lines: [String]; var error: String? }
    var brew: Bool, npm: Bool
    var items: [Item]
    var job: Job?
}

/// What `agents.which` returns (the "Outro" card: detection only).
struct AgentWhich: Codable, Sendable, Equatable { var found: Bool; var path, version: String? }

/// Detects and installs the agent CLIs of `AgentCatalog`, one install at a time. Runs in the daemon's process, outside
/// any terminal sandbox (`brew` fails inside Collie's). Never builds a command from a request: only the catalog's.
/// Job state is in memory only: a daemon restart forgets it.
actor AgentInstaller {
    let env: @Sendable () async -> [String: String]
    let home: String
    let locate: @Sendable (_ name: String, _ env: [String: String]) -> String?
    let runner: AgentRunner

    private var job: AgentsStatus.Job?
    private var work: Task<Void, Never>?
    /// Bumped by every `start`: a finishing task of an older job never writes over a newer one.
    private var generation = 0
    private var cancelRequested = false

    static let installTimeout: Duration = .seconds(600)
    static let versionTimeout: Duration = .seconds(5)
    static let keptLines = 40

    init(env: @escaping @Sendable () async -> [String: String], home: String,
         locate: (@Sendable (_ name: String, _ env: [String: String]) -> String?)? = nil,
         runner: @escaping AgentRunner = AgentInstaller.run) {
        self.env = env; self.home = home; self.runner = runner
        self.locate = locate ?? { name, env in BinaryLocator.locate(name, env: env, home: home)?.path }
    }

    func status() async -> AgentsStatus {
        let e = await env()
        let hasBrew = locate("brew", e) != nil, hasNpm = locate("npm", e) != nil
        let found = AgentCatalog.all.map { locate($0.bin, e) }
        // the versions in parallel: three 5 s ceilings must not add up past the command's 10 s
        let versions = await withTaskGroup(of: (Int, String?).self) { g in
            for (i, entry) in AgentCatalog.all.enumerated() {
                guard let p = found[i] else { continue }
                let runner = runner
                g.addTask { (i, await Self.version(p, entry.versionArgs, e, runner)) }
            }
            var out: [Int: String] = [:]
            for await (i, v) in g { out[i] = v }
            return out
        }
        let items = AgentCatalog.all.enumerated().map { i, entry -> AgentsStatus.Item in
            if let p = found[i] {
                return .init(id: entry.id, state: "ok", version: versions[i], path: p, plan: "", command: "")
            }
            switch AgentInstallPlan.choose(entry, hasBrew: hasBrew, hasNpm: hasNpm) {
            case .brew(let argv):
                return .init(id: entry.id, state: "missing", version: nil, path: nil, plan: "brew",
                             command: (["brew"] + argv).joined(separator: " "))
            case .script(let s):
                return .init(id: entry.id, state: "missing", version: nil, path: nil, plan: "script", command: s)
            case .blocked(let m):
                return .init(id: entry.id, state: "blocked", version: nil, path: nil, plan: "blocked", command: m)
            }
        }
        return AgentsStatus(brew: hasBrew, npm: hasNpm, items: items, job: job)
    }

    /// Starts installing catalog entry `id`; returns the job at once (follow it with `status()`).
    func start(id: String) async throws(ProtocolError) -> AgentsStatus.Job {
        guard let entry = AgentCatalog.entry(id) else {
            throw ProtocolError(code: .invalidArgs, message: "unknown agent '\(id)'")
        }
        try ensureIdle()
        let e = await env()
        try ensureIdle()   // another start may have run during the await
        let brew = locate("brew", e)
        let exe: String, args: [String]
        switch AgentInstallPlan.choose(entry, hasBrew: brew != nil, hasNpm: locate("npm", e) != nil) {
        case .brew(let argv): exe = brew ?? "brew"; args = argv
        case .script(let s): exe = "/bin/bash"; args = ["-lc", s]
        case .blocked(let m): throw ProtocolError(code: .unavailable, message: m)
        }
        var runEnv = e
        runEnv["NONINTERACTIVE"] = "1"   // Homebrew and the official scripts never wait on a prompt (stdin is /dev/null)
        let j = AgentsStatus.Job(id: entry.id, phase: "running", lines: [], error: nil)
        job = j
        generation += 1
        cancelRequested = false
        let gen = generation, runner = runner, name = (exe as NSString).lastPathComponent
        work = Task {
            let outcome: Result<(status: Int32, output: String), Error>
            do { outcome = .success(try await runner(exe, args, runEnv, Self.installTimeout)) } catch { outcome = .failure(error) }
            await self.finish(gen, name, outcome)
        }
        return j
    }

    /// Stops the running install: its task is cancelled (the real runner kills the process group).
    func cancel() async {
        guard job?.phase == "running" else { return }
        cancelRequested = true
        job?.phase = "cancelled"
        work?.cancel()
    }

    /// Detection only, for a binary name typed by the user (validated: no path, no shell).
    func which(bin: String) async throws(ProtocolError) -> AgentWhich {
        guard AgentCatalog.validBinaryName(bin) else {
            throw ProtocolError(code: .invalidArgs, message: "invalid binary name '\(bin)'")
        }
        let e = await env()
        guard let p = locate(bin, e) else { return AgentWhich(found: false, path: nil, version: nil) }
        return AgentWhich(found: true, path: p, version: await Self.version(p, ["--version"], e, runner))
    }

    private func ensureIdle() throws(ProtocolError) {
        if job?.phase == "running" { throw ProtocolError(code: .conflict, message: "an agent install is already running") }
    }

    private func finish(_ gen: Int, _ name: String, _ outcome: Result<(status: Int32, output: String), Error>) {
        guard gen == generation else { return }
        work = nil
        switch outcome {
        case .success(let r):
            let lines = Self.tail(r.output)
            if cancelRequested { job?.phase = "cancelled"; job?.lines = lines; return }
            if r.status == 0 {
                job?.phase = "done"; job?.lines = lines
            } else {
                job?.phase = "failed"; job?.lines = lines
                job?.error = tr("\(name) terminou com status \(r.status)", "\(name) exited with status \(r.status)")
            }
        case .failure(let error):
            if cancelRequested { job?.phase = "cancelled"; return }
            job?.phase = "failed"
            let detail = (error as? ProtocolError)?.message ?? "\(error)"
            job?.error = detail.isEmpty ? tr("\(name) falhou", "\(name) failed") : detail
        }
    }

    static func tail(_ output: String) -> [String] {
        Array(output.split(whereSeparator: \.isNewline).map(String.init).suffix(keptLines))
    }

    /// First `\d+(\.\d+)+` in `<path> <args>`'s output; nil when it fails, times out or prints none.
    static func version(_ path: String, _ args: [String], _ env: [String: String], _ runner: AgentRunner) async -> String? {
        guard let out = try? await runner(path, args, env, versionTimeout).output,
              let m = out.firstMatch(of: /\d+(\.\d+)+/) else { return nil }
        return String(m.output.0)
    }

    /// The daemon's runner: `BoundedProcess` in the user's home, its group killed when the task is cancelled.
    static let run: AgentRunner = { exe, args, env, timeout in
        let r = try await BoundedProcess.$killOnCancel.withValue(true) {
            try await BoundedProcess.run(executable: URL(fileURLWithPath: exe), args: args,
                                         in: URL(fileURLWithPath: NSHomeDirectory()), env: env, timeout: timeout, cap: 256 << 10)
        }
        let joined = [r.stdout, r.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        return (r.status, joined)
    }
}
