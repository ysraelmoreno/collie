#if COLLIE_INTERNAL
import SwiftUI
import CollieTheme

/// One command span as a row: name, caller, duration, bytes, result, age. Click: its span tree.
struct DebugCommandRow: View {
    let span: DebugPanel.Span
    var compact = false
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            HStack(spacing: CollieSpace.m) {
                Text(verbatim: span.command).font(.collieMono(11)).foregroundStyle(Color.collieText).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: span.fields["caller"] ?? "").foregroundStyle(Color.collieMuted).frame(width: 58, alignment: .leading)
                Text(verbatim: DebugFormat.ms(span.ms)).foregroundStyle(DebugFormat.color(ms: span.ms)).frame(width: 64, alignment: .trailing)
                if !compact {
                    Text(verbatim: "\(DebugFormat.bytes(Double(span.fields["bytesIn"] ?? "") ?? 0)) / \(DebugFormat.bytes(Double(span.fields["bytesOut"] ?? "") ?? 0))")
                        .foregroundStyle(Color.collieMuted).frame(width: 110, alignment: .trailing)
                }
                result.frame(width: 62, alignment: .leading)
                if !compact { Text(verbatim: "\(Int(span.agoMs / 1_000))s ago").foregroundStyle(Color.collieMuted).frame(width: 52, alignment: .trailing) }
            }
            .font(.collieMono(11)).padding(.vertical, 3).padding(.horizontal, 4).contentShape(Rectangle())
        }
        .buttonStyle(CollieRowButtonStyle())
    }

    private var result: some View {
        let r = span.fields["result"] ?? "?"
        return CollieTag(r, tone: r == "error" ? .danger : r == "wrapped" ? .secondary : .accent)
    }
}

struct DebugCommandsTab: View {
    @Bindable var model: DebugPanelModel
    var body: some View {
        let rows = DebugPanel.commands(model.spans, filter: model.commandFilter, slowOnly: model.slowOnly)
        VStack(alignment: .leading, spacing: CollieSpace.s) {
            HStack(spacing: CollieSpace.m) {
                TextField(text: $model.commandFilter, prompt: Text(verbatim: "filter: memory* | ask | result*")) { Text(verbatim: "Filter") }
                    .textFieldStyle(.plain).collieField(mono: true)
                Toggle(isOn: $model.slowOnly) { Text(verbatim: "≥ 500 ms") }.toggleStyle(.checkbox)
            }
            Text(verbatim: "\(rows.count) of \(model.spans.filter(\.isCommand).count) commands · last 90 s · newest first")
                .font(.collieUI(11)).foregroundStyle(Color.collieMuted)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { c in DebugCommandRow(span: c) { model.openTrace(c.id) } }
                }
            }
        }
        .padding(CollieSpace.l)
    }
}

/// One command's span tree as a waterfall: each span's bar placed in its root's time.
struct DebugTraceTab: View {
    @Bindable var model: DebugPanelModel
    var body: some View {
        VStack(alignment: .leading, spacing: CollieSpace.s) {
            if model.traceId == nil {
                DebugNotice(title: "No span picked", message: "Click a command (Commands, Slowest commands) or Trace → on the bottleneck.")
            } else if let e = model.traceError {
                DebugNotice(title: "Span \(model.traceId ?? "") is gone", message: e)
            } else if let root = model.trace {
                HStack {
                    Text(verbatim: root.name).font(.collieMono(12, .semibold)).foregroundStyle(Color.collieText)
                    Text(verbatim: DebugFormat.ms(root.ms)).font(.collieMono(12)).foregroundStyle(DebugFormat.color(ms: root.ms))
                    Spacer()
                    Button { Task { await model.loadTrace() } } label: { Text(verbatim: "Reload") }.buttonStyle(CollieButtonStyle(.quiet))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(root.flattened(), id: \.node.id) { item in row(item.node, depth: item.depth, root: root) }
                    }
                }
            } else {
                Text(verbatim: "Loading span \(model.traceId ?? "")…").font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            }
        }
        .padding(CollieSpace.l)
    }

    private func row(_ n: DebugPanel.TraceNode, depth: Int, root: DebugPanel.TraceNode) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: CollieSpace.m) {
                Text(verbatim: n.name).font(.collieMono(11)).foregroundStyle(Color.collieText).lineLimit(1)
                    .padding(.leading, CGFloat(depth) * 12).frame(width: 190, alignment: .leading)
                GeometryReader { g in
                    let total = max(root.ms, 0.001), start = max(0, root.agoMs - n.agoMs)
                    RoundedRectangle(cornerRadius: 2).fill(DebugFormat.color(ms: n.ms) == .collieText ? Color.collieSecondary : DebugFormat.color(ms: n.ms))
                        .frame(width: max(2, g.size.width * n.ms / total))
                        .offset(x: min(g.size.width - 2, g.size.width * start / total))
                }
                .frame(height: 8)
                Text(verbatim: DebugFormat.ms(n.ms)).font(.collieMono(11)).foregroundStyle(DebugFormat.color(ms: n.ms)).frame(width: 64, alignment: .trailing)
            }
            if !n.fields.isEmpty {
                Text(verbatim: n.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "  "))
                    .font(.collieMono(10)).foregroundStyle(Color.collieMuted).lineLimit(2)
                    .padding(.leading, CGFloat(depth) * 12)
            }
            if n.fields["work"] != nil || n.fields["terminal"] != nil {
                HStack(spacing: CollieSpace.m) {
                    if let w = n.fields["work"] { DebugLink(text: "Loop: work \(DebugLink.short(w)) →") { model.openLoop(work: w) } }
                    if let t = n.fields["terminal"] { DebugLink(text: "Sessions: \(DebugLink.short(t)) →") { model.openSessions(terminal: t) } }
                }
                .padding(.leading, CGFloat(depth) * 12)
            }
        }
        .padding(.vertical, 2)
    }
}

/// `debug.top --by cpu|rss|fds|threads`: the daemon and each child process, wall time per subsystem, slowest spans.
struct DebugResourcesTab: View {
    @Bindable var model: DebugPanelModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CollieSpace.l) {
                Picker(selection: $model.topSort) {
                    ForEach(["cpu", "rss", "fds", "threads"], id: \.self) { Text(verbatim: $0).tag($0) }
                } label: { Text(verbatim: "Sort by") }
                .pickerStyle(.segmented).frame(maxWidth: 320)
                if let top = model.top {
                    VStack(alignment: .leading, spacing: 2) {
                        DebugCap("Processes")
                        row(["process", "pid", "terminal", "CPU", "RSS", "thr", "fds"], header: true)
                        ForEach(top.processes) { p in
                            row([p.isDaemon == true ? "collied (daemon)" : p.name, "\(p.pid)", p.terminal.map { String($0.prefix(8)) } ?? "–",
                                 String(format: "%.1f%%", p.cpuPercent), DebugFormat.bytes(Double(p.residentBytes)), "\(p.threads)", "\(p.fds)"])
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        DebugCap("Wall time per subsystem · last minute")
                        ForEach(top.subsystems, id: \.name) { s in row([s.name, "\(s.count) spans", DebugFormat.ms(s.totalMs)]) }
                        if top.subsystems.isEmpty { Text(verbatim: "No spans in the last minute.").font(.collieUI(12)).foregroundStyle(Color.collieMuted) }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        DebugCap("Spans by total time · last minute")
                        ForEach(top.slowest.prefix(12), id: \.name) { s in
                            row([s.name, "\(s.count)×", "max \(DebugFormat.ms(s.maxMs ?? 0))", DebugFormat.ms(s.totalMs)])
                        }
                    }
                } else {
                    Text(verbatim: "Reading debug.top…").font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                }
            }
            .padding(CollieSpace.l)
        }
    }

    private func row(_ cells: [String], header: Bool = false) -> some View {
        HStack(spacing: CollieSpace.m) {
            ForEach(Array(cells.enumerated()), id: \.offset) { i, c in
                Text(verbatim: c).lineLimit(1).frame(maxWidth: i == 0 ? .infinity : nil, alignment: i == 0 ? .leading : .trailing)
                    .frame(minWidth: i == 0 ? 0 : 48, alignment: .trailing)
            }
        }
        .font(.collieMono(11, header ? .medium : .regular)).foregroundStyle(header ? Color.collieMuted : Color.collieText).padding(.vertical, 2)
    }
}

/// The layer over the tabs: a node's or a wire's numbers and its latest calls. Esc or × closes it.
struct DebugDetailLayer: View {
    @Bindable var model: DebugPanelModel
    let detail: DebugPanelModel.Detail

    var body: some View {
        VStack(alignment: .leading, spacing: CollieSpace.m) {
            HStack {
                Text(verbatim: title).font(.collieUI(13, .semibold)).foregroundStyle(Color.collieText)
                CollieTag(healthText, tone: tone)
                Spacer()
                Button { model.detail = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(CollieButtonStyle(.quiet, iconOnly: true)).accessibilityLabel(Text(verbatim: "Close the detail"))
            }
            Text(verbatim: what).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: CollieSpace.l) {
                cell("calls/min", "\(Int(stat.rate))"); cell("p50", DebugFormat.ms(stat.p50)); cell("p95", DebugFormat.ms(stat.p95))
                cell("errors", "\(stat.errors)")
            }
            if let b = model.map.bottleneck, onThis(b) {
                DebugCallout(tier: .danger) { Text(verbatim: "Bottleneck here: \(b.span) \(DebugFormat.ms(b.stall)) of a \(DebugFormat.ms(b.total)) command; daemon work elsewhere \(DebugFormat.ms(b.work)).") }
            }
            if let w = model.map.wait, onThis(w) {
                DebugCallout(tier: .attention) { Text(verbatim: "Waiting on the agent: turn waits \(DebugFormat.ms(w.stall)), daemon work \(DebugFormat.ms(w.work)).") }
            }
            DebugCap("Latest calls")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(calls.prefix(10)) { s in
                        Button { model.openTrace(s.id) } label: {
                            HStack {
                                Text(verbatim: s.name).lineLimit(1)
                                Spacer()
                                Text(verbatim: DebugFormat.ms(s.ms)).foregroundStyle(DebugFormat.color(ms: s.ms))
                                Text(verbatim: "\(Int(s.agoMs / 1_000))s ago").foregroundStyle(Color.collieMuted).frame(width: 52, alignment: .trailing)
                            }
                            .font(.collieMono(11)).padding(.vertical, 2).contentShape(Rectangle())
                        }
                        .buttonStyle(CollieRowButtonStyle())
                    }
                    if calls.isEmpty { Text(verbatim: "Nothing in the last 90 s.").font(.collieUI(12)).foregroundStyle(Color.collieMuted) }
                }
            }
            .frame(maxHeight: 180)
            if case .wire(let w) = detail, !calls.isEmpty {
                Button { model.jump(to: w) } label: { Text(verbatim: "Show in Commands →") }.buttonStyle(CollieButtonStyle(.secondary))
            }
            if case .engine(let e) = detail, e != .app {
                Button { model.open(e) } label: { Text(verbatim: "Open \(DebugPanel.tab(for: e).title) →") }.buttonStyle(CollieButtonStyle(.secondary))
            }
        }
        .padding(CollieSpace.l)
        .background(RoundedRectangle(cornerRadius: CollieRadius.card).fill(Color.collieRaised))
        .overlay(RoundedRectangle(cornerRadius: CollieRadius.card).strokeBorder(Color.collieBorder))
        .shadow(color: .black.opacity(0.3), radius: 14, y: -2)
        .padding(CollieSpace.m)
    }

    private var stat: DebugPanel.Stat {
        switch detail {
        case .engine(let e): model.map.nodes[e] ?? DebugPanel.Stat()
        case .wire(let w): model.map.wires[w] ?? DebugPanel.Stat()
        }
    }

    private var calls: [DebugPanel.Span] {
        switch detail {
        case .engine(let e):
            model.spans.filter { DebugPanel.engine(span: $0.name) == e || ($0.isCommand && DebugPanel.engine(command: $0.command) == e) }
                .sorted { $0.agoMs < $1.agoMs }
        case .wire(let w): (model.map.calls[w] ?? []).sorted { $0.agoMs < $1.agoMs }
        }
    }

    private func onThis(_ s: DebugPanel.Stall) -> Bool {
        switch detail {
        case .engine(let e): s.engine == e
        case .wire(let w): s.wire == w
        }
    }

    private var title: String {
        switch detail {
        case .engine(let e): e.title
        case .wire(let w): "\(w.from.title) → \(w.to.title)"
        }
    }

    private var what: String {
        switch detail {
        case .engine(let e): model.map.notes[e] ?? ""
        case .wire(let w) where w.from == .app: "Every command from the app, the CLI and the agents' terminals (cmd.* spans)."
        case .wire(let w) where w.from == .router: "Commands the router hands to \(w.to.rawValue), and \(w.to.rawValue) spans begun under another command."
        case .wire(let w) where w == DebugPanel.Wire(.loop, .sessions): "Loop effects that hand work to a session: summon, ask, nudges, the wait for the agent's turn."
        case .wire(let w): "\(w.to.rawValue) spans begun under a \(w.from.rawValue) span."
        }
    }

    private var healthText: String {
        switch stat.health {
        case .idle: "idle"
        case .ok: "healthy"
        case .slow: stat.agent ? "waiting" : "slow"
        case .over: "over budget"
        }
    }

    private var tone: CollieTag.Tone {
        switch stat.health {
        case .idle: .neutral
        case .ok: .accent
        case .slow: .attention
        case .over: .danger
        }
    }

    private func cell(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: k).font(.collieMono(10)).foregroundStyle(Color.collieMuted)
            Text(verbatim: v).font(.collieMono(13, .medium)).foregroundStyle(Color.collieText)
        }
    }
}
#endif
