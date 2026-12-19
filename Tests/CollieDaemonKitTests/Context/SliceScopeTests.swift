import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

@Suite struct SliceScopeTests {
    private let spec = """
    # Plano
    intro

    ## Tarefa a1: parser
    Faça o parser.
    - Pronto: o parser lê tudo
    - Aceite: testes verdes
    - outra coisa
    ### Detalhe
    - Done: sub-seção fica

    ## Tarefa b2: render
    - Pronto: de outra tarefa
    """
    private func task(_ id: String = "a1", scope: [String]? = ["Sources/P/**"], check: String? = "swift test --filter P", accept: String? = nil) -> WorkTask {
        var t = WorkTask(id: id, title: "parser", check: check); t.scope = scope; t.accept = accept; return t
    }

    @Test func sectionByHeader() {
        let s = SliceScope.slice(task: task(), spec: spec)
        #expect(s.spec.hasPrefix("## Tarefa a1: parser") && s.spec.contains("Detalhe") && !s.spec.contains("de outra tarefa"))
        #expect(s.criteria == ["Pronto: o parser lê tudo", "Aceite: testes verdes", "Done: sub-seção fica", "check: swift test --filter P"])
        #expect(s.paths == ["Sources/P/**"])
    }
    @Test func noHeaderTakesWholeSpecCut() {
        let s = SliceScope.slice(task: task("zz", scope: nil, check: nil), spec: "sem cabeçalho\n- Pronto: x")
        #expect(s.spec == "sem cabeçalho\n- Pronto: x" && s.criteria.isEmpty && s.paths.isEmpty)
    }
    @Test func huge5MBSpecBecomesCap() {
        let s = SliceScope.slice(task: task("zz"), spec: String(repeating: "x", count: 5_000_000))
        #expect(s.spec.utf8.count == ContextBudget.bytes(.packet))
    }
    @Test func nilSpecKeepsLiterals() {
        let s = SliceScope.slice(task: task(accept: "./acc.sh"), spec: nil, gate: "swift build")
        #expect(s.spec == "" && s.criteria == ["check: swift test --filter P", "gate: swift build", "accept: ./acc.sh"])
    }
    @Test func deterministicAndWithinSpec() {
        let a = SliceScope.slice(task: task(), spec: spec), b = SliceScope.slice(task: task(), spec: spec)
        #expect(a == b && spec.contains(a.spec))
    }
    @Test func renderOnlyWithScopeAndSwitch() throws {
        let s = SliceScope.slice(task: task(), spec: spec)
        #expect(SliceScope.render(s, enabled: false) == nil)
        #expect(SliceScope.render(SliceScope.slice(task: task(scope: nil), spec: spec), enabled: true) == nil)
        let out = try #require(SliceScope.render(s, enabled: true))
        #expect(out.contains("- Sources/P/**") && out.contains("- Pronto: o parser lê tudo"))
    }
    @Test func renderDoesNotPromiseEnforcement() throws {
        let out = try #require(SliceScope.render(SliceScope.slice(task: task(), spec: spec), enabled: true))
        #expect(out.contains(tr("não bloqueia", "does not block")))
    }
    @Test func controlCharsAndCapsInRender() throws {
        var t = task(); t.scope = (0..<30).map { "d\($0)/\u{1B}[31m**" }
        let out = try #require(SliceScope.render(SliceScope.slice(task: t, spec: nil), enabled: true))
        #expect(!out.contains("\u{1B}") && out.components(separatedBy: "\n- d").count - 1 == SliceScope.maxPaths)
    }

    // review L4: plan ids `1`, `2`, `3` against headings that merely contain the digit
    private let numbered = """
    # Plano
    ## Background (2026 rewrite)
    contexto
    ## Step 12
    outra coisa
    ## 1. Setup
    faça o setup
    ## Task 2: parser
    faça o parser
    ## Task 3
    faça o render
    """
    private func numTask(_ id: String, _ title: String) -> WorkTask { WorkTask(id: id, title: title, check: nil) }

    @Test func numericIdMatchesOnlyAsWholeToken() {
        #expect(SliceScope.slice(task: numTask("2", "unrelated title"), spec: numbered).spec.hasPrefix("## Task 2: parser"))
        #expect(SliceScope.slice(task: numTask("1", "unrelated title"), spec: numbered).spec.hasPrefix("## 1. Setup"))
        #expect(SliceScope.slice(task: numTask("3", "unrelated title"), spec: numbered).spec.hasPrefix("## Task 3"))
        // no heading names `6`: the whole spec, never "Background (2026 …)"
        #expect(SliceScope.slice(task: numTask("6", "unrelated title"), spec: numbered).spec == numbered)
    }
    @Test func titleMatchWinsOverId() {
        #expect(SliceScope.slice(task: numTask("1", "parser"), spec: numbered).spec.hasPrefix("## Task 2: parser"))
    }
    @Test func ambiguousMatchFallsBackToWholeSpec() {
        let twice = numbered + "\n## Notes on task 2\nmore"
        #expect(SliceScope.slice(task: numTask("2", "unrelated title"), spec: twice).spec == twice)
    }
}
