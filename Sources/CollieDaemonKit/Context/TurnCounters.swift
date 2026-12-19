import Foundation
import CollieCore

/// Per-terminal turn and tool-call counters for rotation (C5, D8: `RotationDriver`; advice only on an interactive session).
/// A value type held by the router, like `PluginTurn`. The router's is always enabled (two dictionary increments);
/// `enabled` false (tests) counts nothing and keeps no entry.
/// Turns: `turn.completed` (Claude, Codex) and `cursorStop` (Cursor). Tools: `work.hook tool` (Claude) and Cursor's `pre`.
/// Also the rotation ledger (the loop guard): rotations per task key, which `reset` keeps.
struct TurnCounters: Sendable {
    let enabled: Bool
    private var turnCount: [UUID: Int] = [:]
    private var toolCount: [UUID: Int] = [:]
    private var rotationCount: [String: Int] = [:]
    /// ponytail: a key per rotated task, never pruned below this; past it the ledger restarts (worst case: one more rotation).
    static let ledgerMax = 1024

    init(enabled: Bool) { self.enabled = enabled }

    func turns(_ t: UUID) -> Int { turnCount[t] ?? 0 }
    func tools(_ t: UUID) -> Int { toolCount[t] ?? 0 }

    mutating func turnEnded(_ t: UUID) { if enabled { turnCount[t, default: 0] += 1 } }
    mutating func toolCalled(_ t: UUID) { if enabled { toolCount[t, default: 0] += 1 } }
    /// Cursor: the `pre` counts, the `post` does not (a `pre` without its `post` still counts once).
    mutating func cursorTool(_ t: UUID, phase: PluginHooks.ToolPhase) { if phase == .pre { toolCalled(t) } }
    /// A session's counts go (a terminal relaunched or gone); its task's rotations stay.
    mutating func reset(terminal t: UUID) { turnCount[t] = nil; toolCount[t] = nil }

    /// Rotations so far under `key`: a loop's `work|task`, a summon's terminal id.
    func rotations(_ key: String) -> Int { rotationCount[key] ?? 0 }
    mutating func rotated(_ key: String) {
        if rotationCount.count >= Self.ledgerMax, rotationCount[key] == nil { rotationCount.removeAll() }
        rotationCount[key, default: 0] += 1
    }
}
