import Foundation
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
        case .source(let provider, _, _, let query, _, _):
            label = tr("Fonte", "Source")
            summary = [provider, query].filter { !$0.isEmpty }.map(s).joined(separator: " · ")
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
        case .land:
            label = tr("Entregar", "Deliver")
            summary = tr("entrega na base", "lands on the base")
            if issues.contains(where: { $0.step == step.id && ($0.message.contains("só por juiz") || $0.message.contains("só juiz") || $0.message.contains("judge only")) }) {
                tags.append((tr("só juiz", "judge only"), .warning))
            }
        }
        return Face(label: label, summary: summary, tags: tags)
    }
}
