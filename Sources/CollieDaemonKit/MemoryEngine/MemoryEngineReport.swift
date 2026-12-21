import Foundation

/// `collie memory engine report` (spec 2026-12-20 active recall §12): what the `shadow` can measure live, from the event
/// log alone, per moment (start|edit|failure) and in total. Pure: events in, numbers and text out. Nothing here is a
/// memory's text — ids, counts and bytes only. A number with no data is nil (printed "sem dado" / "no data"), never 0.
enum MemoryEngineReport {
    static let moments = ["start", "edit", "failure"]

    struct Row: Codable, Equatable, Sendable {
        /// `.engine` events (what the new engine would be asked), and how many would have delivered something.
        var requests = 0, delivered = 0
        var deliveryRate: Double?, silenceRate: Double?
        /// Requests that carry `bytes` (and a session), the new engine's bytes per such request against the old one's in
        /// the same session and moment.
        var bytesRequests = 0
        var newBytes: Double?, oldBytes: Double?
        /// Requests that carry `ms`, and recall's nearest-rank p50 and p95 over them.
        var msEvents = 0
        var p50: Double?, p95: Double?
        /// Of the ids the old engine delivered (same session and moment), the share the new one would also deliver; and
        /// how many ids only the new one would deliver.
        var overlap: Double?
        var newOnly = 0
        /// Of the old engine's ids without / with evidence of use, the share the new one would not / would also deliver.
        var noiseCut: Double?, usePreserved: Double?
        /// Of the new-only ids, the share the agent later searched or read in the same session.
        var convergence: Double?
    }

    struct Report: Codable, Equatable, Sendable {
        var start = Row(), edit = Row(), failure = Row(), total = Row()
        /// `memory.save` by the agent, sweep proposals the owner accepted, and the first over their sum.
        var agentSaves = 0, acceptedProposals = 0
        var captureRate: Double?

        func text(english: Bool) -> String { MemoryEngineReport.render(self, english: english) }
    }

    /// The period's start: `7d` when absent, like `memory stats`; nil when it does not parse.
    static func window(_ since: String?, now: Date) -> Date? { MemoryObservability.since(since ?? "7d", now: now) }

    private struct Key: Hashable { var session: String, moment: String }

    static func compute(_ all: [MemoryEvent]) -> Report {
        // oldest first, ties in log order (the log's timestamps are whole seconds)
        let es = all.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)

        // searches and reads carry no session (a `searched`) or only the used one: a terminal's session is its latest told
        var sessionOf: [UUID: String] = [:]
        var looked: [(session: String, at: Date, ids: Set<UUID>)] = []
        var evidenced: [String: Set<UUID>] = [:]
        for e in es {
            if let t = e.terminal, let s = e.session { sessionOf[t] = s }
            if e.type == .searched, let t = e.terminal, let s = sessionOf[t] { looked.append((s, e.at, Set(e.ids ?? []))) }
            if e.type == .used, let s = e.session, let ev = e.evidenced, !ev.isEmpty {
                evidenced[s, default: []].formUnion(ev)
                if e.where == "get" { looked.append((s, e.at, Set(ev))) }
            }
        }
        // the new engine's `start` fires per prompt; the old one's per-prompt delivery is moment `prompt`, its checklist `start`
        let oldMoment = { (e: MemoryEvent) -> String in
            let m = e.moment ?? MemoryEvent.moment(forPlace: e.where ?? "")
            return m == "prompt" ? "start" : m
        }
        let olds = es.filter { $0.type == .injected && ($0.engine ?? "old") == "old" && $0.session != nil }

        func row(_ ms: [String]) -> Row {
            var r = Row()
            let engines = es.filter { $0.type == .engine && ms.contains($0.where ?? "") }
            r.requests = engines.count
            r.delivered = engines.filter { !($0.ids ?? []).isEmpty }.count
            if r.requests > 0 {
                r.deliveryRate = Double(r.delivered) / Double(r.requests)
                r.silenceRate = Double(r.requests - r.delivered) / Double(r.requests)
            }
            func key(_ e: MemoryEvent, _ moment: String) -> Key? { e.session.map { Key(session: $0, moment: moment) } }

            // bytes: only requests that carry them, the old engine's of the same sessions and moments beside
            let sized = engines.filter { $0.bytes != nil && $0.session != nil }
            if !sized.isEmpty {
                let keys = Set(sized.compactMap { key($0, $0.where ?? "") })
                r.bytesRequests = sized.count
                r.newBytes = Double(sized.reduce(0) { $0 + ($1.bytes ?? 0) }) / Double(sized.count)
                let oldSum = olds.filter { o in key(o, oldMoment(o)).map(keys.contains) == true }.reduce(0) { $0 + ($1.bytes ?? 0) }
                r.oldBytes = Double(oldSum) / Double(sized.count)
            }

            // recall latency: nearest rank over the events that carry ms
            let times = engines.compactMap(\.ms).sorted()
            r.msEvents = times.count
            if !times.isEmpty {
                func rank(_ p: Double) -> Double { times[max(0, Int((p * Double(times.count)).rounded(.up)) - 1)] }
                r.p50 = rank(0.5); r.p95 = rank(0.95)
            }

            // the old engine's ids and the new one's, by session and moment
            var oldIds: [Key: Set<UUID>] = [:], newIds: [Key: Set<UUID>] = [:]
            for e in engines { if let k = key(e, e.where ?? "") { newIds[k, default: []].formUnion(e.ids ?? []) } }
            for o in olds { if let k = key(o, oldMoment(o)), newIds[k] != nil { oldIds[k, default: []].formUnion(o.ids ?? []) } }
            var oldTotal = 0, common = 0, used = 0, kept = 0, unused = 0, cut = 0
            for (k, old) in oldIds {
                let new = newIds[k] ?? []
                oldTotal += old.count; common += old.intersection(new).count
                for id in old {
                    if evidenced[k.session]?.contains(id) == true { used += 1; if new.contains(id) { kept += 1 } }
                    else { unused += 1; if !new.contains(id) { cut += 1 } }
                }
            }
            if oldTotal > 0 { r.overlap = Double(common) / Double(oldTotal) }
            if used > 0 { r.usePreserved = Double(kept) / Double(used) }
            if unused > 0 { r.noiseCut = Double(cut) / Double(unused) }

            // convergence: a new-only id of a request, searched or read later in its session
            var onlyNew = 0, followed = 0
            for e in engines {
                guard let s = e.session, let k = key(e, e.where ?? "") else { continue }
                for id in Set(e.ids ?? []).subtracting(oldIds[k] ?? []) {
                    onlyNew += 1
                    if looked.contains(where: { $0.session == s && $0.at > e.at && $0.ids.contains(id) }) { followed += 1 }
                }
            }
            r.newOnly = onlyNew
            if onlyNew > 0 { r.convergence = Double(followed) / Double(onlyNew) }
            return r
        }

        var report = Report(start: row(["start"]), edit: row(["edit"]), failure: row(["failure"]), total: row(moments))
        // live capture: the agent's own saves over those and the sweep's proposals the owner accepted (a proposal whose id
        // the owner's accept later created)
        let created = es.filter { $0.type == .created }
        let proposed = Set(es.filter { $0.type == .sweep }.flatMap { $0.ids ?? [] })
        report.agentSaves = created.filter { $0.source == "agent" }.reduce(0) { $0 + ($1.ids?.count ?? 0) }
        report.acceptedProposals = Set(created.filter { $0.source != "agent" }.flatMap { $0.ids ?? [] }).intersection(proposed).count
        let denominator = report.agentSaves + report.acceptedProposals
        if denominator > 0 { report.captureRate = Double(report.agentSaves) / Double(denominator) }
        return report
    }

    // MARK: text

    fileprivate static func render(_ r: Report, english: Bool) -> String {
        func t(_ pt: String, _ en: String) -> String { english ? en : pt }
        let none = t("sem dado", "no data")
        func pct(_ x: Double?) -> String { x.map { String(format: "%.1f%%", $0 * 100) } ?? none }
        func num(_ x: Double) -> String { String(format: "%.1f", x) }
        let rows = [("start", r.start), ("edit", r.edit), ("failure", r.failure)]
        let cols = [t("momento", "moment")] + rows.map(\.0) + ["total"]
        let all = rows.map(\.1) + [r.total]
        var table: [[String]] = [cols]
        table.append([t("pedidos", "requests")] + all.map { String($0.requests) })
        table.append([t("entrega", "delivery")] + all.map { pct($0.deliveryRate) })
        table.append([t("silêncio vivo", "live silence")] + all.map { pct($0.silenceRate) })
        table.append([t("bytes por pedido, novo / antigo", "bytes per request, new / old")] + all.map {
            guard let n = $0.newBytes, let o = $0.oldBytes else { return none }
            return "\(num(n)) / \(num(o)) (\($0.bytesRequests))"
        })
        table.append([t("recall p50 / p95 (ms)", "recall p50 / p95 (ms)")] + all.map {
            guard let a = $0.p50, let b = $0.p95 else { return none }
            return "\(num(a)) / \(num(b)) (\($0.msEvents) \(t("de", "of")) \($0.requests))"
        })
        table.append([t("sobreposição com o antigo", "overlap with the old")] + all.map { pct($0.overlap) })
        table.append([t("só do novo (ids)", "new-only (ids)")] + all.map { String($0.newOnly) })
        table.append([t("ruído cortado", "noise cut")] + all.map { pct($0.noiseCut) })
        table.append([t("uso preservado", "use preserved")] + all.map { pct($0.usePreserved) })
        table.append([t("convergência", "convergence")] + all.map { pct($0.convergence) })
        let capture = r.captureRate.map { "\(pct($0)) (\(r.agentSaves) / \(r.agentSaves + r.acceptedProposals))" } ?? none
        table.append([t("taxa de gravação viva", "live capture rate"), "–", "–", "–", capture])

        let widths = (0..<cols.count).map { c in table.map { $0[c].count }.max() ?? 0 }
        let lines = table.map { row in row.enumerated().map { $0.element.padding(toLength: widths[$0.offset], withPad: " ", startingAt: 0) }
            .joined(separator: "  ").trimmingCharacters(in: .whitespaces) }

        let notes = english ? [
            "These are proxies from live use, not the gate. Precision, coverage and silence in the gate's sense come only from",
            "MemoryQuality, offline, on the real set. What each live number does not cover:",
            "- noise cut and use preserved speak only of what the old engine delivered (use evidence exists only for it), not of everything the new one would bring;",
            "- convergence needs the agent to search or read a memory it was never shown: it undercounts what it would have used if shown;",
            "- live capture rate undercounts the loss: what neither the agent nor the safety pass caught does not appear;",
            "- bytes and recall time count only requests that carry them (older log lines have neither); n is in the cell.",
        ] : [
            "Estas são proxies do uso vivo, não o gate. Precisão, cobertura e silêncio no sentido do gate saem só do",
            "MemoryQuality, offline, no conjunto real. O que cada número vivo não cobre:",
            "- ruído cortado e uso preservado falam só do que o motor antigo entregou (a evidência de uso só existe para ele), não de tudo que o novo traria;",
            "- convergência exige que o agente busque ou leia uma memória que nunca viu: subconta o que usaria se visse;",
            "- taxa de gravação viva subestima a perda: o que nem o agente nem a rede de segurança pegaram não aparece;",
            "- bytes e tempo de recall contam só pedidos que os trazem (linhas antigas não têm); o n está na célula.",
        ]
        return ([t("Motor de memória em shadow: medidas vivas (proxies)", "Memory engine in shadow: live measures (proxies)")]
                + [""] + lines + [""] + notes).joined(separator: "\n") + "\n"
    }
}
