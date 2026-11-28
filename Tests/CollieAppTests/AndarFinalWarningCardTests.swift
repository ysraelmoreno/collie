import Foundation
import Testing
import CollieCore
@testable import CollieApp

/// l4-16: a final andar's repair warning (`blockedReason`) reaches its card: the block's look, its owner, the reason.
@Suite struct AndarFinalWarningCardTests {
    private let warn = AndarBlock(.landInterrompido, detail: ["operacao-alheia: operação git do dono em curso (abc123)"])

    private func andar(_ s: Andar.State, _ b: AndarBlock?) -> Andar {
        var a = Andar(name: "x", paddockId: UUID(), branch: "collie/andar/x", base: "abc", path: "/r/andar-x", createdAt: Date(timeIntervalSince1970: 0))
        a.state = s; a.blockedReason = b
        return a
    }

    @Test func aDroppedAndarWithAWarningShowsAsABlockWithItsReason() {
        let c = Andar.State.descartado.card(blocked: warn)
        #expect(c.chip == .danger && c.needsOwner)
        #expect(c.warning == warn.message && c.warning?.contains("operacao-alheia") == true)
    }

    @Test func aDroppedAndarWithNoWarningIsMuted() {
        #expect(Andar.State.descartado.card(blocked: nil) == AndarCard(chip: .muted, needsOwner: false, warning: nil))
    }

    @Test func aLandedAndarWithAWarningShowsAsABlockAndWithoutItIsUnchanged() {
        #expect(Andar.State.aterrissado.card(blocked: warn).chip == .danger)
        #expect(Andar.State.aterrissado.card(blocked: nil) == AndarCard(chip: .muted, needsOwner: false, warning: nil))
    }

    @Test func aBlockedAndarIsUnchanged() {
        #expect(Andar.State.bloqueado.card(blocked: warn) == AndarCard(chip: .danger, needsOwner: true, warning: nil))
        #expect(Andar.State.bloqueado.card(blocked: nil) == AndarCard(chip: .danger, needsOwner: true, warning: nil))
    }

    @Test func theBarAndTheDotCarryTheWarning() {
        let a = andar(.descartado, warn)
        let bar = AndarBar.model(andar: a, info: nil, terminals: [], badges: [:], pending: [:])
        #expect(bar.chip == .danger && bar.waiting && bar.facts.contains(warn.message))
        let plain = AndarBar.model(andar: andar(.descartado, nil), info: nil, terminals: [], badges: [:], pending: [:])
        #expect(plain.chip == .muted && !plain.waiting && !plain.facts.contains(warn.message))
    }
}
