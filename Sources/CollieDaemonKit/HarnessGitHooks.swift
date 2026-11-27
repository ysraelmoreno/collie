import Foundation
import CollieCore
import CollieProtocol

/// h5 (docs/superpowers/specs/harness/h5.md): git's `pre-commit` and `pre-push` with the harness's `commit` and
/// `requireBefore`. The daemon writes, per terminal, a hooks dir the agent can read and not write (0555, under
/// `sandbox/<id>/`, outside the worktree) and hands it to the terminal as `core.hooksPath` by `GIT_CONFIG_*` env (never
/// `.git/config`). The scripts are thin: `collie harness git <hook>`; the daemon decides here (pure: config, runner and
/// asker come in).
/// Honest about what it holds: it stops a cooperative agent. `--no-verify`, `-c core.hooksPath`, `GIT_CONFIG_*` and
/// `config --unset` get past it; h2's built-in rules refuse those in the PreToolUse of Claude and of Cursor (the same
/// matcher), and a push is really stopped only outside the terminal (branch protection on the remote). hb6 m8: the 0555
/// holds only under the sandbox profile (which denies the write); the same user outside it can `chmod` the dir back.
public enum HarnessGitHooks {
    public enum Hook: String, Sendable, CaseIterable { case preCommit = "pre-commit", prePush = "pre-push" }

    /// `commit.run` and the `requireBefore` checks have no timeout of their own: the longest the harness allows.
    public static let runTimeout = HarnessConfig.timeoutRange.upperBound
    public static let maxMessage = 2048
    static let honesty = "(o hook de git segura o agente cooperativo; o push de verdade só é barrado pela proteção de branch no remoto)"
    /// hb6 m4/m8: what `collie harness doctor` says after its lines.
    public static let doctorNote = "O hook de git segura o agente cooperativo; --no-verify e afins são recusados no PreToolUse do Claude e do Cursor (o mesmo matcher), e o push de verdade só pela proteção de branch no remoto. O 0555 da pasta só segura sob o perfil do sandbox: fora dele o mesmo usuário pode voltar a gravá-la."

    public struct Outcome: Sendable, Equatable {
        public var exit: Int32, message: String?
        public init(exit: Int32, message: String? = nil) { self.exit = exit; self.message = message }
        public static let pass = Outcome(exit: 0)
        var json: JSONValue {
            var o: [String: JSONValue] = ["exit": .number(Double(exit))]
            if let message { o["output"] = .string(message) }
            return .object(o)
        }
    }

    // MARK: - The dir

    /// The terminal's hooks dir: readable inside its sandbox, not writable there (only `state/` is).
    public static func dir(_ id: UUID, root: URL) -> URL { SandboxLaunch.dir(id, root: root).appendingPathComponent("git-hooks") }

    static func script(_ hook: Hook, collie: String) -> String {
        let args = hook == .prePush ? #" --remote "$1" --url "$2""# : ""
        return """
        #!/bin/sh
        # Collie harness git hook (generated; read-only to the terminal). The daemon decides: collie harness git.
        exec \(AgentLaunch.quote(collie)) harness git \(hook.rawValue) --cwd "$PWD"\(args)

        """
    }

    /// Writes (or rewrites) `d` with both scripts, then locks it: 0555 dir, 0555 scripts.
    @discardableResult
    public static func materialize(_ d: URL, collie: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: d.path) { unlock(d) }
        try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for h in Hook.allCases {
            let f = d.appendingPathComponent(h.rawValue)
            try? fm.removeItem(at: f)
            guard fm.createFile(atPath: f.path, contents: Data(script(h, collie: collie.path).utf8), attributes: [.posixPermissions: 0o555]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: f.path])
            }
        }
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: d.path)
        return d
    }

    /// Writable again, so the terminal's dir can be removed or rewritten.
    static func unlock(_ d: URL) { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path) }

    /// `env` with `core.hooksPath` = `d` appended to the `GIT_CONFIG_*` list (the last entry wins over the user's).
    public static func environment(_ env: [String: String], hooks d: URL) -> [String: String] {
        var e = env
        let n = Int(env["GIT_CONFIG_COUNT"] ?? "").map { max($0, 0) } ?? 0
        e["GIT_CONFIG_COUNT"] = String(n + 1)
        e["GIT_CONFIG_KEY_\(n)"] = "core.hooksPath"
        e["GIT_CONFIG_VALUE_\(n)"] = d.path
        return e
    }

    /// What is wrong with `d`; empty: fine. Missing or unreadable, git runs without the hooks (it fails open).
    public static func doctor(_ d: URL) -> [String] {
        var st = stat()
        let open = "o git roda sem os hooks da harness (falha aberto)"
        guard lstat(d.path, &st) == 0 else { return ["a pasta de hooks de git \(d.path) não existe: \(open)"] }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return ["\(d.path) não é uma pasta: \(open)"] }
        guard access(d.path, R_OK | X_OK) == 0 else { return ["a pasta de hooks de git \(d.path) está ilegível: \(open)"] }
        var out: [String] = []
        if st.st_mode & 0o222 != 0 { out.append("a pasta de hooks de git \(d.path) é gravável (modo \(String(st.st_mode & 0o777, radix: 8))): o agente pode trocar os hooks") }
        // hb6 m8: a real write, not the mode: whoever runs this (the daemon, outside the sandbox) could replace the hooks
        let probe = d.appendingPathComponent(".collie-doctor-\(UUID().uuidString)")
        if FileManager.default.createFile(atPath: probe.path, contents: nil) {
            try? FileManager.default.removeItem(at: probe)
            out.append("a pasta de hooks de git \(d.path) aceita escrita deste usuário fora do sandbox: o 0555 só segura sob o perfil do sandbox")
        }
        for h in Hook.allCases where access(d.appendingPathComponent(h.rawValue).path, R_OK | X_OK) != 0 {
            out.append("\(h.rawValue) falta ou não é executável em \(d.path): \(open)")
        }
        return out
    }

    /// The repository's own hook for `hook` (its local `core.hooksPath`, else `<common dir>/hooks`), which ours replaces
    /// by env: the CLI runs it after a pass, so a project's own hooks keep running. nil: none, or not executable.
    public static func ownHook(_ hook: Hook, cwd: URL) async -> URL? {
        let local = (try? await GitRunner.run(["config", "--local", "--get", "core.hooksPath"], in: cwd, timeout: .seconds(10)))
            .flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
        let dir: URL
        if let local, !local.isEmpty {
            dir = URL(fileURLWithPath: (local as NSString).expandingTildeInPath, relativeTo: cwd)
        } else {
            guard let g = try? await GitRunner.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: cwd, timeout: .seconds(10)),
                  g.status == 0 else { return nil }
            dir = URL(fileURLWithPath: g.stdout.trimmingCharacters(in: .whitespacesAndNewlines)).appendingPathComponent("hooks")
        }
        let f = dir.appendingPathComponent(hook.rawValue).standardizedFileURL
        return FileManager.default.isExecutableFile(atPath: f.path) ? f : nil
    }

    // MARK: - The decision

    /// `pre-commit`: `commit.run` (`"gate"`: the file's gate) failing is a refusal in `block`, a message in `advisory`,
    /// a card in `ask` (no answer: refused). `pre-push`: every `requireBefore` matching `git push` runs its check; one
    /// failing refuses the push. A loop running, no harness or an unreadable one: exit 0. hb5: a check `checkPassed` says
    /// passed on this tree (`harness.check`'s record) is not run again.
    /// hb6 m8: `refs` are the pushed refspecs (`pushRefs`), so `git push <remote> <refspec>` rules match too.
    /// hc8: `heads` are what the pre-push stdin sends (`PushHeads.resolve(prePush:)`): only removals pass without a check;
    /// otherwise a check not passed on exactly the commit that goes out is refused, never run on the worktree instead.
    public static func decide(_ hook: Hook, loaded: HarnessHook.Loaded, loopRunning: Bool, remote: String? = nil, refs: [String] = [],
                              heads: PushHeads? = nil, checkPassed: (String) -> Bool = { _ in false },
                              run: HarnessHook.Runner, ask: HarnessHook.Asker) async -> Outcome {
        if loopRunning { return .pass }   // the loop has its own gate
        let c: ProjectWorkConfig
        switch loaded {
        case .unreadable(let why):
            return Outcome(exit: 0, message: "aviso: a harness do collie-work.json commitado não pôde ser lida (\(HarnessHook.clean(why, 300))); nada foi bloqueado")
        case .file(nil): return .pass
        case .file(let x?), .pinned(let x, _): c = x
        }
        guard let h = c.harness else { return .pass }
        switch hook {
        case .preCommit:
            guard let k = h.commit else { return .pass }
            guard let command = k.run == HarnessConfig.gateRun ? c.gate : k.run else {
                return Outcome(exit: 0, message: "aviso: harness.commit pede o gate, mas o collie-work.json não tem gate; nada foi rodado")
            }
            let r = await run(command, k.timeout)   // hc7 m2
            if r.ok { return .pass }
            let m = "harness.commit falhou (\(HarnessHook.clean(command, 300))):\n" + HarnessHook.tail(r.output, maxMessage)
            switch k.mode {
            case .advisory: return Outcome(exit: 0, message: m + "\n(advisory: o commit segue)")
            case .block: return Outcome(exit: 1, message: m + "\nCorrija e faça o commit de novo. " + honesty)
            case .ask:
                guard await ask(m + "\nCommitar mesmo assim?") == true else {
                    return Outcome(exit: 1, message: m + "\n(a harness pediu confirmação ao usuário e ela não veio em \(HarnessHook.askSeconds) s: recusado) " + honesty)
                }
                return Outcome(exit: 0, message: m + "\n(o usuário deixou o commit seguir)")
            }
        case .prePush:
            guard !h.requireBefore.isEmpty, heads?.onlyDeletes != true else { return .pass }
            var only = HarnessConfig()
            only.requireBefore = h.requireBefore
            var requires: [String] = []
            let r = remote.map { ["git push " + AgentLaunch.quote($0)] } ?? []
            for command in ["git push"] + r + r.flatMap { p in refs.map { p + " " + AgentLaunch.quote($0) } } {
                _ = HarnessMatcher.evaluate(command: command, config: only) { if !requires.contains($0) { requires.append($0) }; return false }
            }
            for name in requires where !checkPassed(name) {
                if heads?.isPush == true {
                    return Outcome(exit: 1, message: "harness.guardrails.requireBefore: o git push pede \(HarnessHook.clean(name, 100)) no commit que sai: rode `collie harness check \(HarnessHook.clean(name, 100))` nele (sem editar depois). " + honesty)
                }
                guard let command = checkCommand(name, c) else {
                    return Outcome(exit: 1, message: "harness.guardrails.requireBefore: o git push pede \(HarnessHook.clean(name, 100)) antes, e o collie-work.json não o define. " + honesty)
                }
                let r = await run(command, runTimeout)
                guard r.ok else {
                    return Outcome(exit: 1, message: "harness.guardrails.requireBefore: o git push pede \(HarnessHook.clean(name, 100)) antes, e ele falhou (\(HarnessHook.clean(command, 300))):\n"
                                   + HarnessHook.tail(r.output, maxMessage) + "\n" + honesty)
                }
            }
            return .pass
        }
    }

    /// hb6 m8: the refspecs of git's pre-push stdin (`<local ref> <local sha> <remote ref> <remote sha>` per line), short
    /// (`refs/heads/` and `refs/tags/` dropped): `dst`, and `src:dst` when they differ (a delete, `(delete)`, is `:dst`).
    public static func pushRefs(_ stdin: String) -> [String] {
        func short(_ r: Substring) -> String {
            for p in ["refs/heads/", "refs/tags/"] where r.hasPrefix(p) { return String(r.dropFirst(p.count)) }
            return String(r)
        }
        var out: [String] = []
        for line in stdin.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard f.count >= 3 else { continue }
            let src = f[0] == "(delete)" ? "" : short(f[0]), dst = short(f[2])
            for x in [dst, src == dst ? nil : src + ":" + dst].compactMap({ $0 }) where !out.contains(x) { out.append(x) }
        }
        return out
    }

    /// `"gate"`, `"smoke"` or an area's command.
    static func checkCommand(_ name: String, _ c: ProjectWorkConfig) -> String? {
        switch name {
        case HarnessConfig.gateRun: c.gate
        case HarnessConfig.smokeCheck: c.smoke
        default: c.areas[name]
        }
    }
}
