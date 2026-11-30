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

        var title: String { spec?.title ?? tr("card inválido", "invalid card") }
        /// "gerado por <nome>".
        var byline: String { tr("gerado por \(creator)", "made by \(creator)") }
        /// "<título> · <criador>", at most 48 characters.
        var pillText: String { AgentCardFloat.cut("\(title) · \(creator)", 48) }
        var accessibilityLabel: String {
            [tr("card \(title)", "card \(title)"), byline,
             invalid.map { tr("inválido (\($0))", "invalid (\($0))") },
             collapsed ? tr("recolhido", "collapsed") : tr("aberto", "expanded")]
                .compactMap { $0 }.joined(separator: ", ")
        }
    }

    /// How many cards of one terminal stay open; the older ones become pills.
    static let openPerTerminal = 2
    static let width: CGFloat = 280

    static func cut(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

    /// One item per card, in creation order (`createdAt`, then `id`). Per terminal, at most 2 open: those the user opened
    /// (`expanded`, the newest 2 of them), then the newest others. `terminals`: those on the canvas (`visibleTerminals`).
    static func make(frames: [AgentCardFrame], terminals: [TerminalRecord], expanded: Set<UUID>) -> [Item] {
        let sorted = frames.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        var open: Set<UUID> = []
        for creator in Set(sorted.map(\.createdBy)) {
            let newestFirst = sorted.filter { $0.createdBy == creator }.reversed().map(\.id)
            var mine = Array(newestFirst.filter(expanded.contains).prefix(openPerTerminal))
            for id in newestFirst where mine.count < openPerTerminal && !mine.contains(id) { mine.append(id) }
            open.formUnion(mine)
        }
        let onCanvas = Set(terminals.map(\.id))
        return sorted.map { f in
            var spec: AgentCardSpec?, invalid: String?
            switch AgentCardSpec.parse(Data(f.spec.utf8)) {
            case .success(let s): spec = s
            case .failure(let e): invalid = e.code.hasPrefix("card.") ? AgentCardText.clean(e.code, limit: 40, lines: 1) : "card.invalid"
            }
            return Item(id: f.id, anchor: onCanvas.contains(f.createdBy) ? f.createdBy : nil,
                        creator: AgentCardText.clean(f.creatorName, limit: 60, lines: 1), createdAt: f.createdAt,
                        spec: spec, invalid: invalid, collapsed: !open.contains(f.id))
        }
    }

    // MARK: the stack

    /// The cards' screen frames (`cards`: their content sizes, in creation order), with the loop's float (`loop`, its
    /// size; nil: no running loop) always on top: beside `node` on `LoopFloat.side`, the loop at the node's top
    /// (`LoopFloat.frame`) and the cards under it, `LoopFloat.gap` apart; no node: from the lower-left corner up, above the
    /// loop's pill. No frame leaves the viewport horizontally. The loop's own frame stays `LoopFloat.frame`'s.
    static func stack(node: CGRect?, loop: CGSize?, cards: [CGSize], viewport: CGSize) -> (side: LoopFloat.Side, frames: [CGRect]) {
        let side = LoopFloat.side(node: node, viewport: viewport)
        let loopFrame = loop.map { LoopFloat.frame(node: node, side: side, size: $0, viewport: viewport) }
        func fit(_ r: CGRect) -> CGRect {
            var r = r
            r.origin.x = max(0, min(r.origin.x, viewport.width - r.width))
            return r
        }
        var frames: [CGRect] = []
        if node != nil, side != .none {
            var y = loopFrame.map { $0.maxY + LoopFloat.gap } ?? (node?.minY ?? 0)
            for size in cards {
                var r = LoopFloat.frame(node: node, side: side, size: size, viewport: viewport)
                r.origin.y = y
                frames.append(fit(r))
                y = r.maxY + LoopFloat.gap
            }
        } else {
            var bottom = loopFrame.map { $0.minY - LoopFloat.gap } ?? (viewport.height - LoopFloat.margin)
            for size in cards {
                let r = CGRect(x: LoopFloat.margin, y: bottom - size.height, width: size.width, height: size.height)
                frames.append(fit(r))
                bottom = r.minY - LoopFloat.gap
            }
        }
        return (side, frames)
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

    static let notYet = tr("fatia 4", "slice 4")

    /// Why a button is drawn disabled (`process.*` and a process card's `open-url` come with slice 4); nil: enabled.
    static func disabledReason(_ a: AgentCardAction) -> String? {
        switch a {
        case .processStart, .processStop, .processRestart, .openAppURL: notYet
        case .notifyAgent, .openURL, .copy, .dismiss: nil
        }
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
            if let why = disabledReason(a) { return .refused(why) }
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
                return .refused(notYet)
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
