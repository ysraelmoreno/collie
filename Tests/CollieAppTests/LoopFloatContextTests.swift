import Testing
import Foundation
import CollieCore
@testable import CollieClient
@testable import CollieApp

/// lf-2: the loop float follows the canvas tab's context. The base shows only the base's loop, a bay's tab only that
/// bay's, "Todos" all; a loop of another context never falls to the corner pill; several stack without overlapping,
/// the base's on top.
@MainActor @Suite(.appPT) struct LoopFloatContextTests {
    let pad = UUID(), bayA = UUID(), bayB = UUID()
    let baseOwner = UUID(), bayOwner = UUID()

    func term(_ id: UUID, bay: UUID? = nil) -> TerminalRecord {
        var t = TerminalRecord(id: id, name: "t-\(id.uuidString.prefix(4))", preset: .shell, command: nil, cwd: "/tmp", isShepherd: false,
                               paddockId: pad)
        t.bayId = bay
        return t
    }
    func work(_ title: String, owner: UUID, bay: UUID? = nil, state: WorkLoopState.State = .running, opened: Date = Date()) -> Work {
        var w = Work(title: title, terminalId: owner, paddockId: pad, openedAt: opened,
                     tasks: [WorkTask(id: "a", title: "A", state: .inProgress, tries: 1)], bayId: bay)
        w.loop = WorkLoopState(state: state, task: "a", attempt: 1, tries: 3)
        return w
    }

    @Test func eachTabShowsOnlyItsOwnLoop() {
        let base = work("base", owner: baseOwner), bay = work("baia", owner: bayOwner, bay: bayA)
        let ts = [term(baseOwner), term(bayOwner, bay: bayA)]
        #expect(LoopFloat.make(works: [base, bay], terminals: [ts[0]], context: .base).map(\.id) == [base.id])
        #expect(LoopFloat.make(works: [base, bay], terminals: [ts[1]], context: .bay(bayA)).map(\.id) == [bay.id])
        #expect(Set(LoopFloat.make(works: [base, bay], terminals: ts, context: .todos).map(\.id)) == [base.id, bay.id])
    }

    @Test func aBayLoopDoesNotLeakToTheBaseAsAPill() {
        // the owner's bay tab is not shown: today this fell to the base's corner pill
        let bay = work("Cards: planejamento", owner: bayOwner, bay: bayA)
        #expect(LoopFloat.make(works: [bay], terminals: [term(baseOwner)], context: .base).isEmpty)
    }

    @Test func anotherBaysLoopIsNotShownOnABayTab() {
        let b = work("b", owner: bayOwner, bay: bayB)
        #expect(LoopFloat.make(works: [b], terminals: [], context: .bay(bayA)).isEmpty)
    }

    @Test func aLoopOfTheTabWithoutAVisibleOwnerIsThePill() throws {
        let base = work("base", owner: baseOwner)
        let i = try #require(LoopFloat.make(works: [base], terminals: [], context: .base).first)
        #expect(i.anchor == nil && i.owner == nil)
    }

    @Test func theBaseLoopIsAlwaysOnTop() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let a = work("a", owner: UUID(), bay: bayA, opened: t0), b = work("b", owner: UUID(), bay: bayB, opened: t0 + 1)
        let base = work("base", owner: baseOwner, opened: t0 + 2)   // the newest, still first
        let running = WorkFeed.runningLoops([b, base, a])
        #expect(running.map(\.id) == [a.id, b.id, base.id])
        #expect(LoopFloat.make(works: running, terminals: [], context: .todos).map(\.id) == [base.id, a.id, b.id])
    }

    @Test func twoLoopsOfOneTabStackInDistinctPills() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let a = work("a", owner: UUID(), bay: bayA, opened: t0), b = work("b", owner: UUID(), bay: bayB, opened: t0 + 1)
        let items = LoopFloat.make(works: WorkFeed.runningLoops([b, a]), terminals: [], context: .todos)
        #expect(items.map(\.id) == [a.id, b.id])   // stable: by opening
        let vp = CGSize(width: 800, height: 600), s = CGSize(width: 150, height: 30)
        let fs = LoopFloat.frames(nodes: [nil, nil], sides: [.none, .none], sizes: [s, s], viewport: vp)
        #expect(fs[0] != fs[1] && !fs[0].intersects(fs[1]))
        #expect(fs[0].maxY < fs[1].minY)   // one below the other, the first on top
        #expect(fs[1] == CGRect(x: 12, y: 558, width: 150, height: 30))   // the last one at the corner
    }

    @Test func twoFloatsOnOneOwnerStackBesideIt() {
        let vp = CGSize(width: 1000, height: 600), n = CGRect(x: 40, y: 40, width: 400, height: 300)
        let s = CGSize(width: LoopFloat.width + LoopFloat.gap, height: 200)
        let fs = LoopFloat.frames(nodes: [n, n], sides: [.right, .right], sizes: [s, s], viewport: vp)
        #expect(fs[0].origin == CGPoint(x: 440, y: 40))
        #expect(fs[1].minX == 440 && fs[1].minY >= fs[0].maxY)
    }

    @Test func anchoredAndPillDoNotShareAPlace() {
        let vp = CGSize(width: 1000, height: 600), n = CGRect(x: 40, y: 40, width: 400, height: 300)
        let s = CGSize(width: 150, height: 30)
        let fs = LoopFloat.frames(nodes: [n, nil], sides: [.right, .none], sizes: [s, s], viewport: vp)
        #expect(fs[0].origin == CGPoint(x: 440, y: 40))
        #expect(fs[1] == CGRect(x: 12, y: 558, width: 150, height: 30))
    }

    @Test func aVisibleOwnerKeepsItsAnchorAndSide() throws {
        let bay = work("baia", owner: bayOwner, bay: bayA)
        let i = try #require(LoopFloat.make(works: [bay], terminals: [term(bayOwner, bay: bayA)], context: .bay(bayA)).first)
        #expect(i.anchor == bayOwner && i.owner != nil)
        let vp = CGSize(width: 1000, height: 600), n = CGRect(x: 600, y: 40, width: 380, height: 300)
        #expect(LoopFloat.side(node: n, viewport: vp) == .left)
    }

    @Test func finishedOrStoppedLoopsAreGone() {
        let done = work("feito", owner: baseOwner, state: .finished), stopped = work("parado", owner: baseOwner, state: .stopped)
        #expect(LoopFloat.make(works: WorkFeed.runningLoops([done, stopped]), terminals: [term(baseOwner)], context: .base).isEmpty)
        #expect(LoopFloat.make(works: [done, stopped], terminals: [term(baseOwner)], context: .todos).isEmpty)
    }
}
