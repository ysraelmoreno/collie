import Testing
@testable import CollieDaemonKit
import CollieCore

@Suite struct RotationPolicyTests {
    let l = RotationLimits(contextTokens: 100, turns: 10, toolCalls: 20)

    @Test func sizeBeatsCounts() {
        let d = RotationPolicy.decide(contextTokens: 100, turns: 10, toolCalls: 20, limits: l)
        #expect(d == .init(rotate: true, reason: .contextSize))
    }
    @Test func nilSignalIsIgnored() {
        #expect(RotationPolicy.decide(contextTokens: nil, turns: nil, toolCalls: nil, limits: l).rotate == false)
        #expect(RotationPolicy.decide(contextTokens: nil, turns: 10, toolCalls: nil, limits: l).reason == .turnCount)
    }
    @Test func belowLimitStays() {
        #expect(RotationPolicy.decide(contextTokens: 99, turns: 9, toolCalls: 19, limits: l).rotate == false)
    }
    @Test func agentLimits() {
        #expect(RotationDriver.limits(agent: "cursor").toolCalls == 40)
        #expect(RotationDriver.limits(agent: "cursor").turns == 12)
        #expect(RotationDriver.limits(agent: "codex").turns == 12)
        #expect(RotationDriver.limits(agent: "claude").contextTokens == ContextAdvice.warn)
        #expect(RotationDriver.limits(agent: "whatever").toolCalls == Int.max)   // unknown agent: turns only
    }
}
