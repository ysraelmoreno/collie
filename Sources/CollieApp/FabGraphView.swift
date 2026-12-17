import SwiftUI
import CollieCore
import ColliePlugins
import CollieTheme

struct FabGraphView: View {
    let doc: FabDoc
    let issues: [FabIssue]

    private enum Metric {
        static let nodeW: CGFloat = 200
        static let nodeH: CGFloat = 96
        static let colPitch: CGFloat = 244
        static let rowPitch: CGFloat = 116
        static let head: CGFloat = 30
        static let pad: CGFloat = 14
        static let left: CGFloat = 18
        static let gap: CGFloat = 12
    }

    private struct Band: Identifiable {
        let id: Int
        let lane: FabLane?
        let frame: CGRect
    }

    private struct Plan {
        var bands: [Band]
        var rects: [String: CGRect]
        var size: CGSize
    }

    private var plan: Plan {
        let places = FabGraphLayout.places(doc)
        var groups: [(lane: FabLane?, places: [FabGraphLayout.Place])] = doc.lanes.map { lane in
            (lane, places.filter { $0.lane == lane.id })
        }
        let loose = places.filter { $0.lane == nil }
        if !loose.isEmpty { groups.append((nil, loose)) }
        var y = Metric.gap
        var heights: [(lane: FabLane?, y: CGFloat, h: CGFloat)] = []
        var rects: [String: CGRect] = [:]
        for g in groups {
            let rows = max(1, (g.places.map(\.row).max() ?? 0) + 1)
            let h = Metric.head + CGFloat(rows) * Metric.rowPitch + Metric.pad
            for p in g.places {
                rects[p.id] = CGRect(x: Metric.left + CGFloat(p.column) * Metric.colPitch,
                                     y: y + Metric.head + CGFloat(p.row) * Metric.rowPitch,
                                     width: Metric.nodeW, height: Metric.nodeH)
            }
            heights.append((g.lane, y, h))
            y += h + Metric.gap
        }
        let width = max((rects.values.map(\.maxX).max() ?? 0) + Metric.left, 320)
        let bands = heights.enumerated().map { i, b in
            Band(id: i, lane: b.lane, frame: CGRect(x: 0, y: b.y, width: width, height: b.h))
        }
        return Plan(bands: bands, rects: rects, size: CGSize(width: width, height: max(y, 120)))
    }

    var body: some View {
        let plan = self.plan
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                ForEach(plan.bands) { band in bandView(band) }
                needsPath(plan).stroke(Color.collieMuted, lineWidth: 1.5)
                    .allowsHitTesting(false).accessibilityHidden(true)
                failPath(plan).stroke(Color.collieAccent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .allowsHitTesting(false).accessibilityHidden(true)
                ForEach(Array(doc.steps.enumerated()), id: \.offset) { _, step in
                    if let f = step.onFail, let from = plan.rects[step.id], let to = plan.rects[f.goto] { failLabel(f, from, to) }
                }
                ForEach(Array(doc.steps.enumerated()), id: \.offset) { _, step in
                    if let r = plan.rects[step.id] { node(step, r) }
                }
            }
            .frame(width: plan.size.width, height: plan.size.height, alignment: .topLeading)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.collieSunken))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.collieBorder, lineWidth: 1))
    }

    private func needsPath(_ plan: Plan) -> Path {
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

    private func failPath(_ plan: Plan) -> Path {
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
            .accessibilityLabel(Text(tr("volta para \(FabText.shown(f.goto, max: 40)), \(text)", "back to \(FabText.shown(f.goto, max: 40)), \(text)")))
    }

    private func bandView(_ band: Band) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        let title = band.lane.map { FabText.shown($0.id, max: 40) } ?? tr("sem etapa", "no lane")
        let detail: String = band.lane.map { lane in
            let team = lane.herd.isEmpty ? tr("sem time", "no team") : FabText.shown(lane.herd, max: 40)
            return team + " · " + tr("\(lane.wip) por vez", "\(lane.wip) at a time")
        } ?? ""
        return ZStack(alignment: .topLeading) {
            shape.fill(Color.collieSurface.opacity(0.4))
            shape.strokeBorder(Color.collieBorder, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            HStack(spacing: 8) {
                Text(verbatim: title.uppercased()).font(.collieMono(11, .semibold)).foregroundStyle(Color.collieText)
                if !detail.isEmpty { Text(verbatim: detail).font(.collieMono(11)).foregroundStyle(Color.collieMuted) }
            }
            .padding(.horizontal, 10).padding(.top, 7)
        }
        .frame(width: band.frame.width, height: band.frame.height)
        .offset(x: band.frame.minX, y: band.frame.minY)
        .accessibilityElement(children: .combine)
    }

    private func tone(_ t: FabGraphLayout.Face.Tone) -> CollieTag.Tone {
        switch t {
        case .neutral: .neutral
        case .judge: .accent
        case .allow: .secondary
        case .warning: .danger
        }
    }

    private func node(_ step: FabStep, _ r: CGRect) -> some View {
        let face = FabGraphLayout.face(step, issues: issues)
        let mine = issues.filter { $0.step == step.id }
        let failing = mine.contains { $0.level == .error }
        let border: Color = failing ? .collieDanger : (mine.isEmpty ? .collieBorder : .collieAttention)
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
        .overlay(shape.strokeBorder(border, lineWidth: mine.isEmpty ? 1 : 2))
        .offset(x: r.minX, y: r.minY)
        .help(Text(verbatim: notes))
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: notes))
    }
}
