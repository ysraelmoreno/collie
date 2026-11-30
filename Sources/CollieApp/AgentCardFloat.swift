import Foundation
import CollieCore
import CollieProtocol

/// cd3-1: the cards agents showed, as the canvas stacks them beside their creating terminal, under the loop's float
/// (`LoopFloat`, always on top). Pure model: built from `DaemonClient.agentCards` and the paddock's terminals; the view
/// (cd3-2) draws it. The frame is input to the app too: the spec is parsed again here and the name cleaned again.
enum AgentCardFloat {
    struct Item: Equatable, Identifiable {
        var id: UUID
        /// The creating terminal's node, when it is on this canvas; nil: the stack sits in the canvas's lower-left corner
        /// (like the loop's pill).
        var anchor: UUID?
        /// The creating terminal's name, cleaned again (≤ 60 characters, one line).
        var creator: String
        var createdAt: Date
        /// nil when the frame's spec did not parse again (`invalid` says why).
        var spec: AgentCardSpec?
        /// The `card.*` code of a spec that did not parse again: the card shows a short error, never the raw text.
        var invalid: String?
        /// A pill: more than 2 cards on its terminal and not among the 2 open ones.
        var collapsed: Bool
        /// cd4-2: a `kind: "process"` card's App state, from the frame (nil: a `kind: "card"`, or not resolved yet).
        var process: AgentCardProcessStatus? = nil

        /// The phase in words for a `kind: "process"` card (nil: a `kind: "card"`).
        var phaseText: String? { spec?.kind == .process ? AgentCardFloat.phaseText(process) : nil }

        var title: String { spec?.title ?? tr("card inválido", "invalid card") }
        /// "gerado por <nome>".
        var byline: String { tr("gerado por \(creator)", "made by \(creator)") }
        /// "<título> · <criador>", at most 48 characters.
        /// A process card's pill shows its phase first: "<título> · no ar · <criador>".
        var pillText: String {
            AgentCardFloat.cut([title, phaseText, creator].compactMap { $0 }.joined(separator: " · "), 48)
        }
        var accessibilityLabel: String {
            [tr("card \(title)", "card \(title)"), byline, phaseText,
             invalid.map { tr("inválido (\($0))", "invalid (\($0))") },
             collapsed ? tr("recolhido", "collapsed") : tr("aberto", "expanded")]
                .compactMap { $0 }.joined(separator: ", ")
        }
    }

    /// How many cards of one anchor group stay open (a terminal on the canvas, or all the cards off it together); the
    /// older ones become pills.
    static let openPerTerminal = 2
    static let width: CGFloat = 280
    /// A pill's size when the view has not measured one yet.
    static let pillSize = CGSize(width: width, height: 30)

    static func cut(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

    /// One item per card, in creation order (`createdAt`, then `id`). Per anchor group (the creating terminal when it is
    /// on the canvas; every card off the canvas together, whatever its creator), at most 2 open: those the user opened
    /// (`expanded`, the newest 2 of them), then the newest others. `terminals`: those on the canvas (`visibleTerminals`).
    static func make(frames: [AgentCardFrame], terminals: [TerminalRecord], expanded: Set<UUID>) -> [Item] {
        let sorted = frames.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        let onCanvas = Set(terminals.map(\.id))
        func anchor(_ f: AgentCardFrame) -> UUID? { onCanvas.contains(f.createdBy) ? f.createdBy : nil }
        var open: Set<UUID> = []
        for group in Set(sorted.map(anchor)) {
            let newestFirst = sorted.filter { anchor($0) == group }.reversed().map(\.id)
            var mine = Array(newestFirst.filter(expanded.contains).prefix(openPerTerminal))
            for id in newestFirst where mine.count < openPerTerminal && !mine.contains(id) { mine.append(id) }
            open.formUnion(mine)
        }
        return sorted.map { f in
            var spec: AgentCardSpec?, invalid: String?
            switch AgentCardSpec.parse(Data(f.spec.utf8)) {
            case .success(let s): spec = s
            case .failure(let e): invalid = e.code.hasPrefix("card.") ? AgentCardText.clean(e.code, limit: 40, lines: 1) : "card.invalid"
            }
            return Item(id: f.id, anchor: anchor(f), creator: AgentCardText.clean(f.creatorName, limit: 60, lines: 1),
                        createdAt: f.createdAt, spec: spec, invalid: invalid, collapsed: !open.contains(f.id),
                        process: spec?.kind == .process ? f.process : nil)
        }
    }

    // MARK: the stack

    /// The side of `node` for a whole stack (the loop's float and the cards beside the same terminal): decided with the
    /// widest panel of the stack (the loop's `LoopFloat.width`, a card's `width`), so loop and cards always share it and
    /// a card near the edge never covers the node. Only the loop: the same as `LoopFloat.side`.
    static func side(node: CGRect?, loop: Bool, cards: Bool, viewport: CGSize) -> LoopFloat.Side {
        guard let n = node else { return .none }
        let w = max(LoopFloat.width, cards ? width : 0) + LoopFloat.gap
        return n.maxX + w <= viewport.width || n.minX - w < 0 ? .right : .left
    }

    /// The cards' screen frames (`cards`: their content sizes, in creation order), with the loop's float (`loop`, its
    /// size; nil: no running loop) always on top: beside `node` on `side(node:loop:cards:viewport:)`, the loop at the
    /// node's top (`LoopFloat.frame`) and the cards under it, `LoopFloat.gap` apart; no node: from the lower-left corner
    /// up, above the loop's pill. No frame leaves the viewport: a card that does not fit vertically (past the bottom of an
    /// anchored stack, past the top of the corner one) becomes a pill (`pills[i]`, else `pillSize`; its index in
    /// `collapsed`), and a pill that still does not fit is moved inside. The loop's own frame stays `LoopFloat.frame`'s.
    static func stack(node: CGRect?, loop: CGSize?, cards: [CGSize], viewport: CGSize,
                      pills: [CGSize?] = []) -> (side: LoopFloat.Side, frames: [CGRect], collapsed: Set<Int>) {
        let side = side(node: node, loop: loop != nil, cards: !cards.isEmpty, viewport: viewport)
        let loopFrame = loop.map { LoopFloat.frame(node: node, side: side, size: $0, viewport: viewport) }
        func fit(_ r: CGRect) -> CGRect {
            var r = r
            r.origin.x = max(0, min(r.origin.x, viewport.width - r.width))
            return r
        }
        func layout(_ sizes: [CGSize]) -> [CGRect] {
            var frames: [CGRect] = []
            if node != nil, side != .none {
                var y = loopFrame.map { $0.maxY + LoopFloat.gap } ?? (node?.minY ?? 0)
                for size in sizes {
                    var r = LoopFloat.frame(node: node, side: side, size: size, viewport: viewport)
                    r.origin.y = y
                    frames.append(fit(r))
                    y = r.maxY + LoopFloat.gap
                }
            } else {
                var bottom = loopFrame.map { $0.minY - LoopFloat.gap } ?? (viewport.height - LoopFloat.margin)
                for size in sizes {
                    let r = CGRect(x: LoopFloat.margin, y: bottom - size.height, width: size.width, height: size.height)
                    frames.append(fit(r))
                    bottom = r.minY - LoopFloat.gap
                }
            }
            return frames
        }
        func outside(_ r: CGRect) -> Bool { r.minY < 0 || r.maxY > viewport.height }
        var sizes = cards, collapsed: Set<Int> = []
        var frames = layout(sizes)
        while let i = frames.indices.first(where: { !collapsed.contains($0) && outside(frames[$0]) }) {
            collapsed.insert(i)
            sizes[i] = (i < pills.count ? pills[i] : nil) ?? pillSize
            frames = layout(sizes)
        }
        frames = frames.map { r in
            var r = r
            r.origin.y = max(0, min(r.origin.y, viewport.height - r.height))
            return r
        }
        return (side, frames, collapsed)
    }

    // MARK: actions

    /// A form field's value as the view holds it (a number field may still be the typed text).
    enum FieldValue: Equatable { case text(String), number(Double), bool(Bool) }

    /// What the user touched in a node.
    enum Touch: Equatable {
        /// A button of a `buttons` node, by id.
        case button(String)
        /// A form's submit, with the view's values by field id.
        case form([String: FieldValue])
        /// A checklist's checked item ids.
        case checklist([String])
        /// A top-level action of a `kind: "process"` card, by wire name.
        case process(String)
    }

    /// The `card.act` the app sends (`DaemonClient.actCard`). `values`: JSON text.
    struct Request: Equatable, Sendable {
        var id: UUID
        var node: String
        var action: String
        var button: String?
        var values: String?
    }

    /// What the view does with the touch: copying and opening never reach the daemon.
    enum Local: Equatable { case copy(String), open(URL) }

    enum Outcome: Equatable {
        case send(Request)
        case local(Local)
        /// Not sent; the message is shown on the card.
        case refused(String)
    }

    static let onlyProcess = tr("só num card de processo", "only in a process card")

    /// Why a button of a `buttons` node (`kind: "card"`) is drawn disabled: the process actions belong to a
    /// `kind: "process"` card's own buttons (`processButtons`); nil: enabled.
    static func disabledReason(_ a: AgentCardAction) -> String? {
        switch a {
        case .processStart, .processStop, .processRestart, .openAppURL: onlyProcess
        case .notifyAgent, .openURL, .copy, .dismiss: nil
        }
    }

    // MARK: the process card (cd4-2)

    /// The state in words (pill, status line): the approval first, then the phase. nil: not resolved by the daemon yet.
    static func phaseText(_ s: AgentCardProcessStatus?) -> String {
        guard let s else { return tr("verificando", "checking") }
        switch s.approval {
        case .missing: return tr("App não encontrado", "App not found")
        case .pending: return tr("aguardando aprovação", "awaiting approval")
        case .noService: return tr("sem serviço", "no service")
        case .approved:
            switch s.phase {
            case .stopped: return tr("parado", "stopped")
            case .starting: return tr("subindo", "starting")
            case .running: return tr("no ar", "running")
            case .failed: return tr("falhou", "failed")
            }
        }
    }

    /// The status line under the title (`app`: the spec's App id, cleaned again).
    static func statusLine(_ s: AgentCardProcessStatus?, app: String) -> String {
        let id = AgentCardText.clean(app, limit: 70, lines: 1)
        switch s?.approval {
        case .pending?: return tr("aguardando aprovação do dono", "awaiting the owner's approval")
        case .missing?: return tr("App \(id) não encontrado", "App \(id) not found")
        case .noService?: return tr("o App não declara serviço", "the App declares no service")
        case .approved?, nil: return phaseText(s)
        }
    }

    static func isProcessAction(_ a: AgentCardAction) -> Bool {
        switch a {
        case .processStart, .processStop, .processRestart, .openAppURL: true
        case .notifyAgent, .openURL, .copy, .dismiss: false
        }
    }

    /// Whether the status lets `a` run now: start only stopped/failed, stop only starting/running, restart only
    /// `restartable` and running, open only running; every process action only on an `approved` App. Others: always.
    static func allowed(_ a: AgentCardAction, _ s: AgentCardProcessStatus?) -> Bool {
        guard isProcessAction(a) else { return true }
        guard let s, s.approval == .approved else { return false }
        switch a {
        case .processStart: return s.phase == .stopped || s.phase == .failed
        case .processStop: return s.phase == .starting || s.phase == .running
        case .processRestart: return s.restartable && s.phase == .running
        case .openAppURL: return s.phase == .running
        case .notifyAgent, .openURL, .copy, .dismiss: return true
        }
    }

    /// The buttons a process card draws: only the spec's `actions`; the process ones only on an `approved` App, and
    /// `restart` only when `restartable`; `enabled` by `allowed`.
    static func processButtons(_ p: AgentCardProcess, _ s: AgentCardProcessStatus?) -> [(action: AgentCardAction, enabled: Bool)] {
        p.actions.compactMap { a in
            if isProcessAction(a) {
                guard let s, s.approval == .approved else { return nil }
                if a == .processRestart && !s.restartable { return nil }
            }
            return (a, allowed(a, s))
        }
    }

    /// A process button's label, in words.
    static func label(_ a: AgentCardAction) -> String {
        switch a {
        case .processStart: tr("Iniciar", "Start")
        case .processStop: tr("Parar", "Stop")
        case .processRestart: tr("Reiniciar", "Restart")
        case .openAppURL, .openURL: tr("Abrir", "Open")
        case .dismiss: tr("Fechar", "Close")
        case .notifyAgent: tr("Avisar", "Notify")
        case .copy: tr("Copiar", "Copy")
        }
    }

    /// The log lines the card shows (at most `logLines`), each cleaned again (one line, ≤ 300), joined for the mono block.
    static func logBlock(_ s: AgentCardProcessStatus?, lines: Int) -> String {
        (s?.log ?? []).suffix(max(0, lines))
            .map { AgentCardText.clean($0, limit: AgentCardProcessStatus.maxLogLine, lines: 1) }
            .joined(separator: "\n")
    }

    /// What to do with the daemon's reply to a process card's `open-url` (`{url}`): open it only when
    /// `AgentCardAction.loopbackURL` accepts it again right now; anything else is refused before opening.
    static func openReply(_ reply: JSONValue?) -> Outcome {
        guard case .object(let o)? = reply, case .string(let raw)? = o["url"] else {
            return .refused(tr("o daemon não devolveu um endereço", "the daemon returned no address"))
        }
        guard let url = AgentCardAction.loopbackURL(raw) else {
            return .refused(tr("só abre http(s) para 127.0.0.1, localhost ou ::1", "only opens http(s) to 127.0.0.1, localhost or ::1"))
        }
        return .local(.open(url))
    }

    /// cd4-3: after the daemon answered a process card's `open-url`, decided again with the card as it is now
    /// (`current`, nil: closed meanwhile): opened (by `open`, once) only while the card is open, its App still running
    /// (`allowed(.openAppURL, …)`) and the URL loopback again; else nothing opens and the line says why.
    static func openAfterReply(_ reply: JSONValue?, current: Item?, open: (URL) -> Void) -> String? {
        guard let current, allowed(.openAppURL, current.process) else {
            return tr("o App não está mais no ar", "the App is no longer running")
        }
        switch openReply(reply) {
        case .local(.open(let url)): open(url); return nil
        case .refused(let why): return why
        default: return tr("o daemon não devolveu um endereço", "the daemon returned no address")
        }
    }

    /// cd4-3: the port line of a process card: only while its service is starting or running (and `show` has `port`).
    static func portText(_ p: AgentCardProcess, _ s: AgentCardProcessStatus?) -> String? {
        guard p.show.contains(.port), let s, s.approval == .approved, s.phase == .starting || s.phase == .running,
              let port = s.port else { return nil }
        return tr("porta \(port)", "port \(port)")
    }

    static func wireName(_ a: AgentCardAction) -> String {
        switch a {
        case .notifyAgent: "notify-agent"
        case .processStart: "process.start"
        case .processStop: "process.stop"
        case .processRestart: "process.restart"
        case .openURL, .openAppURL: "open-url"
        case .copy: "copy"
        case .dismiss: "dismiss"
        }
    }

    /// The request for `touch` on node `node` of `item`. The action is always the card's own there (a button's own
    /// action, a form's and a checklist's `notify-agent`): the app never invents one. Form values are typed by the
    /// field's kind, only the form's fields; an empty required field sends nothing.
    static func act(item: Item, node: String, touch: Touch) -> Outcome {
        guard let spec = item.spec else { return .refused(tr("card inválido", "invalid card")) }
        if case .process(let name) = touch {
            guard spec.kind == .process, let a = spec.process?.actions.first(where: { wireName($0) == name }) else {
                return .refused(tr("o card não tem essa ação", "the card has no such action"))
            }
            guard allowed(a, item.process) else {
                return .refused(tr("não vale agora (\(phaseText(item.process)))", "not now (\(phaseText(item.process)))"))
            }
            return .send(Request(id: item.id, node: "actions", action: wireName(a)))
        }
        guard spec.kind == .card, let n = spec.nodes.first(where: { $0.id == node }) else {
            return .refused(tr("o card não tem esse nó", "the card has no such node"))
        }
        switch (n.body, touch) {
        case (.buttons(let buttons), .button(let id)):
            guard let b = buttons.first(where: { $0.id == id }) else { return .refused(tr("o card não tem esse botão", "the card has no such button")) }
            switch b.action {
            case .copy(let text): return .local(.copy(text))
            case .openURL(let url):
                // defense in depth: accepted again at click time, never the URL as it came
                guard let ok = AgentCardAction.loopbackURL(url.absoluteString) else {
                    return .refused(tr("só abre http(s) para 127.0.0.1, localhost ou ::1", "only opens http(s) to 127.0.0.1, localhost or ::1"))
                }
                return .local(.open(ok))
            case .notifyAgent, .dismiss:
                return .send(Request(id: item.id, node: n.id, action: wireName(b.action), button: b.id))
            case .processStart, .processStop, .processRestart, .openAppURL:
                return .refused(onlyProcess)
            }
        case (.form(let fields, _), .form(let given)):
            var out: [String: JSONValue] = [:]
            for f in fields {
                let v: JSONValue?
                switch (f.kind, given[f.id]) {
                case (_, nil): v = nil
                case (.text, .text(let s)?), (.multiline, .text(let s)?):
                    v = s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .string(s)
                case (.choice, .text(let s)?):
                    if s.isEmpty { v = nil } else {
                        guard f.options.contains(s) else { return .refused(tr("\(f.label): opção fora da lista", "\(f.label): not one of the options")) }
                        v = .string(s)
                    }
                case (.number, .number(let d)?):
                    guard d.isFinite else { return .refused(tr("\(f.label): não é um número", "\(f.label): not a number")) }
                    v = .number(d)
                case (.number, .text(let s)?):
                    let t = s.trimmingCharacters(in: .whitespaces)
                    if t.isEmpty { v = nil } else {
                        guard let d = Double(t.replacingOccurrences(of: ",", with: ".")), d.isFinite else {
                            return .refused(tr("\(f.label): não é um número", "\(f.label): not a number"))
                        }
                        v = .number(d)
                    }
                case (.bool, .bool(let b)?): v = .bool(b)
                default: return .refused(tr("\(f.label): valor de outro tipo", "\(f.label): a value of another kind"))
                }
                if let v { out[f.id] = v } else if f.required {
                    return .refused(tr("\(f.label): campo obrigatório", "\(f.label): required field"))
                }
            }
            return .send(Request(id: item.id, node: n.id, action: "notify-agent", values: json(.object(out))))
        case (.checklist(let items), .checklist(let ids)):
            var checked: [String] = []
            for id in ids where items.contains(where: { $0.id == id }) && !checked.contains(id) { checked.append(id) }
            return .send(Request(id: item.id, node: n.id, action: "notify-agent",
                                 values: json(.object(["checked": .array(checked.map(JSONValue.string))]))))
        default:
            return .refused(tr("o nó \"\(n.id)\" não tem esse clique", "the node \"\(n.id)\" takes no such click"))
        }
    }

    static func json(_ v: JSONValue) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
