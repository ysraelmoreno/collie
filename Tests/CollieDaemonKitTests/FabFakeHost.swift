import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

actor FabFakeHost: FabHost {
    var opened: [String] = [], reopened: [String] = [], closed: [String] = []
    var tasks: [String] = [], given: [String?] = [], checks: [String] = [], cancelled: [String] = []
    var running = 0, most = 0
    var held: Set<String> = []
    var outcomes: [String: [TaskOutcome]] = [:]
    var checkResults: [String: [CheckOutcome]] = [:]
    nonisolated let started = Arrivals()
    nonisolated let cancels = Arrivals()
    private var parked: [UUID: CheckedContinuation<Void, Never>] = [:]

    func hold(_ steps: Set<String>) { held = steps }
    func script(_ step: String, _ o: [TaskOutcome]) { outcomes[step] = o }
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

    func runTask(_ step: FabStep, bay: BayRef, spec: String, failure: String?) async -> TaskOutcome {
        let key = bay.name + "/" + step.id
        tasks.append(key)
        given.append(failure)
        running += 1
        most = Swift.max(most, running)
        await started.hit()
        if held.contains(step.id) { await park() }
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

    var verdicts: [String: [FabVerdict]] = [:]
    var judged: [String] = []
    func verdict(_ step: String, _ v: [FabVerdict]) { verdicts[step] = v }
    private func nextVerdict(_ step: String) -> FabVerdict {
        guard var queue = verdicts[step], !queue.isEmpty else { return FabVerdict(pass: true, reason: "ok", evidence: []) }
        let v = queue.removeFirst()
        verdicts[step] = queue
        return v
    }

    func judge(_ step: FabStep, criterion: String, quick: Bool, bay: BayRef) async -> FabVerdict {
        judged.append("judge \(step.id)" + (quick ? " quick" : ""))
        return nextVerdict(step.id)
    }

    func review(_ step: FabStep, persona: String, until: String, round: Int, bay: BayRef) async -> FabVerdict {
        judged.append("review \(step.id) \(round)")
        return nextVerdict(step.id)
    }

    nonisolated func now() -> Date { Date() }
}
