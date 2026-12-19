import Foundation

/// The drawing language of the "Novidades do Collie" art (docs/release.md, "Arte dos destaques"): text, one statement per
/// line (or `;`), `#` comments. It mirrors the Feature Tour's helpers (`FeatureArt`: box, bar, ArtRect, ArtDisc, ArtInk,
/// ArtText, DotGrid) in a 190 × 150 space and evaluates to a flat list of draw ops; the app's `ArtCanvas` draws them with
/// the theme's colors. Pure and bounded: a parse error carries its line; an unknown statement, option or color is an error.
public enum ArtColor: String, Sendable, CaseIterable {
    case accent, attention, secondary, border, muted, text, surface, sunken, raised, background
}

public struct ArtPoint: Equatable, Sendable {
    public var x, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public enum ArtSegment: Equatable, Sendable {
    case move(ArtPoint), line(ArtPoint), curve(to: ArtPoint, c1: ArtPoint, c2: ArtPoint), close
}

public enum ArtOp: Equatable, Sendable {
    /// The canvas' dot grid over the whole drawing.
    case dots
    /// A rounded rectangle at (x, y) (`ArtRect`).
    case rect(x: Double, y: Double, w: Double, h: Double, r: Double, fill: ArtColor?, stroke: ArtColor?, lw: Double, dash: [Double], alpha: Double)
    /// A circle centered at (cx, cy) (`ArtDisc`).
    case disc(cx: Double, cy: Double, r: Double, fill: ArtColor?, stroke: ArtColor?, lw: Double)
    /// Lines and curves (`ArtInk`): round caps and joins unless dashed.
    case path([ArtSegment], fill: ArtColor?, stroke: ArtColor?, lw: Double, dash: [Double])
    /// Monospaced text with its baseline at `y` (`ArtText`); `en` is the English (the Portuguese when not given).
    case text(pt: String, en: String, x: Double, y: Double, size: Double, color: ArtColor)
}

public struct ArtDrawing: Equatable, Sendable {
    public var width = 190.0, height = 150.0
    public var ops: [ArtOp] = []
}

public struct ArtError: Error, Equatable, CustomStringConvertible {
    public let line: Int, message: String
    public var description: String { "line \(line): \(message)" }
}

public enum ArtScript {
    public static let maxBytes = 16_384, maxLines = 1_000, maxOps = 500, maxDepth = 6, maxText = 120
    public static let maxCoord = 2_000.0, maxSize = 400.0

    public static func parse(_ source: String) throws -> ArtDrawing {
        guard source.utf8.count <= maxBytes else { throw ArtError(line: 0, message: "larger than \(maxBytes) bytes") }
        var lines: [(Int, [Token])] = []
        for (i, raw) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard i < maxLines else { throw ArtError(line: i + 1, message: "more than \(maxLines) lines") }
            for stmt in try tokenize(String(raw), line: i + 1) where !stmt.isEmpty { lines.append((i + 1, stmt)) }
        }
        var pos = 0
        let body = try block(lines, &pos, depth: 0)
        if pos < lines.count { throw ArtError(line: lines[pos].0, message: "\"}\" without a block") }
        var ev = Evaluator()
        for (n, s) in body.enumerated() {
            if case .cmd(let line, let t) = s, t.first == .word("art") {
                guard n == 0 else { throw ArtError(line: line, message: "\"art\" must be the first statement") }
                try ev.size(t, line: line); continue
            }
            ev.ops += try ev.eval(s).ops
        }
        return ArtDrawing(width: ev.width, height: ev.height, ops: ev.ops)
    }

    // MARK: tokens

    enum Token: Equatable { case word(String), string(String) }

    /// Statements of one line: `#` starts a comment and `;` splits, both outside quotes; `{` and `}` stand alone; a comma
    /// outside `key=value` is a separator token.
    static func tokenize(_ s: String, line: Int) throws -> [[Token]] {
        var out: [[Token]] = [[]], word = "", it = s.makeIterator()
        func flush() {
            guard !word.isEmpty else { return }
            if word.contains("=") { out[out.count - 1].append(.word(word)) }
            else {
                for (i, part) in word.split(separator: ",", omittingEmptySubsequences: false).enumerated() {
                    if i > 0 { out[out.count - 1].append(.word(",")) }
                    if !part.isEmpty { out[out.count - 1].append(.word(String(part))) }
                }
            }
            word = ""
        }
        while let c = it.next() {
            switch c {
            case "#": flush(); return out
            case ";": flush(); out.append([])
            case "{", "}": flush(); out[out.count - 1].append(.word(String(c)))
            case "\"":
                flush()
                var str = "", closed = false
                while let d = it.next() { if d == "\"" { closed = true; break }; str.append(d) }
                guard closed else { throw ArtError(line: line, message: "unterminated string") }
                out[out.count - 1].append(.string(str))
            case " ", "\t", "\r": flush()
            default: word.append(c)
            }
        }
        flush()
        // "row gap 8 {" opens on its line; a "}" closes: split them into their own statements
        return out.flatMap { stmt -> [[Token]] in
            var parts: [[Token]] = [[]]
            for t in stmt {
                if t == .word("}") { parts.append([t]); parts.append([]) }
                else { parts[parts.count - 1].append(t); if t == .word("{") { parts.append([]) } }
            }
            return parts.filter { !$0.isEmpty }
        }
    }

    // MARK: statements

    indirect enum Stmt { case cmd(Int, [Token]); case stack(Int, horizontal: Bool, gap: Double, [Stmt]) }

    static func block(_ lines: [(Int, [Token])], _ pos: inout Int, depth: Int) throws -> [Stmt] {
        var out: [Stmt] = []
        while pos < lines.count {
            let (line, t) = lines[pos]
            if t == [.word("}")] { return out }
            pos += 1
            guard t.last == .word("{") else { out.append(.cmd(line, t)); continue }
            guard depth < maxDepth else { throw ArtError(line: line, message: "blocks nested deeper than \(maxDepth)") }
            guard t.count == 4, case .word(let k) = t[0], k == "row" || k == "col", t[1] == .word("gap"), case .word(let g) = t[2],
                  let gap = Double(g), gap.isFinite, abs(gap) <= maxCoord else {
                throw ArtError(line: line, message: "a block is \"row gap N {\" or \"col gap N {\"")
            }
            let kids = try block(lines, &pos, depth: depth + 1)
            guard pos < lines.count else { throw ArtError(line: line, message: "block without \"}\"") }
            pos += 1
            out.append(.stack(line, horizontal: k == "row", gap: gap, kids))
        }
        return out
    }

    struct Box { var minX, minY, maxX, maxY: Double }
    struct Piece { var ops: [ArtOp] = []; var names: [String: Box] = [:] }

    struct Evaluator {
        var width = 190.0, height = 150.0
        var ops: [ArtOp] = []
        var names: [String: Box] = [:]
        var count = 0

        mutating func size(_ t: [Token], line: Int) throws {
            let parts = t.count == 2 ? ArtScript.word(t[1])?.split(separator: "x").compactMap({ Double($0) }) : nil
            guard let p = parts, p.count == 2, p.allSatisfy({ $0 > 0 && $0 <= ArtScript.maxSize }) else {
                throw ArtError(line: line, message: "\"art WxH\" with sizes in (0, \(Int(ArtScript.maxSize))]")
            }
            width = p[0]; height = p[1]
        }

        mutating func eval(_ s: Stmt) throws -> Piece {
            switch s {
            case .cmd(let line, let t):
                do { return try command(t, line: line) } catch let e as ArtError { throw e } catch {
                    throw ArtError(line: line, message: "\(error)")
                }
            case .stack(_, let horizontal, let gap, let kids):
                var all = Piece(), cursor: Double?
                for k in kids {
                    var p = try eval(k)
                    guard let b = Self.bounds(p.ops) else { all.ops += p.ops; continue }
                    if let c = cursor {
                        let d = c - (horizontal ? b.minX : b.minY)
                        p = Self.moved(p, dx: horizontal ? d : 0, dy: horizontal ? 0 : d)
                        for (n, r) in p.names { names[n] = r }
                    }
                    let nb = Self.bounds(p.ops)!
                    cursor = (horizontal ? nb.maxX : nb.maxY) + gap
                    all.ops += p.ops; all.names.merge(p.names) { a, _ in a }
                }
                return all
            }
        }

        // MARK: commands

        mutating func command(_ t: [Token], line: Int) throws -> Piece {
            guard case .word(let k)? = t.first else { throw ArtError(line: line, message: "a statement starts with a word") }
            var a = try Args(Array(t.dropFirst()), line: line)
            var p = Piece()
            func emit(_ op: ArtOp) throws {
                count += 1
                guard count <= ArtScript.maxOps else { throw ArtError(line: line, message: "more than \(ArtScript.maxOps) draw ops") }
                p.ops.append(op)
            }
            switch k {
            case "dots":
                try a.done(); try emit(.dots)
            case "box":
                let name = try a.name()
                let (x, y, w, h) = (try a.num(), try a.num(), try a.len(), try a.len())
                let c = try a.color(); try a.done()
                try emit(.rect(x: x, y: y, w: w, h: h, r: 7, fill: .surface, stroke: c ?? .border, lw: 1.5, dash: [], alpha: 1))
                try define(name, Box(minX: x, minY: y, maxX: x + w, maxY: y + h), into: &p, line: line)
            case "bar":
                let (x, y, w) = (try a.num(), try a.num(), try a.len())
                let c = try a.color(); try a.done()
                try emit(.rect(x: x, y: y, w: w, h: 4, r: 2, fill: c ?? .border, stroke: nil, lw: 1.5, dash: [], alpha: 1))
            case "rect":
                let name = try a.name()
                let (x, y, w, h) = (try a.num(), try a.num(), try a.len(), try a.len())
                let r = try a.opt("r", 7), lw = try a.opt("lw", 1.5), alpha = try a.opt("alpha", 1)
                guard (0...1).contains(alpha) else { throw ArtError(line: line, message: "alpha in [0, 1]") }
                let fill = try a.colorOpt("fill"), stroke = try a.colorOpt("stroke"), dash = try a.dash()
                try a.done()
                try emit(.rect(x: x, y: y, w: w, h: h, r: r, fill: fill, stroke: stroke, lw: lw, dash: dash, alpha: alpha))
                try define(name, Box(minX: x, minY: y, maxX: x + w, maxY: y + h), into: &p, line: line)
            case "disc":
                let (x, y, r) = (try a.num(), try a.num(), try a.len())
                let c = try a.color(), lw = try a.opt("lw", 2)
                var fill = try a.colorOpt("fill"); let stroke = try a.colorOpt("stroke")
                try a.done()
                if fill == nil && stroke == nil { fill = c ?? .accent } else if c != nil {
                    throw ArtError(line: line, message: "a color and fill=/stroke= together")
                }
                try emit(.disc(cx: x, cy: y, r: r, fill: fill, stroke: stroke, lw: lw))
            case "line", "poly":
                var close = false
                if k == "poly" { close = a.flag("close") }
                let runs = try a.runs(names)
                let c = try a.color(), lw = try a.opt("lw", 2), dash = try a.dash()
                var fill: ArtColor?
                if k == "poly" { fill = try a.colorOpt("fill") }
                let stroke = try a.colorOpt("stroke")
                try a.done()
                var segs: [ArtSegment] = []
                for r in runs {
                    guard r.count >= 2 else { throw ArtError(line: line, message: "a run needs two points or more") }
                    segs.append(.move(r[0])); segs += r.dropFirst().map { .line($0) }
                    if close { segs.append(.close) }
                }
                try emit(.path(segs, fill: fill, stroke: stroke ?? c ?? (fill == nil ? .accent : nil), lw: lw, dash: dash))
            case "curve":
                let from = try a.point(names); try a.expect("->"); let to = try a.point(names)
                try a.expect("via"); let c1 = try a.point(names); a.skip(","); let c2 = try a.point(names)
                let c = try a.color(), lw = try a.opt("lw", 2); try a.done()
                try emit(.path([.move(from), .curve(to: to, c1: c1, c2: c2)], fill: nil, stroke: c ?? .accent, lw: lw, dash: []))
            case "arc":
                let (cx, cy, r, from, to) = (try a.num(), try a.num(), try a.len(), try a.num(), try a.num())
                let steps = Int(try a.opt("steps", 36)), c = try a.color(), lw = try a.opt("lw", 2)
                try a.done()
                guard (1...360).contains(steps) else { throw ArtError(line: line, message: "steps in 1...360") }
                let pts = (0...steps).map { i -> ArtPoint in
                    let t = (from + (to - from) * Double(i) / Double(steps)) * Double.pi / 180
                    return ArtPoint(cx + r * cos(t), cy + r * sin(t))
                }
                try emit(.path([.move(pts[0])] + pts.dropFirst().map { .line($0) }, fill: nil, stroke: c ?? .accent, lw: lw, dash: []))
            case "text":
                let pt = try a.string(); var en = pt
                if a.skip("|") { en = try a.string() }
                let (x, y, s) = (try a.num(), try a.num(), try a.len())
                let c = try a.color(); try a.done()
                guard pt.count <= ArtScript.maxText, en.count <= ArtScript.maxText else {
                    throw ArtError(line: line, message: "text longer than \(ArtScript.maxText)")
                }
                try emit(.text(pt: pt, en: en, x: x, y: y, size: s, color: c ?? .muted))
            case "connect":
                var (from, fromSide) = try a.end(names); try a.expect("->"); var (to, toSide) = try a.end(names)
                let c = try a.color(), lw = try a.opt("lw", 2); try a.done()
                // a bare name: the side that faces the other end
                let ba = names[String(fromSide.dropFirst(5))] ?? Box(minX: from.x, minY: from.y, maxX: from.x, maxY: from.y)
                let bb = names[String(toSide.dropFirst(5))] ?? Box(minX: to.x, minY: to.y, maxX: to.x, maxY: to.y)
                let (sa, sb) = bb.minX >= ba.maxX ? ("right", "left") : bb.maxX <= ba.minX ? ("left", "right")
                    : bb.minY >= ba.maxY ? ("bottom", "top") : ("top", "bottom")
                if fromSide.hasPrefix("name:") { (from, fromSide) = Self.side(ba, sa) }
                if toSide.hasPrefix("name:") { (to, toSide) = Self.side(bb, sb) }
                try emit(.path(Self.route(from, fromSide, to, toSide), fill: nil, stroke: c ?? .accent, lw: lw, dash: []))
            case "list":
                let (x, y, w) = (try a.num(), try a.num(), try a.len())
                try a.expect("items"); let n = Int(try a.len())
                let gap = try a.opt("gap", 14), c = try a.color(); try a.done()
                guard (1...20).contains(n), w > 14 else { throw ArtError(line: line, message: "list: 1...20 items, width over 14") }
                for i in 0..<n {
                    let cy = y + Double(i) * gap
                    try emit(.disc(cx: x, cy: cy, r: 4, fill: c ?? .accent, stroke: nil, lw: 2))
                    try emit(.rect(x: x + 10, y: cy - 2, w: w - 10, h: 4, r: 2, fill: .border, stroke: nil, lw: 1.5, dash: [], alpha: 1))
                }
            case "lane":
                let name = try a.name()
                let (x, y, w, h) = (try a.num(), try a.num(), try a.len(), try a.len())
                let label = try a.string(), c = try a.color(); try a.done()
                try emit(.rect(x: x, y: y, w: w, h: h, r: 10, fill: nil, stroke: c ?? .border, lw: 1.5, dash: [5, 4], alpha: 1))
                try emit(.text(pt: label, en: label, x: x + 10, y: y + h - 8, size: 9, color: c ?? .muted))
                try define(name, Box(minX: x, minY: y, maxX: x + w, maxY: y + h), into: &p, line: line)
            default:
                throw ArtError(line: line, message: "unknown statement \"\(k)\"")
            }
            return p
        }

        mutating func define(_ name: String?, _ b: Box, into p: inout Piece, line: Int) throws {
            guard let name else { return }
            guard names[name] == nil else { throw ArtError(line: line, message: "name \"\(name)\" already used") }
            names[name] = b; p.names[name] = b
        }

        // MARK: geometry

        static func side(_ b: Box, _ s: String) -> (ArtPoint, String) {
            let mx = (b.minX + b.maxX) / 2, my = (b.minY + b.maxY) / 2
            switch s {
            case "left": return (ArtPoint(b.minX, my), s)
            case "right": return (ArtPoint(b.maxX, my), s)
            case "top": return (ArtPoint(mx, b.minY), s)
            default: return (ArtPoint(mx, b.maxY), s)
            }
        }

        /// Elbow between two ends: across first when the start is a left/right side, down first otherwise.
        static func route(_ a: ArtPoint, _ aSide: String, _ b: ArtPoint, _ bSide: String) -> [ArtSegment] {
            if a.x == b.x || a.y == b.y { return [.move(a), .line(b)] }
            if aSide == "left" || aSide == "right" {
                let mx = (a.x + b.x) / 2
                return [.move(a), .line(ArtPoint(mx, a.y)), .line(ArtPoint(mx, b.y)), .line(b)]
            }
            let my = (a.y + b.y) / 2
            return [.move(a), .line(ArtPoint(a.x, my)), .line(ArtPoint(b.x, my)), .line(b)]
        }

        static func bounds(_ ops: [ArtOp]) -> Box? {
            var b: Box?
            func add(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
                b = b.map { Box(minX: min($0.minX, x0), minY: min($0.minY, y0), maxX: max($0.maxX, x1), maxY: max($0.maxY, y1)) }
                    ?? Box(minX: x0, minY: y0, maxX: x1, maxY: y1)
            }
            for op in ops {
                switch op {
                case .dots: break
                case .rect(let x, let y, let w, let h, _, _, _, _, _, _): add(x, y, x + w, y + h)
                case .disc(let cx, let cy, let r, _, _, _): add(cx - r, cy - r, cx + r, cy + r)
                case .path(let segs, _, _, _, _):
                    for s in segs {
                        switch s {
                        case .move(let p), .line(let p): add(p.x, p.y, p.x, p.y)
                        case .curve(let p, let c1, let c2): for q in [p, c1, c2] { add(q.x, q.y, q.x, q.y) }
                        case .close: break
                        }
                    }
                case .text(let pt, _, let x, let y, let s, _): add(x, y - s, x + Double(pt.count) * s * 0.6, y)
                }
            }
            return b
        }

        static func moved(_ p: Piece, dx: Double, dy: Double) -> Piece {
            func m(_ q: ArtPoint) -> ArtPoint { ArtPoint(q.x + dx, q.y + dy) }
            let ops = p.ops.map { op -> ArtOp in
                switch op {
                case .dots: return .dots
                case .rect(let x, let y, let w, let h, let r, let f, let s, let lw, let d, let a):
                    return .rect(x: x + dx, y: y + dy, w: w, h: h, r: r, fill: f, stroke: s, lw: lw, dash: d, alpha: a)
                case .disc(let cx, let cy, let r, let f, let s, let lw): return .disc(cx: cx + dx, cy: cy + dy, r: r, fill: f, stroke: s, lw: lw)
                case .path(let segs, let f, let s, let lw, let d):
                    return .path(segs.map { seg in
                        switch seg {
                        case .move(let q): .move(m(q))
                        case .line(let q): .line(m(q))
                        case .curve(let q, let c1, let c2): .curve(to: m(q), c1: m(c1), c2: m(c2))
                        case .close: .close
                        }
                    }, fill: f, stroke: s, lw: lw, dash: d)
                case .text(let pt, let en, let x, let y, let s, let c): return .text(pt: pt, en: en, x: x + dx, y: y + dy, size: s, color: c)
                }
            }
            return Piece(ops: ops, names: p.names.mapValues { Box(minX: $0.minX + dx, minY: $0.minY + dy, maxX: $0.maxX + dx, maxY: $0.maxY + dy) })
        }
    }

    // MARK: arguments

    static func word(_ t: Token) -> String? { if case .word(let w) = t { w } else { nil } }

    /// A statement's arguments: positional values in order, then `key=value` options, bare colors and flags anywhere.
    struct Args {
        var pos: [Token] = [], opts: [String: String] = [:], colors: [ArtColor] = [], flags: Set<String> = []
        let line: Int

        init(_ tokens: [Token], line: Int) throws {
            self.line = line
            for t in tokens {
                guard case .word(let w) = t else { pos.append(t); continue }
                if let eq = w.firstIndex(of: "="), eq != w.startIndex {
                    let k = String(w[..<eq])
                    guard opts[k] == nil else { throw ArtError(line: line, message: "option \(k)= twice") }
                    opts[k] = String(w[w.index(after: eq)...])
                } else if let c = ArtColor(rawValue: w) { colors.append(c) }
                else if w == "close" { flags.insert(w) }
                else { pos.append(t) }
            }
        }

        func fail(_ m: String) -> ArtError { ArtError(line: line, message: m) }

        mutating func flag(_ f: String) -> Bool { flags.remove(f) != nil }

        /// A leading identifier that is not a number: the statement's name (for anchors).
        mutating func name() throws -> String? {
            guard case .word(let w)? = pos.first, Double(w) == nil, w.first?.isLetter == true else { return nil }
            guard w.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { throw fail("bad name \"\(w)\"") }
            pos.removeFirst(); return w
        }

        mutating func num() throws -> Double {
            guard !pos.isEmpty else { throw fail("missing a number") }
            guard case .word(let w) = pos.removeFirst(), let v = Double(w), v.isFinite, abs(v) <= ArtScript.maxCoord else {
                throw fail("expected a number within ±\(Int(ArtScript.maxCoord))")
            }
            return v
        }

        /// A size: a number in (0, maxCoord].
        mutating func len() throws -> Double {
            let v = try num(); guard v > 0 else { throw fail("a size must be positive") }; return v
        }

        mutating func string() throws -> String {
            guard case .string(let s)? = pos.first else { throw fail("expected a \"quoted\" text") }
            pos.removeFirst(); return s
        }

        @discardableResult mutating func skip(_ w: String) -> Bool {
            guard pos.first == .word(w) else { return false }
            pos.removeFirst(); return true
        }

        mutating func expect(_ w: String) throws { guard skip(w) else { throw fail("expected \"\(w)\"") } }

        mutating func color() throws -> ArtColor? {
            guard colors.count <= 1 else { throw fail("more than one color") }
            return colors.popLast()
        }

        mutating func colorOpt(_ k: String) throws -> ArtColor? {
            guard let v = opts.removeValue(forKey: k) else { return nil }
            guard let c = ArtColor(rawValue: v) else { throw fail("unknown color \"\(v)\" (\(ArtColor.allCases.map(\.rawValue).joined(separator: ", ")))") }
            return c
        }

        mutating func opt(_ k: String, _ d: Double) throws -> Double {
            guard let v = opts.removeValue(forKey: k) else { return d }
            guard let n = Double(v), n.isFinite, n >= 0, n <= ArtScript.maxCoord else { throw fail("\(k)= takes a number ≥ 0") }
            return n
        }

        mutating func dash() throws -> [Double] {
            guard let v = opts.removeValue(forKey: "dash") else { return [] }
            let d = v.split(separator: ",").map { Double($0) }
            guard !d.isEmpty, d.count <= 4, d.allSatisfy({ ($0 ?? 0) > 0 && $0! <= 100 }) else { throw fail("dash=a,b with positive lengths") }
            return d.map { $0! }
        }

        /// `x y` or `name.side`.
        mutating func point(_ names: [String: Box]) throws -> ArtPoint {
            if case .word(let w)? = pos.first, Double(w) == nil {
                pos.removeFirst(); return try Self.anchor(w, names, line).0
            }
            return ArtPoint(try num(), try num())
        }

        /// `name` (its side facing the other end is picked by `route`'s caller) or `name.side`.
        mutating func end(_ names: [String: Box]) throws -> (ArtPoint, String) {
            guard case .word(let w)? = pos.first, Double(w) == nil else { let p = try point(names); return (p, "point") }
            pos.removeFirst()
            if w.contains(".") { return try Self.anchor(w, names, line) }
            guard let b = names[w] else { throw fail("unknown name \"\(w)\"") }
            return (ArtPoint((b.minX + b.maxX) / 2, (b.minY + b.maxY) / 2), "name:" + w)
        }

        static func anchor(_ w: String, _ names: [String: Box], _ line: Int) throws -> (ArtPoint, String) {
            let p = w.split(separator: ".", omittingEmptySubsequences: false)
            guard p.count == 2 else { throw ArtError(line: line, message: "unexpected \"\(w)\"") }
            guard let b = names[String(p[0])] else { throw ArtError(line: line, message: "unknown name \"\(p[0])\"") }
            switch p[1] {
            case "left", "right", "top", "bottom": return Evaluator.side(b, String(p[1]))
            case "center": return (ArtPoint((b.minX + b.maxX) / 2, (b.minY + b.maxY) / 2), "center")
            default: throw ArtError(line: line, message: "anchor \"\(p[1])\" is not left, right, top, bottom or center")
            }
        }

        /// Runs of points split by `/`.
        mutating func runs(_ names: [String: Box]) throws -> [[ArtPoint]] {
            var out: [[ArtPoint]] = [[]]
            while let t = pos.first, t != .word("->") {
                if t == .word("/") { pos.removeFirst(); out.append([]); continue }
                out[out.count - 1].append(try point(names))
            }
            return out
        }

        func done() throws {
            if let k = opts.keys.sorted().first { throw fail("unknown option \(k)=") }
            if let f = flags.first { throw fail("\"\(f)\" does not apply here") }
            if !colors.isEmpty { throw fail("unexpected color \(colors[0].rawValue)") }
            if let t = pos.first {
                switch t {
                case .word(let w): throw fail(ArtColor(rawValue: w) == nil && Double(w) == nil && w.first?.isLetter == true
                                              ? "unknown word \"\(w)\"" : "too many values (\"\(w)\")")
                case .string(let s): throw fail("unexpected text \"\(s)\"")
                }
            }
        }
    }
}
