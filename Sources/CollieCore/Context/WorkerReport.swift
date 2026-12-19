import Foundation

/// C6, module 3 tasks 1 and 9: what a worker leaves at the end of an attempt. The struct is W0.2's (`TaskPacketTypes.swift`);
/// this is its pure behaviour. A report is an invitation (D4): the agent may send one (`collie report`), and when it does
/// not the daemon builds it with `fromOutcome` from the attempt's `AgentState` and outcome. Agent text is data: every
/// field goes through the caller's cleaner and the byte caps.
extension WorkerReport {
    /// The one-line contract an agent is invited to follow (the packet and `summon` carry it); never required.
    public static var invitation: String {
        tr("Ao terminar: `collie report --status done|blocked|failed --summary … [--ref …] [--next …]` (resumo ≤ \(summaryMax) B; o resto, em referência).",
           "When done: `collie report --status done|blocked|failed --summary … [--ref …] [--next …]` (summary ≤ \(summaryMax) B; the rest by reference).")
    }

    /// Anything that is not one of the three statuses reads as `failed`.
    public static func status(_ raw: String) -> Status { Status(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? .failed }

    /// A line that starts like the daemon's own ("[collie] …") is the agent speaking as the daemon: the bracket goes.
    static func defang(_ s: String) -> String {
        s.replacingOccurrences(of: "[collie", with: "(collie", options: .caseInsensitive)
    }

    /// Cleaned and capped (`clamped`), `[collie` defanged, and never an empty summary: it falls back to `fallback`.
    public func cleaned(fallback: String, clean: @escaping ContextBudget.Cleaner) -> WorkerReport {
        let c: ContextBudget.Cleaner = { clean(Self.defang($0), $1) }
        var r = clamped(clean: c)
        if r.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { r.summary = ContextBudget.field(fallback, Self.summaryMax, c) }
        if r.next?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { r.next = nil }
        return r
    }

    /// The report the daemon builds when the agent sent none: from the attempt's state and how it ended. `failure` is the
    /// attempt's reason (the loop's own text, still cleaned here).
    public static func fromOutcome(state: AgentState?, outcome: AttemptRecord.Outcome, failure: String? = nil,
                                   clean: @escaping ContextBudget.Cleaner) -> WorkerReport {
        let label: String
        switch outcome {
        case .done: label = tr("tentativa concluída", "attempt finished")
        case .failed: label = tr("tentativa falhou", "attempt failed")
        case .deferred: label = tr("tentativa adiada", "attempt deferred")
        case .rotated: label = tr("tentativa rotacionada", "attempt rotated")
        }
        let status: Status = outcome == .done ? .done : outcome == .failed ? .failed : .blocked
        var summary = failure?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if summary.isEmpty, outcome == .done { summary = (state?.done.suffix(3) ?? []).joined(separator: "; ") }
        if summary.isEmpty, let f = state?.failed.last { summary = f.why.isEmpty ? f.what : "\(f.what): \(f.why)" }
        let next = state?.next.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorkerReport(status: status, summary: summary, refs: state?.refs ?? [], next: next?.isEmpty == false ? next : nil)
            .cleaned(fallback: label, clean: clean)
    }
}
