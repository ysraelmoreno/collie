import Foundation
import CollieCore

/// Module 3, task 10 (D7): the daemon side of the task packet, the loop's one prompt composer. Gathers what `TaskPacket.build` needs (the loop's own rules,
/// the previous attempt's record, report and failure note, the work's state, the memories) and calls it. Stateless.
enum PacketBuilder {
    /// The loop's fixed lines (commit, turn and build rules), the feature map's and the memory search's.
    static func rules(task: WorkTask, spec: String?, map: String?) -> [String] {
        var out = [WorkLoop.commitRule, WorkLoop.turnRule, WorkLoop.buildRule]
        if let map { out.append(tr("O mapa de funcionalidades do projeto está em \(map): use os nomes dele.", "The project's feature map is at \(map): use its names.")) }
        if let m = TaskMemoryTerms.line(TaskMemoryTerms.terms(title: task.title, specPath: task.spec, scope: task.scope, header: header(spec))) { out.append(m) }
        return out
    }

    /// The spec's first line when it is a Markdown header (what `TaskMemoryTerms` reads).
    static func header(_ spec: String?) -> String? {
        spec?.split(separator: "\n", maxSplits: 1).first.flatMap { $0.hasPrefix("#") ? String($0) : nil }
    }

    /// The slice (`SliceScope`, tasks 3-4): the scope block, and the spec's section naming the task in place of the whole
    /// spec when there is one (else the whole spec, cut to what is left).
    static func build(task: WorkTask, spec: String?, attempt: Int, tries: Int, dir: URL, notes: [WorkNote], gate: String? = nil, map: String? = nil,
                      state: AgentState? = nil, memories: [MemoryRef] = [], prior: AttemptRecord? = nil, report: WorkerReport? = nil,
                      discarded: Bool? = nil, budget: Int = ContextBudget.limit(.packet)) -> TaskPacket.Composed {
        let slice = SliceScope.slice(task: task, spec: spec, gate: gate)
        return Debug.measure("ctx.packet", ["task": task.id, "attempt": String(attempt)]) { TaskPacket.build(task: task, spec: slice.spec.isEmpty ? spec : slice.spec, attempt: attempt, tries: tries, state: state,
                                memories: memories, priorAttempt: prior, budget: budget, dir: dir.path, gate: gate,
                                rules: rules(task: task, spec: spec, map: map), slice: SliceScope.render(slice, enabled: true),
                                prior: .init(report: report, note: notes.last.map { note(WorkLoop.promptNotes([$0]).joined()) }, discarded: discarded),
                                clean: StateStore.clean) }
    }

    /// P16: from the loop's journal, whether `attempt` of `task` had its patch discarded (`discard` always journals
    /// `.discarded`): true; the journal holds that attempt with no discard: false (kept); not in the journal (a ring): nil.
    static func discarded(_ events: [LoopEvent]?, task: String, attempt: Int) -> Bool? {
        let mine = (events ?? []).filter { $0.task == task && $0.attempt == attempt }
        return mine.isEmpty ? nil : mine.contains { $0.kind == .discarded }
    }

    /// What the packet keeps of a note: its tail of `TaskPacket`'s 1200 B (ponytail: that value; it is internal to CollieCore).
    static let noteMax = 1200

    /// C4a in the packet: an acceptance note past `noteMax` keeps its head and its tail (the packet alone would keep only the
    /// tail and lose where the output starts). Any other note goes as it is.
    static func note(_ n: String) -> String {
        guard n.utf8.count > noteMax, let r = WorkLoop.acceptMarks.lazy.compactMap({ n.range(of: $0) }).first else { return n }
        let head = String(n[..<r.upperBound]), out = Array(n[r.upperBound...].utf8), gap = "\n…\n"
        let half = Swift.max(0, (noteMax - head.utf8.count - gap.utf8.count) / 2 - 4)   // 4: room for a split character's U+FFFD
        return head + String(decoding: out.prefix(half), as: UTF8.self) + gap + String(decoding: out.suffix(half), as: UTF8.self)
    }

    /// Task 12: the journal's compact line, e.g. `context: packet 2140 tok (spec cut, 3 mem)`.
    static func line(_ c: TaskPacket.Composed) -> String {
        let cut = c.cut.map { "\($0.rawValue) " + tr("cortada", "cut") }
        let parts = cut + (c.injected.isEmpty ? [] : ["\(c.injected.count) mem"])
        return "context: packet \(c.tokens) tok" + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))")
    }
}

extension LoopHost {
    /// The tests' fakes: no memories, no report.
    func packetMemories(_ task: WorkTask, header: String?) async -> [MemoryRef] { [] }
    func priorReport(work: UUID, task: String, attempt: Int, state: AgentState?, outcome: AttemptRecord.Outcome, failure: String?) async -> WorkerReport? { nil }
}

extension RouterLoopHost {
    /// D9: none with the engine off.
    func packetMemories(_ task: WorkTask, header: String?) async -> [MemoryRef] {
        guard engine else { return [] }
        return await router.memory.packetMemories(cwd: await memoryCwd(), paddock: await router.loopPaddockName(paddock), focus: PacketMemories.focus(task, header: header))
    }
    /// Where the loop's memory is keyed (`MemoryService.repo(for:)`): the loop's own worktree; a lane's is the bay's or
    /// the paddock's it came from, never the lane worktree (codex lane note).
    func memoryCwd() async -> String {
        Self.memoryCwd(dir: dir, lane: lane, bayPath: bay?.path, paddockPath: lane == nil ? nil : await router.loopPaddockPath(paddock))
    }
    static func memoryCwd(dir: URL, lane: Lane?, bayPath: String?, paddockPath: String?) -> String {
        guard let lane else { return dir.path }
        return bayPath ?? paddockPath ?? lane.repoRoot.path
    }
    func priorReport(work: UUID, task: String, attempt: Int, state: AgentState?, outcome: AttemptRecord.Outcome, failure: String?) async -> WorkerReport?
 {
        guard engine else { return nil }
        return ReportStore(root: root).report(work: work, task: task, attempt: attempt, state: state, outcome: outcome, failure: failure)
    }
}

extension CommandRouter {
    /// The paddock's name (what a paddock-scoped memory is matched by); nil: gone.
    func loopPaddockName(_ id: UUID) -> String? { ws.paddocks.first { $0.id == id }?.name }
    /// The paddock's worktree; nil: gone.
    func loopPaddockPath(_ id: UUID) -> String? { ws.paddocks.first { $0.id == id }?.path }
}
