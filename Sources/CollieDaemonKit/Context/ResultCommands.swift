import Foundation
import CollieCore
import CollieProtocol

/// `result.get` / `result.put` (C1). A result belongs to the paddock that stored it: the paddock always comes from the
/// calling terminal, never from an argument. Pasture terminals and the app have no paddock: `get` says "not found" (the
/// same words as an unknown or foreign ref, so nothing leaks), `put` refuses.
extension CommandRouter {
    static let resultLinesMax = 400

    func resultCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let caller = try await principal(r, peer: peer)   // nil = admin
        let store = ResultStore(root: config.paths.root)
        let notFound = ProtocolError(code: .invalidArgs, message: tr("resultado não encontrado", "result not found"))
        switch r.command {
        case "result.get":
            guard let paddock = caller?.paddockId else { throw notFound }
            let layer = str(r, "layer") ?? "summary"
            guard ["index", "summary", "full"].contains(layer) else {
                throw ProtocolError(code: .invalidArgs, message: tr("--layer: index, summary ou full", "--layer: index, summary or full"))
            }
            let range = try str(r, "lines").map { try Self.parseLines($0) }
            let bytes = try str(r, "bytes").map { try Self.parseBytes($0) }
            if range != nil || bytes != nil, layer != "full" {
                throw ProtocolError(code: .invalidArgs, message: tr("--lines e --bytes só valem com --layer full", "--lines and --bytes only go with --layer full"))
            }
            if range != nil, bytes != nil { throw ProtocolError(code: .invalidArgs, message: tr("--lines ou --bytes, não os dois", "--lines or --bytes, not both")) }
            switch store.get(try need(r, "id"), paddock: paddock, caller: caller?.id) {
            case .notFound: throw notFound
            case .expired: return .object(["output": .string("expired")])
            case .found(let res):
                let out: String
                switch layer {
                case "index": out = Self.indexLayer(res.full, index: res.index)
                case "summary": out = res.summary
                default: out = bytes.map { Self.bytePage(res.full, $0) } ?? Self.fullLayer(res.full, range, tail: OutputLayers.tailSources.contains(res.source))
                }
                if let me = caller {   // P1: a read back of a wrap (`memory stats` pairs it with the wrap by ref)
                    ContextMetrics.record(ContextMetrics.entry(channel: "commandOutput", where: layer, source: "result.get", agent: Self.agentName(me),
                                                               model: me.model, paddock: ws.paddocks.first { $0.id == paddock }?.name,
                                                               textIn: out, textOut: out, wrapped: false, budgetOn: config.contextEngine, ref: res.ref.id),
                                          root: config.paths.root)
                }
                return .object(["output": .string(out)])
            }
        case "result.put":
            guard let me = caller, let paddock = me.paddockId else {
                throw ProtocolError(code: .invalidArgs, message: tr("result.put: só um terminal de cercado", "result.put: only a paddock terminal"))
            }
            guard config.contextEngine else { return .object(["disabled": .bool(true)]) }   // D9: the daemon's brake, no project key
            let text = try need(r, "text")
            store.sweepAll(known: Set(ws.paddocks.map(\.id)))
            let room = ContextBudget.bytes(.commandOutput) - OutputLayers.footer(ref: ResultRef(id: "r-00000000")).utf8.count - 1
            let res = try store.put(text: text, source: str(r, "source") ?? "unknown", paddock: paddock, summaryBytes: max(0, room))
            let footer = OutputLayers.footer(ref: res.ref)
            ContextMetrics.record(ContextMetrics.entry(channel: "commandOutput", where: "output", source: res.source, agent: Self.agentName(me),
                                                       model: me.model, paddock: ws.paddocks.first { $0.id == paddock }?.name,
                                                       textIn: text, textOut: res.summary + "\n" + footer, wrapped: true, budgetOn: true, ref: res.ref.id),
                                  root: config.paths.root)
            return .object(["ref": .string(res.ref.id), "footer": .string(footer), "summary": .string(res.summary)])
        default:
            throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    /// `a:b`, 1-based and inclusive, a ≤ b, at most `resultLinesMax` lines.
    static func parseLines(_ s: String) throws(ProtocolError) -> ClosedRange<Int> {
        let bad = ProtocolError(code: .invalidArgs, message: tr("--lines a:b (a ≤ b, a partir de 1, até \(resultLinesMax) linhas)", "--lines a:b (a ≤ b, from 1, at most \(resultLinesMax) lines)"))
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2, let a = Int(p[0]), let b = Int(p[1]), a >= 1, b >= a, b - a < resultLinesMax else { throw bad }
        return a...b
    }

    /// P2: the most bytes one `--bytes a:b` call returns (the page and its footer stay inside the `commandOutput` budget).
    static var resultBytesMax: Int { ContextBudget.bytes(.commandOutput) - 120 }

    /// `a:b`, 1-based and inclusive byte offsets into the full layer, a ≤ b, at most `resultBytesMax` bytes.
    static func parseBytes(_ s: String) throws(ProtocolError) -> ClosedRange<Int> {
        let bad = ProtocolError(code: .invalidArgs, message: tr("--bytes a:b (a ≤ b, a partir de 1, até \(resultBytesMax) bytes)", "--bytes a:b (a ≤ b, from 1, at most \(resultBytesMax) bytes)"))
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2, let a = Int(p[0]), let b = Int(p[1]), a >= 1, b >= a, b - a < resultBytesMax else { throw bad }
        return a...b
    }

    /// D9 residual: each index entry as `[a:b] entry`, `a:b` its line's 1-based inclusive UTF-8 bytes in the full layer, ready
    /// for `--bytes a:b` (a line past `resultBytesMax` gives its first page; the page's footer names the next). Entries are
    /// matched to lines in order, the way `OutputLayers` built them (trimmed, cut), so an old result gets offsets too; an entry
    /// with no line left (never, unless the file was edited) stays bare.
    static func indexLayer(_ full: String, index: [String]) -> String {
        var lines: [(text: String, start: Int, bytes: Int)] = [], at = 1
        for l in full.split(separator: "\n", omittingEmptySubsequences: false) {
            lines.append((String(l), at, l.utf8.count)); at += l.utf8.count + 1
        }
        var i = 0
        return index.map { e in
            while i < lines.count {
                let l = lines[i]; i += 1
                let t = ContextBudget.cut(l.text.trimmingCharacters(in: .whitespaces), maxBytes: OutputLayers.indexMaxLineBytes)
                if t == e { return "[\(l.start):\(l.start + min(l.bytes, resultBytesMax) - 1)] \(e)" }
            }
            return e
        }.joined(separator: "\n")
    }

    /// P2: bytes `r` of the full layer and a footer with the total and the next call. A page holds the characters whose
    /// first byte is in `r`, so consecutive pages put together give back every byte, even of a single huge line.
    static func bytePage(_ full: String, _ r: ClosedRange<Int>) -> String {
        let u = Array(full.utf8), total = u.count
        guard r.lowerBound <= total else { return tr("(o resultado tem \(total) bytes)", "(the result has \(total) bytes)") }
        func start(_ i: Int) -> Int { var i = i; while i < total, u[i] & 0xC0 == 0x80 { i += 1 }; return i }
        let a = start(r.lowerBound - 1), b = start(min(r.upperBound, total))
        let foot = b < total
            ? tr("… bytes \(a + 1)-\(b) de \(total); siga com --bytes \(b + 1):\(b + resultBytesMax)", "… bytes \(a + 1)-\(b) of \(total); next: --bytes \(b + 1):\(b + resultBytesMax)")
            : tr("… bytes \(a + 1)-\(b) de \(total), o fim", "… bytes \(a + 1)-\(b) of \(total), the end")
        return String(decoding: u[a..<b], as: UTF8.self) + "\n" + foot
    }

    /// The full layer: all of it when it fits the `commandOutput` budget, else the head that fits (`tail`: the end, R1)
    /// and how to ask for more; with a range, just those lines, never more than the budget in bytes (R2).
    static func fullLayer(_ full: String, _ range: ClosedRange<Int>?, tail: Bool = false) -> String {
        let lines = full.split(separator: "\n", omittingEmptySubsequences: false)
        let cap = ContextBudget.bytes(.commandOutput)
        if let range {
            guard range.lowerBound <= lines.count else { return tr("(o resultado tem \(lines.count) linhas)", "(the result has \(lines.count) lines)") }
            let got = lines[(range.lowerBound - 1)..<min(range.upperBound, lines.count)].joined(separator: "\n")
            guard got.utf8.count > cap else { return got }
            // P2: where the cut fell, as a byte offset, so a line longer than the cap is still reachable
            let before = lines[..<(range.lowerBound - 1)].reduce(0) { $0 + $1.utf8.count + 1 }
            let kept = ContextBudget.cut(got, maxBytes: max(0, cap - 160)), next = before + kept.utf8.count + 1
            return kept + "\n" + tr("… cortado; o resto: --bytes \(next):\(next + resultBytesMax - 1) (de \(full.utf8.count) bytes), ou menos linhas",
                                    "… cut; the rest: --bytes \(next):\(next + resultBytesMax - 1) (of \(full.utf8.count) bytes), or fewer lines")
        }
        guard ContextBudget.tokens(full) > ContextBudget.limit(.commandOutput) else { return full }
        // P2: a line longer than the cap can only be paged by bytes; the note says so
        let long = lines.contains { $0.utf8.count + 200 > cap }, total = full.utf8.count
        let note = long
            ? tr("… \(lines.count) linhas, \(total) bytes; uma linha passa do limite: use --bytes a:b (até \(resultBytesMax) por chamada)",
                 "… \(lines.count) lines in all, \(total) bytes; a line is over the cap: use --bytes a:b (up to \(resultBytesMax) per call)")
            : tr("… tem \(lines.count) linhas, \(total) bytes; use --lines a:b (até \(resultLinesMax) por chamada) ou --bytes a:b",
                 "… \(lines.count) lines in all, \(total) bytes; use --lines a:b (up to \(resultLinesMax) per call) or --bytes a:b")
        var kept: [Substring] = []; var used = note.utf8.count + 1
        for l in (tail ? Array(lines.reversed()) : lines) where kept.count < resultLinesMax {
            if used + l.utf8.count + 1 > cap { break }
            kept.append(l); used += l.utf8.count + 1
        }
        let room = max(0, cap - note.utf8.count - 1)
        if tail {
            if kept.isEmpty, let l = lines.last { kept = [Substring(OutputLayers.tailCut(String(l), maxBytes: room))] }
            return ([note] + kept.reversed().map(String.init)).joined(separator: "\n")
        }
        if kept.isEmpty, let l = lines.first { kept = [Substring(ContextBudget.cut(String(l), maxBytes: room))] }
        return (kept.map(String.init) + [note]).joined(separator: "\n")
    }
}
