import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

private func failure(_ text: String) -> String? {
    do { _ = try FabYAML.parse(text); return nil } catch { return error.message }
}

private let base = """
name: x
steps:
  a: { agent: z, spec: s }
  ship:
    needs: [a]
    land: true
"""

private func landKind(_ text: String) throws -> FabStepKind? {
    try FabYAML.parse(text).steps.first { $0.id == "ship" }?.kind
}

private func task(_ id: String, needs: [String] = [], check: String? = "make test") -> FabStep {
    FabStep(id: id, needs: needs, kind: .task(agent: "claude", spec: "x.md", scope: [], check: check, produces: nil, delegate: nil))
}

@Suite struct FabLandModeTests {
    @Test func modoAusenteEMerge() throws {
        let kind = try landKind(base)
        #expect(kind == .land(.merge), "\(String(describing: kind))")
        #expect(try landKind(base + "\n    mode: merge") == .land(.merge))
        #expect(try landKind(base + "\n    mode: pr") == .land(.pr))
    }

    @Test func modoDesconhecidoEErroComALinha() {
        let m = failure(base + "\n    mode: rebase")
        #expect(m?.contains(" 7:") == true, "\(m ?? "")")
        #expect(m?.contains("merge") == true && m?.contains("pr") == true, "\(m ?? "")")
        let typed = failure(base + "\n    mode: [pr]")
        #expect(typed != nil, "\(typed ?? "")")
    }

    @Test func modoSoValeNoLand() {
        let m = failure("name: x\nsteps:\n  a:\n    agent: z\n    spec: s\n    mode: pr")
        #expect(m?.contains("mode") == true && m?.contains(" 6:") == true, "\(m ?? "")")
    }

    @Test func modoIdaEVoltaEmYamlEJson() throws {
        for mode in FabLandMode.allCases {
            let doc = FabDoc(name: "F", steps: [task("a"), FabStep(id: "ship", needs: ["a"], kind: .land(mode))])
            let yaml = doc.yaml(), json = doc.json()
            #expect(try FabYAML.parse(yaml) == doc, "\(yaml)")
            #expect(try FabYAML.parse(json) == doc, "\(json)")
            #expect(yaml.contains("mode: pr") == (mode == .pr), "\(yaml)")
        }
    }

    @Test func cartaoAvisaQueAbrePRNoRemoto() {
        let doc = FabDoc(name: "ok", budget: FabBudget(attempts: 3), steps: [task("a"), FabStep(id: "ship", needs: ["a"], kind: .land(.pr))])
        let text = FabAllowText.summary(doc, remote: "origin")
        let reds = text.split(separator: "\n").filter { $0.hasPrefix(FabAllowText.mark) }
        #expect(reds.contains { $0.contains(tr("abre PR no remoto «origin»", "opens a PR on remote «origin»")) && $0.contains("«ship»") }, "\(text)")
        let unknown = FabAllowText.summary(doc)
        #expect(unknown.contains(tr("nenhum remoto definido no cercado", "no remote set in the paddock")), "\(unknown)")
        let merge = FabDoc(name: "ok", budget: FabBudget(attempts: 3), steps: [task("a"), FabStep(id: "ship", needs: ["a"], kind: .land(.merge))])
        let quiet = FabAllowText.summary(merge, remote: "origin")
        #expect(!quiet.contains("origin") && !quiet.contains(FabAllowText.mark), "\(quiet)")
    }

    @Test func avisoDePRCabeNoLimiteSemOmitirOutros() {
        var steps = (0..<80).map { i in
            FabStep(id: "s\(i)", needs: i > 0 ? ["s\(i - 1)"] : [], kind: .task(agent: "claude", spec: "x.md", scope: [], check: "swift test", produces: nil, delegate: nil),
                    onFail: i > 0 ? FabFail(goto: "s\(i - 1)", max: .unlimited) : nil)
        }
        steps.append(FabStep(id: "j", needs: ["s0"], kind: .decide(check: nil, criterion: "bom", judge: nil)))
        steps.append(FabStep(id: "land-pr", needs: ["j"], kind: .land(.pr)))
        let text = FabAllowText.summary(FabDoc(name: String(repeating: "n", count: 500), steps: steps), remote: String(repeating: "r", count: 300))
        #expect(text.count <= FabAllowText.limit, "\(text.count)")
        let reds = text.split(separator: "\n").filter { $0.hasPrefix(FabAllowText.mark) }
        #expect(reds.contains { $0.contains(tr("abre PR no remoto", "opens a PR on remote")) && $0.contains("«land-pr»") }, "\(reds)")
        #expect(reds.contains { $0.contains(tr("land só por juiz", "land by judge only")) }, "\(reds)")
        #expect(reds.contains { $0.contains(tr("voltas sem limite", "loops with no limit")) }, "\(reds)")
    }
}
