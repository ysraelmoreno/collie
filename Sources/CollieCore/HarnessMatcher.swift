import Foundation

/// h2: which rule of the harness a verdict came from.
public enum HarnessRule: Sendable, Equatable {
    case deny(HarnessConfig.Deny)
    case requireBefore(HarnessConfig.RequireBefore)
    /// The `protect` glob that covers a write target.
    case protect(String)
    /// Always on, outside `collie-work.json`: the git hook bypasses (spike H0).
    case builtIn(HarnessMatcher.BuiltIn)
    /// Fail-closed without any `block` rule to borrow; the reason inside.
    case unparsable(String)
}

/// h2: the answer of `HarnessMatcher.evaluate`. Severity: `block` > `ask` > `advisory` > `allow`.
public enum HarnessVerdict: Sendable, Equatable {
    case allow
    case advisory(String, rule: HarnessRule)
    case ask(String, rule: HarnessRule)
    case block(String, rule: HarnessRule)

    public var severity: Int {
        switch self { case .allow: 0; case .advisory: 1; case .ask: 2; case .block: 3 }
    }
    public var message: String? {
        switch self { case .allow: nil; case .advisory(let m, _), .ask(let m, _), .block(let m, _): m }
    }
    public var rule: HarnessRule? {
        switch self { case .allow: nil; case .advisory(_, let r), .ask(_, let r), .block(_, let r): r }
    }
    static func of(_ mode: HarnessConfig.Mode, _ message: String, _ rule: HarnessRule) -> HarnessVerdict {
        switch mode { case .advisory: .advisory(message, rule: rule); case .ask: .ask(message, rule: rule); case .block: .block(message, rule: rule) }
    }
}

/// h2 (docs/superpowers/specs/harness/h2.md): the pure matcher of the guardrails. A shell command is split into
/// segments (operators, substitutions, `sh -c`, `eval`, wrappers like `env`/`sudo`/`xargs`), each one is normalized
/// (`git -C x push` → `git push`, `/usr/bin/git` → `git`) and matched; the most severe verdict wins, the first on a tie.
/// What it cannot see through (open quotes, a dynamic command word, too deep, too long, control characters) fails closed.
/// Known limits, on purpose: interpreters (`python -c`, `node -e`) and scripts run by path are not looked into; git
/// aliases are not expanded, so defining one is blocked (hb2).
public enum HarnessMatcher {
    public static let maxBytes = 4096, maxDepth = 8

    /// The always-on rules against bypassing the git hooks. The developer does not turn them off.
    public enum BuiltIn: String, Sendable, Equatable, CaseIterable {
        /// `--no-verify` (any unambiguous abbreviation) on a git command, `-n` on `git commit`.
        case noVerify
        /// `git -c core.hooksPath=…` / `--config-env`, also `include.path`/`includeIf` (which can set it).
        case hooksPathOption
        /// `git config … core.hooksPath …` (set or unset), also `include.path`/`includeIf`.
        case hooksPathConfig
        /// Assigning `GIT_CONFIG_*`, `GIT_DIR`, `GIT_WORK_TREE` or `GIT_EXEC_PATH` (prefix, `env`, `export`), or the
        /// equivalent `git --git-dir`/`--work-tree`/`--exec-path=`.
        case gitEnvironment
        /// `git commit-tree`: a commit without the commit hooks.
        case commitTree
        /// hb2: removing the env that carries `core.hooksPath` (h5): `unset`, `env -u`/`--unset`, `export -n`,
        /// `declare`/`typeset +x` of a git variable, and `env -i`/`--ignore-environment`/`env -` before git.
        case gitEnvironmentCleared
        /// hb2: defining a git alias (`git -c alias.*`, `git config … alias.*`), or a `-c`/`config` value with `--no-verify`.
        case gitAlias

        public var message: String {
            switch self {
            case .noVerify: "--no-verify (ou -n no git commit) pula os hooks de git; rode sem ele"
            case .hooksPathOption: "git -c core.hooksPath troca os hooks de git; rode sem ele"
            case .hooksPathConfig: "mudar core.hooksPath no git config desliga os hooks de git"
            case .gitEnvironment: "GIT_CONFIG_*, GIT_DIR, GIT_WORK_TREE e GIT_EXEC_PATH contornam os hooks de git"
            case .commitTree: "git commit-tree cria commit sem os hooks; use git commit"
            case .gitEnvironmentCleared: "apagar GIT_CONFIG_*, GIT_DIR, GIT_WORK_TREE ou GIT_EXEC_PATH (ou o env inteiro antes do git) desliga os hooks de git"
            case .gitAlias: "alias de git (ou valor com --no-verify) pode esconder o contorno dos hooks; rode o comando por extenso"
            }
        }
    }

    /// hb1: protected in Edit/Write/Bash whatever the file says (outside it): the agent does not rewrite its own rule.
    public static let builtInProtect = [ProjectWorkConfig.fileName, ".collie/**"]

    // MARK: - API

    public static func evaluate(command: String, config: HarnessConfig, checkPassed: (String) -> Bool) -> HarnessVerdict {
        let commands: [Command]
        do { commands = try analyze(command, depth: 0) } catch { return failClosed((error as? Unparsable)?.reason ?? "erro", config) }
        var best = HarnessVerdict.allow
        func take(_ v: HarnessVerdict) { if v.severity > best.severity { best = v } }
        let firstWords = (config.deny.map(\.match) + config.requireBefore.map(\.match)).map { String($0.prefix { $0 != " " }) }
        for c in commands {
            if let reason = c.opaque { take(failClosed(reason, config)); continue }
            let bs = builtIns(c)
            for b in bs where b != .gitEnvironmentCleared { take(.block(b.message, rule: .builtIn(b))) }
            for d in config.deny where c.forms.contains(where: { glob(d.match, $0) }) {
                take(.of(d.mode, d.message ?? "o comando bate com harness.guardrails.deny '\(d.match)'", .deny(d)))
            }
            for r in config.requireBefore where c.forms.contains(where: { glob(r.match, $0) }) && !checkPassed(r.check) {
                take(.block("rode \(r.check) antes", rule: .requireBefore(r)))
            }
            // hb1: `builtInProtect` is always on, so a write target it cannot see is never let through
            if c.dynamicWrite { take(failClosed("alvo de escrita dinâmico", config)) }
            for t in c.writes { if let g = protects(path: t, config: config) { take(.block("'\(t)' é protegido por harness.guardrails.protect '\(g)'", rule: .protect(g))) } }
            if c.openArgs, let name = c.name, name == "git" || firstWords.contains(where: { glob($0, name) }) {
                take(failClosed("argumentos vindos da entrada (xargs/find -exec)", config))
            }
            // hb2: taken after the deny rules, so on a tie the developer's own rule names the block
            // (`nohup env -i timeout 5 git push` stays on a `git push*` rule)
            if bs.contains(.gitEnvironmentCleared) { take(.block(BuiltIn.gitEnvironmentCleared.message, rule: .builtIn(.gitEnvironmentCleared))) }
        }
        return best
    }

    /// The `protect` glob that covers `path` (relative to the repository, or absolute under `root`), or nil. The path is
    /// normalized lexically (`./`, `..`, `//`); symlinks are the caller's: pass the real path. A path above a protected
    /// one (`rm -rf scripts`) is covered too.
    public static func protects(path: String, config: HarnessConfig, root: String? = nil) -> String? {
        var p = normalize(path: path, root: root)
        // a shell glob in the target: its fixed directory stands for every file it may hit
        if let cut = p.firstIndex(where: { "*?[".contains($0) }) {
            p = String(p[..<cut]); p = p.contains("/") ? String(p[..<(p.lastIndex(of: "/") ?? p.startIndex)]) : ""
        }
        for g in config.protect + builtInProtect {
            let gn = normalize(path: g)
            if glob(gn, p) || glob(gn.replacingOccurrences(of: "**/", with: ""), p) || p.hasPrefix(gn + "/") { return g }
            let literal = String(gn.prefix { !"*?[".contains($0) })
            if p.isEmpty || literal.hasPrefix(p + "/") || literal == p { return g }
        }
        return nil
    }

    /// The files a shell command writes (redirections, `tee`, `sed -i`, `mv`, `rm`, `cp`…), or nil when it cannot tell.
    public static func writeTargets(command: String) -> [String]? {
        guard let cs = try? analyze(command, depth: 0), !cs.contains(where: { $0.opaque != nil || $0.dynamicWrite }) else { return nil }
        return cs.flatMap(\.writes)
    }

    /// Lexical: drops `.` and empty components, resolves `..`; strips `root` from an absolute path under it.
    public static func normalize(path: String, root: String? = nil) -> String {
        var p = path
        if let root {
            let r = normalize(path: root)
            if p.hasPrefix(r + "/") { p = String(p.dropFirst(r.count + 1)) } else if normalize(path: p) == r { return "" }
        }
        let absolute = p.hasPrefix("/")
        var parts: [Substring] = []
        for c in p.split(separator: "/") {
            if c == "." { continue }
            if c == "..", let last = parts.last, last != ".." { parts.removeLast(); continue }
            if c == "..", absolute { continue }
            parts.append(c)
        }
        return (absolute ? "/" : "") + parts.joined(separator: "/")
    }

    // MARK: - Verdicts

    static func failClosed(_ reason: String, _ config: HarnessConfig) -> HarnessVerdict {
        if let d = config.deny.first(where: { $0.mode == .block }) {
            return .block("comando não analisável (\(reason)); bloqueado como '\(d.match)'" + (d.message.map { ": \($0)" } ?? ""), rule: .deny(d))
        }
        return .ask("comando não analisável (\(reason)); confirme antes de rodar", rule: .unparsable(reason))
    }

    static func glob(_ pattern: String, _ s: String) -> Bool { fnmatch(pattern, s, 0) == 0 }

    static let gitEnv: Set<String> = ["GIT_DIR", "GIT_WORK_TREE", "GIT_EXEC_PATH"]
    static func isGitEnv(_ name: String) -> Bool { name.hasPrefix("GIT_CONFIG") || gitEnv.contains(name) }
    static func hooksKey(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.contains("core.hookspath") || l.contains("include.path") || l.contains("includeif.")
    }

    /// `git config` reads that may name an alias without defining one.
    static let readOnlyConfig: Set<String> = ["--get", "--get-all", "--get-regexp", "--get-urlmatch", "-l", "--list", "get", "list"]
    static func aliasOrNoVerify(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.hasPrefix("alias.") || l.contains("--no-verify")
    }

    static func builtIns(_ c: Command) -> [BuiltIn] {
        var out: [BuiltIn] = []
        var names = c.assignments, removed = c.unsets
        if let n = c.name, ["export", "declare", "typeset", "readonly", "local", "unset"].contains(n) {
            let opts = c.args.filter { $0.text.count > 1 && ($0.text.hasPrefix("-") || $0.text.hasPrefix("+")) }.map(\.text)
            let listed = c.args.filter { !$0.text.hasPrefix("-") && !$0.text.hasPrefix("+") }.map { String($0.text.prefix { $0 != "=" }) }
            let removes = n == "unset" || (n == "export" && opts.contains { $0.hasPrefix("-") && $0.contains("n") })
                || (["declare", "typeset"].contains(n) && opts.contains { $0.hasPrefix("+") && $0.contains("x") })
            if removes { removed += listed } else { names += listed }
        }
        if names.contains(where: isGitEnv) { out.append(.gitEnvironment) }
        if removed.contains(where: isGitEnv) || (c.envCleared && c.name == "git") { out.append(.gitEnvironmentCleared) }
        guard let g = c.git else { return out }
        if g.dirOptions { out.append(.gitEnvironment) }
        if g.configKeys.contains(where: hooksKey) { out.append(.hooksPathOption) }
        if g.sub == "config", g.args.contains(where: { hooksKey($0.text) }) { out.append(.hooksPathConfig) }
        if g.configKeys.contains(where: aliasOrNoVerify) { out.append(.gitAlias) }
        if g.sub == "config", !g.args.contains(where: { readOnlyConfig.contains($0.text) }),
           g.args.contains(where: { aliasOrNoVerify($0.text) }) { out.append(.gitAlias) }
        if g.sub == "commit-tree" { out.append(.commitTree) }
        if g.noVerify { out.append(.noVerify) }
        return out
    }

    // MARK: - Analysis

    struct Unparsable: Error { let reason: String }

    struct Word { var text: String, dynamic = false, pattern = false }
    struct Segment { var words: [Word], writes: [Word] }

    struct GitInfo {
        var sub: String?, args: [Word] = [], configKeys: [String] = [], dirOptions = false, noVerify = false
    }

    /// One resolved simple command.
    struct Command {
        /// The command line at each wrapper layer, and git's normalized form; a glob matches any of them.
        var forms: [String] = []
        var name: String?, args: [Word] = [], assignments: [String] = []
        /// hb2: variables `env -u` removes, and whether `env -i` cleared the whole env for what follows.
        var unsets: [String] = [], envCleared = false
        var git: GitInfo?
        var writes: [String] = [], dynamicWrite = false
        /// Why it cannot be judged (dynamic command word, shell reading stdin…).
        var opaque: String?
        /// Gets more arguments at run time (xargs, find -exec).
        var openArgs = false
    }

    /// The dynamic part of a word (`$x`, `$(…)`); input with control characters never gets here.
    static let marker: Unicode.Scalar = "\u{1}"

    static func analyze(_ text: String, depth: Int) throws -> [Command] {
        guard depth <= maxDepth else { throw Unparsable(reason: "expansão profunda demais") }
        guard text.utf8.count <= maxBytes else { throw Unparsable(reason: "mais de 4 KB") }
        guard !text.unicodeScalars.contains(where: { ($0 != "\n" && $0 != "\t" && CharacterSet.controlCharacters.contains($0)) || $0.properties.generalCategory == .format })
        else { throw Unparsable(reason: "caractere de controle") }
        let lexer = Lexer(text, depth: depth)
        try lexer.run()
        var out: [Command] = []
        for s in lexer.out { out += try resolve(s, depth: depth) }
        return out
    }

    static let keywords: Set<String> = ["!", "{", "}", "if", "then", "else", "elif", "fi", "do", "done", "while", "until", "case", "esac", "function", "select"]
    /// Wrappers that run the rest of the line as a command, with their options that take a value.
    static let wrappers: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-h", "-p", "-C", "-U", "-r", "-t", "-D", "-R", "-T", "--user", "--group", "--host", "--prompt", "--chdir", "--other-user", "--role", "--type", "--close-from", "--chroot", "--command-timeout"],
        "doas": ["-u", "-C"], "command": [], "builtin": [], "exec": ["-a"], "nohup": [], "time": ["-f", "-o", "--format", "--output"],
        "nice": ["-n", "--adjustment"], "stdbuf": ["-i", "-o", "-e"], "timeout": ["-s", "-k", "--signal", "--kill-after"],
        "xargs": ["-I", "-n", "-L", "-l", "-P", "-d", "-E", "-e", "-s", "-a", "--arg-file", "--delimiter", "--max-args", "--max-procs", "--replace", "--max-lines", "--eof"],
    ]
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "mksh", "fish"]

    static func assignmentName(_ w: Word) -> String? {
        guard let eq = w.text.firstIndex(of: "=") else { return nil }
        var name = w.text[..<eq]
        if name.hasSuffix("+") { name = name.dropLast() }
        guard let f = name.first, f.isLetter || f == "_", name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), f.isASCII else { return nil }
        return String(name)
    }

    static func join(_ ws: [Word]) -> String { ws.map(\.text).joined(separator: " ") }

    static func skipOptions(_ w: inout [Word], valued: Set<String>) {
        while let f = w.first, f.text.hasPrefix("-"), f.text.count > 1, !f.dynamic {
            w.removeFirst()
            if f.text == "--" { break }
            if valued.contains(f.text), !w.isEmpty { w.removeFirst() }
        }
    }

    static func resolve(_ seg: Segment, depth: Int, openArgs: Bool = false) throws -> [Command] {
        var c = Command(openArgs: openArgs)
        var nested: [Command] = []
        for t in seg.writes { if t.dynamic { c.dynamicWrite = true } else { c.writes.append(t.text) } }
        var w = seg.words
        resolving: while true {
            while let f = w.first, !f.dynamic, keywords.contains(f.text) { w.removeFirst() }
            while let f = w.first, let n = assignmentName(f) { c.assignments.append(n); w.removeFirst() }
            guard let first = w.first else { break }
            if first.dynamic || first.pattern { c.opaque = "comando dinâmico"; break }
            c.forms.append(join(w))
            let name = first.text.split(separator: "/").last.map(String.init) ?? first.text
            w.removeFirst()
            if name == "env" {
                if let reason = try envOptions(&w, &c, depth: depth) { c.opaque = reason; break resolving }
                continue
            }
            if let valued = wrappers[name] {
                skipOptions(&w, valued: valued)
                if name == "timeout", !w.isEmpty { w.removeFirst() }
                if name == "xargs" { c.openArgs = true }
                continue
            }
            c.name = name
            if shells.contains(name) {
                var dashC = false
                while let f = w.first, (f.text.hasPrefix("-") || f.text.hasPrefix("+")), f.text.count > 1, !f.dynamic {
                    w.removeFirst()
                    if f.text == "--" { break }
                    if f.text.hasPrefix("--") { if ["--rcfile", "--init-file"].contains(f.text), !w.isEmpty { w.removeFirst() }; continue }
                    if f.text.contains("c") { dashC = true }
                    if f.text.contains("o") || f.text.contains("O"), !w.isEmpty { w.removeFirst() }
                }
                if dashC {
                    guard let s = w.first, !s.dynamic else { c.opaque = "script de \(name) -c dinâmico"; break }
                    nested += try analyze(s.text, depth: depth + 1)
                } else if w.isEmpty { c.opaque = "\(name) lendo comandos da entrada" }
                c.args = w
                break
            }
            if name == "eval" {
                guard !w.contains(where: { $0.dynamic }) else { c.opaque = "eval dinâmico"; break }
                nested += try analyze(join(w), depth: depth + 1)
                break
            }
            if name == "find" {
                var rest = w[...]
                while let e = rest.firstIndex(where: { ["-exec", "-execdir", "-ok", "-okdir"].contains($0.text) }) {
                    let body = rest[(e + 1)...].prefix { $0.text != ";" && $0.text != "+" }
                    nested += try resolve(Segment(words: Array(body), writes: []), depth: depth + 1, openArgs: true)
                    rest = rest[(e + 1 + body.count)...]
                }
            }
            c.args = w
            if name == "git" { c.git = try gitInfo(w, &c) }
            break
        }
        if let name = c.name { try addWrites(name, c.args, &c) }
        // hb2: what `sh -c`/`find -exec` runs inherits the env `env -i` cleared
        if c.envCleared { for i in nested.indices { nested[i].envCleared = true } }
        return nested + [c]
    }

    static let envLong = ["--ignore-environment", "--null", "--unset", "--chdir", "--split-string", "--debug", "--block-signal",
                          "--default-signal", "--ignore-signal", "--list-signal-handling", "--help", "--version"]

    /// hb2: GNU and BSD `env` options (short clusters, `--opt=v`, unambiguous long prefixes), recording `-u` and `-i`
    /// on `c` and splicing `-S` back into the words. `NOME=valor` that follows is left for the assignment loop.
    /// Returns the reason when it cannot tell what is removed or run.
    static func envOptions(_ w: inout [Word], _ c: inout Command, depth: Int) throws -> String? {
        func value(_ attached: String?) -> Word? { attached.map { Word(text: $0) } ?? (w.isEmpty ? nil : w.removeFirst()) }
        func apply(_ opt: String, _ v: Word?) throws -> String? {
            switch opt {
            case "u":
                guard let v, !v.dynamic else { return "env -u dinâmico" }
                c.unsets.append(v.text)
            case "S":
                guard let v, !v.dynamic else { return "env -S dinâmico" }
                w = (try lex(v.text, depth: depth + 1).first?.words ?? []) + w
            default: break
            }
            return nil
        }
        while let f = w.first, f.text.hasPrefix("-"), !f.dynamic {
            w.removeFirst()
            let t = f.text
            if t == "--" { break }
            if t == "-" { c.envCleared = true; continue }
            if t.hasPrefix("--") {
                let flag = String(t.prefix { $0 != "=" })
                let attached = t.contains("=") ? String(t.drop { $0 != "=" }.dropFirst()) : nil
                let hits = envLong.filter { $0.hasPrefix(flag) }
                guard let long = hits.contains(flag) ? flag : (hits.count == 1 ? hits[0] : nil) else { continue }
                switch long {
                case "--ignore-environment": c.envCleared = true
                case "--unset": if let r = try apply("u", value(attached)) { return r }
                case "--split-string": if let r = try apply("S", value(attached)) { return r }
                case "--chdir": _ = value(attached)
                default: break
                }
                continue
            }
            var rest = Substring(t.dropFirst())
            while let ch = rest.popFirst() {
                if ch == "i" { c.envCleared = true; continue }
                guard "uCSP".contains(ch) else { continue }
                let v = value(rest.isEmpty ? nil : String(rest)); rest = ""
                if let r = try apply(String(ch), v) { return r }
            }
        }
        return nil
    }

    static func lex(_ text: String, depth: Int) throws -> [Segment] {
        let l = Lexer(text, depth: depth); try l.run(); return l.out
    }

    /// Strips git's global options (recording the ones that matter) and checks the bypass flags of the subcommand.
    static func gitInfo(_ args: [Word], _ c: inout Command) throws -> GitInfo {
        var g = GitInfo()
        var i = 0
        let valued: Set<String> = ["--namespace", "--super-prefix", "--attr-source", "--list-cmds"]
        while i < args.count {
            let a = args[i], t = a.text
            if a.dynamic || a.pattern { c.opaque = "opção de git dinâmica"; return g }
            if t == "-C" { i += 2; continue }
            if t == "-c" || t == "--config-env" {
                if i + 1 < args.count { if args[i + 1].dynamic { c.opaque = "git -c dinâmico"; return g }; g.configKeys.append(args[i + 1].text) }
                i += 2; continue
            }
            if t.hasPrefix("--config-env=") { g.configKeys.append(String(t.dropFirst(13))); i += 1; continue }
            if t.hasPrefix("-c"), !t.hasPrefix("--") { g.configKeys.append(String(t.dropFirst(2))); i += 1; continue }
            if t == "--git-dir" || t == "--work-tree" { g.dirOptions = true; i += 2; continue }
            if t.hasPrefix("--git-dir=") || t.hasPrefix("--work-tree=") || t.hasPrefix("--exec-path=") { g.dirOptions = true; i += 1; continue }
            if valued.contains(t) { i += 2; continue }
            if t.hasPrefix("-") { i += 1; continue }
            break
        }
        guard i < args.count else { return g }
        g.sub = args[i].text
        g.args = Array(args[(i + 1)...])
        c.forms.append((["git", args[i].text] + g.args.map(\.text)).joined(separator: " "))
        let checked: Set<String> = ["commit", "push", "merge", "am", "rebase", "cherry-pick", "revert", "pull", "config", "commit-tree"]
        guard let sub = g.sub, checked.contains(sub) else { return g }
        // options whose next word is a value (a message may be a $(…)): never a flag
        let valuedSub: Set<String> = ["-m", "-F", "-C", "-c", "-t", "--author", "--date", "--file", "--message", "--template", "--fixup",
                                      "--squash", "--cleanup", "--trailer", "-o", "--push-option", "--repo", "-X", "--strategy-option", "-s", "--strategy"]
        var skip = false
        for w in g.args {
            if skip { skip = false; continue }
            let t = w.text
            if t == "--" { break }
            if valuedSub.contains(t) { skip = true; continue }
            if t.hasPrefix("--") {
                let flag = String(t.prefix { $0 != "=" })
                if flag.count >= 9, "--no-verify".hasPrefix(flag) { g.noVerify = true }
                if (w.dynamic && !t.contains("=")) || (t.contains("=") && flag.unicodeScalars.contains(marker)) { c.opaque = "argumento de git dinâmico" }
                continue
            }
            if t.hasPrefix("-"), t.count > 1 {
                for ch in t.unicodeScalars.dropFirst() {
                    if ch == marker { c.opaque = "argumento de git dinâmico"; break }
                    if ch == "n", sub == "commit" { g.noVerify = true; break }
                    if sub == "commit", "mFCct".unicodeScalars.contains(ch) { skip = t.unicodeScalars.last == ch; break }
                }
                continue
            }
            if w.dynamic || w.pattern { c.opaque = "argumento de git dinâmico" }
        }
        return g
    }

    static func addWrites(_ name: String, _ args: [Word], _ c: inout Command) throws {
        var targets: [Word] = []
        var positional: [Word] = []
        var endOpts = false
        for w in args {
            if !endOpts, w.text == "--" { endOpts = true; continue }
            if endOpts || !w.text.hasPrefix("-") || w.text == "-" { positional.append(w) }
        }
        switch name {
        case "tee", "rm", "mv", "touch", "truncate", "rmdir", "unlink", "shred", "chmod": targets = positional
        case "cp", "ln", "install": targets = positional.suffix(1)
        case "dd": targets = args.filter { $0.text.hasPrefix("of=") }.map { Word(text: String($0.text.dropFirst(3)), dynamic: $0.dynamic, pattern: $0.pattern) }
        case "sed", "gsed":
            var inPlace = false, hasScript = false, files: [Word] = []
            var i = 0
            while i < args.count {
                let t = args[i].text
                if t == "-i" || t == "--in-place" {
                    inPlace = true
                    if i + 1 < args.count, args[i + 1].text.isEmpty || args[i + 1].text.hasPrefix(".") { i += 1 } // BSD suffix
                } else if t.hasPrefix("--in-place=") || (t.hasPrefix("-i") && !t.hasPrefix("--")) { inPlace = true }
                else if t == "-e" || t == "-f" || t == "--expression" || t == "--file" { hasScript = true; i += 1 }
                else if t.hasPrefix("-"), !t.hasPrefix("--"), t.count > 1 {
                    if t.contains("i") { inPlace = true }
                    if t.hasSuffix("e") || t.hasSuffix("f") { hasScript = true; i += 1 }
                } else if !t.hasPrefix("-") { files.append(args[i]) }
                i += 1
            }
            if inPlace { targets = hasScript ? files : Array(files.dropFirst()) }
        default: return
        }
        for t in targets { if t.dynamic { c.dynamicWrite = true } else { c.writes.append(t.text) } }
    }
}
