#if COLLIE_INTERNAL
import SwiftUI
import CollieCore
import CollieTheme

/// Overview: the connected engines map, the bottleneck and wait callouts, the resource tiles, gauges, slowest commands.
struct DebugOverview: View {
    @Bindable var model: DebugPanelModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CollieSpace.l) {
                HStack {
                    DebugCap("Engines · who calls whom")
                    Spacer()
                    Text(verbatim: "click a node or a wire").font(.collieUI(11)).foregroundStyle(Color.collieMuted)
                    Toggle(isOn: $model.showPath) { Text(verbatim: "Show bottleneck path") }
                        .toggleStyle(.button).controlSize(.small)
                        .tint(model.showPath ? Color.collieDanger : nil)
                }
                DebugEnginesMap(model: model)
                callouts
                tiles
                gauges
                slowest
            }
            .padding(CollieSpace.l)
        }
    }

    @ViewBuilder private var callouts: some View {
        let m = model.map
        if let b = m.bottleneck, let c = b.command {
            DebugCallout(tier: .danger, action: ("Trace →", { model.openTrace(c.id) })) {
                Text(verbatim: "Bottleneck: \(b.span) ").bold() + Text(verbatim: b.unbroken
                    ? "\(DebugFormat.ms(b.stall)) (\(c.command), \(c.fields["caller"] ?? "?")) with no probe inside it: the time is not broken down."
                    : "\(DebugFormat.ms(b.stall)) of a \(DebugFormat.ms(b.total)) command (\(c.command), \(c.fields["caller"] ?? "?")); daemon work elsewhere \(DebugFormat.ms(b.work)).")
            }
        } else {
            let slow = model.spans.filter(\.isCommand).max { $0.ms < $1.ms }
            Text(verbatim: slow.map { "No bottleneck: the slowest command in 90 s (\($0.command)) took \(DebugFormat.ms($0.ms))." } ?? "No commands in the last 90 s.")
                .font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
        }
        if let w = m.wait {
            DebugCallout(tier: .attention, action: ("Loop →", { model.tab = .loop })) {
                Text(verbatim: "Loop waits on the agent: ").bold() + Text(verbatim: "turn waits \(DebugFormat.ms(w.stall)), daemon work \(DebugFormat.ms(w.work)). The time is the agent's, not the daemon's, so it is a wait, not the bottleneck.")
            }
        }
        if !m.stalls.isEmpty {
            Text(verbatim: "Ranked by stall ÷ daemon work: " + m.stalls.map { "\($0.engine.rawValue) \($0.work > 0 ? "\(Int($0.ratio.rounded()))×" : "no work around it")\($0.agent ? " (agent's turn, excluded)" : "")" }.joined(separator: " · "))
                .font(.collieUI(11)).foregroundStyle(Color.collieMuted)
        }
        if model.showPath, let p = m.path { DebugPathBar(path: p) }
    }

    private var tiles: some View {
        let s = model.samples
        let cols = [GridItem(.adaptive(minimum: 190), spacing: CollieSpace.m)]
        return LazyVGrid(columns: cols, spacing: CollieSpace.m) {
            DebugTile(title: "collied CPU", value: s.last.map { String(format: "%.1f", $0.cpuPercent) } ?? "–", unit: "%", values: s.map(\.cpuPercent))
            DebugTile(title: "Resident memory", value: s.last.map { "\($0.residentBytes / 1_048_576)" } ?? "–", unit: "MB", values: s.map { Double($0.residentBytes) })
            DebugTile(title: "Threads", value: s.last.map { "\($0.threads)" } ?? "–", unit: "", values: s.map { Double($0.threads) })
            DebugTile(title: "Open fds", value: s.last.map { "\($0.fds)" } ?? "–", unit: "", values: s.map { Double($0.fds) })
        }
    }

    @ViewBuilder private var gauges: some View {
        VStack(alignment: .leading, spacing: CollieSpace.s) {
            DebugCap("Queue depths")
            let g = model.status?.gauges ?? [:]
            Text(verbatim: "No queue gauges are recorded yet." + (g.isEmpty ? "" : " Gauges: " + g.sorted { $0.key < $1.key }.map { "\($0.key) \(Int($0.value))" }.joined(separator: " · ")))
                .font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary)
        }
    }

    private var slowest: some View {
        VStack(alignment: .leading, spacing: CollieSpace.xs) {
            DebugCap("Slowest commands · last minute")
            let rows = model.spans.filter { $0.isCommand && $0.agoMs <= 60_000 }.sorted { $0.ms > $1.ms }.prefix(6)
            if rows.isEmpty { Text(verbatim: "None.").font(.collieUI(12)).foregroundStyle(Color.collieMuted) }
            ForEach(Array(rows)) { c in DebugCommandRow(span: c, compact: true) { model.openTrace(c.id) } }
        }
    }
}

/// The map itself. Nodes and labels are views; the wires and their pulses are one Canvas, redrawn at most 30 times a
/// second only while the Overview shows and nothing covers it.
struct DebugEnginesMap: View {
    @Bindable var model: DebugPanelModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let lay = DebugMapLayout(size: geo.size)
            let m = model.map
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: CollieRadius.card).fill(Color.collieSunken)
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || model.detail != nil)) { tl in
                    Canvas { gc, _ in draw(&gc, lay, m, t: tl.date.timeIntervalSinceReferenceDate) }
                }
                ForEach(m.drawn) { w in label(w, lay, m) }
                ForEach(DebugPanel.Engine.allCases, id: \.self) { e in node(e, lay, m) }
                if let b = m.bottleneck { badge(b, lay) }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { p in if let w = lay.wire(near: p, in: m.drawn) { model.detail = .wire(w) } }
        }
        .frame(height: 330)
        .overlay(alignment: .bottomLeading) { legend.padding(CollieSpace.m) }
    }

    private func onPath(_ w: DebugPanel.Wire) -> Bool { !model.showPath || model.map.path?.wires.contains(w) == true }
    private func onPath(_ e: DebugPanel.Engine) -> Bool { !model.showPath || model.map.path?.nodes.contains(e) == true }

    private func health(_ w: DebugPanel.Wire, _ m: DebugPanel.Map) -> DebugPanel.Health {
        m.bottleneck?.wire == w ? .over : m.wires[w]?.health ?? .idle
    }

    private func draw(_ gc: inout GraphicsContext, _ lay: DebugMapLayout, _ m: DebugPanel.Map, t: Double) {
        let maxR = max(1, m.wires.values.map(\.rate).max() ?? 1)
        for w in m.drawn {
            let (a, b) = lay.ends(w)
            let s = m.wires[w] ?? DebugPanel.Stat()
            let color = DebugFormat.color(health(w, m)).opacity(onPath(w) ? 1 : 0.18)
            let width = 1.5 + 5.5 * (min(s.rate, maxR) / maxR).squareRoot()
            var line = Path(); line.move(to: a); line.addLine(to: b)
            gc.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: s.health == .idle ? [3, 4] : []))
            let ang = atan2(b.y - a.y, b.x - a.x), len: CGFloat = 9
            var head = Path()
            head.move(to: b)
            head.addLine(to: CGPoint(x: b.x - len * cos(ang - 0.45), y: b.y - len * sin(ang - 0.45)))
            head.addLine(to: CGPoint(x: b.x - len * cos(ang + 0.45), y: b.y - len * sin(ang + 0.45)))
            head.closeSubpath()
            gc.fill(head, with: .color(color))
            // pulses: more dots for more calls, slower dots for slower calls
            let n = s.rate > 0 ? min(4, Int((s.rate / 8).rounded(.up))) : 0
            let period = s.p95 >= 5_000 ? 4.2 : s.p95 >= 500 ? 2.6 : 1.4
            for i in 0..<n {
                let f = reduceMotion ? (Double(i) + 0.5) / Double(n) : (t / period + Double(i) / Double(n)).truncatingRemainder(dividingBy: 1)
                let p = CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
                gc.fill(Path(ellipseIn: CGRect(x: p.x - 2.8, y: p.y - 2.8, width: 5.6, height: 5.6)), with: .color(color))
            }
        }
    }

    @ViewBuilder private func label(_ w: DebugPanel.Wire, _ lay: DebugMapLayout, _ m: DebugPanel.Map) -> some View {
        let s = m.wires[w] ?? DebugPanel.Stat()
        let isB = m.bottleneck?.wire == w
        if !lay.narrow || isB, s.health != .idle || !lay.narrow {
            let (a, b) = lay.ends(w)
            let text = s.health == .idle ? "idle" : "\(isB ? "⚠ " : "")\(DebugFormat.rate(s.rate)) · p95 \(DebugFormat.ms(s.p95))"
            Text(verbatim: text).font(.collieMono(10)).foregroundStyle(DebugFormat.color(health(w, m)))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color.collieSunken.opacity(0.9)))
                .opacity(onPath(w) ? 1 : 0.25)
                .position(x: min(max((a.x + b.x) / 2, 60), lay.size.width - 60), y: (a.y + b.y) / 2 - (w == DebugPanel.Wire(.app, .router) ? 16 : 0))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func node(_ e: DebugPanel.Engine, _ lay: DebugMapLayout, _ m: DebugPanel.Map) -> some View {
        let p = lay.point(e), size = lay.size(e)
        if e == .app {
            Text(verbatim: lay.narrow ? "app/CLI" : e.title).font(.collieMono(11)).foregroundStyle(Color.collieTextSecondary)
                .frame(width: size.width, height: size.height)
                .background(RoundedRectangle(cornerRadius: size.height / 2).fill(Color.collieSurface))
                .overlay(RoundedRectangle(cornerRadius: size.height / 2).strokeBorder(Color.collieBorder))
                .position(p)
        } else {
            let s = m.nodes[e] ?? DebugPanel.Stat()
            let isB = m.bottleneck?.engine == e, isW = m.wait?.engine == e
            let h: DebugPanel.Health = isB ? .over : s.health
            Button { model.detail = .engine(e) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Circle().fill(DebugFormat.color(h)).frame(width: 6, height: 6)
                        Text(verbatim: e.title).font(.collieUI(12, .semibold)).foregroundStyle(Color.collieText)
                    }
                    if !lay.narrow {
                        Text(verbatim: m.notes[e] ?? "").lineLimit(1)
                        Text(verbatim: s.health == .idle ? "idle" : "\(DebugFormat.rate(s.rate)) · p95 \(DebugFormat.ms(s.p95))").lineLimit(1)
                    }
                }
                .font(.collieMono(10)).foregroundStyle(Color.collieTextSecondary)
                .padding(.horizontal, 8).frame(width: size.width, height: size.height, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.collieRaised))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isB ? Color.collieDanger : isW ? Color.collieAttention : Color.collieBorder,
                                                                       style: StrokeStyle(lineWidth: isB || isW ? 2 : 1, dash: isW && !isB ? [4, 3] : [])))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(onPath(e) ? 1 : 0.35)
            .position(p)
            .accessibilityLabel(Text(verbatim: "\(e.title)\(isB ? ", bottleneck" : ""), \(m.notes[e] ?? "")"))
        }
    }

    private func badge(_ b: DebugPanel.Stall, _ lay: DebugMapLayout) -> some View {
        let p = lay.point(b.engine), size = lay.size(b.engine), low = p.y > lay.size.height / 2
        return Text(verbatim: b.unbroken ? "bottleneck · no probe inside" : "bottleneck · \(Int(b.ratio.rounded()))× stall/work")
            .font(.collieMono(10, .semibold)).foregroundStyle(Color.collieOnAccent)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.collieDanger))
            .fixedSize()
            .position(x: min(p.x, lay.size.width - 90), y: low ? p.y - size.height / 2 - 12 : p.y + size.height / 2 + 12)
            .allowsHitTesting(false)
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach([(Color.collieAccent, "p95 < 500 ms"), (.collieAttention, "< 5 s or waiting"), (.collieDanger, "≥ 5 s")], id: \.1) { c, t in
                HStack(spacing: 4) { Capsule().fill(c).frame(width: 12, height: 3); Text(verbatim: t) }
            }
            Text(verbatim: "thickness = calls/min · dots = live traffic")
        }
        .font(.collieMono(10)).foregroundStyle(Color.collieMuted).lineLimit(1).minimumScaleFactor(0.7)
        .allowsHitTesting(false)
    }
}

/// Where the map puts things: fractions of its box (the prototype's), node sizes by width.
struct DebugMapLayout {
    let size: CGSize
    var narrow: Bool { size.width < 560 }
    static let fractions: [DebugPanel.Engine: CGPoint] = [
        .app: CGPoint(x: 0.05, y: 0.5), .router: CGPoint(x: 0.28, y: 0.5), .loop: CGPoint(x: 0.58, y: 0.14),
        .sessions: CGPoint(x: 0.94, y: 0.14), .context: CGPoint(x: 0.58, y: 0.86), .memory: CGPoint(x: 0.94, y: 0.86),
        .dreaming: CGPoint(x: 0.94, y: 0.5)]

    func size(_ e: DebugPanel.Engine) -> CGSize {
        if e == .app { return narrow ? CGSize(width: 58, height: 24) : CGSize(width: 72, height: 30) }
        return narrow ? CGSize(width: 88, height: 28) : CGSize(width: min(170, max(118, size.width * 0.15)), height: 58)
    }

    func point(_ e: DebugPanel.Engine) -> CGPoint {
        let n = size(.router), padX = n.width / 2 + 6, padY = n.height / 2 + 14
        let f = Self.fractions[e] ?? .zero
        let x = e == .app ? (narrow ? 26 : 36) + 6 : padX + f.x * (size.width - 2 * padX)
        return CGPoint(x: x, y: padY + f.y * (size.height - 40 - 2 * padY))   // 40: the legend's strip
    }

    /// A wire's ends, clipped to its nodes' boxes.
    func ends(_ w: DebugPanel.Wire) -> (CGPoint, CGPoint) {
        let a = point(w.from), b = point(w.to), ha = size(w.from), hb = size(w.to)
        return (clip(a, toward: b, ha.width / 2 + 3, ha.height / 2 + 3), clip(b, toward: a, hb.width / 2 + 5, hb.height / 2 + 5))
    }

    private func clip(_ c: CGPoint, toward o: CGPoint, _ hw: CGFloat, _ hh: CGFloat) -> CGPoint {
        let dx = o.x - c.x, dy = o.y - c.y
        let t = min(dx == 0 ? .infinity : hw / abs(dx), dy == 0 ? .infinity : hh / abs(dy))
        return CGPoint(x: c.x + dx * t, y: c.y + dy * t)
    }

    /// The wire within 8 pt of `p`, the nearest.
    func wire(near p: CGPoint, in wires: [DebugPanel.Wire]) -> DebugPanel.Wire? {
        wires.map { w -> (DebugPanel.Wire, CGFloat) in
            let (a, b) = ends(w)
            let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let t = l2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
            return (w, hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy)))
        }
        .filter { $0.1 <= 8 }.min { $0.1 < $1.1 }?.0
    }
}

/// The critical path of the slowest command: one bar, a segment per engine hop.
struct DebugPathBar: View {
    let path: DebugPanel.Path
    var body: some View {
        let total = max(1, path.hops.reduce(0) { $0 + $1.ms })
        VStack(alignment: .leading, spacing: CollieSpace.xs) {
            HStack { DebugCap("Critical path · \(path.command.command)"); Spacer(); Text(verbatim: DebugFormat.ms(path.command.ms)).font(.collieMono(11)) }
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(Array(path.hops.enumerated()), id: \.offset) { _, h in
                        Rectangle().fill(Self.color(h.engine)).frame(width: max(2, g.size.width * h.ms / total))
                    }
                }
            }
            .frame(height: 8).clipShape(RoundedRectangle(cornerRadius: 3))
            Text(verbatim: path.hops.map { "\($0.engine.rawValue) \(DebugFormat.ms($0.ms)) (\($0.top))" }.joined(separator: " · "))
                .font(.collieMono(10)).foregroundStyle(Color.collieTextSecondary)
        }
    }
    static func color(_ e: DebugPanel.Engine) -> Color {
        switch e {
        case .router, .app: .collieSecondary
        case .memory: .collieDanger
        case .context: .collieAccent
        case .loop: .collieAttention
        case .sessions, .dreaming: .collieTextSecondary
        }
    }
}

struct DebugCap: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(verbatim: text.uppercased()).font(.collieMono(10, .medium)).foregroundStyle(Color.collieMuted).kerning(0.6) }
}

struct DebugCallout<Body: View>: View {
    let tier: CollieTier
    let action: (String, () -> Void)?
    @ViewBuilder let text: () -> Body
    init(tier: CollieTier, action: (String, () -> Void)? = nil, @ViewBuilder text: @escaping () -> Body) {
        self.tier = tier; self.action = action; self.text = text
    }
    var body: some View {
        HStack(alignment: .top, spacing: CollieSpace.m) {
            text().font(.collieUI(12)).foregroundStyle(Color.collieText).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action { Button(action: action.1) { Text(verbatim: action.0) }.buttonStyle(CollieButtonStyle(.quiet)) }
        }
        .padding(CollieSpace.ml)
        .background(RoundedRectangle(cornerRadius: CollieRadius.field).fill(tier.tint))
        .overlay(RoundedRectangle(cornerRadius: CollieRadius.field).strokeBorder(tier.color.opacity(0.5)))
    }
}

struct DebugTile: View {
    let title: String, value: String, unit: String, values: [Double]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { DebugCap(title); Spacer(); Text(verbatim: "2 min").font(.collieMono(10)).foregroundStyle(Color.collieMuted) }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(verbatim: value).font(.collieMono(18, .medium)).foregroundStyle(Color.collieText)
                Text(verbatim: unit).font(.collieMono(10)).foregroundStyle(Color.collieMuted)
            }
            DebugSparkline(values: values).frame(height: 22)
        }
        .padding(CollieSpace.ml)
        .background(RoundedRectangle(cornerRadius: CollieRadius.field).fill(Color.collieSunken))
        .overlay(RoundedRectangle(cornerRadius: CollieRadius.field).strokeBorder(Color.collieBorderSoft))
    }
}

struct DebugSparkline: View {
    let values: [Double]
    var color: Color = .collieSecondary
    var body: some View {
        Canvas { gc, size in
            guard values.count > 1, let lo = values.min(), let hi = values.max() else { return }
            let span = hi - lo == 0 ? 1 : hi - lo
            var p = Path()
            for (i, v) in values.enumerated() {
                let pt = CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1), y: size.height - 2 - (size.height - 4) * (v - lo) / span)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            gc.stroke(p, with: .color(color), lineWidth: 1.2)
        }
        .accessibilityHidden(true)
    }
}
#endif
