import AppKit
import Charts
import SwiftUI
import CollieCore
import CollieProtocol
import CollieTheme

// cd3-2: the cards agents showed, drawn natively beside their creating terminal, under the loop's float. Everything the
// agent wrote is hostile text: it is drawn only with `Text(verbatim:)` (no markdown, no links, no web view); the only
// way out of a card is `AgentCardFloat.act` (copy, a loopback `open-url` accepted again, or `card.act` to the daemon).

/// What the canvas does with the cards (pure: `CanvasViewport.syncAgentCards` calls it).
enum AgentCardCanvas {
    /// The cards' items with the window's choices: `expanded` the pills the user opened, `collapsed` the open cards the
    /// user closed to a pill (both in the window's memory, ephemeral like the cards). A closed card frees its slot: the 2
    /// open per terminal are chosen (`AgentCardFloat.make`) among the cards the user did not close.
    static func items(frames: [AgentCardFrame], terminals: [TerminalRecord], expanded: Set<UUID>, collapsed: Set<UUID>) -> [AgentCardFloat.Item] {
        let rest = AgentCardFloat.make(frames: frames.filter { !collapsed.contains($0.id) }, terminals: terminals,
                                       expanded: expanded.subtracting(collapsed))
        let open = Set(rest.filter { !$0.collapsed }.map(\.id))
        return AgentCardFloat.make(frames: frames, terminals: terminals, expanded: []).map { i in
            var i = i
            i.collapsed = !open.contains(i.id)
            return i
        }
    }

    struct Placement: Equatable {
        var side: LoopFloat.Side
        var frame: CGRect
        /// The card did not fit the viewport vertically: drawn as a pill whatever the user chose (cd3-3).
        var collapsed = false
    }

    /// Each card's screen frame: per creating terminal (`anchor`; nil: the lower-left corner), the stack of
    /// `AgentCardFloat.stack`, with the loop's float (`loop`: its anchor and real size) on top of its own terminal's.
    /// `sizes`: each card's content size as the model wants it (open or pill; unknown: a pill's). `pills`: the pill size
    /// the view measured, for a card that has to become one. `node`: a terminal's screen frame.
    static func place(items: [AgentCardFloat.Item], sizes: [UUID: CGSize], pills: [UUID: CGSize] = [:],
                      loop: (anchor: UUID?, size: CGSize)?, node: (UUID) -> CGRect?, viewport: CGSize) -> [UUID: Placement] {
        place(items: items, sizes: sizes, pills: pills, loops: loop.map { [$0.anchor: $0.size] } ?? [:], node: node, viewport: viewport)
    }

    /// lf-2: each anchor's loop extent (several loop floats of one terminal stack; the cards go under all of them).
    static func place(items: [AgentCardFloat.Item], sizes: [UUID: CGSize], pills: [UUID: CGSize] = [:],
                      loops: [UUID?: CGSize], node: (UUID) -> CGRect?, viewport: CGSize) -> [UUID: Placement] {
        var groups: [UUID?: [AgentCardFloat.Item]] = [:]
        var order: [UUID?] = []
        for i in items {
            if groups[i.anchor] == nil { order.append(i.anchor) }
            groups[i.anchor, default: []].append(i)
        }
        var out: [UUID: Placement] = [:]
        for anchor in order {
            let cards = groups[anchor] ?? []
            let rect = anchor.flatMap(node)
            let loopSize = loops[anchor]
            let stacked = AgentCardFloat.stack(node: rect, loop: loopSize,
                                               cards: cards.map { sizes[$0.id] ?? defaultSize },
                                               viewport: viewport, pills: cards.map { pills[$0.id] })
            for (k, (c, f)) in zip(cards, stacked.frames).enumerated() {
                out[c.id] = Placement(side: stacked.side, frame: f, collapsed: stacked.collapsed.contains(k))
            }
        }
        return out
    }

    static let defaultSize = AgentCardFloat.pillSize
}

/// A form's values as the view holds them (number fields as the typed text; `AgentCardFloat.act` types them).
struct AgentCardFormState: Equatable {
    var values: [String: AgentCardFloat.FieldValue] = [:]

    init(fields: [AgentCardNode.FormField]) {
        for f in fields { values[f.id] = f.kind == .bool ? .bool(false) : .text("") }
    }
    /// The state for a card update that changed the form's fields (cd3-3): a new field starts at its default, a field
    /// that stayed (same `id` and `kind` in `old`) keeps the typed value, a removed one is dropped.
    func updated(from old: [AgentCardNode.FormField], to new: [AgentCardNode.FormField]) -> AgentCardFormState {
        var next = AgentCardFormState(fields: new)
        for f in new where old.contains(where: { $0.id == f.id && $0.kind == f.kind }) {
            if let v = values[f.id] { next.values[f.id] = v }
        }
        return next
    }
    func text(_ id: String) -> String { if case .text(let s)? = values[id] { s } else { "" } }
    func bool(_ id: String) -> Bool { if case .bool(let b)? = values[id] { b } else { false } }
    var touch: AgentCardFloat.Touch { .form(values) }
}

/// A checklist's checked ids as the view holds them; toggling one is the touch sent.
struct AgentCardChecklistState: Equatable {
    var checked: [String]

    init(items: [AgentCardNode.CheckItem]) { checked = items.filter(\.checked).map(\.id) }
    mutating func toggle(_ id: String) -> AgentCardFloat.Touch {
        if let i = checked.firstIndex(of: id) { checked.remove(at: i) } else { checked.append(id) }
        return .checklist(checked)
    }
}

/// The card's hosting view: tells the canvas when its content changed size so the stack is placed again.
@MainActor final class AgentCardHost: NSHostingView<AgentCardView> {
    var onResize: () -> Void = {}
    /// The last measured sizes, open and as a pill: a card the viewport forces to a pill is placed again with its open
    /// size, so it opens once there is room (no flip-flop between the two).
    var openSize: CGSize?
    var pillSize: CGSize?
    override func invalidateIntrinsicContentSize() { super.invalidateIntrinsicContentSize(); onResize() }
}

/// cd4-3: the newest item of a card view (a reference: the reply's task reads what the canvas draws now, not its copy).
@MainActor final class AgentCardLatest { var item: AgentCardFloat.Item? }

/// An agent card: open (header, one view per node) or a pill.
struct AgentCardView: View {
    let item: AgentCardFloat.Item
    let side: LoopFloat.Side
    /// Opens a pill or collapses an open card (the window keeps the choice).
    let onToggle: () -> Void
    /// `DaemonClient.actCard`; the reply matters only to a process card's `open-url` (`{url}`).
    let send: @MainActor (AgentCardFloat.Request) async throws -> JSONValue?
    /// `DaemonClient.dismissCard`.
    let dismiss: @MainActor () async throws -> Void
    @State private var busy = false
    @State private var error: String?
    /// cd4-3: the card as the canvas draws it now (nil once it is gone), read again after the daemon's reply.
    @State private var latest = AgentCardLatest()

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if side == .right { leash }
            Group { if item.collapsed { pill } else { panel } }
            if side == .left { leash }
        }
        .fixedSize()
        .onChange(of: item, initial: true) { _, now in latest.item = now }
        .onDisappear { latest.item = nil }
    }

    private var leash: some View {
        Rectangle().fill(Color.collieAccent.opacity(0.6)).frame(width: LoopFloat.gap, height: 1.5).padding(.top, 15)
            .accessibilityHidden(true)
    }

    private var pill: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Image(systemName: "square.stack").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.collieAccent)
                Text(verbatim: item.pillText).font(.collieUI(12)).foregroundStyle(Color.collieText).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 30)
            .background(Color.collieSurface, in: .capsule)
            .overlay { Capsule().stroke(Color.collieBorder, lineWidth: 1) }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(tr("Abrir o card", "Open the card"))
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityHint(tr("Abre o card", "Opens the card"))
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            content
            if let error {
                Text(verbatim: error).font(.collieUI(11)).foregroundStyle(Color.collieDanger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(tr("erro: \(error)", "error: \(error)"))
            }
        }
        .padding(10).frame(width: AgentCardFloat.width, alignment: .leading)
        .background(Color.collieSurface, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(Color.collieBorder, lineWidth: 1) }
        .accessibilityElement(children: .contain).accessibilityLabel(item.accessibilityLabel)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "square.stack").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.collieAccent)
                .padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.title).font(.collieUI(13, .semibold)).foregroundStyle(Color.collieText).lineLimit(2)
                Text(verbatim: item.byline).font(.collieUI(10)).foregroundStyle(Color.collieMuted).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onToggle) { Image(systemName: "minus").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(Color.collieMuted)
                .help(tr("Recolher", "Collapse")).accessibilityLabel(tr("Recolher o card", "Collapse the card"))
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(Color.collieMuted).disabled(busy)
                .help(tr("Fechar", "Close")).accessibilityLabel(tr("Fechar o card", "Close the card"))
        }
    }

    @ViewBuilder private var content: some View {
        if let spec = item.spec {
            if spec.kind == .process, let p = spec.process {
                AgentCardProcessView(process: p, status: item.process, busy: busy, run: run)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(spec.nodes, id: \.id) { n in
                            AgentCardNodeView(node: n, busy: busy, run: run)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            AgentCardInvalidView(code: item.invalid ?? "card.invalid")
        }
    }

    /// Does what `AgentCardFloat.act` says: local copy/open, `card.act` to the daemon, or the refusal on the card.
    private func run(_ node: String, _ touch: AgentCardFloat.Touch) {
        switch AgentCardFloat.act(item: item, node: node, touch: touch) {
        case .refused(let why): error = why
        case .local(.copy(let text)):
            error = nil
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .local(.open(let url)):
            error = nil
            NSWorkspace.shared.open(url)
        case .send(let r):
            busy = true; error = nil
            // a process card's open-url: the daemon answers {url}, opened only if loopback again right now
            let opensApp = item.spec?.kind == .process && r.action == "open-url"
            Task { @MainActor in
                do {
                    let reply = try await send(r)
                    if opensApp {   // cd4-3: the card and its App checked again after the await
                        self.error = AgentCardFloat.openAfterReply(reply, current: latest.item) { NSWorkspace.shared.open($0) }
                    }
                } catch { self.error = Self.message(error) }
                busy = false
            }
        }
    }

    private func close() {
        busy = true; error = nil
        Task { @MainActor in
            do { try await dismiss() } catch { self.error = Self.message(error) }
            busy = false
        }
    }

    static func message(_ e: Error) -> String {
        AgentCardText.clean((e as? ProtocolError)?.message ?? "\(e)", limit: 200, lines: 3)
    }
}

// MARK: nodes

typealias AgentCardRun = (String, AgentCardFloat.Touch) -> Void

/// One node, by type (focus and VoiceOver follow the node order of the spec).
struct AgentCardNodeView: View {
    let node: AgentCardNode
    let busy: Bool
    let run: AgentCardRun

    var body: some View {
        bodyView.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var bodyView: some View {
        switch node.body {
        case .text(let s, let style): AgentCardTextNode(text: s, style: style)
        case .status(let label, let state, let detail): AgentCardStatusNode(label: label, state: state, detail: detail)
        case .list(let items, let ordered): AgentCardListNode(items: items, ordered: ordered)
        case .table(let columns, let rows): AgentCardTableNode(columns: columns, rows: rows)
        case .code(let code, let language): AgentCardCodeNode(code: code, language: language)
        case .progress(let label, let value, let total): AgentCardProgressNode(label: label, value: value, total: total)
        case .chart(let style, let series, let labels): AgentCardChartNode(style: style, series: series, labels: labels)
        case .form(let fields, let submit):
            AgentCardFormNode(fields: fields, submit: submit, busy: busy) { run(node.id, $0) }
        case .buttons(let buttons): AgentCardButtonsNode(buttons: buttons, busy: busy) { run(node.id, $0) }
        case .checklist(let items): AgentCardChecklistNode(items: items, busy: busy) { run(node.id, $0) }
        }
    }
}

struct AgentCardTextNode: View {
    let text: String
    let style: AgentCardNode.TextStyle

    var body: some View {
        Text(verbatim: text).font(font).foregroundStyle(style == .caption ? Color.collieMuted : Color.collieText)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .accessibilityLabel(text)
    }
    private var font: Font {
        switch style { case .body: .collieUI(12); case .caption: .collieUI(10); case .heading: .collieUI(14, .semibold) }
    }
}

struct AgentCardStatusNode: View {
    let label: String
    let state: AgentCardNode.StatusState
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: Self.symbol(state)).font(.system(size: 11, weight: .bold)).foregroundStyle(Self.color(state))
                    .accessibilityHidden(true)
                Text(verbatim: label).font(.collieUI(12, .medium)).foregroundStyle(Color.collieText).lineLimit(2)
                Spacer(minLength: 4)
                // the state in words too: never only a color
                Text(verbatim: Self.word(state)).font(.collieMono(10, .medium)).foregroundStyle(Self.color(state))
            }
            if let detail {
                Text(verbatim: detail).font(.collieUI(11)).foregroundStyle(Color.collieTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([label, Self.word(state), detail].compactMap { $0 }.joined(separator: ", "))
    }

    static func word(_ s: AgentCardNode.StatusState) -> String {
        switch s {
        case .idle: tr("parado", "idle")
        case .running: tr("rodando", "running")
        case .ok: tr("ok", "ok")
        case .warn: tr("atenção", "warning")
        case .fail: tr("falhou", "failed")
        }
    }
    static func symbol(_ s: AgentCardNode.StatusState) -> String {
        switch s {
        case .idle: "circle"
        case .running: "circle.lefthalf.filled"
        case .ok: "checkmark.circle.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .fail: "xmark.octagon.fill"
        }
    }
    static func color(_ s: AgentCardNode.StatusState) -> Color {
        switch s {
        case .idle: .collieMuted
        case .running: .collieAccent
        case .ok: .collieSecondary
        case .warn: .collieAttention
        case .fail: .collieDanger
        }
    }
}

struct AgentCardListNode: View {
    let items: [String]
    let ordered: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: ordered ? "\(i + 1)." : "•").font(.collieMono(11)).foregroundStyle(Color.collieMuted)
                        .accessibilityHidden(true)
                    Text(verbatim: s).font(.collieUI(12)).foregroundStyle(Color.collieText).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ordered ? "\(i + 1). \(s)" : s)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("lista, \(items.count) itens", "list, \(items.count) items"))
    }
}

struct AgentCardTableNode: View {
    let columns: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                GridRow {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
                        Text(verbatim: c).font(.collieUI(11, .semibold)).foregroundStyle(Color.collieText).lineLimit(1)
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<columns.count, id: \.self) { j in
                            Text(verbatim: j < row.count ? row[j] : "").font(.collieUI(11)).foregroundStyle(Color.collieTextSecondary)
                                .lineLimit(3)
                        }
                    }
                }
            }
            .padding(.bottom, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("tabela, \(columns.count) colunas, \(rows.count) linhas", "table, \(columns.count) columns, \(rows.count) rows"))
    }
}

struct AgentCardCodeNode: View {
    let code: String
    let language: String?

    /// Above this many bytes the code is drawn by `AgentCardCodeTextView`: a SwiftUI `Text` of tens of KB froze a debug
    /// snapshot for ~104 s (the Rede panel), an `NSTextView` took 2.4 s. The node takes up to 16 KiB.
    static let textViewThreshold = 2048
    static func usesTextView(_ code: String) -> Bool { code.utf8.count > textViewThreshold }

    var body: some View {
        // mono, scrolling, no highlighting
        Group {
            if Self.usesTextView(code) {
                AgentCardCodeTextView(code: code).frame(height: 160)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: code).font(.collieMono(11)).foregroundStyle(Color.collieText).textSelection(.enabled)
                        .fixedSize().padding(6)
                }
                .frame(maxHeight: 160)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(Color.collieSunken, in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("código \(language ?? "")", "code \(language ?? "")"))
        .accessibilityValue(code)
    }
}

/// A large `code` node: a read-only, plain-text `NSTextView` (no rich text, no link or data detection), mono, scrolling.
struct AgentCardCodeTextView: NSViewRepresentable {
    let code: String

    static func makeScrollView(_ code: String) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        if let tv = scroll.documentView as? NSTextView { configure(tv); set(tv, code) }
        return scroll
    }
    static func configure(_ tv: NSTextView) {
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textColor = .labelColor
        // no wrapping: long lines scroll sideways, like the small code
        tv.isHorizontallyResizable = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }
    /// The text as a plain string: the storage never gets attributes from the agent.
    static func set(_ tv: NSTextView, _ code: String) {
        guard tv.string != code else { return }
        tv.string = code
    }

    func makeNSView(context: Context) -> NSScrollView { Self.makeScrollView(code) }
    func updateNSView(_ v: NSScrollView, context: Context) {
        if let tv = v.documentView as? NSTextView { Self.set(tv, code) }
    }
}

struct AgentCardProgressNode: View {
    let label: String
    let value: Double
    let total: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(verbatim: label).font(.collieUI(12)).foregroundStyle(Color.collieText).lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: "\(Self.number(value))/\(Self.number(total))").font(.collieMono(10)).monospacedDigit()
                    .foregroundStyle(Color.collieMuted)
            }
            ProgressView(value: min(max(value, 0), max(total, 0)), total: max(total, .leastNonzeroMagnitude)).tint(Color.collieSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(tr("\(Self.number(value)) de \(Self.number(total))", "\(Self.number(value)) of \(Self.number(total))"))
    }

    static func number(_ d: Double) -> String {
        d.rounded() == d && abs(d) < 1e15 ? String(Int64(d)) : String(format: "%.2f", d)
    }
}

struct AgentCardChartNode: View {
    let style: AgentCardNode.ChartStyle
    let series: [AgentCardNode.Series]
    let labels: [String]

    struct Point: Identifiable {
        var id: String { "\(series)-\(index)" }
        var series: Int
        var name: String
        var index: Int
        /// The category's identity on the axis: the index, never the label (repeated labels or a label equal to the
        /// fallback must not merge categories, cd3-3).
        var x: String { String(index) }
        /// The axis text only.
        var label: String
        var y: Double
    }

    static func points(series: [AgentCardNode.Series], labels: [String]) -> [Point] {
        series.enumerated().flatMap { si, s in
            s.points.enumerated().map { i, y in
                Point(series: si, name: s.name, index: i, label: axisLabel(i, labels: labels), y: y)
            }
        }
    }
    static func axisLabel(_ i: Int, labels: [String]) -> String { i < labels.count ? labels[i] : String(i + 1) }

    private var points: [Point] { Self.points(series: series, labels: labels) }

    var body: some View {
        Chart(points) { p in
            if style == .line {
                LineMark(x: .value("x", p.x), y: .value("y", p.y)).foregroundStyle(by: .value("s", p.name))
            } else {
                BarMark(x: .value("x", p.x), y: .value("y", p.y)).foregroundStyle(by: .value("s", p.name))
                    .position(by: .value("s", p.name))
            }
        }
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    Text(verbatim: value.as(String.self).flatMap(Int.init).map { Self.axisLabel($0, labels: labels) } ?? "")
                }
            }
        }
        .frame(height: 120)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("gráfico de \(style == .line ? "linha" : "barras")", "\(style == .line ? "line" : "bar") chart"))
        .accessibilityValue(series.map { "\($0.name): \($0.points.map(AgentCardProgressNode.number).joined(separator: ", "))" }
            .joined(separator: "; "))
    }
}

struct AgentCardFormNode: View {
    let fields: [AgentCardNode.FormField]
    let submit: String
    let busy: Bool
    let touch: (AgentCardFloat.Touch) -> Void
    @State private var state: AgentCardFormState

    init(fields: [AgentCardNode.FormField], submit: String, busy: Bool, touch: @escaping (AgentCardFloat.Touch) -> Void) {
        self.fields = fields; self.submit = submit; self.busy = busy; self.touch = touch
        _state = State(initialValue: AgentCardFormState(fields: fields))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(fields, id: \.id) { f in field(f) }
            HStack {
                Spacer(minLength: 0)
                Button(submit) { touch(state.touch) }
                    .buttonStyle(CollieButtonStyle(.primary)).controlSize(.small).disabled(busy)
                    .accessibilityLabel(submit)
            }
        }
        // a card update that changes the fields rebuilds the state (kept: the fields with the same id and kind)
        .onChange(of: fields) { old, new in state = state.updated(from: old, to: new) }
    }

    @ViewBuilder private func field(_ f: AgentCardNode.FormField) -> some View {
        let label = f.required ? "\(f.label) *" : f.label
        switch f.kind {
        case .bool:
            Toggle(label, isOn: boolBinding(f.id)).font(.collieUI(12)).accessibilityLabel(label)
        case .choice:
            Picker(label, selection: textBinding(f.id)) {
                Text(verbatim: "—").tag("")
                ForEach(f.options, id: \.self) { o in Text(verbatim: o).tag(o) }
            }
            .font(.collieUI(12)).accessibilityLabel(label)
        case .multiline:
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: label).font(.collieUI(11)).foregroundStyle(Color.collieTextSecondary).accessibilityHidden(true)
                TextField(label, text: textBinding(f.id), prompt: f.placeholder.map { Text(verbatim: $0) }, axis: .vertical)
                    .lineLimit(3...6).textFieldStyle(.roundedBorder).font(.collieUI(12)).accessibilityLabel(label)
            }
        case .text, .number:
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: label).font(.collieUI(11)).foregroundStyle(Color.collieTextSecondary).accessibilityHidden(true)
                TextField(label, text: textBinding(f.id), prompt: f.placeholder.map { Text(verbatim: $0) })
                    .textFieldStyle(.roundedBorder).font(f.kind == .number ? .collieMono(12) : .collieUI(12)).accessibilityLabel(label)
            }
        }
    }

    private func textBinding(_ id: String) -> Binding<String> {
        Binding(get: { state.text(id) }, set: { state.values[id] = .text($0) })
    }
    private func boolBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { state.bool(id) }, set: { state.values[id] = .bool($0) })
    }
}

struct AgentCardButtonsNode: View {
    let buttons: [AgentCardNode.Button]
    let busy: Bool
    let touch: (AgentCardFloat.Touch) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(buttons, id: \.id) { b in
                let why = AgentCardFloat.disabledReason(b.action)
                Button(b.label) { touch(.button(b.id)) }
                    .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small)
                    .disabled(busy || why != nil)
                    .help(why ?? "")
                    .accessibilityLabel(b.label)
            }
            Spacer(minLength: 0)
        }
    }
}

struct AgentCardChecklistNode: View {
    let items: [AgentCardNode.CheckItem]
    let busy: Bool
    let touch: (AgentCardFloat.Touch) -> Void
    @State private var state: AgentCardChecklistState

    init(items: [AgentCardNode.CheckItem], busy: Bool, touch: @escaping (AgentCardFloat.Touch) -> Void) {
        self.items = items; self.busy = busy; self.touch = touch
        _state = State(initialValue: AgentCardChecklistState(items: items))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(items, id: \.id) { i in
                Toggle(i.label, isOn: Binding(get: { state.checked.contains(i.id) }, set: { _ in touch(state.toggle(i.id)) }))
                    .toggleStyle(.checkbox).font(.collieUI(12)).disabled(busy)
                    .accessibilityLabel(i.label)
            }
        }
        // the agent's update wins over the local marks
        .onChange(of: items) { _, new in state = AgentCardChecklistState(items: new) }
    }
}

/// cd4-2: a `kind: "process"` card: the App's state from the daemon (approval, phase in words **and** color, the
/// failure's reason, port, the log's last lines in a mono block) and only the buttons the spec lists and the state allows.
struct AgentCardProcessView: View {
    let process: AgentCardProcess
    let status: AgentCardProcessStatus?
    let busy: Bool
    let run: AgentCardRun

    static func color(_ s: AgentCardProcessStatus?) -> Color {
        guard let s else { return .collieMuted }
        switch s.approval {
        case .pending: return .collieAttention
        case .missing: return .collieDanger
        case .noService: return .collieMuted
        case .approved:
            switch s.phase {
            case .stopped: return .collieMuted
            case .starting: return .collieAccent
            case .running: return .collieSecondary
            case .failed: return .collieDanger
            }
        }
    }

    private var line: String { AgentCardFloat.statusLine(status, app: process.app) }
    private var approved: Bool { status?.approval == .approved }
    private var log: String { AgentCardFloat.logBlock(status, lines: process.logLines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: tr("app \(process.app)", "app \(process.app)")).font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary)
            if process.show.contains(.state) || !approved {
                HStack(spacing: 6) {
                    Circle().fill(Self.color(status)).frame(width: 8, height: 8).accessibilityHidden(true)
                    // the state in words too: never only a color
                    Text(verbatim: line).font(.collieUI(12, .medium)).foregroundStyle(Self.color(status))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(line)
            }
            if approved, let s = status {
                if s.phase == .failed, let reason = s.reason {
                    Text(verbatim: reason).font(.collieUI(11)).foregroundStyle(Color.collieDanger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let port = AgentCardFloat.portLine(process, s) {   // cd4-3: only starting / running
                    Text(verbatim: port).font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary)
                }
                if process.show.contains(.log), process.logLines > 0, !log.isEmpty {
                    AgentCardCodeNode(code: log, language: "log")
                }
            }
            HStack(spacing: 6) {
                ForEach(Array(AgentCardFloat.processButtons(process, status).enumerated()), id: \.offset) { _, b in
                    let name = AgentCardFloat.wireName(b.action)
                    let label = AgentCardFloat.label(b.action)
                    Button(label) { run("actions", .process(name)) }
                        .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small)
                        .disabled(busy || !b.enabled)
                        .accessibilityLabel(label)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// A frame whose spec the app refused: the stable code only, never the raw text.
struct AgentCardInvalidView: View {
    let code: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.collieDanger).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: tr("spec recusada pelo app", "spec refused by the app")).font(.collieUI(12, .medium))
                    .foregroundStyle(Color.collieText)
                Text(verbatim: code).font(.collieMono(11)).foregroundStyle(Color.collieDanger)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("spec recusada pelo app, \(code)", "spec refused by the app, \(code)"))
    }
}
