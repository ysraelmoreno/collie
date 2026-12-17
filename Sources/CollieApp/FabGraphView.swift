import SwiftUI
import CollieCore
import ColliePlugins
import CollieTheme

struct FabGraphInteraction {
    var selected: String?
    var onSelect: (String?) -> Void
    var onMove: (_ step: String, _ lane: String) -> Void
    var onLink: (_ from: String, _ to: String) -> Void
}

struct FabGraphView: View {
    let doc: FabDoc
    let issues: [FabIssue]
    var interaction: FabGraphInteraction?

    private enum Drag {
        case move(id: String, by: CGSize)
        case link(from: String, to: CGPoint)
    }

    @State private var drag: Drag?

    private var plan: FabGraphLayout.Plan { FabGraphLayout.plan(doc) }

    var body: some View {
        let plan = self.plan
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(plan.bands.enumerated()), id: \.offset) { _, band in bandView(band, plan) }
                needsPath(plan).stroke(Color.collieMuted, lineWidth: 1.5)
                    .allowsHitTesting(false).accessibilityHidden(true)
                failPath(plan).stroke(Color.collieAccent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .allowsHitTesting(false).accessibilityHidden(true)
                ForEach(Array(doc.steps.enumerated()), id: \.offset) { _, step in
                    if let f = step.onFail, let from = plan.rects[step.id], let to = plan.rects[f.goto] { failLabel(f, from, to) }
                }
                ForEach(Array(doc.steps.enumerated()), id: \.offset) { _, step in
                    if let r = plan.rects[step.id] { node(step, shifted(step.id, r)) }
                }
                if let line = linkLine(plan) {
                    line.stroke(Color.collieAccent, style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(width: plan.size.width, height: plan.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(dragGesture(plan))
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                interaction?.onSelect(plan.hit(point: tap.location))
            })
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.collieSunken))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.collieBorder, lineWidth: 1))
    }

    private func shifted(_ id: String, _ r: CGRect) -> CGRect {
        if case .move(let moving, let by)? = drag, moving == id { return r.offsetBy(dx: by.width, dy: by.height) }
        return r
    }

    private func dragGesture(_ plan: FabGraphLayout.Plan) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard interaction != nil else { return }
                switch drag {
                case nil:
                    if let port = plan.portHit(point: value.startLocation), port.side == .output {
                        drag = .link(from: port.id, to: value.location)
                    } else if let id = plan.hit(point: value.startLocation) {
                        drag = .move(id: id, by: value.translation)
                    }
                case .move(let id, _)?: drag = .move(id: id, by: value.translation)
                case .link(let from, _)?: drag = .link(from: from, to: value.location)
                }
            }
            .onEnded { value in
                let ended = drag
                drag = nil
                switch ended {
                case .move(let id, _)?:
                    guard let r = plan.rects[id] else { return }
                    let drop = CGPoint(x: r.midX + value.translation.width, y: r.midY + value.translation.height)
                    if let lane = plan.lane(at: drop) { interaction?.onMove(id, lane) }
                case .link(let from, _)?:
                    if let to = plan.portHit(point: value.location)?.id ?? plan.hit(point: value.location), to != from {
                        interaction?.onLink(from, to)
                    }
                case nil: break
                }
            }
    }

    private func linkLine(_ plan: FabGraphLayout.Plan) -> Path? {
        guard case .link(let from, let to)? = drag, let a = plan.port(of: from, side: .output) else { return nil }
        return Path { path in
            path.move(to: a)
            path.addLine(to: to)
        }
    }

    private func needsPath(_ plan: FabGraphLayout.Plan) -> Path {
        Path { path in
            for step in doc.steps {
                guard let to = plan.rects[step.id] else { continue }
                for need in step.needs {
                    guard let from = plan.rects[need] else { continue }
                    let a = CGPoint(x: from.maxX, y: from.midY), b = CGPoint(x: to.minX, y: to.midY)
                    let dx = max(abs(b.x - a.x) / 2, 30)
                    path.move(to: a)
                    path.addCurve(to: b, control1: CGPoint(x: a.x + dx, y: a.y), control2: CGPoint(x: b.x - dx, y: b.y))
                }
            }
        }
    }

    private func failY(_ from: CGRect, _ to: CGRect) -> CGFloat { max(from.maxY, to.maxY) + 8 }

    private func failPath(_ plan: FabGraphLayout.Plan) -> Path {
        Path { path in
            for step in doc.steps {
                guard let f = step.onFail, let from = plan.rects[step.id], let to = plan.rects[f.goto] else { continue }
                let y = failY(from, to)
                path.move(to: CGPoint(x: from.midX, y: from.maxY))
                path.addLine(to: CGPoint(x: from.midX, y: y))
                path.addLine(to: CGPoint(x: to.midX, y: y))
                path.addLine(to: CGPoint(x: to.midX, y: to.maxY))
            }
        }
    }

    private func failLabel(_ f: FabFail, _ from: CGRect, _ to: CGRect) -> some View {
        let cap: String
        if case .count(let n) = f.max { cap = String(n) } else { cap = "∞" }
        let text = "0/" + cap
        return Text(verbatim: text).font(.collieMono(10)).foregroundStyle(Color.collieAccent)
            .padding(.horizontal, 4).background(Color.collieSunken)
            .fixedSize()
            .offset(x: (from.midX + to.midX) / 2 - 12, y: failY(from, to) - 7)
            .allowsHitTesting(false)
            .accessibilityLabel(Text(tr("volta para \(FabText.shown(f.goto, max: 40)), \(text)", "back to \(FabText.shown(f.goto, max: 40)), \(text)")))
    }

    private func bandView(_ band: FabGraphLayout.Band, _ plan: FabGraphLayout.Plan) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        let lane = doc.lanes.first { $0.id == band.lane }
        let title = lane.map { FabText.shown($0.id, max: 40) } ?? tr("sem etapa", "no lane")
        let detail: String = lane.map { lane in
            let team = lane.herd.isEmpty ? tr("sem time", "no team") : FabText.shown(lane.herd, max: 40)
            return team + " · " + tr("\(lane.wip) por vez", "\(lane.wip) at a time")
        } ?? ""
        let target = dropTarget(plan) == band.lane && band.lane != nil
        return ZStack(alignment: .topLeading) {
            shape.fill(target ? Color.collieAccent.opacity(0.12) : Color.collieSurface.opacity(0.4))
            shape.strokeBorder(target ? Color.collieAccent : Color.collieBorder, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            HStack(spacing: 8) {
                Text(verbatim: title.uppercased()).font(.collieMono(11, .semibold)).foregroundStyle(Color.collieText)
                if !detail.isEmpty { Text(verbatim: detail).font(.collieMono(11)).foregroundStyle(Color.collieMuted) }
            }
            .padding(.horizontal, 10).padding(.top, 7)
        }
        .frame(width: band.frame.width, height: band.frame.height)
        .offset(x: band.frame.minX, y: band.frame.minY)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private func dropTarget(_ plan: FabGraphLayout.Plan) -> String? {
        guard case .move(let id, let by)? = drag, let r = plan.rects[id] else { return nil }
        return plan.lane(at: CGPoint(x: r.midX + by.width, y: r.midY + by.height))
    }

    private func tone(_ t: FabGraphLayout.Face.Tone) -> CollieTag.Tone {
        switch t {
        case .neutral: .neutral
        case .judge: .accent
        case .allow: .secondary
        case .warning: .danger
        }
    }

    private func port(at point: CGPoint) -> some View {
        Circle().fill(Color.collieSurface).overlay(Circle().strokeBorder(Color.collieAccent, lineWidth: 1.5))
            .frame(width: 10, height: 10).offset(x: point.x - 5, y: point.y - 5)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func node(_ step: FabStep, _ r: CGRect) -> some View {
        let face = FabGraphLayout.face(step, issues: issues)
        let mine = issues.filter { $0.step == step.id }
        let failing = mine.contains { $0.level == .error }
        let chosen = interaction?.selected == step.id
        let border: Color = chosen ? .collieAccent : (failing ? .collieDanger : (mine.isEmpty ? .collieBorder : .collieAttention))
        let shape = RoundedRectangle(cornerRadius: 9)
        let notes = mine.map { FabText.shown($0.message) }.joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: FabText.shown(step.id, max: 40)).font(.collieMono(12, .semibold)).foregroundStyle(Color.collieText).lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: face.label.uppercased()).font(.collieMono(9)).foregroundStyle(Color.collieMuted).lineLimit(1)
            }
            Text(verbatim: face.summary.isEmpty ? "—" : face.summary).font(.collieMono(10.5)).foregroundStyle(Color.collieMuted).lineLimit(2)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ForEach(Array(face.tags.enumerated()), id: \.offset) { _, t in CollieTag(t.text, tone: tone(t.tone)) }
            }
        }
        .padding(9)
        .frame(width: r.width, height: r.height, alignment: .topLeading)
        .background(shape.fill(Color.collieSurface))
        .overlay(shape.strokeBorder(border, lineWidth: chosen ? 2.5 : (mine.isEmpty ? 1 : 2)))
        .overlay(alignment: .topLeading) {
            if interaction != nil {
                ZStack(alignment: .topLeading) {
                    port(at: CGPoint(x: 0, y: r.height / 2))
                    port(at: CGPoint(x: r.width, y: r.height / 2))
                }
                .frame(width: r.width, height: r.height, alignment: .topLeading)
            }
        }
        .offset(x: r.minX, y: r.minY)
        .help(Text(verbatim: notes))
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: notes))
        .accessibilityAddTraits(interaction == nil ? [] : .isButton)
        .accessibilityAction { interaction?.onSelect(step.id) }
    }
}
