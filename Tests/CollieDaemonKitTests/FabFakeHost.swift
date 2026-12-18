import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

final class FabWall: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date = Date()) { self.date = date }
    var now: Date { lock.withLock { date } }
    func set(_ d: Date) { lock.withLock { date = d } }
}

actor FabFakeHost: FabHost {
    var opened: [String] = [], reopened: [String] = [], closed: [String] = []
    var tasks: [String] = [], given: [String?] = [], checks: [String] = [], cancelled: [String] = []
    var running = 0, most = 0
    var crews: [FabTeam?] = [], agents: [String] = []
    nonisolated let wall = FabWall()
    var held: Set<String> = []
    var outcomes: [String: [TaskOutcome]] = [:]
    var checkResults: [String: [CheckOutcome]] = [:]
    nonisolated let started = Arrivals()
    nonisolated let cancels = Arrivals()
    private var parked: [UUID: CheckedContinuation<Void, Never>] = [:]
    var stubborn = 0
    private var stuck: [CheckedContinuation<Void, Never>] = []

    func hold(_ steps: Set<String>) { held = steps }
    func holdDeaf(_ n: Int) { stubborn = n }
    func releaseDeaf() {
        let s = stuck
        stuck = []
        for c in s { c.resume() }
    }
    func script(_ step: String, _ o: [TaskOutcome]) { outcomes[step] = o }
    var routes: [String] = []
    func routing(_ texts: [String]) { routes = texts }
    func checking(_ cmd: String, _ o: [CheckOutcome]) { checkResults[cmd] = o }
    func releaseAll() {
        held = []
        let p = parked
        parked = [:]
        for c in p.values { c.resume() }
    }

    private func park() async {
        let token = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { c.resume() } else { parked[token] = c }
            }
        } onCancel: { Task { await self.unpark(token) } }
    }
    private func unpark(_ token: UUID) { parked.removeValue(forKey: token)?.resume() }

    func openBay(item: FabItem, flow: String, existing: BayRef?) async throws(ProtocolError) -> BayRef {
        if let existing {
            reopened.append(item.id)
            return existing
        }
        opened.append(item.id)
        return BayRef(id: UUID(), name: item.id, path: "/tmp/fab-fake-\(item.id)", starter: nil)
    }

    func runTask(_ step: FabStep, bay: BayRef, spec: String, failure: String?, team: FabTeam?) async -> TaskOutcome {
        crews.append(team)
        if case .task(let agent, _, _, _, _, _) = step.kind { agents.append(agent) }
        return await runTask(step, bay: bay, spec: spec, failure: failure)
    }

    func runTask(_ step: FabStep, bay: BayRef, spec: String, failure: String?) async -> TaskOutcome {
        let key = bay.name + "/" + step.id
        tasks.append(key)
        if case .task(_, _, _, _, let produces?, _) = step.kind, produces == FabRoute.path, !routes.isEmpty {
            _ = try? FabItemFile.write(routes.removeFirst(), FabTriage.file, in: URL(fileURLWithPath: bay.path))
        }
        given.append(failure)
        running += 1
        most = Swift.max(most, running)
        let deaf = stubborn > 0
        if deaf { stubborn -= 1 }
        await started.hit()
        if deaf {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in stuck.append(c) }
        } else if held.contains(step.id) { await park() }
        running -= 1
        if Task.isCancelled {
            cancelled.append(key)
            await cancels.hit()
            return .failed("cancelled")
        }
        guard var queue = outcomes[step.id], !queue.isEmpty else { return .passed }
        let o = queue.removeFirst()
        outcomes[step.id] = queue
        return o
    }

    func check(_ cmd: String, bay: BayRef, timeout: Duration) async -> CheckOutcome {
        checks.append(cmd)
        guard var queue = checkResults[cmd], !queue.isEmpty else { return CheckOutcome(passed: true, output: "") }
        let o = queue.removeFirst()
        checkResults[cmd] = queue
        return o
    }

    func closeBay(_ bay: BayRef) async { closed.append(bay.name) }

    var terminals: Int?
    func counting(_ n: Int?) { terminals = n }
    func liveTerminals(flow: String) async -> Int? { terminals }

    nonisolated func now() -> Date { wall.now }
    var verdicts: [String: [FabVerdict]] = [:]
    var judged: [String] = []
    var criteria: [String] = []
    func verdict(_ step: String, _ v: [FabVerdict]) { verdicts[step] = v }
    private func nextVerdict(_ step: String) -> FabVerdict {
        guard var queue = verdicts[step], !queue.isEmpty else { return FabVerdict(pass: true, reason: "ok", evidence: []) }
        let v = queue.removeFirst()
        verdicts[step] = queue
        return v
    }

    func judge(_ step: FabStep, criterion: String, quick: Bool, bay: BayRef) async -> FabVerdict {
        judged.append("judge \(step.id)" + (quick ? " quick" : ""))
        criteria.append(criterion)
        return nextVerdict(step.id)
    }

    func review(_ step: FabStep, persona: String, until: String, round: Int, bay: BayRef) async -> FabVerdict {
        judged.append("review \(step.id) \(round)")
        return nextVerdict(step.id)
    }

    var humans: [Bool] = [], asked: [String] = [], summaries: [String] = []
    var holdHuman = false
    nonisolated let humansAsked = Arrivals()
    func answering(_ a: [Bool], hold: Bool = false) {
        humans = a
        holdHuman = hold
    }
    func releaseHuman() {
        holdHuman = false
        releaseAll()
    }

    func askHuman(step: String, summary: String, flow: String, bay: BayRef) async -> Bool {
        asked.append(step)
        summaries.append(summary)
        await humansAsked.hit()
        if holdHuman { await park() }
        if Task.isCancelled || humans.isEmpty { return false }
        return humans.removeFirst()
    }

    var landings: [LandOutcome] = []
    var landed = 0
    var modes: [FabLandMode] = []
    func landing(_ o: [LandOutcome]) { landings = o }

    func land(bay: BayRef, flow: String, mode: FabLandMode) async -> LandOutcome {
        landed += 1
        modes.append(mode)
        guard !landings.isEmpty else {
            return mode == .pr ? .opened(url: "https://forge.example/acme/app/pull/1", remote: "origin") : .landed(String(repeating: "a", count: 40))
        }
        return landings.removeFirst()
    }

}
