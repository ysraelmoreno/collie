import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// mb1: a loop task's agent is told what to `collie memory search` (terms of its title, spec and scope), the plain
/// orientation asks for a search per task, the evidence rule stays as strict, and `memory stats` counts loop searches.
@Suite(.memoryPT) struct MemoryTaskNudgeTests {
    private func terms(_ title: String, spec: String? = nil, scope: [String]? = nil, header: String? = nil) -> [String] {
        TaskMemoryTerms.terms(title: title, specPath: spec, scope: scope, header: header)
    }

    // MARK: terms

    @Test func pathGivesFileThenFolder() {
        #expect(terms("ajustar", scope: ["Sources/Foo/Bar.swift"]) == ["bar", "foo"])
        #expect(terms("see Sources/CollieDaemonKit/Memory/UseEvidence.swift:184") == ["useevidence", "memory"])
    }

    @Test func camelCaseAndSnakeIdentifiers() {
        #expect(terms("Use TaskMemoryTerms in WorkLoop, with memory_task") == ["taskmemoryterms", "workloop", "memory_task"])
        #expect(terms("CollieOrientation.swift too") == ["collieorientation"])
    }

    @Test func portugueseAndEnglishTitlesGiveTheSameTerms() {
        #expect(terms("Corrigir o MemoryService no laço de tarefas") == ["memoryservice"])
        #expect(terms("Fix the MemoryService in the task loop") == ["memoryservice"])
        #expect(terms("mb1: lembrete de busca ativa por tarefa (memory_task nudge) e medição de uso",
                      spec: "docs/superpowers/specs/memory-b/mb1.md", header: "# mb1: busca ativa por tarefa")
                == ["mb1", "memory_task", "memory-b"])
    }

    @Test func noiseRemovedAndAtMostFour() {
        #expect(terms("fix task test docs", spec: "docs/specs/task.md").isEmpty)
        let many = terms("AaBb CcDd EeFf GgHh IiJj", scope: ["Sources/X/KkLl.swift"])
        #expect(many == ["aabb", "ccdd", "eeff", "gghh"])
    }

    @Test func deterministicAndNoRepeat() {
        let a = terms("WorkLoop workloop WORKLOOP", spec: "Sources/W/WorkLoop.swift", scope: ["Sources/W/WorkLoop.swift"])
        #expect(a == ["workloop"] && a == terms("WorkLoop workloop WORKLOOP", spec: "Sources/W/WorkLoop.swift", scope: ["Sources/W/WorkLoop.swift"]))
    }

    @Test func secretLookingTokensRefused() {
        #expect(terms("API_KEY=abc123 deadbeefcafebabe0123 user:hunter2pass TOKEN_x9=1").isEmpty)
        #expect(terms("ok", scope: ["a=b/Secret.swift", "Sources/0123456789abcdef0/A1b.swift"]).isEmpty)
    }

    @Test func emptyInputGivesNoTerm() {
        #expect(terms("").isEmpty && terms("", spec: nil, scope: []).isEmpty)
    }

    // MARK: the loop prompt's line

    private func prompt(_ t: WorkTask, spec: String? = nil) -> String {
        WorkLoop.prompt(task: t, spec: spec, attempt: 1, tries: 3, dir: URL(fileURLWithPath: "/tmp/w"), notes: [])
    }

    @Test func loopLinePresentWithTermsAbsentWithout() {
        let with = prompt(WorkTask(id: "a", title: "Ajustar WorkLoop", check: "true"))
        #expect(with.contains("Memória: antes de editar, rode `collie memory search \"<termo>\"` (sugeridos: workloop);"), "\(with)")
        #expect(with.contains("`collie memory get <id>` e cite o id (8 letras) no Resultado."))
        let without = prompt(WorkTask(id: "b", title: "Ajustar a tela", check: "true"))
        #expect(!without.contains("collie memory search"))
    }

    @Test func loopLineIsBoundedAndCarriesNoMemoryText() {
        let long = (1...4).map { "Ident\($0)" + String(repeating: "x", count: 34) }.joined(separator: " ")
        #expect(terms(long).count == 4)
        let line = TaskMemoryTerms.line(terms(long)) ?? ""
        #expect(!line.isEmpty && line.utf8.count <= TaskMemoryTerms.lineMaxBytes && !line.contains("\n"))
        // only the command and the terms: the line is fixed text around them (built from no store: no title nor body)
        let a = (TaskMemoryTerms.line(["workloop"]) ?? "").replacingOccurrences(of: "workloop", with: "")
        let b = (TaskMemoryTerms.line(["abcdef"]) ?? "").replacingOccurrences(of: "abcdef", with: "")
        #expect(!a.isEmpty && a == b)
        #expect(TaskMemoryTerms.line([]) == nil)
        // too long for one line: terms drop from the end until it fits
        let huge = TaskMemoryTerms.line([String(repeating: "a", count: 200), String(repeating: "b", count: 200)])
        #expect(huge.map { $0.utf8.count <= TaskMemoryTerms.lineMaxBytes && !$0.contains("bbbb") } == true)
    }

    @Test func loopLineInEnglish() async {
        await L10n.$override.withValue(.en) {
            let p = prompt(WorkTask(id: "a", title: "Fix WorkLoop", check: "true"))
            #expect(p.contains("Memory: before editing, run `collie memory search \"<term>\"` (suggested: workloop); read what you use with `collie memory get <id>` and cite the id (8 letters) in the Result."), "\(p)")
        }
    }

    @Test func loopLineReadsTheSpecHeaderAndScope() {
        var t = WorkTask(id: "a", title: "Ajustar a tela", spec: "docs/x/telas.md", check: "true")
        t.scope = ["Sources/App/LoginView.swift"]
        let p = prompt(t, spec: "# LoginFlow: refazer\n\ncorpo")
        #expect(p.contains("(sugeridos: loginflow, telas, loginview, app);"), "\(p)")
    }

    // MARK: orientation

    @Test func orientationAsksForASearchPerTaskWithinTheCap() {
        let c = CollieOrientation.text(terminal: "Ana", isShepherd: false, paddock: nil, peers: [], panels: [], agent: "claude")
        #expect(c.contains("- Memory: each new task: collie memory search \"<area>\" before reading code; cite the id used; collie memory save."))
        #expect(c.count <= 1500)
        let many = (1...40).map { "agent-with-a-long-name-\($0)" }
        let ps = ["design", "browser"].flatMap { id in (1...3).map { (name: "\(id)-" + String(repeating: "x", count: 30) + "\($0)", pluginId: id) } }
        for shepherd in [false, true] {
            let full = CollieOrientation.text(terminal: "Ana", isShepherd: shepherd, paddock: "p", peers: many, panels: ps,
                                              lot: (name: String(repeating: "l", count: 40), goal: String(repeating: "g", count: 300)),
                                              morePanels: true, agent: "claude", sharedFolder: many)
            #expect(full.count <= 1500, "\(full.count)")
            #expect(full.contains("collie memory search"))
        }
    }

    // MARK: stats

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ev(_ type: MemoryEvent.Kind, _ t: UUID, _ agent: String?, _ dt: Double, _ f: (inout MemoryEvent) -> Void = { _ in }) -> MemoryEvent {
        var e = MemoryEvent(type: type, terminal: t, agent: agent); e.at = now.addingTimeInterval(dt); f(&e); return e
    }
    private func stats(_ es: [MemoryEvent]) -> [String: MemoryObservability.AgentUsage] {
        MemoryObservability.compute(events: es, since: now.addingTimeInterval(-86_400), now: now, records: [], verified: { _ in true },
                                    scores: [:], openDigest: [], curator: nil).byAgent
    }

    @Test func statsCountOnlyLoopAgentsActiveSearches() {
        let loopA = UUID(), loopB = UUID(), owner = UUID(), cursor = UUID()
        let by = stats([
            ev(.loopTask, loopA, nil, -500), ev(.loopTask, loopB, nil, -400), ev(.loopTask, cursor, nil, -400),
            ev(.searched, loopA, "claude", -600),   // before the loop summoned it: not the task's
            ev(.searched, loopA, "claude", -300), ev(.searched, loopA, "claude", -200),
            ev(.injected, loopB, "claude", -350) { $0.where = "start" },   // loop B never searched
            ev(.searched, owner, "claude", -100), ev(.searched, owner, "claude", -90),   // the owner's terminal: never counts
            ev(.injected, cursor, "cursor", -300) { $0.where = "pull" }, ev(.noHit, cursor, "cursor", -200) { $0.where = "pull" },
        ])
        #expect(by["claude"]?.taskPulls == 2 && by["claude"]?.tasksWithPull == 0.5)
        #expect(by["cursor"]?.taskPulls == 2 && by["cursor"]?.tasksWithPull == 1)
    }

    @Test func statsWithoutALoopAreZeroAndAnOldReportDecodes() throws {
        let by = stats([ev(.searched, UUID(), "claude", -10)])
        #expect(by["claude"]?.taskPulls == 0 && by["claude"]?.tasksWithPull == 0)
        let old = #"{"sessions":1,"sessionsWithStart":0,"pulls":0,"asksDelivered":0,"useful":0,"precision":{"def":1,"injected":0,"candidates":0,"used":0,"corrected":0,"unresolved":0,"flags":0},"evidence":{"def":1,"candidates":0,"evidenced":0,"byKind":{}}}"#
        let u = try JSONDecoder().decode(MemoryObservability.AgentUsage.self, from: Data(old.utf8))
        #expect(u.taskPulls == nil && u.tasksWithPull == nil && u.sessions == 1)
        let line = #"{"at":"2026-11-27T10:00:00Z","type":"loopTask"}"#
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        #expect(try d.decode(MemoryEvent.self, from: Data(line.utf8)).type == .loopTask)
    }

    @Test func usefulFlagCapUnchanged() {
        #expect(MemoryService.usefulFlagCap == 3)
    }
}

/// mb1 item 4: the nudge asks the agent to cite and `memory get`, but only an id injected in this session is evidence.
@Suite(.serialized, .memoryPT) struct MemoryTaskNudgeEvidenceTests {
    private let prompt = "postgres pool sizing"
    private let d1 = Date(timeIntervalSince1970: 1_800_000_000)
    private func id8(_ r: MemoryRecord) -> String { String(r.id.uuidString.lowercased().prefix(8)) }

    /// One session: `r` (matches the prompt) is injected, `other` (unrelated) is not; `act` cites or reads, then the
    /// user's next prompt resolves. Returns both lifecycle entries.
    private func session(_ act: (MemoryService, UUID, MemoryRecord, MemoryRecord) async -> Void) async throws -> (LifecycleEntry?, LifecycleEntry?) {
        let repo = try await makeRepo(), fake = FakeCurator()
        fake.gated = true
        var out: (LifecycleEntry?, LifecycleEntry?) = (nil, nil)
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, _ in
            let store = await d.router.memory.repo(for: repo.path), mem = d.router.memory
            let r = MemoryRecord(kind: .decision, subject: "db", title: "Use Postgres pool", body: prompt)
            let other = MemoryRecord(kind: .decision, subject: "zz", title: "Zebra kite", body: "zebra kite quilt")
            _ = try await store.run { try $0.store.save(r); try $0.store.save(other) }
            let term = UUID()
            await mem.noteSession(term, transcript: "/x/s0.jsonl")
            _ = await mem.relevant(for: term, cwd: repo.path, prompt: prompt)
            await act(mem, term, r, other)
            await mem.resolvePending(for: term, correction: false, user: true, now: d1)
            out = (await mem.lifecycle.entry(r.id), await mem.lifecycle.entry(other.id))
            fake.open()
        }
        return out
    }

    @Test func citingAnIdNotInjectedIsNoEvidence() async throws {
        let (r, other) = try await session { mem, t, _, o in await mem.noteTurnCitations(t, message: "Usei a [\(id8(o))].") }
        #expect(other?.evidencedUses == nil && r?.evidencedUses == nil)
    }

    @Test func citingAnInjectedIdIsEvidence() async throws {
        let (r, _) = try await session { mem, t, rec, _ in await mem.noteTurnCitations(t, message: "Usei a [\(id8(rec))].") }
        #expect(r?.evidencedUses?.count == 1)
    }

    @Test func getMarksOnlyAnInjectedOne() async throws {
        let (r, other) = try await session { mem, t, rec, o in await mem.noteGet(t, record: rec); await mem.noteGet(t, record: o) }
        #expect(r?.evidencedUses?.count == 1 && other?.evidencedUses == nil)
    }
}
