import Foundation
import Testing
import CollieCore
@testable import ColliePlugins

@Suite(.pt) struct FabDraftDiffTests {
    private func base() -> FabDoc { FabDoc.template("features") }

    @Test func iguaisNaoDaoDiferenca() {
        #expect(FabDraftDiff.make(old: base(), new: base()).isEmpty)
    }

    @Test func acrescentadaRemovidaEMudada() {
        let old = base()
        var new = old
        let gone = new.steps.removeLast().id
        new.steps.append(FabStep(id: "extra", needs: [], kind: .human))
        new.steps[0].needs = ["xyz"]
        let changed = new.steps[0].id
        let d = FabDraftDiff.make(old: old, new: new)
        #expect(d.added == ["extra"] && d.removed == [gone] && d.changed == [changed])
    }

    @Test func raiaComWipMudadoApareceComoLane() throws {
        let old = base()
        var new = old
        let i = try #require(new.lanes.firstIndex { $0.herd != "" || $0.wip >= 1 })
        new.lanes[i].wip += 1
        let id = new.lanes[i].id
        let d = FabDraftDiff.make(old: old, new: new)
        #expect(d.changed == ["lane:\(id)"] && d.added.isEmpty && d.removed.isEmpty)
    }

    @Test func raiaRemovidaEAcrescentada() {
        let old = base()
        var new = old
        let gone = new.lanes.removeLast().id
        new.lanes.append(FabLane(id: "nova"))
        let d = FabDraftDiff.make(old: old, new: new)
        #expect(d.removed == ["lane:\(gone)"] && d.added == ["lane:nova"])
    }
}
