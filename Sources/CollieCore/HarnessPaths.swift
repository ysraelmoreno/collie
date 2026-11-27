import Foundation

extension HarnessMatcher {
    /// hb3 (docs/superpowers/specs/harness2/hb3.md): where a command's write targets really are. It starts at `cwd` (else
    /// `root`) and follows `cd`/`pushd` as a set of possible directories: a `cd` adds to the set, never replaces (it may
    /// fail, or sit in a subshell), so a target is protected when it is protected from any of them. A dynamic `cd`, or
    /// more than `maxDirs`, loses the directory: every later write fails closed. With `root`, the real path (symlinks
    /// resolved) is checked as well as the written one.
    /// ponytail: CDPATH is not followed; a `cd` through it lands in the set as a plain relative directory.
    struct PathScope {
        static let maxDirs = 64, maxDiffBytes = 1 << 20

        let root: String?, realRoot: String?
        /// Absolute, or "" (no root: targets stay repository-relative).
        private(set) var dirs: [String]
        private(set) var lost: String?
        /// hc4: the symbolic links an earlier command of the line created (absolute link, absolute source): a write
        /// through one is a write to its source.
        private(set) var aliases: [(link: String, to: String)] = []

        init(root: String?, cwd: String?) {
            self.root = root.map(HarnessMatcher.lexical)
            realRoot = self.root.map(PathScope.realPath)
            let start = cwd.map(HarnessMatcher.lexical) ?? self.root ?? ""
            // a relative cwd is the root's
            dirs = [start.hasPrefix("/") || self.root == nil ? start : HarnessMatcher.lexical((self.root ?? "") + "/" + start)]
        }

        static var home: String { ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory() }

        /// `t` from directory `d`: `~` is the home, an absolute path stays.
        func resolve(_ t: String, in d: String) -> String {
            var t = t
            if t == "~" || t.hasPrefix("~/") { t = PathScope.home + t.dropFirst() }
            if t.hasPrefix("/") || d.isEmpty { return HarnessMatcher.lexical(t) }
            return HarnessMatcher.lexical(d + "/" + t)
        }

        func guardOf(_ path: String, _ config: HarnessConfig) -> String? {
            if let g = HarnessMatcher.lexicalGuard(path, config, root: root) { return g }
            guard let realRoot, path.hasPrefix("/") else { return nil }
            return HarnessMatcher.lexicalGuard(PathScope.realPath(path), config, root: realRoot)
        }

        /// hc4: `path` as written and, through the aliases, the source it lands in.
        func aliased(_ path: String) -> [String] {
            [path] + aliases.compactMap { a in
                path == a.link ? a.to : path.hasPrefix(a.link + "/") ? a.to + path.dropFirst(a.link.count) : nil
            }
        }

        /// hc4: `c`'s `ln -s` links from each directory: (absolute link, absolute source; a relative source from the link's directory).
        func links(_ c: Command, in here: [String]) -> [(link: String, to: String)] {
            c.links.filter { !$0.from.dynamic && !$0.at.dynamic }.flatMap { l in
                here.map { d in
                    let at = resolve(l.at.text, in: d)
                    return (at, resolve(l.from.text, in: String(at[..<(at.lastIndex(of: "/") ?? at.startIndex)])))
                }
            }
        }

        /// The protected targets of `c` (as written, with their glob), and why it cannot tell when it cannot.
        func protectedWrites(_ c: Command, _ config: HarnessConfig) -> ([(String, String)], String?) {
            let writes = !c.writes.isEmpty || c.diff != nil
            guard writes else { return ([], nil) }
            if let lost { return ([], lost) }
            var here = dirs
            for d in c.chdirs {
                if d.dynamic || d.pattern { return ([], "diretório dinâmico") }
                here = here.map { resolve(d.text, in: $0) }
            }
            var hits: [(String, String)] = []
            for t in c.writes {
                if let g = here.lazy.flatMap({ aliased(resolve(t, in: $0)) }).compactMap({ guardOf($0, config) }).first { hits.append((t, g)) }
            }
            for l in links(c, in: here) where !hits.contains(where: { $0.0 == l.to }) {
                if let g = guardOf(l.to, config) { hits.append((l.to, g)) }
            }
            guard let diff = c.diff else { return (hits, nil) }
            // the diff file is opened from the command's directory; a `<` redirect, from the shell's
            let sources = diff.files.map { ($0, here) } + (diff.stdin ? c.reads.map { ($0, dirs) } : [])
            if sources.isEmpty { return (hits, "diff vindo da entrada") }
            guard root != nil else { return (hits, "diff sem a raiz do projeto") }
            var texts: [String] = []
            for (w, from) in sources {
                if w.dynamic || w.pattern { return (hits, "arquivo de diff dinâmico") }
                let read = from.compactMap { PathScope.readDiff(resolve(w.text, in: $0)) }
                if read.isEmpty { return (hits, "diff '\(w.text)' não legível") }
                texts += read
            }
            let bases = diff.fromRoot ? here + [root ?? ""] : here
            for name in texts.flatMap(PathScope.diffTargets) {
                // patch -p / git apply -p: any number of leading components may be stripped
                let parts = name.split(separator: "/")
                for k in parts.indices {
                    let rel = diff.prefix + parts[k...].joined(separator: "/")
                    if let g = bases.lazy.compactMap({ guardOf(resolve(rel, in: $0), config) }).first { hits.append((name, g)); break }
                }
            }
            return (hits, nil)
        }

        /// After `c` ran: `cd`/`pushd` add their directory. `popd`, `cd -` and `pushd` alone go back to one already in the set.
        mutating func follow(_ c: Command) {
            if lost == nil, !c.links.isEmpty {
                var here = dirs
                for d in c.chdirs where !d.dynamic && !d.pattern { here = here.map { resolve(d.text, in: $0) } }
                aliases += links(c, in: here)
            }
            guard lost == nil, let name = c.name, name == "cd" || name == "pushd", c.chdirs.isEmpty else { return }
            let ops = HarnessMatcher.operands(c.args)
            if let t = ops.first, t.dynamic || t.pattern { lost = "cd dinâmico"; return }
            let target = ops.first?.text ?? (name == "cd" ? "~" : "-")
            if target == "-" || (name == "pushd" && (target.hasPrefix("+") || target.hasPrefix("-"))) { return }
            for d in dirs {
                let n = resolve(target, in: d)
                if dirs.contains(n) { continue }
                // stop growing at once: each relative cd doubles the set
                guard dirs.count < PathScope.maxDirs else { lost = "cd demais para acompanhar"; return }
                dirs.append(n)
            }
        }

        /// The paths a unified or git diff touches (`---`/`+++`, `rename`/`copy` lines), `/dev/null` and `a/` `b/` kept.
        static func diffTargets(_ text: String) -> [String] {
            var out: [String] = []
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                var name: Substring?
                for p in ["--- ", "+++ ", "rename from ", "rename to ", "copy to "] where line.hasPrefix(p) { name = line.dropFirst(p.count) }
                guard var n = name else { continue }
                if let tab = n.firstIndex(of: "\t") { n = n[..<tab] }   // `--- file\tdate`
                let t = n.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !t.isEmpty, t != "/dev/null", !out.contains(t) { out.append(t) }
            }
            return out
        }

        /// A regular file of at most `maxDiffBytes`, read without blocking: a fifo, a device or `/dev/stdin` is nil.
        static func readDiff(_ path: String) -> String? {
            let fd = open(path, O_RDONLY | O_NONBLOCK)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, Int(st.st_size) <= maxDiffBytes else { return nil }
            let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let d = try? h.read(upToCount: maxDiffBytes) else { return "" }
            return String(decoding: d, as: UTF8.self)
        }

        /// The real path of an absolute `path`: `realpath` of the longest part that exists, plus the rest. A dangling
        /// symlink along the way is followed by hand (it is where a write would land), at most 8 deep.
        static func realPath(_ path: String) -> String { realPath(path, depth: 0) }

        private static func realPath(_ path: String, depth: Int) -> String {
            var head = HarnessMatcher.lexical(path), tail: [String] = []
            while true {
                if let r = realpath(head, nil) {
                    defer { free(r) }
                    let base = String(cString: r)
                    return tail.isEmpty ? base : (base == "/" ? "" : base) + "/" + tail.reversed().joined(separator: "/")
                }
                var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
                let n = readlink(head, &buf, buf.count - 1)
                guard let cut = head.lastIndex(of: "/") else { return path }
                let parent = cut == head.startIndex ? "/" : String(head[..<cut])
                if n > 0, depth < 8 {
                    let link = String(decoding: buf[..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    let to = link.hasPrefix("/") ? link : parent + "/" + link
                    return realPath(([to] + tail.reversed()).joined(separator: "/"), depth: depth + 1)
                }
                guard head != "/" else { return path }
                tail.append(String(head[head.index(after: cut)...]))
                head = parent
            }
        }
    }
}
