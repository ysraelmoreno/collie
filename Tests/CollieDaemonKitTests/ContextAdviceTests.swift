import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// M5.5 (M10.1: measured in tokens, see `PastorContextLifecycleTests`): never in the Stop of the memory ask; shown to
/// the user, it never blocks the turn.
@Suite(.memoryPT) struct ContextAdviceTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func neverWithTheMemoryAsk() {
        #expect(ContextAdvice.decide(tokens: 300_000, isShepherd: true, memoryAsked: true, last: nil, now: t0) == nil)
        #expect(ContextAdvice.decide(tokens: 300_000, isShepherd: true, memoryAsked: false, last: nil, now: t0) != nil)
    }

    @Test func systemMessageNeverBlocks() throws {
        let o = try #require(MemoryHookClient.systemMessage("x").flatMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] })
        #expect(o == ["systemMessage": "x"])
    }

    @Test func stateOffLeavesTheLineByteForByte() {
        for level in [1, 2] {
            #expect(ContextAdvice.line(tokens: 300_000, level: level, state: nil) == ContextAdvice.line(tokens: 300_000, level: level))
            #expect(ContextAdvice.line(tokens: 300_000, level: level, state: "") == ContextAdvice.line(tokens: 300_000, level: level))
        }
    }

    // MARK: S6: count-based rotation advice for Cursor/Codex (advice only: nothing is killed or restarted)

    private func rot(_ agent: String, shepherd: Bool = true, on: Bool = true, turns: Int = 0, tools: Int = 0, pty: Int? = nil,
                     last: ContextAdvice.Advised? = nil) -> RotationDecision? {
        ContextAdvice.rotation(agent: agent, isShepherd: shepherd, turns: turns, toolCalls: tools, ptyBytes: pty, last: last, now: t0) { on }
    }

    @Test func rotationAdviceByCount() {
        #expect(rot("cursor", tools: 40)?.reason == .toolCallCount)
        #expect(rot("cursor", turns: 12, tools: 40)?.reason == .toolCallCount)   // contextSize > toolCallCount > turnCount
        #expect(rot("cursor", turns: 12)?.reason == .turnCount)
        #expect(rot("codex", turns: 12)?.reason == .turnCount)
        #expect(rot("codex", pty: RotationDriver.codexPTYBytes)?.reason == .contextSize)
        #expect(rot("cursor", turns: 11, tools: 39) == nil)                       // under every limit
    }

    @Test func rotationAdviceOnlyForCursorCodexShepherdsWithTheSwitch() {
        #expect(rot("claude", turns: 100, tools: 1000) == nil)   // Claude has the transcript: the token advice
        #expect(rot("cursor", shepherd: false, tools: 40) == nil)
        #expect(rot("cursor", on: false, tools: 40) == nil)     // switch off: byte-identical, nothing new
        var asked = false
        _ = ContextAdvice.rotation(agent: "cursor", isShepherd: true, turns: 1, toolCalls: 1, ptyBytes: nil, last: nil, now: t0) { asked = true; return true }
        #expect(!asked, "under the limits the config is never read")
    }

    @Test func rotationAdviceOncePerEvery() {
        let recent = ContextAdvice.Advised(at: Date(timeIntervalSince1970: 1_800_000_000 - 60), level: 1)
        let old = ContextAdvice.Advised(at: Date(timeIntervalSince1970: 1_800_000_000 - ContextAdvice.every), level: 1)
        #expect(rot("cursor", tools: 40, last: recent) == nil)
        #expect(rot("cursor", tools: 40, last: old) != nil)
    }

    @Test func rotationLineNamesTheCountAndTheHandoff() {
        let l = ContextAdvice.rotationLine(.toolCallCount, turns: 3, toolCalls: 41, state: nil)
        #expect(l.contains("41") && l.contains("collie work handoff"))
        #expect(ContextAdvice.rotationLine(.turnCount, turns: 12, toolCalls: 0, state: "## Work state").hasSuffix("## Work state"))
    }

    @Test func stateIsAppendedAfterTheFixedText() {
        let base = ContextAdvice.line(tokens: 160_000, level: 1)
        let l = ContextAdvice.line(tokens: 160_000, level: 1, state: "## Work state")
        #expect(l.hasPrefix(base)); #expect(l.hasSuffix("## Work state"))
    }
}
