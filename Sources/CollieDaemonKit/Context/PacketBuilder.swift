import Foundation
import CollieCore

/// Module 3, task 10: the daemon side of the task packet. Gathers what `TaskPacket.build` needs (the loop's own rules,
/// the previous attempt's record, report and failure note, the work's state, the memories) and calls it. Stateless.
enum PacketBuilder {
    /// The loop's fixed lines (the same as today's prompt), the feature map's and the memory search's.
    static func rules(task: WorkTask, spec: String?, map: String?) -> [String] {
        var out = [WorkLoop.commitRule, WorkLoop.turnRule, WorkLoop.buildRule]
        if let map { out.append(tr("O mapa de funcionalidades do projeto está em \(map): use os nomes dele.", "The project's feature map is at \(map): use its names.")) }
        if let m = TaskMemoryTerms.line(TaskMemoryTerms.terms(title: task.title, specPath: task.spec, scope: task.scope, header: header(spec))) { out.append(m) }
        return out
    }

    /// The spec's first line when it is a Markdown header (what `TaskMemoryTerms` reads, as today's prompt does).
    static func header(_ spec: String?) -> String? {
        spec?.split(separator: "\n", maxSplits: 1).first.flatMap { $0.hasPrefix("#") ? String($0) : nil }
    }

    /// The slice (`SliceScope`, tasks 3-4): the scope block, and the spec's section naming the task in place of the whole
    /// spec when there is one (else the whole spec, cut to what is left).
    static func build(task: WorkTask, spec: String?, attempt: Int, tries: Int, dir: URL, notes: [WorkNote], gate: String?, map: String?,
                      state: AgentState?, memories: [MemoryRef], prior: AttemptRecord?, report: WorkerReport?,
                      budget: Int = ContextBudget.limit(.packet)) -> TaskPacket.Composed {
        let slice = SliceScope.slice(task: task, spec: spec, gate: gate)
        return TaskPacket.build(task: task, spec: slice.spec.isEmpty ? spec : slice.spec, attempt: attempt, tries: tries, state: state,
                                memories: memories, priorAttempt: prior, budget: budget, dir: dir.path, gate: gate,
                                rules: rules(task: task, spec: spec, map: map), slice: SliceScope.render(slice, enabled: true),
                                prior: .init(report: report, note: notes.last.map { WorkLoop.promptNotes([$0]).joined() }), clean: StateStore.clean)
    }

    /// Task 12: the journal's compact line, e.g. `context: packet 2140 tok (spec cut, 3 mem)`.
    static func line(_ c: TaskPacket.Composed) -> String {
        let cut = c.cut.map { "\($0.rawValue) " + tr("cortada", "cut") }
        let parts = cut + (c.injected.isEmpty ? [] : ["\(c.injected.count) mem"])
        return "context: packet \(c.tokens) tok" + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))")
    }
}

extension LoopHost {
    /// The tests' fakes: the switch off, no memories, no report.
    func packetEnabled() async -> Bool { false }
    func packetMemories(_ task: WorkTask, header: String?) async -> [MemoryRef] { [] }
    func priorReport(work: UUID, task: String, attempt: Int) async -> WorkerReport? { nil }
}

extension RouterLoopHost {
    /// `context.packet` of the `collie-work.json` committed at the loop's worktree HEAD (what the loop reads), once per attempt.
    func packetEnabled() async -> Bool { ContextSwitches.packet(project: await CommandRouter.loopFileDefaults(dir).config) }
    func packetMemories(_ task: WorkTask, header: String?) async -> [MemoryRef] {
        await router.memory.packetMemories(cwd: dir.path, paddock: await router.loopPaddockName(paddock), focus: PacketMemories.focus(task, header: header))
    }
    func priorReport(work: UUID, task: String, attempt: Int) async -> WorkerReport? {
        ReportStore(root: root).load(work: work, task: task, attempt: attempt)
    }
}

extension CommandRouter {
    /// The paddock's name (what a paddock-scoped memory is matched by); nil: gone.
    func loopPaddockName(_ id: UUID) -> String? { ws.paddocks.first { $0.id == id }?.name }
}
