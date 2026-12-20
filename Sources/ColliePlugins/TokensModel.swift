import Foundation
import CollieCore
import CollieProtocol

/// Token cost visualizer: the Tokens panel's model over `tokens.list` / `tokens.report` (schema 1, the daemon's
/// `SessionSummary` / `SessionReport`; their doc says what each count is) and the app-only `tokens.clear` / `tokens.pause`.
/// Counts only, never money. Polls every 2 s while the panel is on screen, nothing while it is hidden.
@MainActor public final class TokensModel: ObservableObject {
    public struct Summary: Decodable, Equatable, Sendable, Identifiable {
        public let session: String, agent: String, model: String?
        public let first: Double, last: Double, turns: Int, relativeIndex: Double, usage: String
        public var id: String { session }
    }
    public struct Totals: Decodable, Equatable, Sendable {
        public var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
        public var sum: Int { input + output + cacheRead + cacheWrite }
    }
    public struct Heavy: Decodable, Equatable, Sendable { public let call: Int, turn: Int, index: Double }
    public struct Comparison: Decodable, Equatable, Sendable {
        public let baseSessions: Int, medianIndex: Double?, ratio: Double?, state: String
    }
    public struct Balance: Decodable, Equatable, Sendable {
        public let added: Int, cut: Int, avoided: Int, measuredNet: Int, withEstimate: Int, engineOff: Bool, rotations: Int
    }
    public struct Report: Decodable, Equatable, Sendable {
        public let schema: Int, session: String, agent: String, model: String?, turns: Int, totals: Totals, relativeIndex: Double
        public let window: Int, windowLimit: Int?, windowFraction: Double?
        public let heaviest: [Heavy], cacheMisses: [Int], bigToolOutputs: [Int]
        public let comparison: Comparison, balance: Balance?, usage: String
    }
    public enum Display: Equatable { case loading, empty, report(Report) }

    /// One number of Collie's balance: measured (solid) or estimated (hatched, always tagged "estimado").
    public struct Figure: Equatable, Sendable {
        public let label: String, value: Int, estimated: Bool
        public var tag: String { estimated ? tr("estimado", "estimated") : tr("medido", "measured") }
    }
    public struct Note: Equatable, Sendable { public let text: String, negative: Bool }
    public struct Missing: Equatable, Sendable { public let title: String, detail: String }
    /// A line of "O que pesou": `call` is the call's position in the session (0-based).
    public struct Weighed: Equatable, Sendable, Identifiable {
        public let kind: String, call: Int, detail: String, value: String?
        public var id: String { "\(kind)#\(call)" }
    }

    @Published public private(set) var sessions: [Summary] = []
    @Published public private(set) var selected: Report?
    @Published public private(set) var selectedSession: String?
    /// The capture switch as last set here. ponytail: the daemon has no read of it, so a fresh app shows "Pausar"
    /// until the user flips it; add `paused` to `tokens.list` if that confuses.
    @Published public private(set) var paused = false
    @Published public private(set) var error: String?
    @Published private var loaded = false

    /// Starts a repeating timer of `seconds` and returns its stop.
    public typealias Ticker = @MainActor (_ seconds: Double, _ tick: @escaping @MainActor () -> Void) -> (@MainActor () -> Void)
    public static let pollSeconds: Double = 2
    /// Below this many turns a negative balance is explained as a short session.
    static let shortSession = 30

    private let call: PanelHostContext.Call
    private let ticker: Ticker
    private var stopTicker: (@MainActor () -> Void)?
    /// The poll's refresh in flight (a tick while one runs is dropped).
    var inflight: Task<Void, Never>?

    public init(call: @escaping PanelHostContext.Call, ticker: @escaping Ticker = TokensModel.runLoopTicker) {
        self.call = call; self.ticker = ticker
    }

    public static let runLoopTicker: Ticker = { seconds, tick in
        // a poll interval is a time by nature: a repeating run-loop timer, invalidated on hide
        let t = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        return { t.invalidate() }
    }

    public var display: Display {
        if let selected { return .report(selected) }
        return loaded && sessions.isEmpty ? .empty : .loading
    }
    public var isPolling: Bool { stopTicker != nil }

    /// The panel came on screen (true) or left it (false).
    public func setVisible(_ on: Bool) {
        if on {
            guard stopTicker == nil else { return }
            stopTicker = ticker(Self.pollSeconds) { [weak self] in self?.poll() }
            poll()
        } else {
            stopTicker?(); stopTicker = nil
        }
    }

    private func poll() {
        guard stopTicker != nil, inflight == nil else { return }
        inflight = Task { await refresh(); inflight = nil }
    }

    /// The session list, then the picked session's report (the picked one while it is still listed, else the latest).
    public func refresh() async {
        guard let list: [Summary] = decode(await send("tokens.list", ["limit": .number(50)])) else { return }   // the error shows; not "empty"
        sessions = list
        let keep = selectedSession.flatMap { s in list.contains { $0.session == s } ? s : nil }
        await show(keep ?? list.first?.session)
    }

    public func select(_ session: String) async { await show(session) }

    public func clearHistory() async {
        guard await send("tokens.clear") != nil else { return }
        selectedSession = nil; selected = nil
        await refresh()
    }

    public func setPaused(_ on: Bool) async {
        guard case .object(let o)? = await send("tokens.pause", ["on": .string(on ? "on" : "off")]), case .bool(let p)? = o["paused"] else { return }
        paused = p
    }

    private func show(_ session: String?) async {
        if session != selectedSession { selected = nil }
        selectedSession = session
        defer { loaded = true }
        guard let session else { selected = nil; return }
        guard let r: Report = decode(await send("tokens.report", ["session": .string(session)])), selectedSession == session else { return }
        selected = r
    }

    func send(_ command: String, _ args: [String: JSONValue] = [:]) async -> JSONValue? {
        do { let v = try await call(command, args); error = nil; return v }
        catch { self.error = error.message; return nil }
    }
    func decode<T: Decodable>(_ v: JSONValue?) -> T? {
        guard let v, let data = try? JSONEncoder().encode(v) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: texts (all through `tr`; counts only)

    public static var emptyTitle: String { tr("sem turnos ainda", "no turns yet") }
    public static var emptyDetail: String { tr("A primeira linha aparece quando o agente terminar o primeiro turno.", "The first row shows up when the agent finishes its first turn.") }

    /// Collie's balance: rows (injected and cut measured, avoided estimated) and totals (measured only, with the
    /// estimate). None when Collie wrote no line in the session or ran without its context layer: a sentence, not 0.
    public static func balanceFigures(_ r: Report) -> (rows: [Figure], totals: [Figure]) {
        guard let b = r.balance, !b.engineOff else { return ([], []) }
        return ([Figure(label: tr("injetado", "injected"), value: b.added, estimated: false),
                 Figure(label: tr("cortado", "cut"), value: b.cut, estimated: false),
                 Figure(label: tr("evitado pela rotação", "avoided by rotation"), value: b.avoided, estimated: true)],
                [Figure(label: tr("só o medido", "measured only"), value: b.measuredNet, estimated: false),
                 Figure(label: tr("com o estimado", "with the estimate"), value: b.withEstimate, estimated: true)])
    }

    /// The plain sentence under the balance. A negative balance keeps its sign and says why (owner's decision).
    public static func balanceNote(_ r: Report) -> Note {
        guard let b = r.balance else {
            return Note(text: tr("Ainda nenhuma linha do Collie nesta sessão: nada para somar.", "No Collie line in this session yet: nothing to add up."), negative: false)
        }
        if b.engineOff {
            return Note(text: tr("Collie sem camada de contexto (COLLIE_CONTEXT=off): não há o que injetar nem cortar.", "Collie without its context layer (COLLIE_CONTEXT=off): nothing to inject or cut."), negative: false)
        }
        if b.measuredNet < 0 {
            return Note(text: r.turns < shortSession
                        ? tr("Sessão curta: o Collie injetou mais do que cortou. Costuma se pagar em sessões longas.", "Short session: Collie injected more than it cut. It usually pays off in long sessions.")
                        : tr("Nesta sessão o Collie injetou mais do que cortou: houve pouca saída longa para embrulhar.", "In this session Collie injected more than it cut: there was little long output to wrap."),
                        negative: true)
        }
        if b.measuredNet == 0 { return Note(text: tr("O Collie cortou o mesmo que injetou.", "Collie cut as much as it injected."), negative: false) }
        return Note(text: b.rotations > 0
                    ? tr("O Collie cortou bem mais do que injetou, e as rotações seguraram a janela.", "Collie cut far more than it injected, and rotations kept the window in check.")
                    : tr("O Collie cortou mais do que injetou.", "Collie cut more than it injected."), negative: false)
    }

    /// The agent wrote no usage of its own (Codex, Cursor): what the cards show instead.
    public static func usageNote(_ r: Report) -> Missing? {
        guard r.usage != "real" else { return nil }
        return Missing(title: tr("sem dados de uso do agente", "no usage data from the agent"),
                       detail: tr("O \(r.agent) não grava uso por mensagem. Aqui ficam só os números do próprio Collie.", "\(r.agent) does not record usage per message. Only Collie's own numbers here."))
    }

    /// "O que pesou": the heaviest calls, the cache misses after a pause, the big tool outputs.
    public static func weighed(_ r: Report) -> [Weighed] {
        r.heaviest.map { h in Weighed(kind: tr("chamada pesada", "heavy call"), call: h.call,
                                      detail: tr("turno \(h.turn): muita saída ou cache escrito", "turn \(h.turn): a lot of output or cache write"), value: tokens(Int(h.index.rounded()))) }
            + r.cacheMisses.map { c in Weighed(kind: tr("cache perdido", "cache miss"), call: c,
                                               detail: tr("pausa longa antes: o cache expirou e a janela foi escrita de novo", "long pause before: the cache expired and the window was written again"), value: nil) }
            + r.bigToolOutputs.map { c in Weighed(kind: tr("saída de ferramenta grande", "big tool output"), call: c,
                                                  detail: tr("mais de 8 mil tokens de saída de ferramenta", "over 8k tokens of tool output"), value: nil) }
    }

    /// The session against the user's own median, or why there is no baseline yet.
    public static func comparisonLine(_ r: Report) -> (headline: String, detail: String) {
        let c = r.comparison
        guard c.state == "ok", let ratio = c.ratio else {
            return (tr("sem base ainda (precisa de 5 sessões)", "no baseline yet (needs 5 sessions)"),
                    tr("\(c.baseSessions) de 5 sessões de \(r.agent) com este modelo. A comparação aparece na quinta.", "\(c.baseSessions) of 5 \(r.agent) sessions with this model. The comparison shows up on the fifth."))
        }
        let side = ratio > 1.1 ? tr("acima da mediana", "above the median") : ratio < 0.9 ? tr("abaixo da mediana", "below the median") : tr("perto da mediana", "near the median")
        return (tr("\(times(ratio)) a sua mediana, \(side)", "\(times(ratio)) your median, \(side)"),
                tr("índice total contra a mediana de \(c.baseSessions) sessões de \(r.agent) com este modelo", "total index against the median of \(c.baseSessions) \(r.agent) sessions with this model"))
    }

    // MARK: numbers

    public static func tokens(_ t: Int) -> String { MemoryPanelModel.tokens(t) }
    /// "+3 mil", "−1 mil", "0".
    public static func signed(_ t: Int) -> String { (t > 0 ? "+" : t < 0 ? "−" : "") + tokens(abs(t)) }
    static func times(_ x: Double) -> String { x.formatted(.number.precision(.fractionLength(1)).locale(MemoryPanelModel.ptBR)) + "×" }
    static func percent(_ x: Double) -> String { MemoryPanelModel.percent(x) }
}
