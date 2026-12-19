import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let ended = Date(timeIntervalSince1970: 1_800_000_000 - 7_200)

private func rec(_ work: UUID, _ n: Int, _ outcome: String = "failed", failure: String? = nil, agent: String = "composer-2.5",
                 store: String? = nil) -> AttemptRecord {
    AttemptRecord(work: work, task: "t\(n)", attempt: n, agent: agent, outcome: outcome, failure: failure, store: store, startedAt: ended, endedAt: ended)
}

/// Module 4, task 8, step 3: a labelled synthetic set, in the mould of `MemoryQualityTests` (the real set stays outside git;
/// only totals are printed). A proposal is right when the label says "real pitfall" for it.
@Suite struct DreamPrecisionTests {
    private struct Case { var failure: String; var works: Int; var perWork: Int; var outcome = "failed"; var real: Bool }

    /// Real: the same failure over ≥ 2 works, ≥ 3 attempts. Noise: one work's loop, two attempts only, not failures.
    private let cases: [Case] = [
        Case(failure: "check: error: no such module 'Foo' in <path>", works: 3, perWork: 2, real: true),
        Case(failure: "gate: swift build exited 1 after 120s", works: 2, perWork: 2, real: true),
        Case(failure: "veto [seguranca] Sources/x.swift", works: 4, perWork: 1, real: true),
        Case(failure: "check: flaky timeout 30s", works: 1, perWork: 6, real: false),       // one work: TrapCandidates' job
        Case(failure: "check: lint warning at line 4", works: 2, perWork: 1, real: false),  // 2 attempts
        Case(failure: "quota exceeded", works: 3, perWork: 3, outcome: "deferred", real: false),
        Case(failure: "rotated after 90 turns", works: 3, perWork: 2, outcome: "rotated", real: false),
    ]

    @Test func syntheticPrecisionAndCoverageClearTheFloor() {
        var all: [AttemptRecord] = []
        for c in cases { for _ in 0..<c.works { let w = UUID(); for i in 0..<c.perWork { all.append(rec(w, i, c.outcome, failure: c.failure)) } } }
        let out = DreamGather.failures(all, now: now), realSigs = Set(cases.filter(\.real).map { TrapCandidates.normalize($0.failure) })
        let right = out.filter { realSigs.contains($0.signature) }.count
        let precision = Double(right) / Double(max(out.count, 1)), coverage = Double(right) / Double(realSigs.count)
        print("dream precision \(right)/\(out.count) = \(precision), coverage \(right)/\(realSigs.count) = \(coverage)")
        #expect(precision >= 0.5)   // the plan's floor; the set is clean, so it is 1
        #expect(precision == 1 && coverage == 1)
    }

    @Test func aMemoryThatAlreadyCoversItLowersCoverageNotPrecision() {
        var all: [AttemptRecord] = []
        for _ in 0..<3 { let w = UUID(); all += [rec(w, 0, failure: "check: error: no such module 'Foo'"), rec(w, 1, failure: "check: error: no such module 'Foo'")] }
        let found = DreamGather.failures(all, now: now)
        let known = MemoryRecord(kind: .pitfall, subject: "foo", title: "check: error: no such module Foo", body: "add Foo to the target")
        #expect(found.count == 1 && DreamGather.uncovered(found, memories: [known], seen: []).isEmpty)
    }
}

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await UnixSocketClient.send(Request(id: "x", token: d.adminToken, command: cmd, args: args), to: p.socket, timeoutSeconds: 60)
}
private func obj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { return o }; return [:] }

/// `collie memory dream`: the data gate and the pass-now (the router's `dreamCommand`, `now` injected). Nested so the one
/// `DreamPrecisionTests` filter runs it.
extension DreamPrecisionTests {
@Suite(.serialized, .memoryPT) struct Command {
    private func run(_ body: (Daemon, Paths, RepoMemory) async throws -> Void) async throws {
        let repo = try await makeRepo()
        try await withDaemon(configure: { $0.curatorRunner = FakeCurator() }) { d, p in
            try await body(d, p, await d.router.memory.repo(for: repo.path))
        }
    }

    private func failures(_ p: Paths, store: RepoMemory, sigs: [String]) {
        let log = AttemptLog(root: p.root), w1 = UUID(), w2 = UUID()
        var n = 0
        for s in sigs { for i in 0..<4 { n += 1
            log.append(rec(i % 2 == 0 ? w1 : w2, n, failure: "build falhou: símbolo \(s) não encontrado", store: store.key), now: now)
        } }
    }

    private func request(_ args: [String: JSONValue]) -> Request { Request(id: "x", token: "t", command: "memory.dream", args: args) }

    @Test func dryRunSaysPlainlyThatTheGateFailsAndQueuesNothing() async throws {
        try await run { d, p, store in
            await d.router.curator.setDream(true)
            failures(p, store: store, sigs: ["alfa", "beta", "gama"])   // 12 attempts, 2 works: not enough works or days
            let r = try await d.router.dreamCommand(request(["dryRun": .bool(true)]), repo: store, now: now)
            guard case .object(let o) = r, case .string(let text)? = o["text"], case .object(let g)? = o["readiness"] else { Issue.record("shape"); return }
            #expect(o["ready"] == .bool(false) && o["dryRun"] == .bool(true) && o["queued"] == nil)
            #expect(text.contains("NÃO passou") && text.contains("fica desligado"))
            #expect(g["attempts"] == .number(12) && g["works"] == .number(2) && g["failed"] == .number(12))
            #expect(g["signatures"] == .number(3) && g["proposals"] == .number(3))
            #expect(await d.router.curator.queued(kind: .dream).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: p.root.appendingPathComponent("learning/dreams.json").path))
        }
    }

    @Test func dryRunReportsCoveredProposals() async throws {
        try await run { d, p, store in
            failures(p, store: store, sigs: ["alfa"])
            _ = try await store.run { m in
                try m.store.write(MemoryRecord(kind: .pitfall, subject: "s", title: "build falhou: símbolo alfa não encontrado"))
            }
            let r = try await d.router.dreamCommand(request(["dryRun": .bool(true)]), repo: store, now: now)
            guard case .object(let o) = r, case .object(let g)? = o["readiness"] else { Issue.record("shape"); return }
            #expect(g["signatures"] == .number(1) && g["proposals"] == .number(0) && g["covered"] == .number(1))
        }
    }

    @Test func nowBypassesTheNewAttemptsDoorOnly() async throws {
        try await run { d, p, store in
            // the gate passes (D1): a ready base and a third signature, both from before the last pass (gama already seen)
            let before = Date(timeIntervalSince1970: 1_800_000_000 - 3 * 86_400)
            writeDreamReadyBase(p.root, store: store.key, now: now, ended: before)
            let log = AttemptLog(root: p.root), w1 = UUID(), w2 = UUID(), gama = "build falhou: símbolo gama não encontrado"
            for i in 0..<4 {
                log.append(AttemptRecord(work: i % 2 == 0 ? w1 : w2, task: "g", attempt: i, agent: "claude", outcome: "failed", failure: gama,
                                         store: store.key, startedAt: before, endedAt: before), now: now)
            }
            let marks = DreamMarks(last: [store.key: Date(timeIntervalSince1970: 1_800_000_000 - 2 * 86_400)],
                                   seen: [store.key + "|" + TrapCandidates.normalize(gama)])
            let learning = p.root.appendingPathComponent("learning")
            try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
            try Curator.encoder.encode(marks).write(to: learning.appendingPathComponent("dreams.json"))
            failures(p, store: store, sigs: ["alfa", "beta"])   // 8 new attempts: under the 10 new
            // switch off: --now reads nothing and queues nothing (on by default since #26: set off first)
            await d.router.curator.setDream(false)
            let off = try await d.router.dreamCommand(request(["now": .bool(true)]), repo: store, now: now)
            guard case .object(let a) = off else { Issue.record("shape"); return }
            #expect(a["queued"] == .number(0) && a["enabled"] == .bool(false))
            #expect(await d.router.dreamMarks() == marks)   // nothing written
            // switch on: without --now the door holds, with it the pass runs
            await d.router.curator.setDream(true)
            #expect(await d.router.dreamIfDue(store, now: now) == 0)
            let on = try await d.router.dreamCommand(request(["now": .bool(true)]), repo: store, now: now)
            guard case .object(let b) = on else { Issue.record("shape"); return }
            #expect(b["queued"] == .number(2) && b["enabled"] == .bool(true))
            #expect(await d.router.curator.queued(kind: .dream).count == 2)
        }
    }

    /// D10: a dry run changes no record, so it never re-renders the skills dirs.
    @Test func dreamIsAMemoryRead() { #expect(CommandRouter.memoryReads.contains("memory.dream")) }

    @Test func aTerminalMayOnlyDryRun() async throws {
        try await run { d, p, _ in
            let spawn = try await admin(d, p, "admin.spawn", ["name": .string("dr"), "preset": .string("shell")])
            guard case .string(let id)? = obj(spawn)["id"] else { Issue.record("spawn"); return }
            let token = try await tokenOf(d, id)
            func call(_ args: [String: JSONValue]) async throws -> Response {
                try await UnixSocketClient.send(Request(id: "m", terminalId: id, token: token, command: "memory.dream", args: args), to: p.socket, timeoutSeconds: 60)
            }
            let denied = try await call([:])
            #expect(!denied.ok && denied.error?.code == .unauthorized)
            let ok = try await call(["dryRun": .bool(true)])
            #expect(ok.ok && obj(ok)["dryRun"] == .bool(true))
            #expect(await d.router.curator.queued(kind: .dream).isEmpty)
        }
    }

    @Test func curatorCommandTurnsTheSwitchOnAndOff() async throws {
        try await run { d, p, _ in
            #expect(await d.router.curator.dreamEnabled == true)   // #26: on by default
            _ = try await admin(d, p, "memory.curator", ["dream": .string("off")])
            #expect(await d.router.curator.dreamEnabled == false)
            _ = try await admin(d, p, "memory.curator", ["dream": .string("on")])
            #expect(await d.router.curator.dreamEnabled == true)
            let bad = try await admin(d, p, "memory.curator", ["dream": .string("maybe")])
            let still = await d.router.curator.dreamEnabled
            #expect(!bad.ok && still)
            _ = try await admin(d, p, "memory.curator", ["dream": .string("off")])
            #expect(await d.router.curator.dreamEnabled == false)
        }
    }
}
}
