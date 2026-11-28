import Foundation
import CollieProtocol

typealias GitResult = ProcessResult

/// Thin git wrapper over `BoundedProcess`; git never prompts or opens an editor/pager.
enum GitRunner {
    /// R4: the profile of the open-mode terminal whose request this is (set by the router per request): its git and gh
    /// run under it (sandbox-exec), so whatever an agent planted in the repo can't reach Collie's internals.
    @TaskLocal static var sandbox: URL?
    /// p6-3: the tests' window: a fake `git` (named `git`) that records each call; nil: `executable`.
    @TaskLocal static var testExecutable: URL?

    /// `config`: settings for this call, passed as GIT_CONFIG_COUNT/KEY_n/VALUE_n (command scope, like `-c`, but a key may
    /// hold `=`, which `-c key=value` would split).
    static func run(_ args: [String], in dir: URL, timeout: Duration = .seconds(120),
                    executable: URL = URL(fileURLWithPath: "/usr/bin/git"), config: [(String, String)] = [],
                    cap: Int = 1 << 20, stdin: Data? = nil, repoHooks: Bool = false) async throws(ProtocolError) -> GitResult {
        let executable = testExecutable ?? executable
        var env = ProcessInfo.processInfo.environment
        if !config.isEmpty {   // replaces any inherited GIT_CONFIG_* list
            for k in env.keys where k.hasPrefix("GIT_CONFIG_KEY_") || k.hasPrefix("GIT_CONFIG_VALUE_") { env[k] = nil }
            env["GIT_CONFIG_COUNT"] = String(config.count)
            for (i, (k, v)) in config.enumerated() { env["GIT_CONFIG_KEY_\(i)"] = k; env["GIT_CONFIG_VALUE_\(i)"] = v }
        }
        env["GIT_TERMINAL_PROMPT"] = "0"; env["GIT_EDITOR"] = "true"; env["GIT_PAGER"] = "cat"
        // a planted promisor remote (partial clone) would fetch, and run its transport, on any missing object
        env["GIT_NO_LAZY_FETCH"] = "1"
        // F2 U2 (reviewNoReplace): `refs/replace` and the commit-graph sit in the (agent-writable) common dir: a judged
        // agent's `git replace C C2` would make every git here (the reviewer's copy and diff, the integrator) read C2
        // while the check ran on C's files. The daemon reads the objects as they are, never a replacement.
        env["GIT_NO_REPLACE_OBJECTS"] = "1"
        // core.fsmonitor and hooks in the (agent-writable) repo would run arbitrary code in the daemon's git (R4); so would
        // an `ext::` remote (a command as transport), never one the daemon needs.
        // ponytail: other planted config (filters, sshCommand, gpg.program) still runs; sandboxed for an open terminal's request
        // p6-3: `repoHooks` (only the owner's `admin.bay.pr` push): the repository's own hooks run (its `pre-push` refusal
        // is shown, never bypassed). ponytail: agent-writable code runs as the daemon on the owner's click, as a push from
        // the owner's own shell would; a sandboxed push needs a profile of its own.
        let hooks = repoHooks ? [] : ["-c", "core.hooksPath=/dev/null"]
        let args = executable.lastPathComponent == "git"
            ? hooks + ["-c", "core.fsmonitor=false", "-c", "protocol.ext.allow=never",
               "-c", "core.commitGraph=false"] + args : args
        if let sandbox {
            return try await BoundedProcess.run(executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"),
                                                args: ["-f", sandbox.path, executable.path] + args, in: dir, env: env, timeout: timeout, cap: cap, stdin: stdin)
        }
        return try await BoundedProcess.run(executable: executable, args: args, in: dir, env: env, timeout: timeout, cap: cap, stdin: stdin)
    }
}

private let excludeLock = NSLock()

extension GitRunner {
    /// Appends `line` to `<commonDir>/info/exclude` once (the user's .gitignore is never touched). Synchronous file I/O.
    static func exclude(_ line: String, commonDir: URL) throws(ProtocolError) {
        excludeLock.lock(); defer { excludeLock.unlock() }   // read-modify-write: concurrent callers share one git dir
        let file = commonDir.appendingPathComponent("info/exclude")
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if old.split(separator: "\n").contains(Substring(line)) { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (old + (old.isEmpty || old.hasSuffix("\n") ? "" : "\n") + line + "\n").write(to: file, atomically: true, encoding: .utf8)
        } catch { throw ProtocolError(code: .internal, message: "cannot update info/exclude: \(error)") }
    }
}
