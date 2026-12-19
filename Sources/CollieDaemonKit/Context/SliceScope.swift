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
        let sec = section(lines, title: task.title, id: task.id)
        let body = sec.map { $0.joined(separator: "\n") } ?? (spec ?? "")
        var crit = Array((sec.map { criteriaLines($0) } ?? []).prefix(maxCriteria))
        for (label, cmd) in [("check", task.check), ("gate", gate), ("accept", task.accept)] {
            if let c = cmd?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { crit.append("\(label): \(c)") }
        }
        return Slice(paths: task.scope ?? [], spec: ContextBudget.cut(body, maxBytes: ContextBudget.bytes(.packet)),
                     criteria: crit.map { ContextBudget.cut(RerailText.plain($0), maxBytes: criterionBytes) })
    }

    /// The `slice` block of the packet, or nil: the engine off (`ContextEngine`), or the task has no scope (it runs alone and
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

    /// The lines from the one heading naming the task up to the next heading of the same or a higher level. The title is
    /// tried first, then the id; each must appear as a whole token (`2` is not in "2026" nor "Step 12"). No heading, or
    /// more than one for the name tried: nil (the caller takes the whole spec).
    private static func section(_ lines: [String], title: String, id: String) -> [String]? {
        let heads = lines.indices.filter { level(lines[$0]) != nil }
        var hit: [Int] = []
        for name in [title, id] where hit.isEmpty && !name.isEmpty {
            hit = heads.filter { names(lines[$0], name) }
        }
        guard hit.count == 1, let i = hit.first, let lv = level(lines[i]) else { return nil }
        let end = lines[(i + 1)...].firstIndex { level($0).map { $0 <= lv } ?? false } ?? lines.endIndex
        return Array(lines[i..<end])
    }

    /// `name` in `heading` (no case) with no word character touching either end. Word characters: letters, digits, `_`,
    /// `-`, and a `.` between two of them (so "1. Setup" names `1`, "1.2" does not).
    static func names(_ heading: String, _ name: String) -> Bool {
        let h = Array(heading.lowercased()), n = Array(name.lowercased())
        guard !n.isEmpty, h.count >= n.count else { return false }
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "-" }
        for i in 0...(h.count - n.count) where Array(h[i..<(i + n.count)]) == n {
            let b = i - 1, a = i + n.count
            let before = b >= 0 && (word(h[b]) || (h[b] == "." && b > 0 && word(h[b - 1])))
            let after = a < h.count && (word(h[a]) || (h[a] == "." && a + 1 < h.count && word(h[a + 1])))
            if !before && !after { return true }
        }
        return false
    }

    private static func criteriaLines(_ sec: [String]) -> [String] {
        sec.dropFirst().compactMap { raw in
            let bare = raw.trimmingCharacters(in: .whitespaces).drop { "-*+• ".contains($0) }
            return marks.contains { bare.lowercased().hasPrefix($0) } ? String(bare) : nil
        }
    }
}
