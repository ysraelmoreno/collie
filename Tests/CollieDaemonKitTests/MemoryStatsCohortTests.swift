import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// mb2: `memory stats` splits the tiers by the ma3 date, counts earned by what gave it, the strict evidence rate and the
/// provisional memories about to expire with no evidence. A measure only: nothing here changes a tier.
private let now = ISO8601DateFormatter().date(from: "2026-11-27T12:00:00Z")!
private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
private func day(_ d: Date) -> String { LifecycleRules.dayFormatter.string(from: d) }
private func rec(_ n: Int, _ kind: MemoryKind = .decision) -> MemoryRecord { MemoryRecord(kind: kind, subject: "s\(n)", title: "T\(n)", createdAt: ago(100)) }
private func report(_ es: [MemoryEvent] = [], records: [MemoryRecord] = [], lifecycle: [UUID: LifecycleEntry] = [:]) -> MemoryObservability.Report {
    MemoryObservability.compute(events: es, since: ago(7), now: now, records: records, verified: { _ in true }, scores: [:], openDigest: [],
                                curator: nil, lifecycle: lifecycle, calendar: utc)
}
private func ev(_ type: MemoryEvent.Kind, _ f: (inout MemoryEvent) -> Void) -> MemoryEvent { var e = MemoryEvent(type: type); e.at = ago(1); f(&e); return e }
private func json(_ r: MemoryObservability.Report) throws -> JSONValue {
    let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
    return try JSONDecoder().decode(JSONValue.self, from: e.encode(r))
}

private struct OpenFacts: GitFacts {
    func branch(_ name: String) async -> BranchState { .open }
    func commitExists(_ sha: String) async -> Bool { true }
    func pathExists(_ rel: String) -> Bool { true }
}

private extension CommandRouter {
    func cohortInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
}

@Suite(.serialized, .memoryPT) struct MemoryStatsCohortTests {
    // MARK: w3-10, a loop task's event placed as its searches are

    @Test func loopTaskEventCarriesItsLotAndProject() async throws {
        try await withDaemon { d, _ in
            let lot = UUID(), t = UUID()
            await d.router.memory.noteLoopTerminal(t, lot: lot, project: "/repo/x")
            let repo = try await makeRepo(); defer { try? FileManager.default.removeItem(at: repo) }
            let u = UUID()
            await d.router.cohortInsert(TerminalRecord(id: u, name: "loop-a", preset: .shell, command: nil, cwd: repo.path, isShepherd: false,
                                                       paddockId: nil, projectRoot: repo.path))
            await d.router.noteLoopTerminal(u)   // the loop host's summon: the terminal's own project, as its `searched`
            d.router.memory.events.flush()
            let es = d.router.memory.events.read(since: .distantPast).filter { $0.type == .loopTask }
            #expect(es.first { $0.terminal == t }.map { $0.lot == lot && $0.project == "/repo/x" } == true)
            let mine = await d.router.memory.repo(for: repo.path).root?.path
            #expect(mine != nil && es.first { $0.terminal == u }?.project == mine, "\(es)")
        }
    }

    @Test func statsByProjectCountsTheLoopTasksPulls() async throws {
        try await withDaemon { d, p in
            let repo = try await makeRepo(); defer { try? FileManager.default.removeItem(at: repo) }
            let t = UUID()
            await d.router.cohortInsert(TerminalRecord(id: t, name: "loop-a", preset: .shell, command: nil, cwd: repo.path, isShepherd: false,
                                                       paddockId: nil, projectRoot: repo.path))
            await d.router.noteLoopTerminal(t)
            let project = try #require(await d.router.memory.repo(for: repo.path).root?.path)
            d.router.memory.events.emit(MemoryEvent(type: .searched, terminal: t, agent: "claude", project: project, hits: 1))
            d.router.memory.events.emit(MemoryEvent(type: .searched, terminal: t, agent: "claude", project: project, hits: 2))
            d.router.memory.events.flush()
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "memory.stats",
                                              args: ["project": .string(project), "since": .string("1d")]), timeoutSeconds: 60)
            #expect(r.ok, "\(r)")
            let rep = try JSONDecoder.iso.decode(MemoryObservability.Report.self, from: JSONEncoder().encode(try #require(r.result)))
            #expect(rep.byAgent["claude"]?.taskPulls == 2 && rep.byAgent["claude"]?.tasksWithPull == 1, "\(rep.byAgent)")
        }
    }


    @Test func earnedByCountsEvidenceImplicitAndUnknown() {
        var recs: [MemoryRecord] = [], entries: [UUID: LifecycleEntry] = [:]
        for (i, by) in [("evidence" as String?), nil, "implicit", "legado"].enumerated() {
            let r = rec(i); recs.append(r); entries[r.id] = LifecycleEntry(tier: .earned, tierSince: ago(3), earnedBy: by)
        }
        let p = rec(9); recs.append(p); entries[p.id] = LifecycleEntry(tier: .provisional, tierSince: ago(3), earnedBy: "evidence")
        let lc = report(records: recs, lifecycle: entries).lifecycle
        #expect(lc.earned == 4 && lc.provisional == 1)
        #expect(lc.earnedBy == .init(evidence: 1, implicit: 2, unknown: 1))   // the provisional one is not in any
    }

    @Test func cohortSplitsAtTheRuleDateWhichCountsAsAfter() {
        let since = LifecycleRules.evidenceRuleSince
        #expect(since == ISO8601DateFormatter().date(from: "2026-11-26T00:00:00Z"))
        var recs: [MemoryRecord] = [], entries: [UUID: LifecycleEntry] = [:]
        func add(_ tier: LifecycleTier, _ at: Date) { let r = rec(recs.count); recs.append(r); entries[r.id] = LifecycleEntry(tier: tier, tierSince: at) }
        add(.earned, since.addingTimeInterval(-1)); add(.earned, since); add(.earned, ago(0.5))
        add(.longTerm, ago(30)); add(.provisional, ago(10))
        var fresh = rec(99); fresh.createdAt = since   // no entry: by createdAt
        recs.append(fresh)
        let co = report(records: recs, lifecycle: entries).lifecycle.byCohort
        #expect(co?.earned == .init(before: 1, after: 2))
        #expect(co?.longTerm == .init(before: 1, after: 0))
        #expect(co?.provisional == .init(before: 1, after: 1))
    }

    @Test func evidenceRateIsZeroWithoutInjection() {
        #expect(MemoryObservability.rate(0, of: 0) == 0)
        #expect(report().usage.evidenceRate == 0)
    }

    @Test func evidenceRateIsEvidencedOverInjected() {
        #expect(MemoryObservability.rate(7, of: 4_523) == 7.0 / 4_523)
        let ids = (0..<4_523).map { _ in UUID() }, ev7 = Array(ids.prefix(7))
        let es = [ev(.injected) { $0.where = "prompt"; $0.ids = ids; $0.eligible = 4_523 },
                  ev(.used) { $0.ids = Array(ids.prefix(3_000)); $0.evidenced = ev7 + ev7 }]   // one id cited and read: once
        let u = report(es).usage
        #expect(u.evidenceRate == 7.0 / 4_523)
        #expect(u.precision.rate == 3_000.0 / 4_523)   // the loose rate, unchanged beside it
    }

    @Test func provisionalExpiringCountsOnlyNearTTLWithoutEvidence() {
        var recs: [MemoryRecord] = [], entries: [UUID: LifecycleEntry] = [:]
        func add(_ kind: MemoryKind, age: Double, evidence: Bool = false, tier: LifecycleTier = .provisional) {
            let r = rec(recs.count, kind); recs.append(r)
            var e = LifecycleEntry(tier: tier, tierSince: ago(age))
            if evidence { let k = UseKey(day: day(ago(age)), session: "s"); e.usefulUses = [k]; e.evidencedUses = [k] }
            entries[r.id] = e
        }
        add(.decision, age: 15)                   // 6 days left of 21: counts
        add(.decision, age: 14)                   // 7 days left: counts
        add(.pitfall, age: 55)                    // 5 days left of 60: counts
        add(.decision, age: 10)                   // 11 days left: no
        add(.decision, age: 22)                   // past its TTL: no (archived next pass)
        add(.decision, age: 15, evidence: true)   // a use with evidence: no
        add(.feedback, age: 300)                  // no TTL: no
        add(.decision, age: 15, tier: .earned)    // not provisional: no
        #expect(report(records: recs, lifecycle: entries).lifecycle.provisionalExpiring == 3)
        #expect(report().lifecycle.provisionalExpiring == 0)
    }

    @Test func reportWithoutTheNewFieldsDecodes() throws {
        guard case .object(var o) = try json(report()), case .object(var u)? = o["usage"], case .object(var lc)? = o["lifecycle"] else {
            Issue.record("not an object"); return
        }
        u["evidenceRate"] = nil; lc["earnedBy"] = nil; lc["byCohort"] = nil; lc["provisionalExpiring"] = nil
        o["usage"] = .object(u); o["lifecycle"] = .object(lc)
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let old = try d.decode(MemoryObservability.Report.self, from: JSONEncoder().encode(JSONValue.object(o)))
        #expect(old.usage.evidenceRate == nil && old.lifecycle.earnedBy == nil && old.lifecycle.byCohort == nil && old.lifecycle.provisionalExpiring == nil)
        #expect(MemoryStatsText.text(.object(o))?.contains("earned por: evidência 0") == true)   // the text does not break on it
    }

    @Test func textShowsBothRatesAndTheCohort() throws {
        let r = rec(1), e = LifecycleEntry(tier: .earned, tierSince: ago(30))
        let s = try #require(MemoryStatsText.text(try json(report(records: [r], lifecycle: [r.id: e]))))
        #expect(s.contains("Precisão (frouxo):"))
        #expect(s.contains("Uso com evidência: 0.0% das injeções (0 de 0)"))
        #expect(s.contains("earned por: evidência 0 · implícito 1 · desconhecido 0"))
        #expect(s.contains("Coorte antes/depois de 2026-11-26: provisória 0/0 · earned 1/0 · longTerm 0/0"))
        #expect(s.contains("Provisórias vencendo em 7 dias sem evidência: 0"))
        #expect(MemoryStatsText.text(.string("não é um relatório")) == nil)
    }

    @Test func textOfAnEmptyStore() throws {
        let s = try #require(MemoryStatsText.text(try json(report())))
        #expect(s.contains("Níveis: provisória 0 · earned 0 · longTerm 0 · contestadas 0"))
        #expect(s.contains("Precisão (frouxo): – "))
    }

    /// The measure writes nothing: a pass after `memory stats` leaves `lifecycle.json` as a pass without it.
    @Test func lifecyclePassIsTheSameWithAndWithoutTheMeasure() async throws {
        let earnedOld = rec(1), toEarn = rec(2), young = rec(3)
        let k1 = UseKey(day: "2026-11-20", session: "a"), k2 = UseKey(day: "2026-11-21", session: "b")
        let seed: [UUID: LifecycleEntry] = [
            earnedOld.id: LifecycleEntry(tier: .earned, usefulUses: [k1, k2], tierSince: ago(20)),   // implicit, kept earned
            toEarn.id: LifecycleEntry(usefulUses: [k1, k2], tierSince: ago(20), evidencedUses: [k2]),  // earns by evidence
            young.id: LifecycleEntry(tierSince: ago(15)),
        ]
        func pass(measure: Bool) async throws -> [UUID: LifecycleEntry] {
            let repo = try await makeRepo(), fake = FakeCurator()
            fake.gated = true
            var out: [UUID: LifecycleEntry] = [:]
            try await withDaemon(configure: { $0.curatorRunner = fake; $0.gitFacts = { _ in OpenFacts() } }) { d, _ in
                let store = await d.router.memory.repo(for: repo.path), lc = d.router.memory.lifecycle
                try await store.run { m in for r in [earnedOld, toEarn, young] { try m.store.write(r) } }
                for (id, e) in seed { await lc.update(id, now: now) { $0 = e } }
                if measure {
                    let records = try await store.run { $0.store.all().records }
                    let r = MemoryObservability.compute(events: [], since: ago(7), now: now, records: records, verified: { _ in true }, scores: [:],
                                                        openDigest: [], curator: nil, lifecycle: await lc.all(), calendar: utc)
                    #expect(r.lifecycle.earnedBy == .init(evidence: 1, implicit: 1, unknown: 0) && r.lifecycle.provisionalExpiring == 1)
                }
                await d.router.lifecyclePass(store, now: now)
                out = await lc.all().mapValues { var e = $0; e.store = nil; return e }   // `store` is the temp repo's path
                fake.open()
            }
            return out
        }
        let without = try await pass(measure: false), with = try await pass(measure: true)
        #expect(with == without)
        #expect(without[earnedOld.id]?.tier == .earned && without[earnedOld.id]?.earnedBy == nil)   // no demotion, no backfill
        #expect(without[toEarn.id]?.tier == .earned && without[toEarn.id]?.earnedBy == "evidence")
    }
}
