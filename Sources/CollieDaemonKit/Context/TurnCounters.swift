import Foundation
import CollieCore

/// Per-terminal turn and tool-call counters for rotation (M2). A value type held by the router, like `PluginTurn`;
/// `enabled` mirrors `context.state`, so a disabled instance does nothing and keeps no entry.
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
