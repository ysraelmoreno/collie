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
    public static func of(_ mode: HarnessConfig.Mode, _ message: String, _ rule: HarnessRule) -> HarnessVerdict {
        switch mode { case .advisory: .advisory(message, rule: rule); case .ask: .ask(message, rule: rule); case .block: .block(message, rule: rule) }
    }
}

/// h2 (docs/superpowers/specs/harness/h2.md): the pure matcher of the guardrails. A shell command is split into
/// segments (operators, substitutions, `sh -c`, `eval`, wrappers like `env`/`sudo`/`xargs`), each one is normalized
/// (`git -C x push` → `git push`, `/usr/bin/git` → `git`) and matched; the most severe verdict wins, the first on a tie.
/// What it cannot see through (open quotes, a dynamic command word before `-c`, too deep, too long, control characters)
/// fails closed; hb6: any other dynamic command word stands for a rule's first word.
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
        /// Writing `GIT_CONFIG_*`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_EXEC_PATH`, `GIT_INDEX_FILE` or `GIT_OBJECT_DIRECTORY` (prefix,
        /// `env`, `export`; hc2: `read`, `printf -v`, `let`, `mapfile`, `getopts`, `for`/`select`, `((…))`, nameref), or the
        /// equivalent `git --git-dir`/`--work-tree`/`--exec-path=`.
        case gitEnvironment
        /// `git commit-tree`: a commit without the commit hooks.
        case commitTree
        /// hb2: removing the env that carries `core.hooksPath` (h5): `unset`, `env -u`/`--unset`, `export -n`,
        /// `declare`/`typeset +x` of a git variable, and `env -i`/`--ignore-environment`/`env -` before git.
        case gitEnvironmentCleared
        /// hb2: defining a git alias (`git -c alias.*`, `git config … alias.*`), or a `-c`/`config` value with `--no-verify`.
        case gitAlias
        /// hc6: `git update-index --skip-worktree`/`--assume-unchanged` (and the `--no-` forms, any unambiguous abbreviation):
        /// marks that hide a file's edits from `git status`.
        case hiddenEdits
        /// hc10: `git config` of `filter.*`, `core.attributesFile` or `core.fsmonitor`, or a write to `info/attributes`
        /// (the common dir's): drivers that make git read a file as other content, blinding the result net of `protect`.
        case gitFilters

        public var message: String {
            switch self {
            case .noVerify: "--no-verify (ou -n no git commit) pula os hooks de git; rode sem ele"
            case .hooksPathOption: "git -c core.hooksPath troca os hooks de git; rode sem ele"
            case .hooksPathConfig: "mudar core.hooksPath no git config desliga os hooks de git"
            case .gitEnvironment: "escrever em GIT_CONFIG_*, GIT_DIR, GIT_WORK_TREE, GIT_EXEC_PATH, GIT_INDEX_FILE ou GIT_OBJECT_DIRECTORY (atribuição, read, printf -v, let, for, ((…)), nameref) contorna os hooks de git"
            case .commitTree: "git commit-tree cria commit sem os hooks; use git commit"
            case .gitEnvironmentCleared: "apagar GIT_CONFIG_*, GIT_DIR, GIT_WORK_TREE ou GIT_EXEC_PATH (ou o env inteiro antes do git) desliga os hooks de git"
            case .gitAlias: "alias de git (ou valor com --no-verify) pode esconder o contorno dos hooks; rode o comando por extenso"
            case .hiddenEdits: "git update-index --skip-worktree/--assume-unchanged esconde edições do git status; não marque arquivos"
            case .gitFilters: "filter.*, core.attributesFile, core.fsmonitor, core.checkStat, core.trustctime e info/attributes mudam como o git lê ou compara os arquivos; não os configure"
            }
        }
    }

    /// hb1: protected in Edit/Write/Bash whatever the file says (outside it): the agent does not rewrite its own rule.
    public static let builtInProtect = [ProjectWorkConfig.fileName, ".collie/**"]

    // MARK: - API

    /// hb3: `root` (the project) and `cwd` (where the command starts) let `protect` see absolute, `~`, `../` and `cd`
    /// targets, and the real path behind a symlink; without `root` the targets are taken as repository-relative.
    public static func evaluate(command: String, config: HarnessConfig, root: String? = nil, cwd: String? = nil,
                                checkPassed: (String) -> Bool) -> HarnessVerdict {
        let commands: [Command]
        do { commands = try analyze(command, depth: 0) } catch { return failClosed((error as? Unparsable)?.reason ?? "erro", config) }
        var best = HarnessVerdict.allow
        func take(_ v: HarnessVerdict) { if v.severity > best.severity { best = v } }
        let firstWords = (config.deny.map(\.match) + config.requireBefore.map(\.match)).map { String($0.prefix { $0 != " " }) }
        var scope = PathScope(root: root, cwd: cwd), headMoved = false
        for c in commands {
            defer { scope.follow(c) }
            if let reason = c.opaque { take(failClosed(reason, config)); continue }
            let bs = builtIns(c)
            for b in bs where b != .gitEnvironmentCleared { take(.block(b.message, rule: .builtIn(b))) }
            for d in config.deny where c.forms.contains(where: { d.mode == .block ? blockGlob(d.match, $0) : glob(d.match, $0) }) {
                take(.of(d.mode, d.message ?? "o comando bate com harness.guardrails.deny '\(d.match)'", .deny(d)))
            }
            let push = PushHeads.refs(c)
            for r in config.requireBefore where c.forms.contains(where: { glob(r.match, $0) }) {
                // hc8: removing a remote branch or tag sends nothing local: no check owed
                if let push, push.allSatisfy({ $0 == .delete }) { continue }
                // hc8: a commit earlier in the line moves HEAD past the check's `head`
                if push != nil, headMoved { take(.block("rode `collie harness check \(r.check)` depois do commit", rule: .requireBefore(r))); continue }
                if !checkPassed(r.check) { take(.block("rode `collie harness check \(r.check)` antes", rule: .requireBefore(r))) }   // hb5: the exact command
            }
            if let sub = c.git?.sub, PushHeads.movesHead.contains(sub) { headMoved = true }
            // hb1: `builtInProtect` is always on, so a write target it cannot see is never let through
            if c.dynamicWrite { take(failClosed("alvo de escrita dinâmico", config)) }
            let (hits, unknown) = scope.protectedWrites(c, config)
            if let unknown { take(failClosed(unknown, config)) }
            for (t, g) in hits { take(.of(protectMode(g, config), "'\(t)' é protegido por harness.guardrails.protect '\(g)'", .protect(g))) }
            if c.openArgs, let name = c.name, name == "git" || firstWords.contains(where: { glob($0, name) }) {
                take(failClosed("argumentos vindos da entrada (xargs/find -exec)", config))
            }
            // hb2: taken after the deny rules, so on a tie the developer's own rule names the block
            // (`nohup env -i timeout 5 git push` stays on a `git push*` rule)
            if bs.contains(.gitEnvironmentCleared) { take(.block(BuiltIn.gitEnvironmentCleared.message, rule: .builtIn(.gitEnvironmentCleared))) }
            // hc14: the dotenv idiom exports what the file says: confirm, never block (a literal git name in it still blocks)
            if c.name == "export", c.args.contains(where: dotenv) { take(.ask(dotenvMessage, rule: .builtIn(.gitEnvironment))) }
        }
        // hc12 N3: after the commands, so on a tie a rule they hit names the block. hc14: over the commands' scan text
        if textualGitEnv(commands.map(\.scan).joined(separator: "\n")) { take(.block(BuiltIn.gitEnvironment.message, rule: .builtIn(.gitEnvironment))) }
        return best
    }

    /// The `protect` glob that covers `path`, or nil. hb3: a relative path is taken from `cwd` (else `root`), `~` is the
    /// home, and with `root` the real path (symlinks resolved) is checked too; any case (APFS ignores it). A path above a
    /// protected one (`rm -rf scripts`, or an ancestor of `root`) is covered; one outside `root` never is.
    public static func protects(path: String, config: HarnessConfig, root: String? = nil, cwd: String? = nil) -> String? {
        let scope = PathScope(root: root, cwd: cwd)
        return scope.guardOf(scope.resolve(path, in: scope.dirs[0]), config)
    }

    /// hc4: what a hit of glob `g` is: the built-ins always `block`, the file's globs `protectMode`.
    public static func protectMode(_ g: String, _ config: HarnessConfig) -> HarnessConfig.Mode {
        builtInProtect.contains(g) ? .block : config.protectMode
    }

    /// hc4: the file's own `protect` glob (never a built-in) that covers the repository-relative file `rel`, or nil.
    public static func userProtect(_ rel: String, _ config: HarnessConfig) -> String? {
        firstGlob(config.protect, normalize(path: rel).lowercased())
    }

    /// Lexical only: `path` normalized against `root`, then matched without case. hc4: with a `protectMode` below
    /// `block` the built-ins come first, so a path both cover stays theirs (`block`).
    static func lexicalGuard(_ path: String, _ config: HarnessConfig, root: String?) -> String? {
        let globs = config.protectMode == .block ? config.protect + builtInProtect : builtInProtect + config.protect
        var p = normalize(path: path, root: root).lowercased()
        if p.hasPrefix("/") {
            guard let root else { return nil }
            let r = normalize(path: root).lowercased()
            return p == "/" || (r + "/").hasPrefix(p + "/") ? globs.first : nil
        }
        // a shell glob in the target: its fixed directory stands for every file it may hit
        if let cut = p.firstIndex(where: { "*?[".contains($0) }) {
            p = String(p[..<cut]); p = p.contains("/") ? String(p[..<(p.lastIndex(of: "/") ?? p.startIndex)]) : ""
        }
        return firstGlob(globs, p)
    }

    /// The first of `globs` that covers the lowercased relative path `p` (or a directory above what they protect).
    static func firstGlob(_ globs: [String], _ p: String) -> String? {
        for g in globs {
            let gn = normalize(path: g).lowercased()
            if globFold(gn, p) || globFold(gn.replacingOccurrences(of: "**/", with: ""), p) || p.hasPrefix(gn + "/") { return g }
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

    /// Lexical: drops `.` and empty components, resolves `..`; strips `root` (any case) from an absolute path under it.
    public static func normalize(path: String, root: String? = nil) -> String {
        let p = lexical(path)
        guard let root, p.hasPrefix("/") else { return p }
        let r = lexical(root)
        if p.compare(r, options: .caseInsensitive) == .orderedSame { return "" }
        guard let under = p.range(of: r == "/" ? "/" : r + "/", options: [.anchored, .caseInsensitive]) else { return p }
        return String(p[under.upperBound...])
    }

    static func lexical(_ p: String) -> String {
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

    /// hb6 m2: the message names the real reason, never a `block` rule the command may have nothing to do with.
    static func failClosed(_ reason: String, _ config: HarnessConfig) -> HarnessVerdict {
        if let d = config.deny.first(where: { $0.mode == .block }) {
            return .block("comando não analisável (\(reason)): a harness recusa o que não consegue ler, pela regra block '\(d.match)'"
                          + (d.message.map { ": \($0)" } ?? ""), rule: .deny(d))
        }
        return .ask("comando não analisável (\(reason)); confirme antes de rodar", rule: .unparsable(reason))
    }

    static func glob(_ pattern: String, _ s: String) -> Bool { fnmatch(pattern, s, 0) == 0 }

    /// hb4: a `block` rule against a form with dynamic words (`npm $x`, `git $sub`): each dynamic word stands for the
    /// rule's word in its place, so a rule whose literal words match the others hits.
    static func blockGlob(_ pattern: String, _ form: String) -> Bool {
        if glob(pattern, form) { return true }
        guard form.unicodeScalars.contains(marker) else { return false }
        let pw = pattern.split(separator: " ")
        let fw = form.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { i, w in
            w.unicodeScalars.contains(marker) ? (i < pw.count ? String(pw[i]) : "x") : String(w)
        }
        return glob(pattern, fw.joined(separator: " "))
    }
    static func globFold(_ pattern: String, _ s: String) -> Bool { fnmatch(pattern, s, FNM_CASEFOLD) == 0 }

    static let gitEnv: Set<String> = ["GIT_DIR", "GIT_WORK_TREE", "GIT_EXEC_PATH", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY"]
    /// hc2: the variable-like words of an arithmetic expression or an argument (`n=GIT_DIR+1` → n, GIT_DIR, 1).
    static func identifiers(_ s: String) -> [String] {
        s.split { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")) }.map(String.init)
    }
    /// hc2: builtins whose arguments name variables they write (`read`, `let`…); ponytail: every word counts, so a
    /// prompt or a value that names a git variable blocks too (over-protects, never under).
    static let varWriters: Set<String> = ["read", "let", "mapfile", "readarray", "getopts", "vared"]
    static func isGitEnv(_ name: String) -> Bool { name.hasPrefix("GIT_CONFIG") || gitEnv.contains(name) }
    static func hooksKey(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.contains("core.hookspath") || l.contains("include.path") || l.contains("includeif.")
    }

    /// hc10: a config key that changes how git reads a file's content.
    static func driverKey(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.hasPrefix("filter.") || l.hasPrefix("core.attributesfile") || l.hasPrefix("core.fsmonitor")
            || l.hasPrefix("core.checkstat") || l.hasPrefix("core.trustctime")   // hc13: `git status` trusting `stat` hides edits
    }

    /// `git config [scope] --get …` / `get …` / `<key>` alone: nothing is written. The read word must come first:
    /// `git config <key> list` writes the value "list".
    static func readsOneKey(_ args: [String]) -> Bool {
        let rest = args.drop { ["--local", "--global", "--system", "--worktree", "--show-origin", "--show-scope"].contains($0) }
        guard let first = rest.first else { return false }
        return readOnlyConfig.contains(first) || (rest.count == 1 && !first.hasPrefix("-"))
    }

    /// `git config` reads that may name an alias without defining one.
    static let readOnlyConfig: Set<String> = ["--get", "--get-all", "--get-regexp", "--get-urlmatch", "-l", "--list", "get", "list"]
    static func aliasOrNoVerify(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.hasPrefix("alias.") || l.contains("--no-verify")
    }

    /// hc6: an `update-index` option that sets or clears a hiding mark (`--sk`, `--as`, `--no-sk`, `--no-as` are unambiguous).
    /// Decision: the flag alone blocks, with or without a path (without one it is a no-op, never needed).
    static func hidesEdits(_ a: String) -> Bool {
        let o = String(a.prefix { $0 != "=" })
        return ["--sk", "--as", "--no-sk", "--no-as"].contains { o.hasPrefix($0) }
            && ["--skip-worktree", "--assume-unchanged", "--no-skip-worktree", "--no-assume-unchanged"].contains { $0.hasPrefix(o) }
    }

    /// hc12 N2: a builtin that writes (or removes) a variable whose name is dynamic (`read $v`, `export "$v"=0`,
    /// `printf -v "$v"`, `let "$v=0"`, `declare -n r=$v`, `unset $v`) may write a git variable: fail-closed. Only the name
    /// part counts (before `=`), so `export PATH=$HOME/bin` and `read -p "$prompt" LINE` stay allowed.
    static func dynamicName(_ c: Command) -> Bool {
        guard let n = c.name else { return false }
        func dyn(_ s: String) -> Bool { s.prefix { $0 != "=" }.unicodeScalars.contains(marker) }
        switch n {
        case "read":
            var names: [Word] = []
            let ops = operands(c.args, valued: Set("pdtnNuia")) { o, v in if o == "-a", let v { names.append(v) } }
            return (names + ops).contains { dyn($0.text) }
        case "mapfile", "readarray": return operands(c.args, valued: Set("dnOsuCc")).contains { dyn($0.text) }
        case "getopts": return operands(c.args).dropFirst().first.map { dyn($0.text) } ?? false
        case "let", "vared": return c.args.contains { dyn($0.text) }
        case "printf", "print":
            return c.args.enumerated().contains { i, a in
                a.text.hasPrefix("-v") && !a.text.hasPrefix("--") && dyn(a.text == "-v" ? (i + 1 < c.args.count ? c.args[i + 1].text : "") : a.text)
            }
        case "export", "declare", "typeset", "readonly", "local", "unset", "nameref":
            let opts = c.args.filter { $0.text.hasPrefix("-") || $0.text.hasPrefix("+") }.map(\.text)
            let ref = n == "nameref" || (n != "export" && opts.contains { $0.hasPrefix("-") && $0.contains("n") })
            return c.args.contains { !$0.text.hasPrefix("-") && !$0.text.hasPrefix("+") && !(n == "export" && dotenv($0))
                && (ref ? $0.text.unicodeScalars.contains(marker) : dyn($0.text)) }
        default: return false
        }
    }

    /// hc12 N3: a protected git variable assigned anywhere in the line once quotes are gone (`$[GIT_DIR=x]`, `a[GIT_DIR=x]=1`,
    /// `${x:GIT_DIR=x}`, `[[ 1 -eq GIT_DIR=x ]]`, `$(( GIT_DIR = x ))` inside `${…}`), `++`/`--` on one, or `${VAR:=}` of one
    /// with `set -a`/`allexport`. ponytail: textual, so a message that spells `GIT_DIR=x` blocks too (over-protects, never under);
    /// this is the last lexical wave: what remains is the sandbox's.
    static let gitEnvNames = "(?:GIT_CONFIG\\w*|GIT_DIR|GIT_WORK_TREE|GIT_EXEC_PATH|GIT_INDEX_FILE|GIT_OBJECT_DIRECTORY)"
    static let textualAssign =
        "(?<![$\\w])\(gitEnvNames)\\b\\s*(?:[-+*/%&|^]|<<|>>)?=(?!=)|(?:\\+\\+|--)\\s*\(gitEnvNames)\\b|(?<![$\\w])\(gitEnvNames)\\b\\s*(?:\\+\\+|--)"
    static let allexport = "\\bset\\s+(?:-\\w*a|-o\\s+allexport)|\\ballexport\\b"
    static let defaultAssign = "\\$\\{\(gitEnvNames):?="
    /// hc14: `line` is the commands' scan text (`Command.scan`), not the raw line: quotes stay part of a word (bash reads
    /// them away in `[[ -eq ]]`, subscripts and `((…))`), but a heredoc's body, git's commit/tag/notes message and git's
    /// paths after `--` count only by their expansions.
    static func textualGitEnv(_ line: String) -> Bool {
        func hit(_ r: String, _ s: String) -> Bool { s.range(of: r, options: .regularExpression) != nil }
        let bare = line.filter { $0 != "'" && $0 != "\"" && $0 != "\\" }
        return hit(textualAssign, bare) || (hit(allexport, bare) && hit(defaultAssign, bare))
    }

    /// hc14: what of a word expands even where its text is data: its `$[…]` (still in `text`, markers inside) and `${…}`.
    static func expansions(_ w: Word) -> String {
        let t = w.text as NSString
        let brackets = (try? NSRegularExpression(pattern: "\\$\\[[^\\]]*\\]"))?.matches(in: w.text, range: NSRange(location: 0, length: t.length))
            .map { t.substring(with: $0.range) } ?? []
        return (brackets + [w.exp]).joined(separator: " ")
    }
    /// hc14: a word as the textual net reads it: its text and the raw `${…}` it only marks.
    static func full(_ w: Word) -> String { w.text + " " + w.exp }

    /// hc14: a dynamic word (`$v`, `GIT_CONFIG_COUN${e}T`) that is assigned (`=`, `op=`, `++`, `--`) in an arithmetic text.
    static let dynamicToken = "[\\w\\x{01}]*\\x{01}[\\w\\x{01}]*"
    static let dynamicAssign = "\(dynamicToken)\\s*(?:[-+*/%&|^]|<<|>>)?=(?!=)|(?:\\+\\+|--)\\s*\(dynamicToken)|\(dynamicToken)\\s*(?:\\+\\+|--)"
    static func assignsDynamic(_ s: String) -> Bool { s.range(of: dynamicAssign, options: .regularExpression) != nil }

    /// hc14 (N2/N3 dynamic): in an arithmetic context only (`((…))`, `$[…]`, `let`, `[[ … -eq … ]]`, a subscript `a[…]=`, the
    /// offset or subscript of `${x:…}`/`${a[…]}`), a dynamic word that is assigned may be a git variable: fail-closed.
    /// `[ "$a" = b ]` and `x=$y` are no arithmetic, so they stay allowed.
    static func dynamicArith(_ seg: Segment, _ c: Command) -> Bool {
        if seg.arith, assignsDynamic(join(seg.words)) { return true }
        if c.name == "let", assignsDynamic(join(c.args)) { return true }
        func groups(_ pattern: String, _ s: String) -> [String] {
            let ns = s as NSString
            return (try? NSRegularExpression(pattern: pattern))?.matches(in: s, range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range(at: 1)) } ?? []
        }
        // `$[…]` (in any word, a heredoc's body too) and `${x:…}`/`${a[…]}` with their `$v` read as dynamic
        let raw = c.scan.replacingOccurrences(of: "\\$\\{[#!]?\\w+\\}|\\$\\w+|\\$[0-9@*#?$!-]", with: String(marker), options: .regularExpression)
        if groups("\\$\\[([^\\]]*)\\]", raw).contains(where: assignsDynamic) { return true }
        if groups("\\$\\{#?\\w+(?::(?![-=?+])|\\[)([^}]*)", raw).contains(where: assignsDynamic) { return true }
        if seg.words.contains(where: { groups("^[A-Za-z_]\\w*\\[(.*)\\]\\+?=", $0.text).contains(where: assignsDynamic) }) { return true }
        if seg.words.contains(where: { $0.text == "[[" }) {
            let ops: Set<String> = ["-eq", "-ne", "-lt", "-le", "-gt", "-ge"]
            for (k, w) in seg.words.enumerated() where ops.contains(w.text) {
                if (k > 0 && assignsDynamic(seg.words[k - 1].text)) || (k + 1 < seg.words.count && assignsDynamic(seg.words[k + 1].text)) { return true }
            }
        }
        return false
    }

    /// hc14: `export $(… .env … | xargs)`: the whole word is one substitution that reads a `.env` through `xargs`, with no
    /// protected git name spelled in it.
    static func dotenv(_ w: Word) -> Bool {
        w.text == String(marker) && w.sub.range(of: "\\.env\\b", options: .regularExpression) != nil
            && w.sub.range(of: "\\bxargs\\b", options: .regularExpression) != nil && w.sub.range(of: gitEnvNames, options: .regularExpression) == nil
    }
    static let dotenvMessage = "export $(… .env | xargs) exporta o que o arquivo diz, e ele pode ter GIT_CONFIG_*/GIT_DIR; confirme antes de rodar"

    static func builtIns(_ c: Command) -> [BuiltIn] {
        var out: [BuiltIn] = []
        var names = c.assignments, removed = c.unsets
        if let n = c.name, varWriters.contains(n) { names += c.args.flatMap { identifiers($0.text) } }
        if let n = c.name, n == "printf" || n == "print" {
            for (i, a) in c.args.enumerated() where a.text.hasPrefix("-v") && !a.text.hasPrefix("--") {
                names += identifiers(a.text == "-v" ? (i + 1 < c.args.count ? c.args[i + 1].text : "") : String(a.text.dropFirst(2)))
            }
        }
        if let n = c.name, ["export", "declare", "typeset", "readonly", "local", "unset", "nameref"].contains(n) {
            let opts = c.args.filter { $0.text.count > 1 && ($0.text.hasPrefix("-") || $0.text.hasPrefix("+")) }.map(\.text)
            let listed = c.args.filter { !$0.text.hasPrefix("-") && !$0.text.hasPrefix("+") }.map { String($0.text.prefix { $0 != "=" }) }
            let removes = n == "unset" || (n == "export" && opts.contains { $0.hasPrefix("-") && $0.contains("n") })
                || (["declare", "typeset"].contains(n) && opts.contains { $0.hasPrefix("+") && $0.contains("x") })
            if removes { removed += listed } else { names += listed }
            // hc2: a nameref (`declare -n r=GIT_DIR`) writes the variable it points to
            if n == "nameref" || (n != "export" && opts.contains { $0.hasPrefix("-") && $0.contains("n") }) {
                names += c.args.filter { !$0.text.hasPrefix("-") && !$0.text.hasPrefix("+") }.flatMap { identifiers($0.text) }
            }
        }
        if names.contains(where: isGitEnv) || dynamicName(c) || c.dynamicArith { out.append(.gitEnvironment) }
        if removed.contains(where: isGitEnv) || (c.envCleared && c.name == "git") { out.append(.gitEnvironmentCleared) }
        // hc10: ponytail: any `…/info/attributes` target counts (the common dir sits outside the root); a write the lexer
        // cannot see (`python -c`) is the sandbox's, not this net's
        if c.writes.contains(where: { lexical($0).lowercased().hasSuffix("info/attributes") }) { out.append(.gitFilters) }
        guard let g = c.git else { return out }
        if g.sub == "config", !g.args.contains(where: { readOnlyConfig.contains($0.text) }), g.args.contains(where: { driverKey($0.text) }) {
            out.append(.gitFilters)
        }
        if g.dirOptions { out.append(.gitEnvironment) }
        if g.configKeys.contains(where: hooksKey) { out.append(.hooksPathOption) }
        if g.sub == "config", g.args.contains(where: { hooksKey($0.text) }), c.openArgs || !readsOneKey(g.args.map(\.text)) { out.append(.hooksPathConfig) }
        if g.configKeys.contains(where: aliasOrNoVerify) { out.append(.gitAlias) }
        if g.sub == "config", !g.args.contains(where: { readOnlyConfig.contains($0.text) }),
           g.args.contains(where: { aliasOrNoVerify($0.text) }) { out.append(.gitAlias) }
        if g.sub == "commit-tree" { out.append(.commitTree) }
        if g.sub == "update-index", g.args.contains(where: { hidesEdits($0.text) }) { out.append(.hiddenEdits) }
        if g.noVerify { out.append(.noVerify) }
        return out
    }

    // MARK: - Analysis

    struct Unparsable: Error { let reason: String }

    /// hb4: `procSub` is a `<(…)`/`>(…)` word (a path to what another command prints).
    /// hc14: `exp` is the raw text of the word's `${…}`, `sub` of its `$(…)` (`text` only marks them).
    struct Word { var text: String, dynamic = false, pattern = false, procSub = false, exp = "", sub = "" }
    /// hb4: `stdin` is the here-string or heredoc text the command reads.
    /// hc2: `arith` is a segment inside `((…))`/`$((…))`.
    /// hc14: `scan` is extra text for the textual net (a heredoc body's expansions, a `case` subject).
    struct Segment { var words: [Word], writes: [Word], reads: [Word] = [], stdin: Word? = nil, arith = false, scan = "" }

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
        /// hc4: the symbolic links `ln -s` creates: (source as written, the link).
        var links: [(from: Word, at: Word)] = []
        /// hb3: directories the command itself moves to first (`git -C`, `env -C`, `patch -d`), and the diff it applies.
        var chdirs: [Word] = [], diff: Diff?, reads: [Word] = []
        /// Why it cannot be judged (dynamic command word, shell reading stdin…).
        var opaque: String?
        /// Gets more arguments at run time (xargs, find -exec).
        var openArgs = false
        /// hc14: the text the textual net reads (`textualGitEnv`), and a dynamic name assigned in arithmetic (`dynamicArith`).
        var scan = "", dynamicArith = false
    }

    /// hb3: `git apply`/`patch` without a target file: what to read to know what they write.
    struct Diff {
        /// Diff files named on the line; none and `stdin`: the `<` redirect of the segment.
        var files: [Word] = [], stdin = false
        /// `git apply --directory`: put before every path of the diff.
        var prefix = ""
        /// git apply's paths are from the top of the repository, not the cwd.
        var fromRoot = false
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
        "nice": ["-n", "--adjustment"], "stdbuf": ["-i", "-o", "-e", "--input", "--output", "--error"],
        "timeout": ["-s", "-k", "--signal", "--kill-after"],
        // hb4
        "arch": ["-arch", "-e", "-d"], "xcrun": ["--sdk", "-sdk", "--toolchain", "-toolchain"], "caffeinate": ["-w", "-t"],
        "script": ["-c", "--command", "-t", "-T", "-I", "-O", "-B", "-E", "-m", "--timing", "--log-in", "--log-out", "--log-io",
                   "--log-timing", "--echo", "--logging-format"],
        "setsid": [], "ionice": ["-c", "-n", "-p", "-P", "-u", "--class", "--classdata", "--pid", "--pgid", "--uid"],
        "chroot": ["--userspec", "--groups"], "sandbox-exec": ["-f", "-n", "-p", "-D"],
        "xargs": ["-I", "-n", "-L", "-l", "-P", "-d", "-E", "-e", "-s", "-a", "--arg-file", "--delimiter", "--max-args", "--max-procs", "--replace", "--max-lines", "--eof"],
    ]
    /// hb4: operands a wrapper takes before the command (`timeout 5`, `chroot /new`, `script /dev/null`).
    static let wrapperOperands: [String: Int] = ["timeout": 1, "chroot": 1, "script": 1]
    /// hc3: git's own subcommands, whose `git-<sub>` binary in `libexec/git-core` runs as `git <sub>`
    /// (`git-lfs`, `git-crypt` are separate tools and stay out).
    static let gitSubcommands: Set<String> = [
        "push", "commit", "config", "checkout", "switch", "reset", "merge", "rebase", "cherry-pick", "revert", "am", "apply",
        "restore", "stash", "update-index", "update-ref", "checkout-index", "read-tree", "write-tree", "commit-tree", "hash-object",
        "branch", "tag", "fetch", "pull", "clean", "rm", "mv", "add", "notes", "replace", "worktree", "submodule", "symbolic-ref",
        "filter-branch", "gc", "prune", "reflog", "send-pack", "receive-pack", "init", "clone", "remote", "var", "bisect", "format-patch",
    ]
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "mksh", "fish"]
    /// hb4: a script path that is the shell's own stdin.
    static let stdinPaths: Set<String> = ["/dev/stdin", "/dev/fd/0", "-"]

    /// hb4: options with a value a tool takes before its subcommand (`npm --loglevel warn publish`).
    static let toolOptions: [String: Set<String>] = {
        let gradle: Set<String> = ["-p", "--project-dir", "-b", "--build-file", "-c", "--settings-file", "-g", "--gradle-user-home",
                                   "-x", "--exclude-task", "-I", "--init-script", "--console", "--warning-mode", "--priority"]
        return [
            "npm": ["--loglevel", "--prefix", "-C", "--registry", "--userconfig", "--globalconfig", "--cache", "-w", "--workspace", "--tag", "--otp", "--access"],
            "yarn": ["--cwd", "--registry", "--cache-folder", "--modules-folder", "--mutex", "--network-timeout", "--use-yarnrc", "--global-folder"],
            "pnpm": ["-C", "--dir", "--filter", "-F", "--workspace-dir", "--reporter", "--loglevel", "--registry"],
            "pip": ["--log", "--proxy", "--retries", "--timeout", "--exists-action", "--trusted-host", "--cert", "--client-cert", "--cache-dir",
                    "--python", "--use-feature", "--use-deprecated", "--progress-bar"],
            "docker": ["-H", "--host", "--config", "--context", "-c", "-l", "--log-level", "--tlscacert", "--tlscert", "--tlskey"],
            "gh": ["-R", "--repo", "--hostname"],
            "kubectl": ["-n", "--namespace", "--context", "--cluster", "--kubeconfig", "-s", "--server", "--user", "--token", "--as", "--as-group",
                        "--request-timeout", "--cache-dir", "--certificate-authority", "--client-certificate", "--client-key", "-v"],
            "swift": ["--package-path", "--scratch-path", "-C", "--configuration", "-c", "--build-path", "-Xswiftc", "-Xcc", "-Xlinker",
                      "-Xcxx", "--sdk", "--triple", "--jobs", "-j", "--cache-path", "--config-path", "--security-path"],
            "xcodebuild": ["-project", "-workspace", "-scheme", "-configuration", "-sdk", "-destination", "-target", "-derivedDataPath", "-arch",
                           "-resultBundlePath", "-xcconfig", "-toolchain", "-archivePath", "-exportPath", "-exportOptionsPlist", "-testPlan",
                           "-only-testing", "-skip-testing", "-jobs", "-clonedSourcePackagesDirPath"],
            "cargo": ["--manifest-path", "-Z", "--config", "--color", "-C", "--target-dir", "-p", "--package", "-j", "--jobs"],
            "gradle": gradle, "gradlew": gradle,
        ]
    }()

    /// hb4: the line with the tool's leading options skipped: known valued ones with their value; an unknown one once as a
    /// flag and once with a value (it does not reorder: both forms are tried, beside the line as written).
    static func skippedForms(_ name: String, _ args: [Word]) -> [String] {
        guard let valued = toolOptions[name] else { return [] }
        var out: [String] = []
        for unknownTakesValue in [false, true] {
            var i = 0
            while i < args.count, !args[i].dynamic, args[i].text.hasPrefix("-"), args[i].text.count > 1 {
                let t = args[i].text
                i += 1
                if t == "--" { break }
                if t.contains("=") { continue }
                if valued.contains(t) || (unknownTakesValue && !t.hasPrefix("--no-")) { i += 1 }
            }
            if i > 0, i <= args.count { out.append(([name] + args[i...].map(\.text)).joined(separator: " ")) }
        }
        return out
    }

    static func assignmentName(_ w: Word) -> String? {
        guard let eq = w.text.firstIndex(of: "=") else { return nil }
        var name = w.text[..<eq]
        if name.hasSuffix("+") { name = name.dropLast() }
        guard let f = name.first, f.isLetter || f == "_", name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), f.isASCII else { return nil }
        return String(name)
    }

    static func join(_ ws: [Word]) -> String { ws.map(\.text).joined(separator: " ") }

    /// Drops the leading options; returns the valued ones with their value (`--opt=v` too).
    @discardableResult
    static func skipOptions(_ w: inout [Word], valued: Set<String>) -> [(String, Word)] {
        var taken: [(String, Word)] = []
        while let f = w.first, f.text.hasPrefix("-"), f.text.count > 1, !f.dynamic {
            w.removeFirst()
            if f.text == "--" { break }
            if f.text.hasPrefix("--"), let eq = f.text.firstIndex(of: "=") {
                taken.append((String(f.text[..<eq]), Word(text: String(f.text[f.text.index(after: eq)...]), dynamic: f.dynamic, pattern: f.pattern)))
            } else if valued.contains(f.text), !w.isEmpty { taken.append((f.text, w.removeFirst())) }
            // hc12 N5: a short group's first letter that takes a value (`exec -ca x`, `sudo -Eu root`) takes the next word;
            // hc14: unless letters follow it, which are its value (`xargs -II`, `exec -aa`, `sudo -uroot`)
            else if !f.text.hasPrefix("--"), f.text.count > 2 {
                let letters = Array(f.text.dropFirst())
                if let k = letters.firstIndex(where: { valued.contains("-\($0)") }) {
                    if k + 1 < letters.count { taken.append(("-\(letters[k])", Word(text: String(letters[(k + 1)...])))) }
                    else if !w.isEmpty { taken.append(("-\(letters[k])", w.removeFirst())) }
                }
            }
        }
        return taken
    }

    static func resolve(_ seg: Segment, depth: Int, openArgs: Bool = false) throws -> [Command] {
        var c = Command(openArgs: openArgs)
        var nested: [Command] = []
        for t in seg.writes { if t.dynamic { c.dynamicWrite = true } else { c.writes.append(t.text) } }
        c.reads = seg.reads
        var w = seg.words
        /// hb4: a shell or `source` reading its script from stdin runs the here-string/heredoc text; from `<(…)` it is unknowable.
        func script(_ name: String, from first: Word?) throws {
            if first?.procSub == true { c.opaque = "script de \(name) vindo de <(…)"; return }
            guard first == nil || stdinPaths.contains(first!.text) else { return }
            guard let t = seg.stdin else { c.opaque = "\(name) lendo comandos da entrada"; return }
            if t.dynamic { c.opaque = "entrada de \(name) dinâmica"; return }
            nested += try analyze(t.text, depth: depth + 1)
        }
        if seg.arith { c.assignments += seg.words.flatMap { identifiers($0.text) } }
        resolving: while true {
            while let f = w.first, !f.dynamic, keywords.contains(f.text) || f.text == "for" {
                w.removeFirst()
                // hc2: `for VAR in …` / `select VAR in …` assign VAR; the list is not run
                if f.text == "for" || f.text == "select" {
                    if let v = w.first { c.assignments += identifiers(v.text) }
                    w = []
                }
            }
            while let f = w.first, let n = assignmentName(f) { c.assignments.append(n); w.removeFirst() }
            guard let first = w.first else { break }
            // hb6 m2: an unknown command word (`"$EDITOR" f`, `$HOME/bin/x`, `gi? push`) stands for any rule's first word
            // (`blockGlob`) and, for the built-ins, for git; only a `-c` script after it stays opaque (it may be a shell)
            if first.dynamic || first.pattern {
                let rest = Array(w.dropFirst())
                c.forms.append(join([Word(text: String(marker), dynamic: true)] + rest))
                // hc12 N4: `"$(git --exec-path)"/git-push`: the literal name after the last `/` is still `git <sub>`
                if let base = first.text.split(separator: "/").last, first.text.contains("/"), !base.unicodeScalars.contains(marker),
                   base.hasPrefix("git-"), gitSubcommands.contains(String(base.dropFirst(4))) {
                    w = [Word(text: String(base))] + rest
                    continue resolving
                }
                // hc14: a pattern or dynamic part after the last `/` that may name `git-<sub>` (`git-commi?`, `git-pu?h`) is opaque
                if let base = first.text.split(separator: "/").last {
                    let p = String(base).replacingOccurrences(of: String(marker), with: "*")
                    if p.contains(where: { $0 != "*" }), p.contains(where: { "*?[".contains($0) }),
                       gitSubcommands.contains(where: { glob(p, "git-" + $0) }) { c.opaque = "nome de git-<sub> com padrão"; break }
                }
                if rest.contains(where: { $0.text == "-c" }) { c.opaque = "comando dinâmico com -c"; break }
                var scratch = Command()
                c.git = try gitInfo(rest, &scratch)
                c.args = rest
                break
            }
            c.forms.append(join(w))
            // hc3: `…/git-core/git-push` is `git push`; only the matcher sees the dashed form as git (the command is not rewritten)
            if let base = first.text.split(separator: "/").last, base.hasPrefix("git-"), gitSubcommands.contains(String(base.dropFirst(4))) {
                w = [Word(text: "git"), Word(text: String(base.dropFirst(4)))] + w.dropFirst()
                c.forms.append(join(w))
            }
            let name = w[0].text.split(separator: "/").last.map(String.init) ?? w[0].text
            w.removeFirst()
            if name == "env" {
                if let reason = try envOptions(&w, &c, depth: depth) { c.opaque = reason; break resolving }
                continue
            }
            if let valued = wrappers[name] {
                // hc2: `exec -c` runs the command with an empty env (`-a NAME` takes a value)
                if name == "exec" {
                    var k = 0
                    scan: while k < w.count, !w[k].dynamic, w[k].text.hasPrefix("-"), w[k].text.count > 1, w[k].text != "--" {
                        k += 1
                        let letters = Array(w[k - 1].text.dropFirst())
                        for (j, ch) in letters.enumerated() {
                            if ch == "c" { c.envCleared = true }
                            if ch == "a" { if j == letters.count - 1 { k += 1 }; continue scan }   // hc14: `-aa`: the value is attached
                        }
                    }
                }
                for (o, v) in skipOptions(&w, valued: valued) where name == "script" && (o == "-c" || o == "--command") {
                    guard !v.dynamic else { c.opaque = "script -c dinâmico"; break resolving }
                    nested += try analyze(v.text, depth: depth + 1)
                }
                for _ in 0..<(wrapperOperands[name] ?? 0) where !w.isEmpty { w.removeFirst() }
                if name == "xargs" { c.openArgs = true }
                continue
            }
            // hb4: `coproc NAME { …; }` names the coprocess; `coproc cmd` runs cmd
            if name == "coproc" {
                if w.count >= 2, w[1].text == "{" { w.removeFirst() }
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
                } else { try script(name, from: w.first) }
                c.args = w
                break
            }
            if name == "eval" {
                guard !w.contains(where: { $0.dynamic }) else { c.opaque = "eval dinâmico"; break }
                nested += try analyze(join(w), depth: depth + 1)
                break
            }
            if name == "source" || name == ".", let f = w.first { try script(name, from: f) }
            // hb4: `trap 'cmd' SIG…` runs cmd later (`trap - SIG` and a lone sigspec reset)
            if name == "trap" {
                let ops = operands(w)
                if ops.count >= 2, ops[0].text != "-" {
                    guard !ops[0].dynamic else { c.opaque = "trap dinâmico"; break }
                    nested += try analyze(ops[0].text, depth: depth + 1)
                }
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
            c.forms += skippedForms(name, w)
            if name == "git" { c.git = try gitInfo(w, &c) }
            break
        }
        if let name = c.name { try addWrites(name, c.args, &c) }
        c.scan = scanText(seg, c)
        c.dynamicArith = dynamicArith(seg, c)
        // hb2: what `sh -c`/`find -exec` runs inherits the env `env -i` cleared
        if c.envCleared { for i in nested.indices { nested[i].envCleared = true } }
        return nested + [c]
    }

    /// hc14: the segment's text for the textual net. git's commit/tag/notes message (`-m`, `-F`, `--message`, `--file`,
    /// `-mtext`, `-am`) and git's paths after `--` count only by their expansions; everything else whole.
    static func scanText(_ seg: Segment, _ c: Command) -> String {
        var data = Set<Int>()
        // only a literal git (a dynamic command word may be `export`, which reads `--` as one more name)
        if c.name == "git", let g = c.git, seg.words.count >= g.args.count, seg.words.suffix(g.args.count).map(\.text) == g.args.map(\.text) {
            let offset = seg.words.count - g.args.count, message = ["commit", "tag", "notes"].contains(g.sub ?? "")
            var i = 0
            while i < g.args.count {
                let t = g.args[i].text
                if t == "--" { data.formUnion((i + 1)..<g.args.count); break }
                if message {
                    if ["-m", "-F", "--message", "--file"].contains(t) { data.insert(i + 1); i += 2; continue }
                    if t.hasPrefix("--message=") || t.hasPrefix("--file=") { data.insert(i); i += 1; continue }
                    if t.hasPrefix("-"), !t.hasPrefix("--"), let k = t.dropFirst().firstIndex(where: { $0 == "m" || $0 == "F" }) {
                        if t.index(after: k) == t.endIndex { data.insert(i + 1); i += 2 } else { data.insert(i); i += 1 }
                        continue
                    }
                }
                i += 1
            }
            data = Set(data.map { $0 + offset })
        }
        let words = seg.words.enumerated().map { data.contains($0.offset) ? expansions($0.element) : full($0.element) }
        return (words + (seg.writes + seg.reads).map(full) + [seg.scan]).joined(separator: " ")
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
            case "C":
                guard let v else { return "env -C sem diretório" }
                c.chdirs.append(v)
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
                case "--chdir": if let r = try apply("C", value(attached)) { return r }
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
            if t == "-C" { if i + 1 < args.count { c.chdirs.append(args[i + 1]) }; i += 2; continue }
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

    /// The words after options, with `--` ending them; `valued` options (separate or attached to a short cluster's end)
    /// take the next word. hb3: `take` sees every option with its value, for the writers that name a target in one.
    static func operands(_ args: [Word], valued: Set<Character> = [], long: Set<String> = [],
                         take: (String, Word?) -> Void = { _, _ in }) -> [Word] {
        var out: [Word] = [], i = 0, endOpts = false
        while i < args.count {
            let w = args[i], t = w.text
            i += 1
            if endOpts || !t.hasPrefix("-") || t == "-" { out.append(w); continue }
            if t == "--" { endOpts = true; continue }
            if t.hasPrefix("--") {
                if let eq = t.firstIndex(of: "=") { take(String(t[..<eq]), Word(text: String(t[t.index(after: eq)...]), dynamic: w.dynamic, pattern: w.pattern)) }
                else if long.contains(t) { take(t, i < args.count ? args[i] : nil); i += 1 }
                else { take(t, nil) }
                continue
            }
            var rest = Substring(t.dropFirst())
            while let ch = rest.popFirst() {
                guard valued.contains(ch) else { take("-\(ch)", nil); continue }
                if rest.isEmpty { take("-\(ch)", i < args.count ? args[i] : nil); i += 1 }
                else { take("-\(ch)", Word(text: String(rest), dynamic: w.dynamic, pattern: w.pattern)) }
                break
            }
        }
        return out
    }

    /// `host:path` is another machine's (scp/rsync); a local path with `:` has a `/` before it.
    static func remote(_ w: Word) -> Bool {
        guard let colon = w.text.firstIndex(of: ":") else { return false }
        return !w.text[..<colon].contains("/")
    }

    /// The file a download without a name lands in: the URL's last path component (wget's `index.html` for none).
    static func urlName(_ w: Word) -> Word {
        var t = w.text
        if let q = t.firstIndex(where: { $0 == "?" || $0 == "#" }) { t = String(t[..<q]) }
        if let scheme = t.range(of: "://") { t = String(t[scheme.upperBound...]); t = t.contains("/") ? String(t.drop { $0 != "/" }) : "" }
        let name = t.split(separator: "/").last.map(String.init) ?? ""
        return Word(text: name.isEmpty || t.hasSuffix("/") ? "index.html" : name, dynamic: w.dynamic, pattern: w.pattern)
    }

    static func prefixed(_ dir: Word?, _ w: Word) -> Word {
        guard let dir, !w.text.hasPrefix("/") else { return w }
        return Word(text: dir.text + "/" + w.text, dynamic: dir.dynamic || w.dynamic, pattern: dir.pattern || w.pattern)
    }

    static func addWrites(_ name: String, _ args: [Word], _ c: inout Command) throws {
        var targets: [Word] = []
        let positional = operands(args)
        switch name {
        // hc12: `link a b` makes a hard link, so both names are ways to write the file
        case "tee", "rm", "touch", "truncate", "rmdir", "unlink", "shred", "chmod", "link": targets = positional
        case "mv", "cp", "ln", "install":
            // hb3: `-t dir` (only these four: rsync's `-t` keeps times) is where everything lands
            var into: [Word] = [], dirs = false, hardLink = false
            let ops = operands(args, valued: ["t", "S", "m", "o", "g"], long: ["--target-directory", "--suffix", "--mode", "--owner", "--group"]) { o, v in
                if o == "-t" || o == "--target-directory", let v { into.append(v) }
                if o == "-d" || o == "--directory" { dirs = true }
                if name == "cp", o == "-l" || o == "--link" { hardLink = true }   // hc12: `cp -l` links, like `ln`
            }
            // hc4: `ln`'s sources count too: a hard or symbolic link to a protected file is a way to write it
            targets = into + (name == "mv" || name == "ln" || hardLink || (name == "install" && dirs) ? ops : into.isEmpty ? ops.suffix(1) : [])
            if name == "ln", args.contains(where: { $0.text == "--symbolic" || ($0.text.hasPrefix("-") && !$0.text.hasPrefix("--") && $0.text.contains("s")) }) {
                // hc4: a relative source is read from the link's directory; the link is an alias for the writes after it
                func base(_ w: Word) -> Word { Word(text: String(w.text.split(separator: "/").last ?? ""), dynamic: w.dynamic, pattern: w.pattern) }
                if let dir = into.first { c.links = ops.map { ($0, prefixed(dir, base($0))) } }
                else if ops.count == 1 { c.links = [(ops[0], base(ops[0]))] }
                else if let at = ops.last { c.links = ops.dropLast().map { ops.count == 2 ? ($0, at) : ($0, prefixed(at, base($0))) } }
            }
        case "rsync", "ditto", "scp": targets = positional.suffix(1).filter { !remote($0) }
        case "dd": targets = args.filter { $0.text.hasPrefix("of=") }.map { Word(text: String($0.text.dropFirst(3)), dynamic: $0.dynamic, pattern: $0.pattern) }
        case "curl":
            var out: [Word] = [], dir: Word?, remoteName = false
            let urls = operands(args, valued: Set("AbcCdDeEFHKmoPQrTuUwxXYyzt"),
                                long: ["--output", "--output-dir", "--cookie-jar", "--dump-header", "--trace", "--trace-ascii", "--stderr",
                                       "--data", "--header", "--request", "--user", "--user-agent", "--referer", "--cookie", "--form",
                                       "--upload-file", "--proxy", "--write-out", "--max-time", "--config", "--url"]) { o, v in
                switch o {
                case "-o", "--output", "-c", "--cookie-jar", "-D", "--dump-header", "--trace", "--trace-ascii", "--stderr":
                    if let v, v.text != "-" { out.append(v) }
                case "--output-dir": dir = v
                case "-O", "--remote-name", "--remote-name-all": remoteName = true
                case "-J", "--remote-header-name", "-K", "--config": c.dynamicWrite = true   // the name comes from the server/file
                default: break
                }
            }
            targets = (out + (remoteName ? urls.map(urlName) : [])).map { prefixed(dir, $0) }
        case "wget":
            var out: [Word] = [], dir: Word?, named = false
            let urls = operands(args, valued: Set("OoaPeiUtTwQ"),
                                long: ["--output-document", "--output-file", "--append-output", "--directory-prefix", "--input-file"]) { o, v in
                switch o {
                case "-O", "--output-document": named = true; if let v, v.text != "-" { out.append(v) }
                case "-o", "--output-file", "-a", "--append-output": if let v { out.append(v) }
                case "-P", "--directory-prefix": dir = v
                case "-i", "--input-file": c.dynamicWrite = true
                default: break
                }
            }
            targets = out + (named ? [] : urls.map { prefixed(dir, urlName($0)) })
        case "perl":
            var inPlace = false
            let ops = operands(args, valued: ["e", "E", "I", "M", "m"]) { o, _ in if o == "-i" { inPlace = true } }
            if inPlace { targets = ops }   // ponytail: without -e the first is the script; taking it too only over-protects
        case "patch":
            var input: Word?
            let ops = operands(args, valued: Set("iodpDFrBVYzg"),
                               long: ["--input", "--output", "--directory", "--strip", "--ifdef", "--fuzz", "--reject-file", "--prefix",
                                      "--version-control", "--basename-prefix", "--suffix", "--get"]) { o, v in
                guard let v else { return }
                switch o {
                case "-i", "--input": input = v
                case "-o", "--output", "-r", "--reject-file": if v.text != "-" { targets.append(v) }
                case "-d", "--directory": c.chdirs.append(v)
                default: break
                }
            }
            // `patch file [diff]` changes that file only; else the files the diff names
            if let file = ops.first { targets.append(file) }
            else { c.diff = Diff(files: input.map { [$0] } ?? [], stdin: input == nil) }
        case "git":
            guard let g = c.git, let sub = g.sub else { return }
            switch sub {
            case "checkout", "restore":
                let ops = operands(g.args, valued: ["b", "B", "s"], long: ["--orphan", "--source", "--conflict"]) { o, _ in
                    if o == "--pathspec-from-file" { c.dynamicWrite = true }
                }
                if let dd = g.args.firstIndex(where: { $0.text == "--" }) { targets = Array(g.args[(dd + 1)...]) }
                else { targets = ops }   // ponytail: `git checkout <rev>` takes the rev too; only a rev named like a protected path asks
            // hc4: the plumbing that writes the index or the tree (or an object from a file) names its paths
            case "update-index", "checkout-index", "read-tree", "hash-object":
                var extra: [Word] = [], write = sub != "hash-object"
                let ops = operands(g.args, long: ["--prefix"]) { o, v in
                    switch o {
                    case "--stdin" where sub != "hash-object", "--index-info", "--stdin-paths": c.dynamicWrite = true   // paths from the input
                    case "-a", "--all": extra.append(Word(text: "."))
                    case "-u" where sub == "read-tree": extra.append(Word(text: "."))   // hc12: checks the tree out over the worktree
                    case "-w": write = true
                    case "--prefix": if let v { extra.append(v) }
                    default: break
                    }
                }
                guard write else { return }
                // `--cacheinfo mode,sha,path` and `tree:path`: the path is after the last `,` / the first `:`
                targets = extra + ops.map { w in
                    var t = Substring(w.text)
                    if let comma = t.lastIndex(of: ",") { t = t[t.index(after: comma)...] }
                    if let colon = t.firstIndex(of: ":") { t = t[t.index(after: colon)...] }
                    return Word(text: String(t), dynamic: w.dynamic, pattern: w.pattern)
                }.filter { !$0.text.isEmpty }
            case "apply":
                var prefix: Word?
                let files = operands(g.args, long: ["--directory", "--include", "--exclude", "--whitespace"]) { o, v in
                    if o == "--directory" { prefix = v }
                }
                if prefix?.dynamic == true || prefix?.pattern == true { c.dynamicWrite = true }
                c.diff = Diff(files: files, stdin: files.isEmpty, prefix: prefix.map { $0.text + "/" } ?? "", fromRoot: true)
            default: return
            }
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
