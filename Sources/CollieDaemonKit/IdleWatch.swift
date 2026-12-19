import Foundation
import CollieCore

/// Agents leashed to a Shepherd, outside a loop, that end a turn while a background shell runs (`· 1 shell` in
/// Claude's footer) have nobody to wake them if the shell hangs (2026-12-18: a worker idle 5 h on a hung test run).
/// A pure state machine: the router feeds it what it sees every `pollEvery` and does what it answers. Loop agents are
/// skipped: `WorkLoop.talk` owns them.
struct IdleWatch {
    struct Seen: Equatable, Sendable {
        var id: UUID
        var working: Bool
        var shells: Int
        var inLoop: Bool
    }
    enum Action: Equatable, Sendable {
        /// The shell ended and the agent is still idle: `WorkLoop.shellDonePrompt`.
        case nudgeDone(UUID)
        /// Idle with a shell for another `stuckAfter`: `IdleWatch.stuckPrompt`.
        case nudgeStuck(UUID)
        /// Two nudges did not help: the Shepherd hears of it, once per episode.
        case tellShepherd(UUID, minutes: Int)
    }

    static let pollEvery: Duration = .seconds(30), stuckAfter: Duration = .seconds(1200), doneAfter: Duration = .seconds(60)
    static let maxNudges = 2
    static var stuckPrompt: String {
        tr("Seu comando em segundo plano roda há 20 min sem você olhar. Confira a saída; se travou, pare-o e rode em primeiro plano com timeout.",
           "Your background command has been running for 20 min without you looking. Check its output; if it hung, stop it and run it in the foreground with a timeout.")
    }
    static func shepherdLine(name: String, minutes: Int) -> String {
        tr("[collie] \(name) está ocioso há \(minutes) min com um comando em segundo plano (collie check \(name))",
           "[collie] \(name) has been idle for \(minutes) min with a background command (collie check \(name))")
    }

    private struct Entry {
        var shells = 0
        /// Idle with a shell since (the episode's start); `mark`: the last 20-minute count began here.
        var since: ContinuousClock.Instant?, mark: ContinuousClock.Instant?
        var nudges = 0, told = false
        /// The shell ended while the agent was idle: the nudge waits `doneAfter` for it to wake by itself.
        var shellEnded: ContinuousClock.Instant?
    }
    private var entries: [UUID: Entry] = [:]

    mutating func tick(now: ContinuousClock.Instant, agents: [Seen]) -> [Action] {
        let live = Set(agents.filter { !$0.inLoop }.map(\.id))
        entries = entries.filter { live.contains($0.key) }
        var out: [Action] = []
        for s in agents where !s.inLoop {
            var e = entries[s.id] ?? Entry()
            defer { e.shells = s.shells; entries[s.id] = e }
            if s.working { e = Entry(); continue }
            if s.shells > 0 {
                e.shellEnded = nil
                if e.since == nil { e.since = now; e.mark = now }
                if let mark = e.mark, now - mark >= Self.stuckAfter, e.nudges < Self.maxNudges {
                    e.nudges += 1; e.mark = now
                    out.append(.nudgeStuck(s.id))
                    if e.nudges == Self.maxNudges, !e.told, let since = e.since {
                        e.told = true
                        out.append(.tellShepherd(s.id, minutes: Int((now - since).components.seconds / 60)))
                    }
                }
            } else {
                if e.shells > 0 { e = Entry(); e.shellEnded = now }   // the episode is over; the wake-up wait begins
                if let ended = e.shellEnded, now - ended >= Self.doneAfter {
                    e.shellEnded = nil
                    out.append(.nudgeDone(s.id))
                }
            }
        }
        return out
    }
}
