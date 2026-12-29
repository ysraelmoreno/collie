import Foundation
import Testing
@testable import CollieDaemonKit
import CollieCore

@Suite struct RotationDriverTests {
    @Test func cursorRotatesOnToolCalls() {
        let d = RotationDriver.evaluate(agent: "cursor", contextTokens: nil, turns: 3, toolCalls: 40, ptyBytes: nil)
        #expect(d == .init(rotate: true, reason: .toolCallCount))
    }
    @Test func claudeRotatesOnContextSizeOnly() {
        #expect(RotationDriver.evaluate(agent: "claude", contextTokens: 160_000, turns: 1, toolCalls: 1, ptyBytes: nil).reason == .contextSize)
        #expect(RotationDriver.evaluate(agent: "claude", contextTokens: 10, turns: 500, toolCalls: 500, ptyBytes: 99 << 20).rotate == false)
    }
    @Test func codexPTYProxyCountsAsSize() {
        #expect(RotationDriver.evaluate(agent: "codex", contextTokens: nil, turns: 1, toolCalls: nil, ptyBytes: 4 << 20).reason == .contextSize)
        #expect(RotationDriver.evaluate(agent: "codex", contextTokens: nil, turns: 12, toolCalls: nil, ptyBytes: 1).reason == .turnCount)
    }

    // MARK: D8: who may rotate

    @Test func sessionKinds() {
        let boss = UUID()
        #expect(RotationDriver.session(isShepherd: false, summonedBy: boss, loop: true) == .loop)
        #expect(RotationDriver.session(isShepherd: false, summonedBy: boss, loop: false) == .summon)
        #expect(RotationDriver.session(isShepherd: true, summonedBy: boss, loop: false) == .interactive)   // a sub-Shepherd: a human may type there
        #expect(RotationDriver.session(isShepherd: false, summonedBy: nil, loop: false) == .interactive)
    }

    // MARK: D8: the order is the contract (guard, state, restart)

    private let due = RotationDecision(rotate: true, reason: .turnCount)

    private func run(_ d: RotationDecision? = nil, session: RotationDriver.Session = .summon, turns: Int = 10, rotations: Int = 0,
                     engine: Bool = true, save: Bool = true, restart: Bool = true, log: RotLog = RotLog()) async -> RotationDriver.Outcome {
        await RotationDriver.execute(d ?? due, session: session, turnsSinceStart: turns, rotations: rotations, engineOn: engine,
                                     saveState: { log.add("save"); return save }, restart: { log.add("restart"); return restart })
    }

    @Test func savesBeforeRestarting() async {
        let log = RotLog()
        #expect(await run(log: log) == .rotated(.turnCount))
        #expect(log.items == ["save", "restart"])
    }
    @Test func unwrittenStateNeverRestarts() async {
        let log = RotLog()
        #expect(await run(save: false, log: log) == .skipped(.turnCount, .stateNotWritten))
        #expect(log.items == ["save"])
    }
    @Test func aFailedRestartIsReported() async {
        #expect(await run(restart: false) == .skipped(.turnCount, .restartFailed))
    }
    @Test func interactiveNeverSavesNorRestarts() async {
        let log = RotLog()
        #expect(await run(session: .interactive, log: log) == .skipped(.turnCount, .interactive))
        #expect(log.items.isEmpty)
    }
    @Test func engineOffDoesNothing() async {
        let log = RotLog()
        #expect(await run(engine: false, log: log) == .skipped(.turnCount, .engineOff))
        #expect(log.items.isEmpty)
    }
    @Test func noDecisionNoAction() async {
        let log = RotLog()
        #expect(await run(.init(rotate: false), log: log) == .none)
        #expect(log.items.isEmpty)
    }

    // MARK: D8: the loop guard

    @Test func capsRotationsPerTask() async {
        let log = RotLog()
        #expect(await run(rotations: RotationDriver.maxPerTask, log: log) == .skipped(.turnCount, .maxPerTask))
        #expect(log.items.isEmpty)
    }
    @Test func aFreshSessionWorksBeforeItRotatesAgain() async {
        #expect(await run(turns: RotationDriver.minTurnsBetween - 1, rotations: 1) == .skipped(.turnCount, .tooSoon))
        #expect(await run(turns: RotationDriver.minTurnsBetween, rotations: 1) == .rotated(.turnCount))
        #expect(await run(turns: 0, rotations: 0) == .rotated(.turnCount))   // the first one has no "since"
    }

    @Test func ledgerSurvivesTheCountersReset() {
        var c = TurnCounters(enabled: true)
        let t = UUID()
        c.turnEnded(t); c.rotated(t.uuidString)
        c.reset(terminal: t)   // a summon's rotation relaunches the same id: its counts restart, its rotations do not
        #expect(c.turns(t) == 0 && c.rotations(t.uuidString) == 1)
    }

    @Test func packetCarriesTheStateAndTheReason() {
        let p = RotationDriver.summonPacket(reason: .toolCallCount, state: "## Work state\n- next: run tests")
        #expect(p.contains("## Work state") && p.contains("collie work handoff"))
        #expect(!RotationDriver.summonPacket(reason: .contextSize, state: nil).isEmpty)
    }

    @Test func packetSaysWhatTheSessionWasLastAskedAndLastSaidAndNoLongerOnlyWaits() {
        let p = RotationDriver.summonPacket(reason: .contextSize, state: nil, lastRequest: "review the router", lastReply: "found 2 issues")
        #expect(p.contains("«review the router»") && p.contains("«found 2 issues»"))
        #expect(p.contains("Quem pediu não sabe do reinício") || p.contains("Whoever asked does not know"))
        let bare = RotationDriver.summonPacket(reason: .contextSize, state: nil)
        #expect(!bare.contains("«"))   // nothing known: no empty quotes
    }

    @Test func theSummonerNoticeNamesTheHelperAndTheReasonAndAsksForNoActionOfItsOwn() {
        let n = RotationDriver.summonerNotice(name: "W", reason: .contextSize)
        #expect(n.hasPrefix("[collie] W ") && (n.contains("contexto grande") || n.contains("large context")))
    }
}

private final class RotLog: @unchecked Sendable {
    private let l = NSLock(); private var a: [String] = []
    func add(_ s: String) { l.withLock { a.append(s) } }
    var items: [String] { l.withLock { a } }
}
