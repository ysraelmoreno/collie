import Foundation
import CollieCore

/// Module 4, phase 1 (tasks 2-4): pure, no model, no network. Reads the attempt log (C7), groups what repeats across works,
/// and drops what memory already covers. Attempt text is agent output: `AttemptRecord.failure` arrives clean (≤ 200 B) and is
/// cleaned again here before any use.
enum DreamGather {
    // MARK: reading

    /// The records of `<root>/attempts/*.jsonl`, newest file (mtime) first. Only regular files (a link is never followed).
    /// With `now`, a file untouched for `DreamLimits.attemptsWindowDays` days is skipped. With `store`, only that store's
    /// records, and a file holding none of them costs nothing (one file is one work of one store: a busy repo never starves
    /// another). At most `maxBytes` charged in all (of a file past what is left, its newest end); a damaged line is skipped
    /// like `MemoryDigest.all`. ponytail: another store's recent files are still read to learn they are not ours; a
    /// store → files index if that I/O ever shows.
    static func readAttempts(dir: URL, store: String? = nil, now: Date? = nil, maxBytes: Int = DreamLimits.readMaxBytes) -> [AttemptRecord] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return [] }
        let cutoff = now?.addingTimeInterval(-Double(DreamLimits.attemptsWindowDays) * 86_400)
        let listed = files.filter { $0.pathExtension == "jsonl" }.compactMap { f -> (url: URL, size: Int, at: Date)? in
            guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true else { return nil }
            let at = v.contentModificationDate ?? .distantPast
            if let cutoff, at < cutoff { return nil }
            return (f, v.fileSize ?? 0, at)
        }.sorted { ($0.at, $1.url.lastPathComponent) > ($1.at, $0.url.lastPathComponent) }
        var left = maxBytes, out: [AttemptRecord] = []
        for f in listed where left > 0 {
            guard let h = try? FileHandle(forReadingFrom: f.url) else { continue }
            defer { try? h.close() }
            let take = min(f.size, left)
            guard take > 0, (try? h.seek(toOffset: UInt64(f.size - take))) != nil, let data = try? h.read(upToCount: take) else { continue }
            // a torn first line (a tail read) is skipped
            let mine = AttemptRecord.lines(String(decoding: data, as: UTF8.self)).filter { store == nil || $0.store == store }
            guard !mine.isEmpty else { continue }
            left -= data.count
            out += mine
        }
        return out
    }

    /// Records that ended in the last `DreamLimits.attemptsWindowDays` days (`now` injected).
    static func window(_ attempts: [AttemptRecord], now: Date) -> [AttemptRecord] {
        let cutoff = now.addingTimeInterval(-Double(DreamLimits.attemptsWindowDays) * 86_400)
        return attempts.filter { $0.endedAt >= cutoff }
    }

    // MARK: failures across works

    private static func ordered(_ ps: [DreamProposal]) -> [DreamProposal] {
        ps.sorted { ($0.works, $0.attempts, $1.signature) > ($1.works, $1.attempts, $0.signature) }
    }

    /// Failed attempts grouped by their normalised failure; a group needs `minFailureWorks` works and `minFailureAttempts`
    /// attempts (one work's repeats are `TrapCandidates`' job). `deferred` and `rotated` are not failures. Not capped.
    static func failureGroups(_ attempts: [AttemptRecord], now: Date) -> [DreamProposal] {
        var count: [String: Int] = [:], works: [String: Set<UUID>] = [:], agents: [String: Set<String>] = [:], samples: [String: [String]] = [:]
        for a in window(attempts, now: now) where a.outcome == AttemptRecord.Outcome.failed.rawValue {
            guard let raw = a.failure else { continue }
            let sig = TrapCandidates.normalize(raw)
            guard !sig.isEmpty else { continue }
            count[sig, default: 0] += 1; works[sig, default: []].insert(a.work); agents[sig, default: []].insert(a.agent)
            let sample = RerailText.clean(raw, max: DreamLimits.sampleMax)
            if (samples[sig] ?? []).count < DreamLimits.samplesMax, !sample.isEmpty, !(samples[sig] ?? []).contains(sample) { samples[sig, default: []].append(sample) }
        }
        return ordered(count.compactMap { sig, n in
            guard let w = works[sig], w.count >= DreamLimits.minFailureWorks, n >= DreamLimits.minFailureAttempts else { return nil }
            return DreamProposal(kind: .pitfall, signature: sig, attempts: n, works: w.count, agents: (agents[sig] ?? []).sorted(), samples: samples[sig] ?? [])
        })
    }

    /// The `.pitfall` proposals, most works then most attempts first, at most `DreamLimits.jobsPerRun`.
    static func failures(_ attempts: [AttemptRecord], now: Date) -> [DreamProposal] {
        Array(failureGroups(attempts, now: now).prefix(DreamLimits.jobsPerRun))
    }

    // MARK: procedures from what worked

    /// Sequences of done steps (the `AgentState.done` of the attempts that ended `done`, one state per work) found in order in
    /// `minSuccessWorks` works, through `ProcedureDetector.recurring`. A state that no longer reads (the `stateRef` is gone):
    /// that work is skipped. Not capped.
    static func procedureGroups(_ attempts: [AttemptRecord], states: (String) -> AgentState?) -> [DreamProposal] {
        // the work's last done attempt names its state (one file per work, accumulating)
        var latest: [UUID: AttemptRecord] = [:]
        for a in attempts where a.outcome == AttemptRecord.Outcome.done.rawValue && a.stateRef != nil {
            if let l = latest[a.work], l.endedAt >= a.endedAt { continue }
            latest[a.work] = a
        }
        var ids: [UUID] = [], raws: [[String]] = [], steps: [[String]] = []
        for (id, a) in latest.sorted(by: { ($0.value.endedAt, $0.key.uuidString) < ($1.value.endedAt, $1.key.uuidString) }) {
            guard let ref = a.stateRef, let s = states(ref) else { continue }
            let done = s.done.map { RerailText.clean($0, max: AgentState.doneMax) }
            ids.append(id); raws.append(done); steps.append(done.map(ProcedureDetector.step).filter { !$0.isEmpty })
        }
        let byWork = Dictionary(grouping: attempts.filter { $0.outcome == AttemptRecord.Outcome.done.rawValue }, by: \.work)
        return ordered(ProcedureDetector.recurring(steps).compactMap { seq in
            let from = steps.indices.filter { ProcedureDetector.isSubsequence(seq, of: steps[$0]) }
            guard let first = from.first else { return nil }
            let named = seq.compactMap { s in steps[first].firstIndex(of: s).flatMap { i in raws[first].filter { !ProcedureDetector.step($0).isEmpty }[i] } }
            let used = from.flatMap { byWork[ids[$0]] ?? [] }
            return DreamProposal(kind: .procedure, signature: seq.joined(separator: ">"), attempts: used.count, works: from.count,
                                 agents: Set(used.map(\.agent)).sorted(), samples: named)
        })
    }

    static func procedures(_ attempts: [AttemptRecord], states: (String) -> AgentState?) -> [DreamProposal] {
        Array(procedureGroups(attempts, states: states).prefix(DreamLimits.jobsPerRun))
    }

    // MARK: what memory already covers

    private static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init))
    }

    /// Covered: Jaccard ≥ `Consolidation.clusterMin` on title + body, or (a proposal of ≥ 3 words) at least 3/4 of its words
    /// in a memory of the same kind. ponytail: word overlap, no vectors (the engine was paused); the 3/4 rule is for a long
    /// body around a short signature. Superseded memories are history, not coverage; archived and discarded count (what the
    /// owner threw away does not come back, like `promotionUndone`).
    static func isCovered(_ p: DreamProposal, by memories: [MemoryRecord]) -> Bool {
        let kind: MemoryKind = p.kind == .pitfall ? .pitfall : .procedure
        let pw = words(p.signature.replacing(">", with: " "))
        guard !pw.isEmpty else { return false }
        return memories.contains { m in
            guard m.kind == kind, m.status != .superseded else { return false }
            let mw = MemoryCleanup.words(m), i = Double(pw.intersection(mw).count)
            guard !mw.isEmpty else { return false }
            return i / Double(pw.union(mw).count) >= Consolidation.clusterMin || (pw.count >= 3 && i / Double(pw.count) >= 0.75)
        }
    }

    /// Already sent to the curator: the same pitfall signature, or a procedure that only grows (or is part of) one sent.
    static func isSeen(_ p: DreamProposal, in seen: Set<String>) -> Bool {
        if seen.contains(p.signature) { return true }
        guard p.kind == .procedure else { return false }
        let mine = p.signature.components(separatedBy: ">")
        return seen.contains { k in
            let old = k.components(separatedBy: ">")
            return old.count > 1 && (ProcedureDetector.isSubsequence(old, of: mine) || ProcedureDetector.isSubsequence(mine, of: old))
        }
    }

    static func uncovered(_ p: [DreamProposal], memories: [MemoryRecord], seen: Set<String>) -> [DreamProposal] {
        p.filter { !isSeen($0, in: seen) && !isCovered($0, by: memories) }
    }

    /// Loads the `AgentState` a record's `stateRef` names, only if it is `<root>/state/<work uuid>.json` (never an arbitrary path).
    static func stateLoader(_ store: StateStore) -> (String) -> AgentState? {
        { ref in
            guard let w = UUID(uuidString: URL(fileURLWithPath: ref).deletingPathExtension().lastPathComponent), store.file(work: w).path == ref else { return nil }
            return store.load(work: w)
        }
    }

    // MARK: the whole phase

    struct Gathered: Equatable {
        var proposals: [DreamProposal]
        var readiness: DreamReadiness
    }

    /// Phase 1 end to end over every attempt read: the proposals to send (at most `jobsPerRun`, pitfalls first) and the data
    /// gate's numbers. `states` loads an `AgentState` from a record's `stateRef`.
    static func gather(_ all: [AttemptRecord], memories: [MemoryRecord], seen: Set<String>, now: Date,
                       states: (String) -> AgentState?) -> Gathered {
        let win = window(all, now: now)
        let fails = failureGroups(win, now: now), procs = procedureGroups(win, states: states)
        let fresh = uncovered(fails, memories: memories, seen: seen) + uncovered(procs, memories: memories, seen: seen)
        let oldest = all.map(\.endedAt).min()
        let r = DreamReadiness(days: oldest.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) } ?? 0, attempts: win.count,
                               works: Set(win.map(\.work)).count, failed: win.filter { $0.outcome == AttemptRecord.Outcome.failed.rawValue }.count,
                               agents: Set(win.map(\.agent)).count, signatures: fails.count, sequences: procs.count,
                               proposals: fresh.count, covered: fails.count + procs.count - fresh.count)
        return Gathered(proposals: Array(fresh.prefix(DreamLimits.jobsPerRun)), readiness: r)
    }
}
