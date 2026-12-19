import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A fixed "now" and the day after it (injected: no real clock).
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let t0Later = Date(timeIntervalSince1970: 1_800_000_000 + 3_600)
private let t1 = Date(timeIntervalSince1970: 1_800_000_000 + 90_000)
private let ended = Date(timeIntervalSince1970: 1_800_000_000 - 7_200)
private let endedLater = Date(timeIntervalSince1970: 1_800_000_000 + 7_200)
private let words = ["alfa", "beta", "gama", "delta", "epsilon", "zeta"]

/// `sigs` distinct failures, each 4 failed attempts in the same 2 works: one pitfall proposal each.
private func writeFailures(_ p: Paths, store: RepoMemory, sigs: [String], at: Date = ended) {
    let log = AttemptLog(root: p.root), w1 = UUID(), w2 = UUID()
    var n = 0
    for s in sigs {
        for i in 0..<4 {
            n += 1
            log.append(AttemptRecord(work: i % 2 == 0 ? w1 : w2, task: "t\(i)", attempt: n, agent: "composer-2.5", outcome: "failed",
                                     failure: "build falhou: símbolo \(s) não encontrado", store: store.key, startedAt: at, endedAt: at), now: t0)
        }
    }
}

@Suite(.serialized, .memoryPT) struct DreamScheduleTests {
    private func run(_ fake: FakeCurator = FakeCurator(), on: Bool = true, _ body: (Daemon, Paths, RepoMemory, FakeCurator) async throws -> Void) async throws {
        let repo = try await makeRepo()
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            if on { await d.router.curator.setDream(true) }
            try await body(d, p, await d.router.memory.repo(for: repo.path), fake)
            fake.open()
        }
    }
    private let marksFile = "learning/dreams.json"

    @Test func offByDefault() async throws {
        try await run(on: false) { d, p, store, fake in
            #expect(await d.router.curator.dreamEnabled == false)
            writeFailures(p, store: store, sigs: Array(words.prefix(2)))
            #expect(await d.router.dreamIfDue(store, now: t0) == 0)
            await d.router.consolidate(store, now: t0)
            #expect(!FileManager.default.fileExists(atPath: p.root.appendingPathComponent(marksFile).path))
            #expect(await d.router.curator.queued(kind: .dream).isEmpty)
            #expect(!fake.inputs.contains { $0.contains("Tentativas:") })
        }
    }

    @Test func needsNewAttempts() async throws {
        try await run { d, p, store, _ in
            // 2 failures of 4 attempts = 8 attempts: under the 10 new
            writeFailures(p, store: store, sigs: Array(words.prefix(2)))
            #expect(await d.router.dreamIfDue(store, now: t0) == 0)
            let none = await d.router.dreamMarks()
            #expect(none.last[store.key] == nil)
            // 12 attempts: the pass runs (the marks are written)
            writeFailures(p, store: store, sigs: ["gama"])
            #expect(await d.router.dreamIfDue(store, now: t0) == 3)
            let marks = await d.router.dreamMarks()
            #expect(marks.last[store.key] == t0)
        }
    }

    @Test func oncePerDay() async throws {
        try await run { d, p, store, _ in
            writeFailures(p, store: store, sigs: Array(words.prefix(3)))
            #expect(await d.router.dreamIfDue(store, now: t0) == 3)
            writeFailures(p, store: store, sigs: ["delta", "epsilon", "zeta"], at: endedLater)
            #expect(await d.router.dreamIfDue(store, now: t0Later) == 0)   // the same day: once
            // the next day the repo may dream again, over the attempts since the last pass; the day's count starts over
            #expect(await d.router.dreamIfDue(store, now: t1) == 3)
        }
    }

    @Test func capsJobs() async throws {
        try await run { d, p, store, _ in
            writeFailures(p, store: store, sigs: words)   // 6 proposals, 24 attempts
            #expect(await d.router.dreamIfDue(store, now: t0) == DreamLimits.jobsPerRun)
            let marks = await d.router.dreamMarks()
            let queued = await d.router.curator.queued(kind: .dream)
            #expect(marks.today == 3 && marks.seen.count == 3 && queued.count <= 3)
        }
    }

    @Test func dailyCapSpansRepositories() async throws {
        let other = try await makeRepo()
        try await run { d, p, store, _ in
            let second = await d.router.memory.repo(for: other.path)
            writeFailures(p, store: store, sigs: Array(words.prefix(2)) + ["gama"])
            writeFailures(p, store: second, sigs: ["delta", "epsilon", "zeta"])
            #expect(await d.router.dreamIfDue(store, now: t0) == 3)
            #expect(await d.router.dreamIfDue(second, now: t0) == 0)   // the day's 3 are spent
            let spent = await d.router.dreamMarks()
            #expect(spent.last[second.key] == nil)
            #expect(await d.router.dreamIfDue(second, now: t1) == 3)   // the next day
        }
    }

    @Test func crossStoreIsolated() async throws {
        let other = try await makeRepo()
        try await run { d, p, store, _ in
            let second = await d.router.memory.repo(for: other.path)
            writeFailures(p, store: second, sigs: Array(words.prefix(3)))   // the attempts are the other repository's
            #expect(await d.router.dreamIfDue(store, now: t0) == 0)
            let queued = await d.router.curator.queued(kind: .dream)
            #expect(queued.allSatisfy { $0.store == second.key })
        }
    }

    @Test func seenSignatureNeverReturns() async throws {
        try await run { d, p, store, _ in
            writeFailures(p, store: store, sigs: Array(words.prefix(3)))
            #expect(await d.router.dreamIfDue(store, now: t0) == 3)
            // the next day the same data: nothing new to send
            #expect(await d.router.dreamIfDue(store, now: t1) == 0)
        }
    }

    @Test func skipsWhenCuratorBusy() async throws {
        let fake = FakeCurator()
        fake.avail = .unavailable("sem claude")   // nothing drains: the jobs stay queued
        try await run(fake) { d, p, store, _ in
            for i in 0..<(Curator.queueMax / 4 + 10) {
                #expect(await d.router.curator.enqueue(CuratorJob(id: UUID(), kind: .docTerms, store: store.key, payload: .null,
                                                                  dedupe: "busy\(i)", createdAt: t0, attempts: 0)))
            }
            writeFailures(p, store: store, sigs: Array(words.prefix(3)))
            #expect(await d.router.dreamIfDue(store, now: t0) == 0)
            #expect(!FileManager.default.fileExists(atPath: p.root.appendingPathComponent(marksFile).path))
        }
    }

    /// With the curator's daily cap at 0 ("off") the job queues and waits: the dream does not go around the cap.
    @Test func respectsCuratorCap() async throws {
        try await run { d, p, store, fake in
            await d.router.curator.setCap(0)
            writeFailures(p, store: store, sigs: Array(words.prefix(3)))
            #expect(await d.router.dreamIfDue(store, now: t0) == 3)
            _ = await d.router.curator.status()
            let queued = await d.router.curator.queued(kind: .dream)
            #expect(queued.count == 3)
            #expect(fake.calls == 0)
        }
    }

    @Test func consolidationTickRunsIt() async throws {
        try await run { d, p, store, _ in
            writeFailures(p, store: store, sigs: Array(words.prefix(3)))
            await d.router.consolidate(store, now: t0)
            let marks = await d.router.dreamMarks()
            #expect(marks.last[store.key] == t0)
        }
    }

    @Test func marksFileIsPrivate() async throws {
        try await run { d, p, store, _ in
            writeFailures(p, store: store, sigs: Array(words.prefix(3)))
            _ = await d.router.dreamIfDue(store, now: t0)
            let f = p.root.appendingPathComponent(marksFile)
            let mode = try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int
            let dirMode = try FileManager.default.attributesOfItem(atPath: f.deletingLastPathComponent().path)[.posixPermissions] as? Int
            #expect(mode == 0o600 && dirMode == 0o700)
        }
    }
}
