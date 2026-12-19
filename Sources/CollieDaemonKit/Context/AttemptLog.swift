import Foundation
import Synchronization
import CollieCore

/// C7 (module 3, task 6): the append-only log of a work's attempts, `<root>/attempts/<work id>.jsonl` (0600 in a 0700
/// dir), one `AttemptRecord` per line. Written at the end of every attempt, with or without `context.packet`
/// (module 4's dreaming reads it). A failed write only logs: it never holds the loop.
struct AttemptLog: Sendable {
    /// Lines kept per work past the retention: only lines older than `AttemptRecord.retention` are ever pruned.
    static let maxLines = 5000
    /// ponytail: the line count is only read when the file passes this size (~400 B a line); exact count if it matters.
    static let pruneBytes = 2 * 1024 * 1024
    static let clean: ContextBudget.Cleaner = { RerailText.clean($0, max: $1) }
    /// ponytail: one lock for every work's log (an append or a rare rewrite); per-work locks if it ever matters.
    private static let lock = Mutex(())

    let root: URL
    /// The tests pass small caps; the daemon uses the defaults.
    var maxLines = AttemptLog.maxLines, pruneBytes = AttemptLog.pruneBytes

    /// The work id is a UUID: always `attempts/<lowercase uuid>.jsonl`, never a path out of `attempts/`.
    func file(work: UUID) -> URL { root.appendingPathComponent("attempts/\(work.uuidString.lowercased()).jsonl") }

    /// `r` cleaned and capped, appended as one line. `now`: what the retention is measured from. false: not written.
    @discardableResult
    func append(_ r: AttemptRecord, now: Date) -> Bool {
        guard let line = r.clamped(clean: Self.clean).line() else { return false }
        let url = file(work: r.work), dir = url.deletingLastPathComponent()
        return Self.lock.withLock { _ in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            chmod(dir.path, 0o700)
            let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return false }
            let data = Data((line + "\n").utf8)
            let wrote = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
            close(fd)
            if wrote { prune(url, now: now) }
            return wrote
        }
    }

    /// Every record of the work, oldest first (none: empty).
    func all(work: UUID) -> [AttemptRecord] {
        (try? String(contentsOf: file(work: work), encoding: .utf8)).map(AttemptRecord.lines) ?? []
    }

    /// The task's last attempt (nil: none yet).
    func last(work: UUID, task: String) -> AttemptRecord? { all(work: work).last { $0.task == task } }

    /// Over `maxLines`: the oldest lines past the retention go (temp + rename, as `Handoff.write`); younger lines always stay.
    private func prune(_ url: URL, now: Date) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > pruneBytes,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.count > maxLines else { return }
        let cutoff = now.addingTimeInterval(-AttemptRecord.retention)
        var excess = lines.count - maxLines, kept: [String] = []
        for l in lines {   // oldest first
            if excess > 0, let r = AttemptRecord.lines(l).first, r.endedAt < cutoff { excess -= 1 } else { kept.append(l) }
        }
        guard kept.count < lines.count else { return }
        if !Handoff.write(kept.joined(separator: "\n") + "\n", to: url) { memoryLog("attempts: not pruned") }
    }
}

extension LoopHost {
    /// The tests' fakes: no log, no store.
    func attemptLog() async -> AttemptLog? { nil }
    func memoryStoreKey() async -> String? { nil }
}

extension RouterLoopHost {
    /// Always, at `<root>/attempts` (C7: the record is additive, `context.packet` only changes the prompt).
    func attemptLog() async -> AttemptLog? { AttemptLog(root: root) }
    func memoryStoreKey() async -> String? { await router.memory.repo(for: await memoryCwd()).key }
}
