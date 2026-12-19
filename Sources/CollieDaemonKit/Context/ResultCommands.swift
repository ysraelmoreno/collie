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
            if range != nil, layer != "full" { throw ProtocolError(code: .invalidArgs, message: tr("--lines só vale com --layer full", "--lines only goes with --layer full")) }
            switch store.get(try need(r, "id"), paddock: paddock, caller: caller?.id) {
            case .notFound: throw notFound
            case .expired: return .object(["output": .string("expired")])
            case .found(let res):
                switch layer {
                case "index": return .object(["output": .string(res.index.joined(separator: "\n"))])
                case "summary": return .object(["output": .string(res.summary)])
                default: return .object(["output": .string(Self.fullLayer(res.full, range, tail: OutputLayers.tailSources.contains(res.source)))])
                }
            }
        case "result.put":
            guard let me = caller, let paddock = me.paddockId else {
                throw ProtocolError(code: .invalidArgs, message: tr("result.put: só um terminal de cercado", "result.put: only a paddock terminal"))
            }
            guard ContextEngine.enabled else { return .object(["disabled": .bool(true)]) }   // D9: the daemon's brake, no project key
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

    /// The full layer: all of it when it fits the `commandOutput` budget, else the head that fits (`tail`: the end, R1)
    /// and how to ask for more; with a range, just those lines, never more than the budget in bytes (R2).
    static func fullLayer(_ full: String, _ range: ClosedRange<Int>?, tail: Bool = false) -> String {
        let lines = full.split(separator: "\n", omittingEmptySubsequences: false)
        let cap = ContextBudget.bytes(.commandOutput)
        if let range {
            guard range.lowerBound <= lines.count else { return tr("(o resultado tem \(lines.count) linhas)", "(the result has \(lines.count) lines)") }
            let got = lines[(range.lowerBound - 1)..<min(range.upperBound, lines.count)].joined(separator: "\n")
            guard got.utf8.count > cap else { return got }
            let note = tr("… cortado; peça menos linhas com --lines a:b", "… cut; ask fewer lines with --lines a:b")
            return ContextBudget.cut(got, maxBytes: max(0, cap - note.utf8.count - 1)) + "\n" + note
        }
        guard ContextBudget.tokens(full) > ContextBudget.limit(.commandOutput) else { return full }
        let note = tr("… tem \(lines.count) linhas; use --lines a:b (até \(resultLinesMax) por chamada)", "… \(lines.count) lines in all; use --lines a:b (up to \(resultLinesMax) per call)")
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
