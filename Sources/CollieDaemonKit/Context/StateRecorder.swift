import Foundation
import CollieCore

/// Module 2, task 4: the daemon writes the work's `AgentState` by itself, from what it already holds, so a weak agent
/// need write nothing (plan M2, "Como o daemon escreve o estado sozinho"). Pure; the loop saves what it returns.
enum StateRecorder {
    /// The state `w` implies for an attempt at `taskId`: goal (work + task titles), done (the done tasks with their
    /// evidence), the work's decisions, next (the first open task other than `taskId`) and the new memories as refs.
    static func state(from w: Work, taskId: String, memories: [Handoff.Memory], now: Date) -> AgentState {
        let task = w.tasks.first { $0.id == taskId }
        let goal = [w.title, task?.title].compactMap { $0.map { RerailText.clean($0, max: 140) } }.joined(separator: " — ")
        let done = w.tasks.filter { $0.state == .done }.map { WorkStatusText.doneLine($0) ?? "✓ " + RerailText.clean($0.title) }
        let next = w.tasks.first { $0.state == .open && $0.id != taskId }.map { RerailText.clean($0.title, max: AgentState.nextMax) } ?? ""
        return AgentState(goal: goal, decisions: w.notes.filter(\.decision).map(\.text), done: done, next: next,
                          refs: memories.map { .memory(String($0.id.uuidString.prefix(8)).lowercased()) }, updatedAt: now)
    }

    /// What failed in attempt `n` of `task`: the same reason the loop's note carries.
    static func failure(_ task: WorkTask, attempt n: Int, tries: Int, reason: String) -> AgentState.Failure {
        .init(what: tr("\(task.title), tentativa \(n)/\(tries)", "\(task.title), attempt \(n)/\(tries)"), why: reason)
    }

    /// `old` (what is on disk: an agent's `state set` included) brought up to `derived`: goal and next are the daemon's
    /// (an empty goal keeps the old one); every list keeps what only `old` had, then `derived`'s (the newest last);
    /// `failure` is appended.
    static func merge(_ old: AgentState, _ derived: AgentState, failure: AgentState.Failure? = nil) -> AgentState {
        func union<T: Equatable>(_ a: [T], _ b: [T]) -> [T] { a.filter { !b.contains($0) } + b }
        var s = old
        if !derived.goal.isEmpty { s.goal = derived.goal }
        s.next = derived.next
        s.decisions = union(old.decisions, derived.decisions)
        s.done = union(old.done, derived.done)
        s.failed = old.failed + (failure.map { [$0] } ?? [])
        s.refs = union(old.refs, derived.refs)
        return s
    }
}

extension LoopHost {
    /// Module 2: the work's state store when the project's `context.state` is on; nil (the default): off, nothing written.
    func stateStore() async -> StateStore? { nil }
}

extension RouterLoopHost {
    /// `context.state` as `work run` read it (`WorkLoopState.contextState`), at `<root>/state`. Fix plan L1: never the
    /// file again, so no git runs here, in a worktree or a lane an agent just wrote.
    func stateStore() async -> StateStore? {
        await loopState()?.contextState == true ? StateStore(root: root) : nil
    }

    /// The work's loop as stored (no git); nil: no such work or no loop.
    func loopState() async -> WorkLoopState? { (try? await router.work.get(work))?.loop }
}
