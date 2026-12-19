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
    @Test func unwrittenStateCancelsRotation() async {
        let rotated = Flag()
        let ran = await RotationDriver.execute(.init(rotate: true, reason: .turnCount), attemptRotations: 0, taskRotations: 0,
                                               saveState: { false }, rotate: { rotated.set() })
        #expect(ran == false); #expect(rotated.value == false)
    }
    @Test func savesBeforeRotating() async {
        let order = Log()
        let ran = await RotationDriver.execute(.init(rotate: true, reason: .turnCount), attemptRotations: 0, taskRotations: 1,
                                               saveState: { order.add("save"); return true }, rotate: { order.add("rotate") })
        #expect(ran); #expect(order.items == ["save", "rotate"])
    }
    @Test func capsOnePerAttemptTwoPerTask() async {
        let d = RotationDecision(rotate: true, reason: .turnCount)
        #expect(await RotationDriver.execute(d, attemptRotations: 1, taskRotations: 1, saveState: { true }, rotate: {}) == false)
        #expect(await RotationDriver.execute(d, attemptRotations: 0, taskRotations: 2, saveState: { true }, rotate: {}) == false)
    }
    @Test func noDecisionNoAction() async {
        let saved = Flag()
        let ran = await RotationDriver.execute(.init(rotate: false), attemptRotations: 0, taskRotations: 0,
                                               saveState: { saved.set(); return true }, rotate: {})
        #expect(ran == false); #expect(saved.value == false)
    }
}

private final class Flag: @unchecked Sendable {
    private let l = NSLock(); private var v = false
    func set() { l.withLock { v = true } }
    var value: Bool { l.withLock { v } }
}
private final class Log: @unchecked Sendable {
    private let l = NSLock(); private var a: [String] = []
    func add(_ s: String) { l.withLock { a.append(s) } }
    var items: [String] { l.withLock { a } }
}
