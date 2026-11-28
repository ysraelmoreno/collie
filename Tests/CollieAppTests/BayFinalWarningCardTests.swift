import Foundation
import Testing
import CollieCore
@testable import CollieApp

/// l4-16: a final bay's repair warning (`blockedReason`) reaches its card: the block's look, its owner, the reason.
@Suite struct BayFinalWarningCardTests {
    private let warn = BayBlock(.landInterrompido, detail: ["operacao-alheia: operação git do dono em curso (abc123)"])

    private func bay(_ s: Bay.State, _ b: BayBlock?) -> Bay {
        var a = Bay(name: "x", paddockId: UUID(), branch: "collie/bay/x", base: "abc", path: "/r/bay-x", createdAt: Date(timeIntervalSince1970: 0))
        a.state = s; a.blockedReason = b
        return a
    }

    @Test func aDroppedBayWithAWarningShowsAsABlockWithItsReason() {
        let c = Bay.State.descartado.card(blocked: warn)
        #expect(c.chip == .danger && c.needsOwner)
        #expect(c.warning == warn.message && c.warning?.contains("operacao-alheia") == true)
    }

    @Test func aDroppedBayWithNoWarningIsMuted() {
        #expect(Bay.State.descartado.card(blocked: nil) == BayCard(chip: .muted, needsOwner: false, warning: nil))
    }

    @Test func aLandedBayWithAWarningShowsAsABlockAndWithoutItIsUnchanged() {
        #expect(Bay.State.aterrissado.card(blocked: warn).chip == .danger)
        #expect(Bay.State.aterrissado.card(blocked: nil) == BayCard(chip: .muted, needsOwner: false, warning: nil))
    }

    @Test func aBlockedBayIsUnchanged() {
        #expect(Bay.State.bloqueado.card(blocked: warn) == BayCard(chip: .danger, needsOwner: true, warning: nil))
        #expect(Bay.State.bloqueado.card(blocked: nil) == BayCard(chip: .danger, needsOwner: true, warning: nil))
    }

    /// l4-18: a gone bay's warning has a style of its own, never a `descartado` card.
    private func orphan(kept: Bool) -> BayOrphanWarning {
        BayOrphanWarning(bayId: UUID(), paddockPath: "/r/p", motivo: kept ? "operacao-alheia" : "base-desfeita", baseCommit: "abc",
                           markerKept: kept, message: kept ? "o marcador fica" : "base desfeita para abc")
    }

    @Test func aKeptMarkersWarningIsADangerWaitingForItsOwner() {
        let w = orphan(kept: true)
        #expect(w.card == BayCard(chip: .danger, needsOwner: true, warning: "o marcador fica"))
    }

    @Test func anEndedRepairsWarningIsAWarnWaitingForItsOwner() {
        let w = orphan(kept: false)
        #expect(w.card == BayCard(chip: .warn, needsOwner: true, warning: "base desfeita para abc"))
    }

    @Test func theBarAndTheDotCarryTheWarning() {
        let a = bay(.descartado, warn)
        let bar = BayBar.model(bay: a, info: nil, terminals: [], badges: [:], pending: [:])
        #expect(bar.chip == .danger && bar.waiting && bar.facts.contains(warn.message))
        let plain = BayBar.model(bay: bay(.descartado, nil), info: nil, terminals: [], badges: [:], pending: [:])
        #expect(plain.chip == .muted && !plain.waiting && !plain.facts.contains(warn.message))
    }
}
