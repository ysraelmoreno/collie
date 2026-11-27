import Foundation
import CollieProtocol

/// w3-9 (w3-4/w3-8): the machine's limit of checks running at once (`andares.maxChecks`, 1 by default). One per daemon
/// (`CommandRouter.checkGate`): every loop's check, gate, accept and pre-check goes through `RouterLoopHost.check`,
/// which takes a slot here. A free slot is taken at once; otherwise the caller waits in a FIFO queue per priority
/// (`landing` before any `loop`). `release` hands the slot straight to the first waiting (it never goes through
/// "free"). A waiter cancelled leaves the queue without taking a slot; an error or a cancel of the body frees its slot.
/// No clock and no sleep: only a queue and continuations. What the wait costs is measured by the caller.
actor CheckGate {
    enum Priority: Sendable, Equatable { case landing, loop }
    static let range = 1...8
    static let cancelled = ProtocolError(code: .internal, message: "check cancelled while waiting for a slot")

    private var capacity = 1, inUse = 0, nextId: UInt64 = 0
    private var queue: [(id: UInt64, priority: Priority, go: CheckedContinuation<Void, any Error>)] = []

    /// Clamped to `range`. Below `inUse` nothing running is stopped: only the next ones wait longer.
    func setCapacity(_ n: Int) {
        capacity = Swift.min(Swift.max(n, Self.range.lowerBound), Self.range.upperBound)
        wake()
    }

    func snapshot() -> (capacity: Int, inUse: Int, waiting: [Priority]) { (capacity, inUse, queue.map(\.priority)) }

    /// `body` holding one slot. Not isolated: `body` runs on the caller's executor, never on the gate.
    nonisolated func withSlot<T>(_ priority: Priority, _ body: () async throws(ProtocolError) -> T) async throws(ProtocolError) -> T {
        try await acquire(priority)
        do {
            let v = try await body()
            await release()
            return v
        } catch {
            await release()
            throw error
        }
    }

    private func acquire(_ priority: Priority) async throws(ProtocolError) {
        if Task.isCancelled { throw Self.cancelled }
        if inUse < capacity { inUse += 1; return }
        let id = nextId
        nextId += 1
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                    // a cancel that came before the enqueue: its handler found nothing to remove
                    if Task.isCancelled { c.resume(throwing: CancellationError()); return }
                    // FIFO within a priority: a landing goes after the landings already waiting, before every loop
                    let at = priority == .landing ? (queue.firstIndex { $0.priority == .loop } ?? queue.count) : queue.count
                    queue.insert((id, priority, c), at: at)
                }
            } onCancel: {
                Task { await self.drop(id) }
            }
        } catch { throw Self.cancelled }
    }

    /// A cancelled waiter out of the queue, no slot taken. Gone already (it got the slot): nothing.
    private func drop(_ id: UInt64) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        queue.remove(at: i).go.resume(throwing: CancellationError())
    }

    private func release() {
        inUse -= 1
        wake()
    }

    /// The first waiting take the free slots, in queue order.
    private func wake() {
        while inUse < capacity, !queue.isEmpty {
            inUse += 1
            queue.removeFirst().go.resume()
        }
    }
}
