import Foundation
import CollieCore
import CollieProtocol

/// M13.1: `collie-work.json` at a project's root, read under the file rules of onda13.md. Reading never runs anything.
enum WorkConfigFile: Equatable {
    case absent, refused(String), loaded(Data)

    /// `<root>/collie-work.json`: a root path without `..`, a regular file (never through a symlink), at most 16 KB.
    static func read(root: URL) -> WorkConfigFile {
        guard !root.pathComponents.contains("..") else { return .refused(tr("o caminho do projeto contém '..'", "the project path contains '..'")) }
        return regular(root.appendingPathComponent(ProjectWorkConfig.fileName).path, name: ProjectWorkConfig.fileName,
                       max: ProjectWorkConfig.maxBytes) { ProjectWorkConfig.ConfigError.tooLarge($0).message }
    }

    /// U3: the same rules for any file: a regular file (never through a symlink), at most `max` bytes. `tooLarge` nil:
    /// a bigger file is cut at `max` instead of refused.
    static func regular(_ path: String, name: String, max: Int, tooLarge: ((Int) -> String)?) -> WorkConfigFile {
        var st = stat()
        guard lstat(path, &st) == 0 else { return errno == ENOENT ? .absent : .refused(tr("\(name) não pôde ser lido", "\(name) could not be read")) }
        if st.st_mode & S_IFMT == S_IFLNK { return .refused(tr("\(name) é um link simbólico; só um arquivo regular é lido", "\(name) is a symbolic link; only a regular file is read")) }
        guard st.st_mode & S_IFMT == S_IFREG else { return .refused(tr("\(name) não é um arquivo regular", "\(name) is not a regular file")) }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)   // swapped for a link after the lstat: ELOOP
        guard fd >= 0 else { return .refused(tr("\(name) não pôde ser aberto sem seguir link simbólico", "\(name) could not be opened without following a symbolic link")) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return .refused(tr("\(name) não é um arquivo regular", "\(name) is not a regular file")) }
        if let tooLarge, st.st_size > max { return .refused(tooLarge(Int(st.st_size))) }
        let data = (try? h.read(upToCount: max + 1)) ?? Data()
        guard data.count <= max else { return tooLarge.map { .refused($0(data.count)) } ?? .loaded(data.prefix(max)) }
        return .loaded(data)
    }

    /// M13.3: the file as committed in `base` (a sha), never the working tree's: a regular blob (never a link or a
    /// submodule) of at most 16 KB at the repository's root. Not in `base`: `.absent`.
    static func read(base: String, dir: URL) async -> WorkConfigFile {
        guard base.count == 40 || base.count == 64, base.allSatisfy(\.isHexDigit) else { return .refused(tr("a base do laço não é um commit", "the loop's base is not a commit")) }
        let name = ProjectWorkConfig.fileName
        guard let ls = try? await GitRunner.run(["--literal-pathspecs", "ls-tree", "-z", "-l", base, "--", name], in: dir, timeout: .seconds(30)),
              ls.status == 0 else { return .refused(tr("\(name) não pôde ser lido do commit \(base.prefix(7))", "\(name) could not be read from commit \(base.prefix(7))")) }
        // "<mode> <type> <oid> <size>\t<name>\0"
        guard let entry = ls.stdout.split(separator: "\0").first, let tab = entry.firstIndex(of: "\t") else { return .absent }
        let meta = entry[..<tab].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard String(entry[entry.index(after: tab)...]) == name, meta.count == 4 else { return .absent }
        guard meta[1] == "blob", meta[0] == "100644" || meta[0] == "100755" else { return .refused(tr("\(name) no commit \(base.prefix(7)) não é um arquivo regular", "\(name) at commit \(base.prefix(7)) is not a regular file")) }
        guard let size = Int(meta[3]), size <= ProjectWorkConfig.maxBytes else {
            return .refused(ProjectWorkConfig.ConfigError.tooLarge(Int(meta[3]) ?? ProjectWorkConfig.maxBytes + 1).message)
        }
        guard let blob = try? await GitRunner.run(["cat-file", "blob", meta[2]], in: dir, timeout: .seconds(30)), blob.status == 0,
              blob.stdoutData.count <= ProjectWorkConfig.maxBytes else { return .refused(tr("\(name) não pôde ser lido do commit \(base.prefix(7))", "\(name) could not be read from commit \(base.prefix(7))")) }
        return .loaded(blob.stdoutData)
    }

    /// M13.3: `config(root:)`'s result for the file committed in `base`.
    static func config(base: String, dir: URL) async -> Result<ProjectWorkConfig?, ProtocolError> {
        parsed(await read(base: base, dir: dir))
    }

    /// M13.2: the file read and parsed. `.success(nil)`: no file; `.failure`: one line, cleaned, saying why it is not used.
    static func config(root: URL) -> Result<ProjectWorkConfig?, ProtocolError> { parsed(read(root: root)) }

    static func parsed(_ file: WorkConfigFile) -> Result<ProjectWorkConfig?, ProtocolError> {
        func bad(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: RerailText.clean(m, max: 300)) }
        switch file {
        case .absent: return .success(nil)
        case .refused(let m): return .failure(bad(m))
        case .loaded(let d):
            switch ProjectWorkConfig.parse(d) {
            case .success(let ok): return .success(ok.config)
            case .failure(let e): return .failure(bad(e.message))
            }
        }
    }
}

extension CommandRouter {
    static var noWorkConfig: String { tr("nenhum collie-work.json neste projeto", "no collie-work.json in this project") }

    /// `work.config`: the terminal's project's `collie-work.json` (its paddock's worktree root), its warnings and the
    /// check each area becomes. Read only: none of its commands is run. Values are the repository's data, cleaned.
    func workConfig(_ t: TerminalRecord) async throws(ProtocolError) -> JSONValue {
        let root = projectRoot(t)
        let committed = await harnessView(t, root: root)
        // w3-9: the machine's limit in force, file or not (1 until a loop approved with `andares.maxChecks` starts)
        let limit = await checkGate.snapshot().capacity
        let limitLine = Self.checkLimitLine(limit)
        let data: Data
        switch WorkConfigFile.read(root: root) {
        case .absent:
            var o: [String: JSONValue] = ["output": .string([Self.noWorkConfig, limitLine].joined(separator: "\n")), "exists": .bool(false),
                                          "maxChecks": .number(Double(limit))]
            if let hv = Self.harnessView(committed.view, warning: committed.warning) {
                o["output"] = .string(([Self.noWorkConfig] + hv.lines + [limitLine]).joined(separator: "\n"))
                if let json = hv.json { o["harness"] = json }
            }
            return .object(o)
        case .refused(let m): throw ProtocolError(code: .invalidArgs, message: m)
        case .loaded(let d): data = d
        }
        let c: ProjectWorkConfig, warnings: [String]
        switch ProjectWorkConfig.parse(data) {
        case .failure(let e): throw ProtocolError(code: .invalidArgs, message: RerailText.clean(e.message, max: 300))
        case .success(let ok): (c, warnings) = (ok.config, ok.warnings)
        }
        let path = root.appendingPathComponent(ProjectWorkConfig.fileName).path
        func v(_ s: String) -> String { RerailText.clean(s, max: 2 * ProjectWorkConfig.maxCommand + 10) }
        var lines = ["\(ProjectWorkConfig.fileName): \(v(path)) \(tr("(árvore de trabalho)", "(working tree)"))"]
        lines.append(tr("o laço lê a versão commitada em HEAD, não a da árvore: o que não estiver commitado não vale (git status mostra se diferem)", "the loop reads the version committed at HEAD, not the tree's: what is not committed does not count (git status shows whether they differ)"))
        lines += warnings.map { tr("aviso: ", "warning: ") + v($0) }
        let fields: [(String, String?)] = [("gate", c.gate), ("precheck", c.precheck), ("smoke", c.smoke), ("full", c.full)]
        for (k, s) in fields { lines.append("\(k): " + (s.map(v) ?? tr("(não definido)", "(not set)"))) }
        var areas: [String: JSONValue] = [:]
        if c.areas.isEmpty { lines.append(tr("áreas: (nenhuma)", "areas: (none)")) } else {
            lines.append(tr("áreas (o check que cada uma vira sozinha):", "areas (the check each one becomes on its own):"))
            for name in c.areas.keys.sorted() {
                guard case .success(let check) = c.composeCheck(areas: [name]) else { continue }
                areas[name] = .string(check)
                lines.append("  \(name): \(v(check))")
            }
        }
        let harness = Self.harnessView(committed.view, warning: committed.warning)
        lines += harness?.lines ?? []
        if let n = c.andares?.maxChecks {
            lines.append(tr("andares.maxChecks: \(n) (vale quando um laço aprovado com ele começa)", "andares.maxChecks: \(n) (applies when a loop approved with it starts)"))
        }
        lines.append(limitLine)
        lines.append(tr("Só leitura: nenhum comando do arquivo foi executado.", "Read only: no command from the file was run."))
        var o: [String: JSONValue] = ["output": .string(lines.joined(separator: "\n")), "exists": .bool(true),
                                      "source": .string("worktree"), "path": .string(v(path)),
                                      "warnings": .array(warnings.map { .string(v($0)) }), "areas": .object(areas)]
        for (k, s) in fields { if let s { o[k] = .string(v(s)) } }
        if let json = harness?.json { o["harness"] = json }
        o["maxChecks"] = .number(Double(limit))
        return .object(o)
    }

    /// w3-9: the machine's limit of checks at once, as `work config` prints it.
    static func checkLimitLine(_ n: Int) -> String {
        tr("limite de checks da máquina em vigor: \(n) ao mesmo tempo", "machine check limit in force: \(n) at once")
    }

    private func projectRoot(_ t: TerminalRecord) -> URL {
        // w3-6: an andar's terminal reads its andar's HEAD (and base), never the paddock's worktree
        if let a = t.andarId.flatMap({ id in ws.andares.first { $0.id == id } }) { return URL(fileURLWithPath: a.path) }
        return ProjectRoot.resolve(cwd: t.cwd, paddock: ws.paddocks.first { $0.id == t.paddockId })
    }

    /// h3, hb1: the harness in force (`harnessLoaded`: the paddock's base or HEAD's committed read), never the tree's: an
    /// agent does not loosen a rule by editing the file nor by moving HEAD. No commit or no harness anywhere: nil view.
    func harnessView(_ t: TerminalRecord, root: URL) async -> (view: (head: String, harness: Result<HarnessConfig?, ProtocolError>)?, warning: String?) {
        let (loaded, sha) = await harnessLoaded(t, root: root)
        guard let sha else { return (nil, nil) }
        switch loaded {
        case .file(let c): return ((sha, .success(c?.harness)), nil)
        case .pinned(let c, let w): return ((sha, .success(c.harness)), w)
        case .unreadable(let m): return ((sha, .failure(ProtocolError(code: .invalidArgs, message: RerailText.clean(m, max: 300)))), nil)
        }
    }

    /// The lines `work.config` prints for the harness in force and its JSON; nil when there is none (omitted).
    static func harnessView(_ c: (head: String, harness: Result<HarnessConfig?, ProtocolError>)?, warning: String? = nil) -> (lines: [String], json: JSONValue?)? {
        guard let c else { return nil }
        let sha = String(c.head.prefix(7))
        let h: HarnessConfig
        switch c.harness {
        case .success(nil): return nil
        case .failure(let e): return (["harness: o collie-work.json commitado em \(sha) é inválido: \(e.message)"], nil)
        case .success(let ok?): h = ok
        }
        func v(_ s: String) -> String { RerailText.clean(s, max: ProjectWorkConfig.maxCommand + 10) }
        var lines = (warning.map { [$0] } ?? []) + ["harness (versão commitada em \(sha); aplicada pelos hooks do Claude e do Cursor e pelos de git; --no-verify é recusado no PreToolUse do Claude e do Cursor):"]
        var o: [String: JSONValue] = ["head": .string(c.head)]
        if let warning { o["warning"] = .string(warning) }
        if let p = h.precheck { lines.append("  precheck: \(v(p))"); o["precheck"] = .string(v(p)) }
        for e in h.edit { lines.append("  edit \(e.paths.map(v).joined(separator: ", ")): \(v(e.run)) (\(e.mode.rawValue), \(e.timeout) s)") }
        o["edit"] = .array(h.edit.map { .object(["paths": .array($0.paths.map { .string(v($0)) }), "run": .string(v($0.run)),
                                                  "mode": .string($0.mode.rawValue), "timeout": .number(Double($0.timeout))]) })
        if let t = h.turnEnd {
            lines.append("  turnEnd: \(v(t.run)) (\(t.mode.rawValue), \(t.timeout) s)")
            o["turnEnd"] = .object(["run": .string(v(t.run)), "mode": .string(t.mode.rawValue), "timeout": .number(Double(t.timeout))])
        }
        if let m = h.commit {
            lines.append("  commit: \(v(m.run)) (\(m.mode.rawValue))")
            o["commit"] = .object(["run": .string(v(m.run)), "mode": .string(m.mode.rawValue)])
        }
        for d in h.deny { lines.append("  deny '\(v(d.match))': \(d.mode.rawValue)" + (d.message.map { " (\(v($0)))" } ?? "")) }
        if !h.protect.isEmpty { lines.append("  protect: \(h.protect.map(v).joined(separator: ", ")) (\(h.protectMode.rawValue))") }
        for r in h.requireBefore { lines.append("  requireBefore '\(v(r.match))': rode \(v(r.check)) antes") }
        o["guardrails"] = .object([
            "deny": .array(h.deny.map { d in .object(["match": .string(v(d.match)), "mode": .string(d.mode.rawValue)]
                .merging(d.message.map { ["message": .string(v($0))] } ?? [:]) { a, _ in a }) }),
            "protect": .array(h.protect.map { .string(v($0)) }), "protectMode": .string(h.protectMode.rawValue),
            "requireBefore": .array(h.requireBefore.map { .object(["match": .string(v($0.match)), "check": .string(v($0.check))]) })])
        return (lines, .object(o))
    }

    /// h3 `harness.explain`: which rule of the committed harness (or a built-in one) the command hits, its mode and
    /// message, and the checks `requireBefore` asks for. Runs nothing; any terminal may ask (it only reads the rule).
    func harnessExplain(_ t: TerminalRecord, command: String) async throws(ProtocolError) -> JSONValue {
        let root = projectRoot(t)
        var config = HarnessConfig(), note = "nenhuma harness no collie-work.json commitado; só as regras embutidas valem"
        let committed = await harnessView(t, root: root)
        if let c = committed.view {
            switch c.harness {
            case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "collie-work.json do HEAD: \(e.message)")
            case .success(let h?): config = h; note = "harness commitada em \(c.head.prefix(7))"
            case .success(nil): break
            }
        }
        if let w = committed.warning { note = w + "\n" + note }
        var requires: [String] = []
        // a check is never known as passed here: the verdict is the one before running it, `requires` says which
        let verdict = HarnessMatcher.evaluate(command: command, config: config) { if !requires.contains($0) { requires.append($0) }; return false }
        let shown = RerailText.clean(command, max: 300)
        let mode: String = switch verdict { case .allow: "allow"; case .advisory: "advisory"; case .ask: "ask"; case .block: "block" }
        let rule: String? = switch verdict.rule {
        case .deny(let d)?: "guardrails.deny '\(d.match)'"
        case .requireBefore(let r)?: "guardrails.requireBefore '\(r.match)'"
        case .protect(let g)?: "guardrails.protect '\(g)'"
        case .builtIn(let b)?: "embutida \(b.rawValue)"
        case .unparsable(let why)?: "não analisável (\(why))"
        case nil: nil
        }
        let message = verdict.message.map { RerailText.clean($0, max: 300) }
        var lines = ["comando: \(shown)", "modo: \(mode)"]
        if let rule { lines.append("regra: \(RerailText.clean(rule, max: 300))") }
        if let message { lines.append("mensagem: \(message)") }
        if !requires.isEmpty { lines.append("requireBefore exige: \(requires.joined(separator: ", "))") }
        lines += [note, HarnessHook.layersText]
        if config.turnEnd?.mode == .block { lines.append("aviso: " + HarnessHook.cursorNoTurnEndHook) }
        lines.append("Só leitura: nada foi executado.")
        var o: [String: JSONValue] = ["output": .string(lines.joined(separator: "\n")), "command": .string(shown), "mode": .string(mode),
                                      "requires": .array(requires.map { .string(RerailText.clean($0, max: 100)) })]
        if let rule { o["rule"] = .string(RerailText.clean(rule, max: 300)) }
        if let message { o["message"] = .string(message) }
        return .object(o)
    }
}
