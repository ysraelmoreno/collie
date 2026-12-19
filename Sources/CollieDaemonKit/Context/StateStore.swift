import Foundation
import Synchronization
import CollieCore

/// C4 (module 2, task 3): one `AgentState` per work, `<root>/state/<work id>.json` (0600 in a 0700 dir, written whole
/// through `Handoff.write`). Agent text is cleaned (`RerailText.clean`) and capped on every save and again on every
/// load (a file edited by hand); a file too big, not JSON or of another `version` reads as nil (nothing is injected).
struct StateStore: Sendable {
    static let maxFileBytes = 8 * 1024
    static let clean: ContextBudget.Cleaner = { RerailText.clean($0, max: $1) }
    /// ponytail: one lock for every work's updates (a read-modify-write of a 4 KB file); per-work locks if it ever matters.
    private static let lock = Mutex(())

    let root: URL

    /// The work id is a UUID: the name is always `state/<lowercase uuid>.json`, never a path out of `state/`.
    func file(work: UUID) -> URL { root.appendingPathComponent("state/\(work.uuidString.lowercased()).json") }

    func load(work: UUID) -> AgentState? {
        let url = file(work: work)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.size] as? Int ?? .max) <= Self.maxFileBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        guard let s = try? d.decode(AgentState.self, from: data), s.version == 1 else { return nil }
        return s.clamped(clean: Self.clean)
    }

    /// false: it could not be written.
    @discardableResult
    func save(_ s: AgentState, work: UUID) -> Bool {
        guard let data = try? AgentState.encoder.encode(s.clamped(clean: Self.clean)) else { return false }
        return Handoff.write(String(decoding: data, as: UTF8.self), to: file(work: work))
    }

    /// Read, `mutate`, write, under the lock (two updates never lose each other's field). No file: starts from an empty state.
    @discardableResult
    func update(work: UUID, now: Date = Date(), _ mutate: (inout AgentState) -> Void) -> Bool {
        Self.lock.withLock { _ in
            var s = load(work: work) ?? AgentState(updatedAt: now)
            mutate(&s)
            s.updatedAt = now
            return save(s, work: work)
        }
    }
}
