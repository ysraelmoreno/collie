import Foundation
import CollieCore

/// "Novidades do Collie": one sheet per update with highlights (docs/pages/whatsnew). The table of updates, the pure rule
/// that decides which one opens at launch, and the ids already shown in `UserDefaults` (`whatsnew.seen`). No UI here;
/// `WhatsNewView` draws it. An update with no entry below (fixes only) opens nothing.
enum WhatsNew {
    enum Kind: Sendable { case new, changed
        var title: String {
            switch self {
            case .new: tr("Novo", "New")
            case .changed: tr("Mudou", "Changed")
            }
        }
    }

    struct Highlight: Identifiable, Equatable, Sendable {
        let id: String
        let kind: Kind
        let title: String
        let body: String
        /// Shortcut, menu or command that reaches it (as the tour's "Como chamar").
        var how: String? = nil
        /// The illustration; with none, `symbol` (an SF Symbol) is drawn large in the art column.
        var art: FeatureTour.Art? = nil
        var symbol: String? = nil
        /// The button; it reuses the tour's actions (`ContentView.runTourAction`).
        var shortcut: FeatureTour.Shortcut? = nil
    }

    struct Update: Identifiable, Equatable, Sendable {
        /// The app version it ships in (`CFBundleShortVersionString`).
        let version: String
        /// Release day, as calendar components (no clock: the table is data).
        let date: DateComponents
        let highlights: [Highlight]
        var id: String { version }
        /// The release's notes on GitHub (the tag's page carries the CHANGELOG section).
        var changelogURL: URL { URL(string: "https://github.com/ysraelmoreno/collie/releases/tag/v\(version)")! }
        var dateText: String {
            guard let d = Calendar(identifier: .gregorian).date(from: date) else { return "" }
            return d.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(Locale(identifier: tr("pt_BR", "en_US"))))
        }
    }

    /// Newest first. Copy through `tr(pt, en)`; read on every access so a language switch applies.
    static var updates: [Update] { [
        Update(version: "1.5.0", date: DateComponents(year: 2026, month: 12, day: 19), highlights: [
            Highlight(id: "factory", kind: .new, title: tr("Fábrica de software", "Software factory"),
                      body: tr("Um fluxo de agentes num arquivo YAML: raias, passos, checks, um juiz isolado e a sua aprovação antes do land. Ele puxa itens do GitHub, de um comando, de um MCP ou de uma pasta.",
                               "A flow of agents in a YAML file: lanes, steps, checks, an isolated judge and your approval before land. It pulls items from GitHub, a command, an MCP server or a folder."),
                      how: tr("⌘K Fábrica de software…", "⌘K Software factory…"), art: .factory,
                      shortcut: FeatureTour.Shortcut(label: tr("Abrir a paleta", "Open the palette"), action: .openPalette)),
            Highlight(id: "triage", kind: .new, title: tr("Triagem na entrada", "Triage on intake"),
                      body: tr("Ao pegar um item, a fábrica troca os rótulos dele e, se você quiser, um agente de triagem escolhe a raia. Rota fora do que você permitiu não é aplicada: vira um cartão para você.",
                               "When it takes an item, the factory swaps its labels and, if you want, a triage agent picks the lane. A route outside what you allowed is not applied: it becomes a card for you."),
                      how: tr("source.claim, triage no fluxo", "source.claim, triage in the flow"), art: .triage),
            Highlight(id: "context", kind: .new, title: tr("Camada de contexto", "Context layer"),
                      body: tr("Orçamento de tokens por saída, um estado curto de cada agente e um pacote de tarefa com tentativas e armadilhas anteriores. Vem ligada em todo projeto; COLLIE_CONTEXT=off é o freio de emergência.",
                               "A token budget per output, a short state per agent and a task packet with earlier attempts and pitfalls. It is on in every project; COLLIE_CONTEXT=off is the emergency brake."),
                      how: "collie state show", art: .context),
            Highlight(id: "refs", kind: .changed, title: tr("Saídas grandes viram referência", "Large outputs become a reference"),
                      body: tr("Uma saída acima do orçamento chega cortada ao agente, com uma referência. Ele busca o resto só se precisar, e o contexto não enche de log.",
                               "An output over budget reaches the agent cut, with a reference. It fetches the rest only if needed, and the context does not fill up with logs."),
                      how: "collie result get <ref>", art: .refs),
            Highlight(id: "rotation", kind: .changed, title: tr("Rotação com passagem", "Rotation with a handoff"),
                      body: tr("Quando o contexto de um agente enche, ele passa o estado e o pacote ao próximo e o trabalho segue de onde parou, sem recomeçar do zero.",
                               "When an agent's context fills up, it hands its state and packet to the next one and the work picks up where it stopped, without starting over."),
                      how: "collie work handoff", symbol: "arrow.triangle.2.circlepath"),
            Highlight(id: "whatsnew", kind: .new, title: tr("Novidades do Collie", "What's new in Collie"),
                      body: tr("Esta folha: abre uma vez depois de cada atualização com novidades. Reabra quando quiser pelo menu Ajuda ou pela paleta.",
                               "This sheet: it opens once after each update with news. Reopen it any time from the Help menu or the palette."),
                      how: tr("Ajuda › Novidades do Collie", "Help › What's new in Collie"), symbol: "sparkles"),
        ]),
        Update(version: "1.4.0", date: DateComponents(year: 2026, month: 12, day: 16), highlights: [
            Highlight(id: "orient", kind: .new, title: tr("Codex e Cursor sabem o que é o Collie", "Codex and Cursor know what Collie is"),
                      body: tr("Desde o primeiro turno, um terminal Codex ou Cursor recebe a orientação do Collie e usa a CLI collie no shell. Um pedido a eles termina quando o turno deles termina.",
                               "From the first turn, a Codex or Cursor terminal gets Collie's orientation and uses the collie CLI in the shell. An ask to them ends when their turn does."),
                      how: tr("＋ Novo agente › Codex ou Cursor", "＋ New agent › Codex or Cursor"), art: .orient,
                      shortcut: FeatureTour.Shortcut(label: tr("Novo terminal", "New terminal"), action: .newTerminal)),
        ]),
    ] }

    static func update(_ id: String, in table: [Update] = updates) -> Update? { table.first { $0.id == id } }

    /// Dotted numeric order ("1.10.0" > "1.9.2"); nil for a version that is not numbers ("dev", a local build).
    static func compare(_ a: String, _ b: String) -> ComparisonResult? {
        func parts(_ s: String) -> [Int]? {
            let p = s.split(separator: ".").map { Int($0) }
            return p.isEmpty || p.contains(nil) ? nil : p.compactMap { $0 }
        }
        guard var x = parts(a), var y = parts(b) else { return nil }
        let n = max(x.count, y.count)
        x += Array(repeating: 0, count: n - x.count); y += Array(repeating: 0, count: n - y.count)
        return x == y ? .orderedSame : (x.lexicographicallyPrecedes(y) ? .orderedAscending : .orderedDescending)
    }

    static let openNotification = Notification.Name("collieOpenWhatsNew")
    static let tourNotification = Notification.Name("collieOpenTour")
}

/// What the launch decides, given the running version, the ids shown before and whether this is a fresh install.
/// A pure value (like `OnboardingFlow.presentation`): the clock comes in as `now`, the calendar does the day math.
struct WhatsNewState: Equatable {
    enum Launch: Equatable {
        /// Open the sheet on this update (the caller marks it seen once it closes).
        case open(String)
        /// Fresh install: these ids count as seen, nothing opens (a new install has no "news").
        case markSeen([String])
        case none
    }

    /// An unseen update older than this when the app first runs it does not open by itself (it stays in the Help menu).
    static let maxAgeDays = 90

    let table: [WhatsNew.Update]
    var seen: Set<String>

    init(table: [WhatsNew.Update] = WhatsNew.updates, seen: Set<String>) {
        self.table = table; self.seen = seen
    }

    /// The updates the running version includes, newest first (a table entry for a later version is not out yet).
    func shipped(in version: String) -> [WhatsNew.Update] {
        table.filter { WhatsNew.compare($0.version, version).map { $0 != .orderedDescending } ?? false }
             .sorted { WhatsNew.compare($0.version, $1.version) == .orderedDescending }
    }

    /// The newest shipped update with an entry: Ajuda › "Novidades do Collie" opens it.
    func latest(in version: String) -> WhatsNew.Update? { shipped(in: version).first }

    /// The shipped ones after the newest: Ajuda › "Novidades anteriores".
    func earlier(in version: String) -> [WhatsNew.Update] { Array(shipped(in: version).dropFirst()) }

    /// Skipped versions (1.3 → 1.5): only the newest shipped entry can open, and only when it was not seen and is recent.
    func launch(version: String, freshInstall: Bool, now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Launch {
        let shipped = shipped(in: version)
        if freshInstall { let ids = shipped.map(\.id).filter { !seen.contains($0) }; return ids.isEmpty ? .none : .markSeen(ids) }
        guard let u = shipped.first, !seen.contains(u.id) else { return .none }
        guard let day = calendar.date(from: u.date),
              let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: now)).day,
              age <= Self.maxAgeDays else { return .none }
        return .open(u.id)
    }

    /// Closing in any way (Entendi, ×, Esc, a highlight's button): per update id, so the next update still opens.
    mutating func dismiss(_ id: String) { seen.insert(id) }
}

/// `whatsnew.seen` in `UserDefaults`, the app's preferences store (as `FeatureTourSeen` keeps `tour.seen`).
enum WhatsNewSeen {
    static let key = "whatsnew.seen"
    static func load(_ d: UserDefaults = .standard) -> Set<String> { Set(d.stringArray(forKey: key) ?? []) }
    /// True when the key was never written: with no daemon consent either, the app runs for the first time.
    static func isUnset(_ d: UserDefaults = .standard) -> Bool { d.object(forKey: key) == nil }
    static func save(_ ids: Set<String>, _ d: UserDefaults = .standard) { d.set(ids.sorted(), forKey: key) }
    static func mark(_ id: String, _ d: UserDefaults = .standard) { save(load(d).union([id]), d) }
}
