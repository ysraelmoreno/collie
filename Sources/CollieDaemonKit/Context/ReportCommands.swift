import Foundation
import CollieCore
import CollieProtocol

/// Module 3, tasks 2 and 9: where a worker's `WorkerReport` lives, `<root>/attempts/<work id>/<task>.<n>.report.json`
/// (0600 in a 0700 dir, one per attempt: a second `report` replaces). The packet builder reads it through `report(...)`,
/// which is also the one place that falls back to the daemon's own report (D4: `report` is an invitation, never required).
struct ReportStore: Sendable {
    static let maxFileBytes = 4 * 1024
    static let clean: ContextBudget.Cleaner = { RerailText.clean($0, max: $1) }
    let root: URL

    /// The task id is the loop's own, but the name never trusts it: only `[A-Za-z0-9_-]` survive, so it stays inside `attempts/<work>/`.
    func file(work: UUID, task: String, attempt: Int) -> URL {
        let t = String(task.unicodeScalars.map { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "-" || $0 == "_") ? Character($0) : "_" })
        return root.appendingPathComponent("attempts/\(work.uuidString.lowercased())/\(t.isEmpty ? "_" : t).\(max(attempt, 0)).report.json")
    }

    @discardableResult
    func save(_ r: WorkerReport, work: UUID, task: String, attempt: Int) -> Bool {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? e.encode(r.cleaned(fallback: "", clean: Self.clean)) else { return false }
        return Handoff.write(String(decoding: data, as: UTF8.self), to: file(work: work, task: task, attempt: attempt))
    }

    /// The agent's own report (cleaned again: the file may have been edited by hand); nil: none, or unreadable.
    func load(work: UUID, task: String, attempt: Int) -> WorkerReport? {
        let url = file(work: work, task: task, attempt: attempt)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size <= Self.maxFileBytes,
              let data = try? Data(contentsOf: url), let r = try? JSONDecoder().decode(WorkerReport.self, from: data) else { return nil }
        return r.cleaned(fallback: "", clean: Self.clean)
    }

    /// The attempt's report: the agent's if it sent one, else built from `state` and the outcome. Never nil, never empty.
    func report(work: UUID, task: String, attempt: Int, state: AgentState?, outcome: AttemptRecord.Outcome, failure: String?) -> WorkerReport {
        if let r = load(work: work, task: task, attempt: attempt), !r.summary.isEmpty { return r }
        return .fromOutcome(state: state, outcome: outcome, failure: failure, clean: Self.clean)
    }
}

/// `report` (the worker's invitation). Only a terminal the loop summoned for an attempt may write, and only that
/// attempt's report: the work, task and attempt always come from the calling terminal's running loop job, never from an
/// argument. Behind the project's `context.packet` (off by default): off, it answers "desligado" and writes nothing.
/// It changes no task state: "done" stays the check's call.
extension CommandRouter {
    func reportCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        guard let me = try await principal(r, peer: peer) else {   // the app/admin has no attempt
            throw ProtocolError(code: .notFound, message: tr("report: só um terminal de laço", "report: only a loop terminal"))
        }
        let root = URL(fileURLWithPath: me.projectRoot ?? me.cwd)
        guard case .loaded(let data) = WorkConfigFile.read(root: root), case .success(let ok) = ProjectWorkConfig.parse(data),
              ContextSwitches.packet(project: ok.config) else {
            return .object(["output": .string(tr("desligado (context.packet)", "off (context.packet)")), "enabled": .bool(false)])
        }
        guard let (w, task, attempt) = try await loopAttempt(of: me) else {
            throw ProtocolError(code: .notFound, message: tr("report: este terminal não está numa tentativa do laço", "report: this terminal is not in a loop attempt"))
        }
        let raw = try need(r, "status").lowercased()
        guard let status = WorkerReport.Status(rawValue: raw) else {
            throw ProtocolError(code: .invalidArgs, message: tr("--status: done, blocked ou failed", "--status: done, blocked or failed"))
        }
        let refs = (str(r, "ref") ?? "").split(separator: ",").map { Self.stateRef($0.trimmingCharacters(in: .whitespaces)) }
        let report = WorkerReport(status: status, summary: try need(r, "summary"), refs: refs, next: str(r, "next"))
        guard ReportStore(root: config.paths.root).save(report, work: w.id, task: task.id, attempt: attempt) else {
            throw ProtocolError(code: .internal, message: tr("report: não gravou", "report: not written"))
        }
        return .object(["output": .string("ok"), "enabled": .bool(true)])
    }

    /// The work, task and attempt of the running loop job whose terminal is `me` (nil: it is no attempt's agent).
    /// R7: with lanes, the lane is the one whose folder the agent runs in (a lane's name is its folder's); without, the
    /// loop's own task. The job's title (`label`) decides only when it names one task alone: two tasks with one title
    /// are never guessed.
    private func loopAttempt(of me: TerminalRecord) async throws -> (Work, WorkTask, Int)? {
        for w in try await work.list(includeClosed: false) {
            guard let job = w.jobs.last(where: { $0.kind == .loop && $0.state == .running && $0.terminal == me.id }) else { continue }
            let live = w.tasks.filter { $0.state == .inProgress }
            let byTitle = live.filter { $0.title == job.label }
            func one(_ id: String?) -> WorkTask? { id.flatMap { id in live.first { $0.id == id } } }
            if let lanes = w.loop?.lanes, !lanes.isEmpty {
                let folder = URL(fileURLWithPath: me.cwd).lastPathComponent
                let titled = lanes.filter { l in byTitle.contains { $0.id == l.task } }
                guard let lane = lanes.first(where: { $0.lane == folder }) ?? (titled.count == 1 ? titled[0] : nil),
                      let task = one(lane.task) else { continue }
                return (w, task, lane.attempt ?? ((task.tries ?? 0) + 1))
            }
            guard let task = one(w.loop?.task) ?? (byTitle.count == 1 ? byTitle[0] : nil) else { continue }
            return (w, task, w.loop?.attempt ?? ((task.tries ?? 0) + 1))
        }
        return nil
    }
}
