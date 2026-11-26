import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// mg1: `flag --useful` counts a use and its evidence only in a session that already got a prompt of the user's own
/// (`InputProvenance.submit`), at most 3 a session. Otherwise it is recorded (`flagged`) and logged `used` with reason
/// `machine`/`cap`, counting nothing. `--wrong`/`--outdated` are unchanged.
@Suite(.serialized) struct MemoryFlagUsefulTests {
    private let d1 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 UTC
    private var d2: Date { d1.addingTimeInterval(86_400) }
    private func rec(_ n: Int = 0) -> MemoryRecord {
        MemoryRecord(kind: .decision, subject: "db\(n)", title: "Use Postgres pool \(n)", body: "postgres pool sizing \(n)")
    }
    private func service() -> MemoryService {
        MemoryService(globalDir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("memory"))
    }
    private func flagUseful(_ mem: MemoryService, _ r: MemoryRecord, _ t: UUID, _ s: String, _ now: Date) async throws {
        _ = try await mem.applyFlag(session: s, id: r.id, record: r, verdict: .useful, reason: "", terminal: t, now: now)
    }
    private func flagEvents(_ mem: MemoryService) -> [MemoryEvent] {
        mem.events.flush()
        return mem.events.read(since: Date.distantPast).filter { $0.type == .used && $0.where == "flag" }
    }

    @Test func noUserPromptCountsNothingAndNeverEarns() async throws {
        let mem = service(), r = rec()
        for (i, day) in [d1, d2].enumerated() {
            let t = UUID()
            await mem.noteSession(t, transcript: "/x/s\(i).jsonl")
            try await flagUseful(mem, r, t, "s\(i)", day)
            try await flagUseful(mem, r, t, "s\(i)", day)
            await mem.endSession(t)
        }
        let e = await mem.lifecycle.entry(r.id)
        #expect(e?.usefulUses.isEmpty ?? true)
        #expect(e?.evidencedUses?.isEmpty ?? true)
        #expect(LifecycleRules.tier(for: e ?? LifecycleEntry(), now: d2) != .earned)
        let fs = flagEvents(mem)
        #expect(fs.count == 4 && fs.allSatisfy { $0.reason == "machine" && $0.ids == [] && $0.evidence == nil }, "\(fs)")
        mem.events.flush()
        #expect(mem.events.read(since: Date.distantPast).filter { $0.type == .flagged }.count == 4)   // still recorded
    }

    @Test func userPromptCountsUseAndEvidenceAsBefore() async throws {
        let mem = service(), r = rec(), t = UUID()
        await mem.noteSession(t, transcript: "/x/s1.jsonl")
        await mem.resolvePending(for: t, correction: false, user: true, now: d1)
        try await flagUseful(mem, r, t, "s1", d1)
        let key = UseKey(day: LifecycleRules.dayFormatter.string(from: d1), session: "s1")
        let e = try #require(await mem.lifecycle.entry(r.id))
        #expect(e.usefulUses == [key] && e.evidencedUses == [key])
        let fs = flagEvents(mem)
        #expect(fs.count == 1 && fs[0].reason == nil && fs[0].ids == [r.id] && fs[0].evidence == ["flag"], "\(fs)")
    }

    @Test func machinePromptDoesNotEnableOnlySubmit() async throws {
        let mem = service(), r = rec(), t = UUID(), prov = InputProvenance()
        await mem.noteSession(t, transcript: "/x/s1.jsonl")
        // an ask / the loop writes the prompt: the terminal is tainted, the submit is not the user's
        prov.taint(t)
        let machine = prov.submit(t, prompt: "faça a tarefa").user
        #expect(!machine)
        await mem.resolvePending(for: t, correction: false, user: machine, now: d1)
        try await flagUseful(mem, r, t, "s1", d1)
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        // the user types and submits the same prompt: now it counts
        prov.typed(t, Data("obrigado, continue\r".utf8))
        let user = prov.submit(t, prompt: "obrigado, continue").user
        #expect(user)
        await mem.resolvePending(for: t, correction: false, user: user, now: d1)
        try await flagUseful(mem, r, t, "s1", d1)
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.count == 1)
        #expect(flagEvents(mem).map(\.reason) == ["machine", nil])
    }

    @Test func fourthUsefulOfTheSessionIsCapped() async throws {
        let mem = service(), t = UUID(), rs = (0..<4).map(rec)
        await mem.noteSession(t, transcript: "/x/s1.jsonl")
        await mem.resolvePending(for: t, correction: false, user: true, now: d1)
        for r in rs { try await flagUseful(mem, r, t, "s1", d1) }
        for r in rs.prefix(3) { #expect(await mem.lifecycle.entry(r.id)?.usefulUses.count == 1) }
        #expect(await mem.lifecycle.entry(rs[3].id)?.usefulUses.isEmpty ?? true)
        let fs = flagEvents(mem)
        #expect(fs.map(\.reason) == [nil, nil, nil, "cap"] && fs[3].ids == [], "\(fs)")
    }

    @Test func endSessionResetsTheUserPromptAndTheCap() async throws {
        let mem = service(), t = UUID(), r = rec()
        await mem.noteSession(t, transcript: "/x/s1.jsonl")
        await mem.resolvePending(for: t, correction: false, user: true, now: d1)
        await mem.endSession(t)
        await mem.noteSession(t, transcript: "/x/s2.jsonl")   // a new process, same terminal
        try await flagUseful(mem, r, t, "s2", d1)
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        #expect(flagEvents(mem).map(\.reason) == ["machine"])
    }

    @Test func noTerminalIsMachine() async throws {
        let mem = service(), r = rec()
        _ = try await mem.applyFlag(session: "s1", id: r.id, record: r, verdict: .useful, reason: "", terminal: nil, now: d1)
        #expect(await mem.lifecycle.entry(r.id)?.usefulUses.isEmpty ?? true)
        #expect(flagEvents(mem).map(\.reason) == ["machine"])
    }

    @Test func wrongAndOutdatedStillContestWithoutUserPrompt() async throws {
        let mem = service(), t = UUID()
        await mem.noteSession(t, transcript: "/x/s1.jsonl")
        for (i, v) in [FlagVerdict.wrong, .outdated].enumerated() {
            let r = rec(i)
            let (contested, _) = try await mem.applyFlag(session: "s1", id: r.id, record: r, verdict: v, reason: "x", terminal: t, now: d1)
            #expect(contested)
            let e = try #require(await mem.lifecycle.entry(r.id))
            #expect(e.flags.map(\.verdict) == [v] && e.contestedNow == true)
        }
        #expect(flagEvents(mem).isEmpty)
    }
}
