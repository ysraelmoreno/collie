import Foundation
import CoreGraphics
import CollieCore

public struct FabGraphLayout {
    public struct Place: Equatable, Sendable {
        public var id: String
        public var column: Int
        public var row: Int
        public var lane: String?
    }

    public static func places(_ doc: FabDoc) -> [Place] {
        let ids = Set(doc.steps.map(\.id))
        let needs = Dictionary(doc.steps.map { step in (step.id, step.needs.filter { ids.contains($0) }) }, uniquingKeysWith: { first, _ in first })
        var depth: [String: Int] = [:]
        var visiting: Set<String> = []
        func column(_ id: String) -> Int {
            if let d = depth[id] { return d }
            guard visiting.insert(id).inserted else { return 0 }
            let d = (needs[id] ?? []).map { column($0) + 1 }.max() ?? 0
            visiting.remove(id)
            depth[id] = d
            return d
        }
        var owner: [String: String] = [:]
        for lane in doc.lanes { for s in lane.steps where owner[s] == nil { owner[s] = lane.id } }
        let groups: [String?] = doc.lanes.map { Optional($0.id) } + [nil]
        var out: [Place] = []
        for group in groups {
            var row = 0
            for step in doc.steps where owner[step.id] == group {
                out.append(Place(id: step.id, column: column(step.id), row: row, lane: group))
                row += 1
            }
        }
        return out
    }

    public enum Metric {
        public static let nodeW: CGFloat = 200
        public static let nodeH: CGFloat = 96
        public static let colPitch: CGFloat = 244
        public static let rowPitch: CGFloat = 116
        public static let head: CGFloat = 30
        public static let pad: CGFloat = 14
        public static let left: CGFloat = 18
        public static let gap: CGFloat = 12
        public static let portRadius: CGFloat = 10
    }

    public struct Band: Equatable, Sendable {
        public var lane: String?
        public var frame: CGRect
        public init(lane: String?, frame: CGRect) { self.lane = lane; self.frame = frame }
    }

    public enum Side: Sendable { case input, output }

    public struct PortHit: Equatable, Sendable {
        public var id: String
        public var side: Side
        public init(id: String, side: Side) { self.id = id; self.side = side }
    }

    public struct Plan: Equatable, Sendable {
        public var bands: [Band]
        public var rects: [String: CGRect]
        public var order: [String]
        public var size: CGSize
        public init(bands: [Band], rects: [String: CGRect], order: [String], size: CGSize) {
            self.bands = bands; self.rects = rects; self.order = order; self.size = size
        }

        public func hit(point: CGPoint) -> String? {
            order.reversed().first { rects[$0]?.contains(point) == true }
        }

        public func port(of id: String, side: Side) -> CGPoint? {
            guard let r = rects[id] else { return nil }
            return CGPoint(x: side == .output ? r.maxX : r.minX, y: r.midY)
        }

        public func portHit(point: CGPoint, radius: CGFloat = Metric.portRadius) -> PortHit? {
            for id in order.reversed() {
                for side in [Side.output, Side.input] {
                    guard let p = port(of: id, side: side) else { continue }
                    if hypot(p.x - point.x, p.y - point.y) <= radius { return PortHit(id: id, side: side) }
                }
            }
            return nil
        }

        public func lane(at point: CGPoint) -> String? {
            bands.first { $0.lane != nil && $0.frame.contains(point) }?.lane
        }
    }

    public static func plan(_ doc: FabDoc) -> Plan {
        let placed = places(doc)
        var groups: [(lane: String?, places: [Place])] = doc.lanes.map { lane in (lane.id, placed.filter { $0.lane == lane.id }) }
        let loose = placed.filter { $0.lane == nil }
        if !loose.isEmpty { groups.append((nil, loose)) }
        var y = Metric.gap
        var spans: [(lane: String?, y: CGFloat, h: CGFloat)] = []
        var rects: [String: CGRect] = [:]
        for g in groups {
            let rows = max(1, (g.places.map(\.row).max() ?? 0) + 1)
            let h = Metric.head + CGFloat(rows) * Metric.rowPitch + Metric.pad
            for p in g.places {
                rects[p.id] = CGRect(x: Metric.left + CGFloat(p.column) * Metric.colPitch,
                                     y: y + Metric.head + CGFloat(p.row) * Metric.rowPitch,
                                     width: Metric.nodeW, height: Metric.nodeH)
            }
            spans.append((g.lane, y, h))
            y += h + Metric.gap
        }
        let width = max((rects.values.map(\.maxX).max() ?? 0) + Metric.left, 320)
        let bands = spans.map { Band(lane: $0.lane, frame: CGRect(x: 0, y: $0.y, width: width, height: $0.h)) }
        var seen: Set<String> = []
        let order = doc.steps.map(\.id).filter { rects[$0] != nil && seen.insert($0).inserted }
        return Plan(bands: bands, rects: rects, order: order, size: CGSize(width: width, height: max(y, 120)))
    }

    public struct Face: Equatable, Sendable {
        public enum Tone: Sendable { case neutral, judge, allow, warning }
        public var label: String
        public var summary: String
        public var tags: [(text: String, tone: Tone)]
        public static func == (a: Face, b: Face) -> Bool {
            a.label == b.label && a.summary == b.summary && a.tags.map(\.text) == b.tags.map(\.text)
        }
    }

    public static func face(_ step: FabStep, issues: [FabIssue] = []) -> Face {
        func s(_ v: String) -> String { FabText.shown(v, max: 60) }
        func limit(_ l: FabLimit) -> String { if case .count(let n) = l { String(n) } else { "∞" } }
        func delegate(_ d: FabDelegate?) -> (text: String, tone: Face.Tone)? {
            guard let d else { return nil }
            return (tr("delega ", "delegates ") + limit(d.workers), d.workers == .unlimited ? .warning : .allow)
        }
        var tags: [(text: String, tone: Face.Tone)] = []
        let label: String, summary: String
        switch step.kind {
        case .source(let src):
            label = tr("Fonte", "Source")
            summary = [src.provider, src.folder ?? src.query].filter { !$0.isEmpty }.map(s).joined(separator: " · ")
        case .task(let agent, let spec, _, let check, _, let d):
            label = tr("Fazer", "Do")
            summary = [agent, spec].filter { !$0.isEmpty }.map(s).joined(separator: " · ")
            if check != nil { tags.append(("check", .neutral)) }
            if let t = delegate(d) { tags.append(t) }
        case .expand(let from, let agent, let max, let d):
            label = tr("Dividir", "Split")
            summary = [s(from), agent.isEmpty ? "" : s(agent)].filter { !$0.isEmpty }.joined(separator: " · ")
            tags.append(("≤ " + limit(max), max == .unlimited ? .warning : .neutral))
            if let t = delegate(d) { tags.append(t) }
        case .decide(let check, let criterion, _):
            label = tr("Conferir", "Verify")
            summary = [check, criterion].compactMap { $0 }.filter { !$0.isEmpty }.map(s).joined(separator: " · ")
            if check != nil { tags.append(("check", .neutral)) }
            if !(criterion ?? "").isEmpty { tags.append((tr("juiz", "judge"), .judge)) }
        case .review(let persona, let rounds, _):
            label = tr("Revisar", "Review")
            summary = s(persona) + " · " + String(rounds) + tr(" rodadas", " rounds")
            tags.append((tr("juiz", "judge"), .judge))
        case .human:
            label = tr("Sua aprovação", "Your approval")
            summary = tr("espera o seu Allow", "waits for your Allow")
            tags.append(("Allow", .allow))
        case .land(let mode):
            label = tr("Entregar", "Deliver")
            summary = mode == .pr ? tr("abre PR para a base", "opens a PR to the base") : tr("entrega na base", "lands on the base")
            if mode == .pr { tags.append(("PR", .warning)) }
            if issues.contains(where: { $0.step == step.id && ($0.message.contains("só por juiz") || $0.message.contains("só juiz") || $0.message.contains("judge only")) }) {
                tags.append((tr("só juiz", "judge only"), .warning))
            }
        }
        return Face(label: label, summary: summary, tags: tags)
    }
}
