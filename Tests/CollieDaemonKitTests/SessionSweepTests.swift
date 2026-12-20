import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func item(_ kind: String = "decision", _ title: String = "Usar Postgres no projeto", body: String = "o dono decidiu: o time já opera Postgres",
                  dup: String? = nil) -> ConversationCapture.Item {
    .init(kind: kind, title: title, body: body, userQuote: nil, duplicateOf: dup)
}
private func out(_ items: [ConversationCapture.Item]) -> CuratorOutput {
    let json = try! JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(ConversationCapture.Output(items: items)))
    return CuratorOutput(json: json, inputTokens: 10, outputTokens: 5, costUSD: 0.0001)
}
private func line(_ o: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]), as: UTF8.self) + "\n"
}
private func user(_ t: String) -> String { line(["type": "user", "message": ["role": "user", "content": t]]) }
private func agent(_ t: String) -> String { line(["type": "assistant", "message": ["role": "assistant", "content": [["type": "text", "text": t]]]]) }

/// The curator's inputs and how many times it was called (a `@Sendable` closure records them).
private final class Spy: @unchecked Sendable {
    private let lock = NSLock()
    private var ins: [String] = []
    var inputs: [String] { lock.withLock { ins } }
    func add(_ s: String) { lock.withLock { ins.append(s) } }
}
/// The queue the hook hands its job to: what it got, and nothing else ran.
private actor QueueSpy {
    var jobs: [CuratorJob] = []
    func take(_ j: CuratorJob) -> Bool { jobs.append(j); return true }
}

private let owner = """
Usuário: vamos usar Postgres neste projeto, nunca SQLite: o time já opera Postgres

Usuário: e não quero mocks de banco nos testes de integração
"""
private let saved = CorrectionPayload.Candidate(id: UUID(), kind: .decision, title: "Postgres, nunca SQLite", body: "o time já opera Postgres")

@Suite(.memoryPT) struct SessionSweepTests {
    // (a) a stated decision no saved memory covers: one proposal
    @Test func statedDecisionWithNoSavedMemoryIsProposed() async {
        let spy = Spy()
        let ps = await SessionSweep.run(owner: owner, known: [], secrets: []) { c in spy.add(c.input); return out([item()]) }
        #expect(ps.count == 1 && ps.first?.kind == .decision && ps.first?.title == "Usar Postgres no projeto")
        #expect(spy.inputs.count == 1 && spy.inputs[0].contains("nunca SQLite"))
    }

    // (b) the agent already saved it: the curator names it (by meaning), nothing is proposed; the saved one is in its input
    @Test func alreadySavedInTheSessionIsNotProposed() async {
        let spy = Spy()
        let ps = await SessionSweep.run(owner: owner, known: [saved], secrets: []) { c in
            spy.add(c.input); return out([item(dup: saved.id.uuidString)])
        }
        #expect(ps.isEmpty)
        #expect(spy.inputs.first?.contains(saved.id.uuidString) == true && spy.inputs.first?.contains("Postgres, nunca SQLite") == true)
    }

    // (c) a secret never reaches the curator nor a proposal, even when the curator echoes one back
    @Test func secretNeverReachesAProposal() async {
        let live = "tok-live-9f8e7d6c5b4a", key = "sk-ant-api03-abcdefghijklmnop"
        let text = owner + "\n\nUsuário: a chave é \(key) e o token \(live), guarde a regra de usar Postgres"
        let spy = Spy()
        let ps = await SessionSweep.run(owner: text, known: [], secrets: [live]) { c in
            spy.add(c.input)
            return out([item("decision", "Chave \(key)", body: "token \(live) e chave \(key)")])
        }
        #expect(!spy.inputs.joined().contains(live) && !spy.inputs.joined().contains(key))
        let all = ps.map { $0.title + $0.body }.joined()
        #expect(!all.contains(live) && !all.contains(key))
    }

    // (d) the hook only enqueues: one job naming where the transcript is, never its text; no read, no curator call
    @Test func enqueueDoesNoWorkInline() async throws {
        let q = QueueSpy(), spy = Spy()
        let p = SweepPayload(terminal: UUID(), name: "dev", transcript: "/nao/existe/sessao.jsonl", projects: "/nao/existe", cwd: "/tmp", lot: nil)
        #expect(await SessionSweep.enqueue(p, store: "repo:x") { await q.take($0) })
        let jobs = await q.jobs
        #expect(jobs.count == 1 && jobs[0].kind == .sweep && jobs[0].store == "repo:x")
        let back = try CommandRouter.sweepPayload(jobs[0])
        #expect(back.transcript == p.transcript && back.terminal == p.terminal)
        #expect(spy.inputs.isEmpty)
        // a second end of the same session is one job (the queue dedupes on it)
        #expect(jobs[0].dedupe == "sweep|/nao/existe/sessao.jsonl")
    }

    // (e) a curator failure or timeout: no proposal, no crash (and no retry: the run returns, it does not throw)
    @Test func curatorFailureYieldsNothing() async {
        let ps = await SessionSweep.run(owner: owner, known: [], secrets: []) { (_: CuratorCall) throws(ProtocolError) -> CuratorOutput in
            throw ProtocolError(code: .timeout, message: "curator: timeout")
        }
        #expect(ps.isEmpty)
        let junk = await SessionSweep.run(owner: owner, known: [], secrets: []) { (_: CuratorCall) throws(ProtocolError) -> CuratorOutput in
            CuratorOutput(json: .string("nada"), inputTokens: 1, outputTokens: 1, costUSD: 0)
        }
        #expect(junk.isEmpty)
    }

    // (f) only task chatter: the curator finds nothing durable; and no owner text at all: the curator is not called
    @Test func taskChatterYieldsNothing() async {
        let spy = Spy()
        let chatter = "Usuário: roda os testes de novo\n\nUsuário: agora corrige o erro da linha 40"
        let ps = await SessionSweep.run(owner: chatter, known: [], secrets: []) { c in spy.add(c.input); return out([]) }
        #expect(ps.isEmpty && spy.inputs.count == 1)
        let none = await SessionSweep.run(owner: "  \n ", known: [], secrets: []) { c in spy.add(c.input); return out([item()]) }
        #expect(none.isEmpty && spy.inputs.count == 1)
    }

    /// Only the owner's kinds of statement, at most `maxItems`, an unknown duplicate id is not a duplicate.
    @Test func capsKindsAndUnknownDuplicates() async {
        let many = (0..<9).map { item("decision", "Decisão \($0) duradoura") } + [item("map", "Mapa do repo")]
        let ps = await SessionSweep.run(owner: owner, known: [], secrets: []) { _ in out(many) }
        #expect(ps.count == SessionSweep.maxItems && ps.allSatisfy { $0.kind == .decision })
        let other = await SessionSweep.run(owner: owner, known: [saved], secrets: []) { _ in out([item(dup: UUID().uuidString)]) }
        #expect(other.count == 1)
    }

    /// A sweep proposal waits for the owner: the 14-day pass never activates it by age (like a dream's).
    @Test func sweepProposalWaitsForTheOwner() {
        #expect(MemoryLearning.waitsForOwner(origin: SessionSweep.origin))
        #expect(MemoryLearning.waitsForOwner(origin: MemoryLearning.dreamOrigin))
        #expect(!MemoryLearning.waitsForOwner(origin: "trabalho (dev)"))
    }

    // The job: the owner's lines of the transcript only, the session's saved memory as known, proposals written as
    // `proposed` (never active), one digest row each ("proposta"), one stamp event with ids and a count, no text.
    @Test func jobWritesProposalsNeverMemories() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("sw-home-\(UUID().uuidString.prefix(8))")
        let projects = home.appendingPathComponent(".claude/projects"), file = projects.appendingPathComponent("-tmp-repo/s.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try (user("vamos usar Postgres, nunca SQLite") + agent("Entendido, AGENTE-SEGREDO-DE-TAREFA") + user("roda os testes")).write(to: file, atomically: true, encoding: .utf8)
        let repo = try await makeRepo(), fake = FakeCurator()
        fake.avail = .unavailable("sem claude")   // the queue never runs: the test calls the job itself
        try await withDaemon(configure: { $0.curatorRunner = fake; $0.sandboxHome = home }) { d, _ in
            let store = await d.router.memory.repo(for: repo.path), tid = UUID()
            // what the agent saved in this session (a `memory.save` by its terminal)
            let mine = MemoryRecord(kind: .decision, subject: "postgres", title: "Postgres, nunca SQLite", body: "o time opera", status: .active, origin: "dev (claude)")
            try await store.run { try $0.store.write(mine) }
            var ev = MemoryEvent(type: .created, terminal: tid, ids: [mine.id], source: "agent"); ev.place(store: store.key)
            await d.router.memory.events.emit(ev)
            await d.router.memory.events.flush()
            let p = SweepPayload(terminal: tid, name: "dev", transcript: file.path, projects: projects.path, cwd: repo.path, lot: nil)
            let j = CuratorJob(id: UUID(), kind: .sweep, store: store.key, payload: try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(p)),
                               dedupe: "x", createdAt: Date(), attempts: 0)
            let spy = Spy()
            let r = try await d.router.runSweepJob(j) { c in spy.add(c.input); return out([item("feedback", "Nunca SQLite neste projeto")]) }
            #expect(r == .ok)
            let input = try #require(spy.inputs.first)
            #expect(input.contains("nunca SQLite") && !input.contains("AGENTE-SEGREDO-DE-TAREFA"))   // the owner's lines only
            #expect(input.contains(mine.id.uuidString))   // the session's saved memory is known to the curator
            let recs = try await store.run { $0.store.all().records }.filter { $0.id != mine.id }
            let rec = try #require(recs.first)
            #expect(recs.count == 1 && rec.status == .proposed && rec.origin == SessionSweep.origin && !rec.reviewed)
            let rows = await d.router.digest.since(.distantPast).filter { $0.action == "proposta" }
            #expect(rows.count == 1 && rows[0].created == [rec.id] && rows[0].job == j.id)
            await d.router.memory.events.flush()
            let stamps = await d.router.memory.events.read(since: .distantPast).filter { $0.type == .sweep }
            #expect(stamps.count == 1 && stamps[0].ids == [rec.id] && stamps[0].hits == 1 && stamps[0].terminal == tid)
            #expect(stamps[0].subject == nil && stamps[0].reason == nil)   // no memory text in the stamp
            // a failed curator: nothing written, the job does not throw (dropped, never retried)
            let again = try await d.router.runSweepJob(j) { (_: CuratorCall) throws(ProtocolError) -> CuratorOutput in throw ProtocolError(code: .timeout, message: "t") }
            #expect(again == .ok)
            #expect(try await store.run { $0.store.all().records }.count == 2)
        }
    }
}
