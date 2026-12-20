#if COLLIE_INTERNAL
import SwiftUI
import CollieCore
import CollieTheme

/// A short id (a UUID's first 8) that opens another tab: a work → Loop, a terminal → Sessions, a span → Trace.
struct DebugLink: View {
    let text: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(verbatim: text).underline() }
            .buttonStyle(.plain).font(.collieMono(11)).foregroundStyle(Color.collieAccent)
    }
    static func short(_ id: String) -> String { String(id.prefix(8)) }
}

/// Per work, the attempts the ring holds: each one's phase, packet, effects (with time) and phase changes.
struct DebugLoopTab: View {
    @Bindable var model: DebugPanelModel
    var body: some View {
        let all = DebugPanel.attempts(model.spans)
        let shown = model.focusWork.map { w in all.filter { $0.work == w } } ?? all
        ScrollView {
            VStack(alignment: .leading, spacing: CollieSpace.m) {
                DebugFocusBar(label: model.focusWork.map { "work \(DebugLink.short($0))" }) { model.focusWork = nil }
                if shown.isEmpty {
                    DebugNotice(title: "No attempts in the last 90 s", message: "The loop records loop.attempt, loop.effect, loop.event and loop.packet while a work runs.")
                }
                ForEach(shown) { a in attempt(a) }
            }
            .padding(CollieSpace.l)
        }
    }

    private func attempt(_ a: DebugPanel.Attempt) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: CollieSpace.m) {
                DebugLink(text: "work \(DebugLink.short(a.work))") { model.focusWork = a.work }
                Text(verbatim: "task \(a.task) · attempt \(a.attempt)").font(.collieMono(11)).foregroundStyle(Color.collieText)
                CollieTag(a.running ? "running" : "ended", tone: a.running ? .attention : .neutral)
                if let p = a.phase { Text(verbatim: p).font(.collieMono(11)).foregroundStyle(Color.collieMuted) }
                Spacer()
                Text(verbatim: DebugFormat.ms(a.ms)).font(.collieMono(11)).foregroundStyle(DebugFormat.color(ms: a.ms))
                if let s = a.span { DebugLink(text: "Trace →") { model.openTrace(s.id) } }
            }
            if let p = a.packet {
                Text(verbatim: "packet \(p.fields["tokens"] ?? "?") tok · fits \(p.fields["fits"] ?? "?") · memories \(p.fields["memories"] ?? "0")"
                     + ((p.fields["cut"] ?? "").isEmpty ? "" : " · cut \(p.fields["cut"] ?? "")"))
                    .font(.collieMono(10)).foregroundStyle(Color.collieTextSecondary)
            }
            ForEach(a.effects) { e in
                HStack {
                    Text(verbatim: e.fields["effect"] ?? "?").frame(width: 130, alignment: .leading)
                    Text(verbatim: e.fields["phase"] ?? "").foregroundStyle(Color.collieMuted).lineLimit(1)
                    Spacer()
                    Text(verbatim: DebugFormat.ms(e.ms)).foregroundStyle(DebugPanel.isAgentWait(e) ? Color.collieMuted : DebugFormat.color(ms: e.ms))
                }
                .font(.collieMono(11)).foregroundStyle(Color.collieText)
            }
            if !a.events.isEmpty {
                Text(verbatim: a.events.map { "\($0.fields["event"] ?? "?") → \($0.fields["to"] ?? "?")" }.joined(separator: "  ·  "))
                    .font(.collieMono(10)).foregroundStyle(Color.collieMuted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(CollieSpace.m)
        .background(RoundedRectangle(cornerRadius: CollieRadius.card).fill(Color.collieRaised))
    }
}

/// Per terminal: turns, git waits, the Stop hook's ask, rotations, memory injected, its process tree's CPU and memory.
struct DebugSessionsTab: View {
    @Bindable var model: DebugPanelModel
    var body: some View {
        let all = DebugPanel.sessions(model.spans, latest: model.samples.last)
        let shown = model.focusTerminal.map { t in all.filter { $0.id == t } } ?? all
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                DebugFocusBar(label: model.focusTerminal.map { "terminal \(DebugLink.short($0))" }) { model.focusTerminal = nil }
                row(["terminal", "turns", "last", "git wait", "stopAsk p95", "rotation", "inj tok", "CPU", "RSS"], header: true)
                ForEach(shown) { s in
                    HStack(spacing: CollieSpace.m) {
                        DebugLink(text: DebugLink.short(s.id)) { model.focusTerminal = s.id }.frame(width: 70, alignment: .leading)
                        row(["\(s.turns)\(s.continued > 0 ? "+\(s.continued)" : "")",
                             s.lastTurnAgoMs.map { "\(Int($0 / 1_000))s" } ?? "–",
                             s.gitWaitMs.isEmpty ? "–" : DebugFormat.ms(s.gitWaitMs.reduce(0, +)),
                             s.stopAskMs.isEmpty ? "–" : DebugFormat.ms(DebugPanel.quantile(s.stopAskMs, 0.95)),
                             s.lastRotation ?? "–", s.injections.isEmpty ? "–" : "\(s.injectedTokens)",
                             s.procs.isEmpty ? "–" : String(format: "%.1f%%", s.cpu),
                             s.procs.isEmpty ? "–" : DebugFormat.bytes(Double(s.rss))])
                    }
                }
                if shown.isEmpty {
                    DebugNotice(title: "No sessions seen", message: "Terminals show up once they end a turn, get rotation advice, get memory injected or run a process.")
                }
            }
            .padding(CollieSpace.l)
        }
    }

    private func row(_ cells: [String], header: Bool = false) -> some View {
        HStack(spacing: CollieSpace.m) {
            ForEach(Array(cells.enumerated()), id: \.offset) { i, c in
                Text(verbatim: c).lineLimit(1).frame(minWidth: header && i == 0 ? 70 : 44, alignment: header && i == 0 ? .leading : .trailing)
            }
        }
        .font(.collieMono(11, header ? .medium : .regular)).foregroundStyle(header ? Color.collieMuted : Color.collieText).padding(.vertical, 2)
    }
}

/// Wraps, state writes, the result store, rotations, memory injection by channel and the dreaming gate.
struct DebugMemoryTab: View {
    @Bindable var model: DebugPanelModel
    var body: some View {
        let c = DebugPanel.context(model.spans), dirs = model.samples.last?.dirBytes ?? [:]
        ScrollView {
            VStack(alignment: .leading, spacing: CollieSpace.l) {
                section("Context engines · last 90 s", [
                    ("wraps", "\(c.wraps)" + (c.wrapMs.isEmpty ? "" : " · p95 \(DebugFormat.ms(DebugPanel.quantile(c.wrapMs, 0.95)))")),
                    ("state writes", "\(c.stateWrites) · \(DebugFormat.bytes(Double(c.stateBytes)))"),
                    ("results stored", "\(c.resultPuts) · \(DebugFormat.bytes(Double(c.resultBytes)))"),
                    ("results evicted", "\(c.evictions)"),
                    ("rotations", c.rotations.isEmpty ? "–" : c.rotations.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · ")),
                ])
                section("Memory injected · last 90 s", c.injections.isEmpty ? [("–", "no memory.inject")] :
                    c.injections.sorted { $0.key < $1.key }.map { ($0.key, "\($0.value.count)× · \($0.value.tokens) tok") })
                section("Dreaming gate · last 90 s", [
                    ("last", c.lastDream.map { "\($0.fields["outcome"] ?? "?") \(Int($0.agoMs / 1_000))s ago" } ?? "not checked in the window"),
                    ("outcomes", c.dreamGates.isEmpty ? "–" : c.dreamGates.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · ")),
                ])
                section("Folders on disk", ["results", "state", "attempts", "metrics", "memory"].map { ($0, dirs[$0].map { DebugFormat.bytes(Double($0)) } ?? "–") })
                section("Since the daemon started", ["ctx.", "memory.", "dream."].flatMap { DebugPanel.counters(model.status, prefix: $0) }
                    .map { ($0.name, "\($0.count)") })
            }
            .padding(CollieSpace.l)
        }
    }

    private func section(_ title: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            DebugCap(title)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack {
                    Text(verbatim: r.0).foregroundStyle(Color.collieTextSecondary)
                    Spacer()
                    Text(verbatim: r.1).foregroundStyle(Color.collieText).lineLimit(1)
                }
                .font(.collieMono(11)).padding(.vertical, 1)
            }
        }
    }
}

/// One lane per engine over the window, newest on the right; bars are spans, ticks are marks. Click: Trace.
struct DebugTimelineTab: View {
    @Bindable var model: DebugPanelModel
    @State private var window: Double = 30_000
    var body: some View {
        let lanes = DebugPanel.lanes(model.spans, window: window)
        VStack(alignment: .leading, spacing: CollieSpace.s) {
            Picker(selection: $window) {
                ForEach([10_000.0, 30_000, 90_000], id: \.self) { Text(verbatim: "\(Int($0 / 1_000)) s").tag($0) }
            } label: { Text(verbatim: "Window") }
            .pickerStyle(.segmented).frame(maxWidth: 240)
            ForEach(lanes, id: \.engine) { lane in
                HStack(spacing: CollieSpace.m) {
                    Button { model.tab = DebugPanel.tab(for: lane.engine) } label: { Text(verbatim: lane.engine.title) }
                        .buttonStyle(.plain).font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary).frame(width: 80, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.collieRaised)
                            ForEach(lane.bars) { b in bar(b, width: g.size.width, color: DebugPathBar.color(lane.engine)) }
                        }
                    }
                    .frame(height: 18)
                }
            }
            HStack {
                Text(verbatim: "−\(Int(window / 1_000)) s"); Spacer(); Text(verbatim: "now")
            }
            .font(.collieMono(10)).foregroundStyle(Color.collieMuted).padding(.leading, 80 + CollieSpace.m)
        }
        .padding(CollieSpace.l)
    }

    private func bar(_ b: DebugPanel.Bar, width: CGFloat, color: Color) -> some View {
        let x = width * (1 - min(b.start, window) / window)
        let w = b.isMark ? 2 : max(2, width * (min(b.start, window) - b.end) / window)
        return Button { model.openTrace(b.span.id) } label: {
            Rectangle().fill(b.isMark ? Color.collieText : color).frame(width: w, height: b.isMark ? 18 : 12)
        }
        .buttonStyle(.plain).offset(x: x).help(Text(verbatim: "\(b.span.name) · \(DebugFormat.ms(b.span.ms))"))
    }
}

/// "Showing only …  × all": the focus a cross-link set.
struct DebugFocusBar: View {
    let label: String?
    let clear: () -> Void
    var body: some View {
        if let label {
            HStack {
                Text(verbatim: "Only \(label)").font(.collieUI(11)).foregroundStyle(Color.collieTextSecondary)
                Button(action: clear) { Text(verbatim: "Show all") }.buttonStyle(CollieButtonStyle(.quiet))
            }
        }
    }
}
#endif
