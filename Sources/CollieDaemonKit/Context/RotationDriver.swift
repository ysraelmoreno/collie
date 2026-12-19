import Foundation
import CollieCore

/// M2 task 8: the counters plus the last context size feed the pure `RotationPolicy`; `execute` runs a rotation safely.
enum RotationDriver {
    static let maxPerAttempt = 1, maxPerTask = 2
    /// Codex has no tool hook or transcript: PTY output bytes since spawn stand in for context size.
    /// ponytail: coarse (build output fills the scrollback without filling the context); calibrate at the baseline (W0.1).
    static let codexPTYBytes = 4 << 20

    /// One literal, not config (YAGNI). `Int.max` = this agent has no such signal.
    static func limits(agent: String) -> RotationLimits {
        switch agent {
        case "claude": RotationLimits(contextTokens: ContextAdvice.warn, turns: .max, toolCalls: .max)
        case "cursor": RotationLimits(contextTokens: .max, turns: 12, toolCalls: 40)
        case "codex": RotationLimits(contextTokens: .max, turns: 12, toolCalls: .max)
        default: RotationLimits(contextTokens: .max, turns: 40, toolCalls: .max)
        }
    }

    static func evaluate(agent: String, contextTokens: Int?, turns: Int?, toolCalls: Int?, ptyBytes: Int?) -> RotationDecision {
        let l = limits(agent: agent)
        // Codex's PTY proxy is reported as size
        let size = contextTokens ?? (agent == "codex" && (ptyBytes ?? 0) >= codexPTYBytes ? l.contextTokens : nil)
        return RotationPolicy.decide(contextTokens: size, turns: turns, toolCalls: toolCalls, limits: l)
    }

    /// Writes the state first; a failed write cancels the rotation (no work is dropped). At most 1 per attempt, 2 per task,
    /// so a wrong count can never rotate without end. Returns whether it rotated.
    static func execute(_ d: RotationDecision, attemptRotations: Int, taskRotations: Int,
                        saveState: () -> Bool, rotate: () async -> Void) async -> Bool {
        guard d.rotate, attemptRotations < maxPerAttempt, taskRotations < maxPerTask, saveState() else { return false }
        await rotate()
        return true
    }
}
