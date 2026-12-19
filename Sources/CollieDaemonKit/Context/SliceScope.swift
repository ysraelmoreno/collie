import Foundation
import CollieCore

/// Module 3, tasks 3-4 (stream B): what a worker gets of the work: its own files and done criteria, not the whole spec.
/// Pure and deterministic: `PacketBuilder` (ctx-m3d) calls `slice` and `render`; nothing here reads disk or the clock.
///
/// Enforcement (audited for task 4): NOTHING in the daemon rejects an edit outside `scope`. `WorkTask.scope` is read only by
/// `TaskScheduler` (two tasks with overlapping scopes do not run together; no scope = the task runs alone) and by
/// `TaskMemoryTerms` (search terms). `LaneIntegrator` and `BayPrecheck` take no scope: the pre-check is a merge
/// simulation plus tests. So `render` says the scope is a request and never promises a check.
enum SliceScope {
    struct Slice: Equatable {
        var paths: [String]       // `task.scope` as is (already vetted by `TaskScheduler.scopeRefusal`); empty: no scope
        var spec: String          // the section naming the task, else the spec cut to the packet limit; "" without a spec
        var criteria: [String]    // done/accept lines of the section, then the literal check/gate/accept
    }

    static let maxPaths = 20, maxCriteria = 8, criterionBytes = 160

    /// Words that mark a criteria line of a spec section (bullet or plain), compared without case.
    private static let marks = ["pronto", "aceite", "aceitação", "critério", "criterio", "done", "acceptance", "accept", "criteria"]

    static func slice(task: WorkTask, spec: String?, gate: String? = nil) -> Slice {
        let lines = (spec ?? "").components(separatedBy: "\n")
        let sec = section(lines, naming: [task.id, task.title])
        let body = sec.map { $0.joined(separator: "\n") } ?? (spec ?? "")
        var crit = Array((sec.map { criteriaLines($0) } ?? []).prefix(maxCriteria))
        for (label, cmd) in [("check", task.check), ("gate", gate), ("accept", task.accept)] {
            if let c = cmd?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { crit.append("\(label): \(c)") }
        }
        return Slice(paths: task.scope ?? [], spec: ContextBudget.cut(body, maxBytes: ContextBudget.bytes(.packet)),
                     criteria: crit.map { ContextBudget.cut(RerailText.plain($0), maxBytes: criterionBytes) })
    }

    /// The `slice` block of the packet, or nil: switch off (`context.packet`), or the task has no scope (it runs alone and
    /// the whole spec is the slice: nothing to say, nothing invented).
    static func render(_ s: Slice, enabled: Bool) -> String? {
        guard enabled, !s.paths.isEmpty else { return nil }
        var out = [tr("Escopo desta tarefa (orientação: o daemon não bloqueia edição fora dele):",
                      "This task's scope (guidance: the daemon does not block edits outside it):"),
                   tr("Edite só estes caminhos; fora disso, não:", "Edit only these paths; nothing outside them:")]
        out += s.paths.prefix(maxPaths).map { "- " + RerailText.plain($0) }
        if s.paths.count > maxPaths { out.append(tr("… e mais \(s.paths.count - maxPaths) globs", "… and \(s.paths.count - maxPaths) more globs")) }
        if !s.criteria.isEmpty { out.append(tr("Pronto quando:", "Done when:")); out += s.criteria.map { "- " + $0 } }
        return out.joined(separator: "\n")
    }

    // MARK: spec section

    private static func level(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        return hashes > 0 && hashes <= 6 && line.dropFirst(hashes).first == " " ? hashes : nil
    }

    /// The lines from the first heading containing any of `names` up to the next heading of the same or a higher level.
    private static func section(_ lines: [String], naming names: [String]) -> [String]? {
        let wanted = names.map { $0.lowercased() }.filter { !$0.isEmpty }
        guard let i = lines.firstIndex(where: { l in level(l) != nil && wanted.contains { l.lowercased().contains($0) } }),
              let lv = level(lines[i]) else { return nil }
        let end = lines[(i + 1)...].firstIndex { level($0).map { $0 <= lv } ?? false } ?? lines.endIndex
        return Array(lines[i..<end])
    }

    private static func criteriaLines(_ sec: [String]) -> [String] {
        sec.dropFirst().compactMap { raw in
            let bare = raw.trimmingCharacters(in: .whitespaces).drop { "-*+• ".contains($0) }
            return marks.contains { bare.lowercased().hasPrefix($0) } ? String(bare) : nil
        }
    }
}
