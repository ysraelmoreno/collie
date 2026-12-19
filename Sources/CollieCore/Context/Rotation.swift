import Foundation

/// C5 (revision 1, item 9): pure rotation policy. The daemon feeds it whatever signals it can read; `nil` means "no signal".
public enum RotationReason: String, Codable, Sendable { case contextSize, turnCount, toolCallCount, manual }

public struct RotationDecision: Equatable, Sendable {
    public var rotate: Bool; public var reason: RotationReason?
    public init(rotate: Bool, reason: RotationReason? = nil) { self.rotate = rotate; self.reason = reason }
}

/// Calibrable per agent. Placeholders until the baseline (W0.1) fixes them; the contract leaves the final values open.
public struct RotationLimits: Codable, Equatable, Sendable {
    public var contextTokens: Int, turns: Int, toolCalls: Int
    public init(contextTokens: Int = 120_000, turns: Int = 40, toolCalls: Int = 150) {
        self.contextTokens = contextTokens; self.turns = turns; self.toolCalls = toolCalls
    }
}

public enum RotationPolicy {
    /// A signal at or over its limit rotates; priority manual > context size > tool calls > turns; `nil` signals are ignored.
    public static func decide(contextTokens: Int?, turns: Int?, toolCalls: Int?, limits: RotationLimits, manual: Bool = false) -> RotationDecision {
        if manual { return .init(rotate: true, reason: .manual) }
        if let c = contextTokens, c >= limits.contextTokens { return .init(rotate: true, reason: .contextSize) }
        if let k = toolCalls, k >= limits.toolCalls { return .init(rotate: true, reason: .toolCallCount) }
        if let t = turns, t >= limits.turns { return .init(rotate: true, reason: .turnCount) }
        return .init(rotate: false)
    }
}
