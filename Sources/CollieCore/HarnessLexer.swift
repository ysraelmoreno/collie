import Foundation

extension HarnessMatcher {
    /// h2: a shell lexer that only has to find the simple commands of a line, never run it. Every `$(…)`, backtick,
    /// `<(…)`, subshell and expanding heredoc body is lexed in place and its commands land in `out` before the command
    /// that contains them. Anything it does not understand throws `Unparsable` (the caller fails closed).
    final class Lexer {
        private let s: [Unicode.Scalar]
        private var i = 0, nest = 0
        /// hc2: open `((`/`$((`: the segments ended inside are arithmetic (they can assign any variable).
        private var arith = 0
        private let depth: Int
        /// hb4: `seg` is the index in `out` of the segment the heredoc feeds (-1: none), set when that segment ends.
        private var pending: [(delim: String, strip: Bool, expand: Bool, seg: Int)] = []
        var out: [Segment] = []

        init(_ text: String, depth: Int) { s = Array(text.unicodeScalars); self.depth = depth }

        func run() throws { try list(until: nil) }

        private func peek(_ k: Int = 0) -> Unicode.Scalar? { i + k < s.count ? s[i + k] : nil }

        private func deeper<T>(_ body: () throws -> T) throws -> T {
            nest += 1; defer { nest -= 1 }
            guard depth + nest <= maxDepth else { throw Unparsable(reason: "expansão profunda demais") }
            return try body()
        }

        /// hc2: `deeper`, marking what is inside as arithmetic when a second `(` follows (`((…))`, `$((…))`).
        private func arithmetic(_ body: () throws -> Void) throws {
            let a = peek() == "("
            if a { arith += 1 }
            defer { if a { arith -= 1 } }
            try deeper(body)
        }

        struct Builder {
            var text = String.UnicodeScalarView(), started = false, quoted = false, dynamic = false, pattern = false, brace = false, procSub = false
            /// hc14: the raw text of the word's `${…}` and of its `$(…)`, which `text` only marks.
            var exp = "", sub = ""
            mutating func add(_ c: Unicode.Scalar) { text.append(c); started = true }
            /// An unquoted character: glob and brace expansion make the word unknowable as a command.
            mutating func addBare(_ c: Unicode.Scalar) {
                add(c)
                if "*?[".unicodeScalars.contains(c) { pattern = true }
                if c == "{" { brace = true }
                if brace, c == "," || c == "." { dynamic = true }
            }
            mutating func dynamicPart() { text.append(HarnessMatcher.marker); started = true; dynamic = true }
            var word: Word { Word(text: String(text), dynamic: dynamic, pattern: pattern, procSub: procSub, exp: exp, sub: sub) }
            var isFD: Bool { started && !quoted && !dynamic && !text.isEmpty && text.allSatisfy { ("0"..."9").contains($0) } }
        }

        private enum Redirect { case write, read, herestring, heredoc(strip: Bool) }

        private struct State {
            var words: [Word] = [], writes: [Word] = [], reads: [Word] = [], cur = Builder(), redirect: Redirect?
            /// hb4: the here-string word, and the `pending` heredocs of this segment.
            var stdin: Word?, heredocs: [Int] = []
            /// hb6 m2: `case` open in this list: a `)` ends a pattern, not a subshell.
            var cases = 0
            /// hc14: the text of the words a `case` pattern dropped (its subject still expands).
            var scan = ""
        }

        private func endWord(_ st: inout State) {
            guard st.cur.started else { return }
            let w = st.cur.word, quoted = st.cur.quoted
            st.cur = Builder()
            if st.redirect == nil, !quoted, !w.dynamic, st.words.allSatisfy({ keywords.contains($0.text) }) {
                if w.text == "case" { st.cases += 1 } else if w.text == "esac", st.cases > 0 { st.cases -= 1 }
            }
            switch st.redirect {
            case .none: st.words.append(w)
            case .write: st.writes.append(w)
            case .read: st.reads.append(w)   // hb3: `patch < fix.diff` reads its diff here
            case .herestring: st.reads.append(w); st.stdin = w
            case .heredoc(let strip): st.heredocs.append(pending.count); pending.append((w.text, strip, !quoted, -1))
            }
            st.redirect = nil
        }

        private func endSegment(_ st: inout State) throws {
            endWord(&st)
            if st.redirect != nil { throw Unparsable(reason: "redirecionamento sem alvo") }
            if !st.words.isEmpty || !st.writes.isEmpty || !st.scan.isEmpty {
                for k in st.heredocs where k < pending.count { pending[k].seg = out.count }
                out.append(Segment(words: st.words, writes: st.writes, reads: st.reads, stdin: st.stdin, arith: arith > 0, scan: st.scan))
            }
            let cases = st.cases
            st = State(); st.cases = cases
        }

        /// Commands until `end` (`)` or a backtick) or the end of the text; consumes the terminator.
        private func list(until end: Unicode.Scalar?) throws {
            var st = State()
            while let c = peek() {
                switch c {
                case " ", "\t": endWord(&st); i += 1
                case "\n": try endSegment(&st); i += 1; try heredocs()
                case ";": try endSegment(&st); i += 1
                case "&":
                    if peek(1) == ">" { endWord(&st); i += 2; if peek() == ">" { i += 1 }; st.redirect = .write }
                    else { try endSegment(&st); i += peek(1) == "&" ? 2 : 1 }
                case "|": try endSegment(&st); i += (peek(1) == "|" || peek(1) == "&") ? 2 : 1
                case "(":
                    try endSegment(&st); i += 1
                    try arithmetic { try list(until: ")") }
                case ")" where st.cases > 0:
                    // hb6 m2: `case … in pattern)`: the words up to here are the subject and the pattern, never run
                    endWord(&st); st.scan += " " + (st.words + st.writes + st.reads).map(HarnessMatcher.full).joined(separator: " ")
                    st.words = []; st.writes = []; st.reads = []; i += 1
                case ")":
                    guard end == ")" else { throw Unparsable(reason: "')' sem par") }
                    try endSegment(&st); i += 1; return
                case "`":
                    if end == "`" { try endSegment(&st); i += 1; return }
                    i += 1; try deeper { try list(until: "`") }; st.cur.dynamicPart()
                case "<", ">": try redirection(&st)
                case "#" where !st.cur.started:
                    while let n = peek(), n != "\n" { i += 1 }
                case "'": i += 1; st.cur.started = true; st.cur.quoted = true; try single(&st.cur)
                case "\"": i += 1; st.cur.started = true; st.cur.quoted = true; try double(&st.cur, terminated: true)
                case "\\":
                    i += 1
                    guard let n = peek() else { st.cur.add(c); break }
                    i += 1
                    if n != "\n" { st.cur.add(n); st.cur.quoted = true }
                case "$": try dollar(&st.cur)
                default: st.cur.addBare(c); i += 1
                }
            }
            if let end { throw Unparsable(reason: "'\(end)' não fechado") }
            try endSegment(&st)
            pending = [] // a heredoc without its end line: the shell warns and runs it as data
        }

        private func redirection(_ st: inout State) throws {
            let c = s[i]
            if st.cur.isFD { st.cur = Builder() } else { endWord(&st) }
            i += 1
            if peek() == "(" { // process substitution: a word
                i += 1; try deeper { try list(until: ")") }; st.cur.dynamicPart(); st.cur.procSub = true; return
            }
            if peek() == "&" { // fd duplication (>&2, <&-) or, for >&, a file
                i += 1
                if let n = peek(), n == "-" || ("0"..."9").contains(n) { while let d = peek(), d == "-" || ("0"..."9").contains(d) { i += 1 }; return }
                st.redirect = c == ">" ? .write : .read; return
            }
            if c == ">" {
                if peek() == ">" || peek() == "|" { i += 1 }
                st.redirect = .write
            } else if peek() == "<" {
                i += 1
                if peek() == "<" { i += 1; st.redirect = .herestring } // here-string: its word is still lexed
                else { let strip = peek() == "-"; if strip { i += 1 }; st.redirect = .heredoc(strip: strip) }
            } else if peek() == ">" { i += 1; st.redirect = .write }
            else { st.redirect = .read }
        }

        private func heredocs() throws {
            let docs = pending; pending = []
            for d in docs {
                var body = String.UnicodeScalarView()
                while i < s.count {
                    var j = i
                    while j < s.count, s[j] != "\n" { j += 1 }
                    var line = s[i..<j]
                    i = min(j + 1, s.count)
                    if d.strip { line = line.drop { $0 == "\t" } }
                    if String(String.UnicodeScalarView(line)) == d.delim { break }
                    body.append(contentsOf: line); body.append("\n")
                }
                // hb4: what a shell or `source` reading stdin runs (raw: the inner analysis sees its `$…` as dynamic)
                if d.seg >= 0, d.seg < out.count { out[d.seg].stdin = Word(text: String(body)) }
                guard d.expand else { continue }
                let sub = Lexer(String(body), depth: depth + nest + 1)
                guard sub.depth <= maxDepth else { throw Unparsable(reason: "expansão profunda demais") }
                var b = Builder()
                try sub.double(&b, terminated: false)
                // hc14: the body's literal text is data; its `$[…]` and `${…}` still expand
                let scan = HarnessMatcher.expansions(b.word)
                if d.seg >= 0, d.seg < out.count { out[d.seg].scan += " " + scan } else { out.append(Segment(words: [], writes: [], scan: scan)) }
                out += sub.out
            }
        }

        private func single(_ b: inout Builder) throws {
            while let c = peek() { i += 1; if c == "'" { return }; b.add(c) }
            throw Unparsable(reason: "aspas simples abertas")
        }

        func double(_ b: inout Builder, terminated: Bool) throws {
            while let c = peek() {
                if terminated, c == "\"" { i += 1; return }
                switch c {
                case "\\":
                    if let n = peek(1), "$`\"\\\n".unicodeScalars.contains(n) { if n != "\n" { b.add(n) }; i += 2 } else { b.add(c); i += 1 }
                case "$": try dollar(&b)
                case "`": i += 1; try deeper { try list(until: "`") }; b.dynamicPart()
                default: b.add(c); i += 1
                }
            }
            if terminated { throw Unparsable(reason: "aspas duplas abertas") }
        }

        private func dollar(_ b: inout Builder) throws {
            i += 1
            guard let n = peek() else { b.add("$"); return }
            switch n {
            case "(":
                let from = i; i += 1; try arithmetic { try list(until: ")") }; b.dynamicPart()
                b.sub += "$" + String(String.UnicodeScalarView(s[from..<i])) + " "
            case "{":
                let from = i; i += 1; try deeper { try braced() }; b.dynamicPart()
                b.exp += "$" + String(String.UnicodeScalarView(s[from..<i])) + " "
            case "'": // $'…': escapes can spell any word (\x67it is git)
                i += 1; b.quoted = true; b.started = true
                while let c = peek() {
                    i += 1
                    if c == "'" { return }
                    if c == "\\" { b.dynamic = true; if peek() != nil { i += 1 } } else { b.add(c) }
                }
                throw Unparsable(reason: "aspas $'…' abertas")
            case "\"": i += 1; b.quoted = true; b.started = true; try double(&b, terminated: true)
            default:
                if n == "_" || n.properties.isAlphabetic {
                    while let c = peek(), c == "_" || c.properties.isAlphabetic || ("0"..."9").contains(c) { i += 1 }
                    b.dynamicPart()
                } else if ("0"..."9").contains(n) || "@*#?$!-".unicodeScalars.contains(n) { i += 1; b.dynamicPart() }
                else { b.add("$") }
            }
        }

        /// `${…}` up to its `}`; substitutions inside run too.
        private func braced() throws {
            var level = 1
            while let c = peek() {
                switch c {
                case "}": i += 1; level -= 1; if level == 0 { return }
                case "{": i += 1; level += 1
                case "$" where peek(1) == "(": i += 2; try deeper { try list(until: ")") }
                case "`": i += 1; try deeper { try list(until: "`") }
                case "\\": i += 2
                case "'": i += 1; var b = Builder(); try single(&b)
                case "\"": i += 1; var b = Builder(); try double(&b, terminated: true)
                default: i += 1
                }
            }
            throw Unparsable(reason: "'${' não fechado")
        }
    }
}
