import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins
@testable import CollieDaemonKit

private let t0: Double = 1_797_760_800   // 2026-12-20T10:00:00Z
private let opus = "claude-opus-5-5"

private func call(_ session: String, at: Double = t0, agent: String = "claude", model: String? = opus, turn: Int = 1,
                  input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, src: String = "transcript") -> LedgerEntry {
    LedgerEntry(at: at, session: session, agent: agent, model: model, paddock: "0f0f0f0f", turn: turn, input: input, output: output,
                cacheRead: cacheRead, cacheWrite: cacheWrite, window: input + cacheRead + cacheWrite, toolOut: 0, src: src, sidechain: false)
}
private func line(_ tokensOut: Int, tokensIn: Int? = nil, wrapped: Bool = false, at: Double = t0) -> ContextMetrics.Entry {
    ContextMetrics.Entry(at: at, channel: "memory", where: wrapped ? "output" : "start", source: "hook", agent: "claude", model: nil,
                         paddock: "0f0f0f0f", bytesIn: 0, bytesOut: 0, tokensIn: tokensIn ?? tokensOut, tokensOut: tokensOut,
                         wrapped: wrapped, budgetOn: true, ref: nil)
}
/// The daemon's own value as `tokens.*` sends it.
private func json(_ v: some Encodable) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v)) }

private func report(_ session: String = "aaaa0001", agent: String = "claude", model: String? = opus, turns: Int = 40,
                    usage: String = "real", balance: TokenBalance?, state: String = "sem-base") -> SessionReport {
    SessionReport(session: session, agent: agent, model: model, turns: turns, totals: Totals(input: 100, output: 10, cacheRead: 1_000, cacheWrite: 200),
                  relativeIndex: 500, window: 50_000, windowLimit: usage == "real" ? 200_000 : nil, windowFraction: usage == "real" ? 0.25 : nil,
                  heaviest: [Heavy(call: 2, turn: 1, index: 300)], cacheMisses: [3], bigToolOutputs: [],
                  comparison: Comparison(baseSessions: 2, medianIndex: nil, ratio: nil, state: state), balance: balance, usage: usage)
}
private func summary(_ session: String, last: Double = t0) -> SessionSummary {
    SessionSummary(session: session, agent: "claude", model: opus, first: t0 - 60, last: last, turns: 3, relativeIndex: 500, usage: "real")
}

/// The fake daemon: answers `tokens.*` and records each call (command and args), in order.
@MainActor private final class FakeDaemon {
    var list: JSONValue = .array([])
    var reports: [String: JSONValue] = [:]
    var log: [(String, [String: JSONValue])] = []
    func count(_ c: String) -> Int { log.filter { $0.0 == c }.count }
    func answer(_ c: String, _ a: [String: JSONValue]) throws(ProtocolError) -> JSONValue {
        log.append((c, a))
        switch c {
        case "tokens.list": return list
        case "tokens.report":
            guard case .string(let s)? = a["session"], let r = reports[s] else { throw ProtocolError(code: .notFound, message: "no session") }
            return r
        case "tokens.clear": list = .array([]); reports = [:]; return .object(["cleared": .bool(true)])
        case "tokens.pause": return .object(["paused": .bool(a["on"] == .string("on"))])
        default: throw ProtocolError(code: .notFound, message: c)
        }
    }
}
/// A ticker the test drives: `tick` fires one poll, `stopped` counts the stops.
@MainActor private final class FakeTicker {
    var tick: (@MainActor () -> Void)?
    var stopped = 0
    var every: Double?
    func start(_ seconds: Double, _ t: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        every = seconds; tick = t
        return { [weak self] in self?.stopped += 1 }
    }
}
@MainActor private func model(_ d: FakeDaemon, _ tk: FakeTicker = FakeTicker()) -> TokensModel {
    TokensModel(call: { c, a throws(ProtocolError) in
        let r = await MainActor.run { Result<JSONValue, ProtocolError>(catching: { () throws(ProtocolError) -> JSONValue in try d.answer(c, a) }) }
        return try r.get()
    }, ticker: { seconds, tick in tk.start(seconds, tick) })
}

/// Token cost visualizer, Task 7: the panel's model (decoded `tokens.report` / `tokens.list`, polling, states, texts).
@MainActor @Suite(.pt) struct TokensModelTests {
    @Test func decodesReportV1() async throws {
        let ledger = [call("aaaa0001", at: t0, input: 1_000, output: 100, cacheRead: 5_000, cacheWrite: 2_000),
                      call("aaaa0001", at: t0 + 60, turn: 2, input: 10, output: 50, cacheRead: 8_000)]
        let context = [line(400, at: t0 - 10), line(100, tokensIn: 3_000, wrapped: true, at: t0 + 30)]
        let r = try #require(TokenReportMath.make(session: "aaaa0001", ledger: ledger, context: context, events: [], now: Date(timeIntervalSince1970: t0)))
        let d = FakeDaemon()
        d.list = try json(TokenReportMath.list(ledger: ledger)); d.reports["aaaa0001"] = try json(r)
        let m = model(d)
        await m.refresh()
        let got = try #require(m.selected)
        #expect(got.schema == 1 && got.session == "aaaa0001" && got.agent == "claude" && got.model == opus)
        #expect(got.totals == .init(input: 1_010, output: 150, cacheRead: 13_000, cacheWrite: 2_000))
        #expect(got.window == r.window && got.windowLimit == 200_000 && got.windowFraction == r.windowFraction)
        #expect(got.heaviest.map(\.call) == r.heaviest.map(\.call) && got.cacheMisses == r.cacheMisses)
        #expect(got.comparison.state == "sem-base" && got.comparison.ratio == nil)
        let b = try #require(got.balance)
        #expect(b.added == 400 && b.cut == 2_900 && b.measuredNet == 2_500 && b.avoided == 0 && !b.engineOff)
        #expect(m.sessions.map(\.session) == ["aaaa0001"] && m.sessions[0].turns == 2)
        #expect(m.display == .report(got))
    }

    @Test func emptySessionShowsEmptyState() async throws {
        let d = FakeDaemon()
        let m = model(d)
        #expect(m.display == .loading)   // nothing asked yet: not an empty ledger
        await m.refresh()
        #expect(m.display == .empty && d.count("tokens.report") == 0)
        #expect(TokensModel.emptyTitle == "sem turnos ainda")
        // a session with no Collie line: no balance figures (never zeros that read as "free"), a plain sentence instead
        let r = try json(report(balance: nil))
        d.list = try json([summary("aaaa0001")]); d.reports["aaaa0001"] = r
        await m.refresh()
        let got = try #require(m.selected)
        #expect(TokensModel.balanceFigures(got).rows.isEmpty)
        #expect(TokensModel.balanceNote(got).text.contains("nenhuma linha do Collie"))
    }

    @Test func negativeBalanceKeepsItsSignAndExplains() async throws {
        let d = FakeDaemon()
        d.list = try json([summary("aaaa0001"), summary("bbbb0002", last: t0 - 600)])
        d.reports["aaaa0001"] = try json(report("aaaa0001", turns: 6, balance: TokenBalance(added: 3_000, cut: 1_800, avoided: 0, measuredNet: -1_200,
                                                                                       withEstimate: -1_200, engineOff: false, rotations: 0)))
        d.reports["bbbb0002"] = try json(report("bbbb0002", turns: 200, balance: TokenBalance(added: 3_000, cut: 1_800, avoided: 0, measuredNet: -1_200,
                                                                                         withEstimate: -1_200, engineOff: false, rotations: 0)))
        let m = model(d)
        await m.refresh()
        let short = try #require(m.selected)
        let net = try #require(TokensModel.balanceFigures(short).totals.first)
        #expect(net.value == -1_200 && TokensModel.signed(net.value) == "−1 mil")
        let note = TokensModel.balanceNote(short)
        #expect(note.negative && note.text == "Sessão curta: o Collie injetou mais do que cortou. Costuma se pagar em sessões longas.")
        await m.select("bbbb0002")
        let long = try #require(m.selected)
        #expect(TokensModel.balanceNote(long).negative && !TokensModel.balanceNote(long).text.contains("Sessão curta"))
        // positive and engine off say so, neither is a 0
        let pos = report(balance: TokenBalance(added: 100, cut: 900, avoided: 0, measuredNet: 800, withEstimate: 800, engineOff: false, rotations: 0))
        let decoded: TokensModel.Report = try #require(m.decode(try json(pos)))
        #expect(!TokensModel.balanceNote(decoded).negative && TokensModel.balanceNote(decoded).text == "O Collie cortou mais do que injetou.")
        let off = report(balance: TokenBalance(added: 0, cut: 0, avoided: 0, measuredNet: 0, withEstimate: 0, engineOff: true, rotations: 0))
        let offR: TokensModel.Report = try #require(m.decode(try json(off)))
        #expect(TokensModel.balanceNote(offR).text.hasPrefix("Collie sem camada de contexto"))
        #expect(TokensModel.balanceFigures(offR).rows.isEmpty)
    }

    @Test func estimatedValuesAreTagged() async throws {
        let b = TokenBalance(added: 1_000, cut: 4_000, avoided: 9_000, measuredNet: 3_000, withEstimate: 12_000, engineOff: false, rotations: 1)
        let m = model(FakeDaemon())
        let r: TokensModel.Report = try #require(m.decode(try json(report(balance: b))))
        let f = TokensModel.balanceFigures(r)
        #expect(f.rows.map(\.value) == [1_000, 4_000, 9_000] && f.totals.map(\.value) == [3_000, 12_000])
        for x in f.rows + f.totals {
            #expect(x.tag == (x.estimated ? "estimado" : "medido"), "\(x.label)")
        }
        #expect(f.rows.filter(\.estimated).map(\.value) == [9_000] && f.totals.filter(\.estimated).map(\.value) == [12_000])
        L10n.$override.withValue(.en) { #expect(f.rows[2].estimated && TokensModel.Figure(label: "", value: 0, estimated: true).tag == "estimated") }
    }

    @Test func codexSessionShowsNoUsageLabel() async throws {
        let m = model(FakeDaemon())
        let codex: TokensModel.Report = try #require(m.decode(try json(report(agent: "codex", model: nil, usage: "sem-dados", balance: nil))))
        let note = try #require(TokensModel.usageNote(codex))
        #expect(note.title == "sem dados de uso do agente" && note.detail.contains("codex"))
        #expect(codex.windowLimit == nil && codex.windowFraction == nil)   // decoded from null, not a missing key
        let claude: TokensModel.Report = try #require(m.decode(try json(report(balance: nil))))
        #expect(TokensModel.usageNote(claude) == nil)
    }

    @Test func pollingStopsWhenHidden() async throws {
        let d = FakeDaemon(), tk = FakeTicker()
        d.list = try json([summary("aaaa0001")]); d.reports["aaaa0001"] = try json(report(balance: nil))
        let m = model(d, tk)
        m.setVisible(true)
        #expect(m.isPolling && tk.every == 2)
        await m.inflight?.value   // shown: one refresh at once
        #expect(d.count("tokens.list") == 1)
        tk.tick?(); await m.inflight?.value
        #expect(d.count("tokens.list") == 2 && m.inflight == nil)
        m.setVisible(true)   // shown again while shown: no second ticker, no extra refresh
        #expect(tk.stopped == 0 && m.inflight == nil)
        m.setVisible(false)
        #expect(!m.isPolling && tk.stopped == 1)
        tk.tick?()   // a late tick of the stopped timer
        #expect(m.inflight == nil)
        #expect(d.count("tokens.list") == 2)
    }

    @Test func selectionSurvivesRefresh() async throws {
        let d = FakeDaemon()
        d.list = try json([summary("aaaa0001"), summary("bbbb0002", last: t0 - 600)])
        d.reports["aaaa0001"] = try json(report("aaaa0001", balance: nil)); d.reports["bbbb0002"] = try json(report("bbbb0002", balance: nil))
        let m = model(d)
        await m.refresh()
        #expect(m.selectedSession == "aaaa0001")   // none picked: the most recent
        await m.select("bbbb0002")
        await m.refresh()
        #expect(m.selectedSession == "bbbb0002" && m.selected?.session == "bbbb0002")
        #expect(d.log.last.map { $0.0 == "tokens.report" && $0.1["session"] == .string("bbbb0002") } == true)
        // the picked session left the ledger (cleared): back to the most recent, no error
        d.list = try json([summary("aaaa0001")])
        await m.refresh()
        #expect(m.selectedSession == "aaaa0001" && m.error == nil)
        await m.clearHistory()
        #expect(m.display == .empty && m.selectedSession == nil && d.count("tokens.clear") == 1)
        await m.setPaused(true)
        #expect(m.paused && d.log.last.map { $0.1["on"] == .string("on") } == true)
    }

    /// Every literal of the panel's two files: no money word anywhere; and the view shows no text outside `tr` (only
    /// `Text(verbatim:)` for numbers and ids).
    @Test func noMoneyInAnyString() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ColliePlugins")
        let files = try ["TokensModel.swift", "TokensPanel.swift"].map { f in try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) }
        let literal = /"((?:[^"\\\n]|\\.)*)"/
        let strings = files.flatMap { s in s.matches(of: literal).map { String($0.1) } }
        let money = ["price", "preço", "preco", "$", "usd", "currency", "moeda", "dinheiro", "custo em dinheiro", "dollar", "dólar"]
        for s in strings {
            for w in money { #expect(!s.lowercased().contains(w), "\(w) in \"\(s)\"") }
        }
        let trCalls = files.joined().matches(of: /tr\("/).count
        #expect(trCalls >= 40, "the scan found \(trCalls) tr calls")
        #expect(!files[1].contains("Text(\""), "a Text with a literal skips tr")
    }
}
