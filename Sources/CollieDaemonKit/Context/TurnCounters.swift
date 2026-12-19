import Foundation
import CollieCore

/// Per-terminal turn and tool-call counters for the count advice (M2, S6: `CommandRouter.rotationAdvice`, never a kill or a
/// restart). A value type held by the router, like `PluginTurn`. The router's is always enabled (two dictionary increments;
/// `context.state` is read only when a count passes its limit); `enabled` false (tests) does nothing and keeps no entry.
/// Turns: `turn.completed` (Claude, Codex) and `cursorStop` (Cursor). Tools: `work.hook tool` (Claude) and Cursor's `pre`.
struct TurnCounters: Sendable {
    let enabled: Bool
    private var turnCount: [UUID: Int] = [:]
    private var toolCount: [UUID: Int] = [:]

    init(enabled: Bool) { self.enabled = enabled }

    func turns(_ t: UUID) -> Int { turnCount[t] ?? 0 }
    func tools(_ t: UUID) -> Int { toolCount[t] ?? 0 }

    mutating func turnEnded(_ t: UUID) { if enabled { turnCount[t, default: 0] += 1 } }
    mutating func toolCalled(_ t: UUID) { if enabled { toolCount[t, default: 0] += 1 } }
    /// Cursor: the `pre` counts, the `post` does not (a `pre` without its `post` still counts once).
    mutating func cursorTool(_ t: UUID, phase: PluginHooks.ToolPhase) { if phase == .pre { toolCalled(t) } }
    mutating func reset(terminal t: UUID) { turnCount[t] = nil; toolCount[t] = nil }
}
