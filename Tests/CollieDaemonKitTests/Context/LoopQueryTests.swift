import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// Context hardening, phase 2, task 2: a loop attempt's memory retrieval is queried with the task (title and check words),
/// not with the first 32 terms of the packet's boilerplate.
@Suite struct LoopQueryTests {
    private let clean: ContextBudget.Cleaner = { s, max in ContextBudget.cut(s, maxBytes: max) }
    private func packet(title: String, check: String?, gate: String? = nil) -> String {
        var t = WorkTask(id: "a", title: title)
        t.check = check
        return TaskPacket.compose(task: t, spec: nil, attempt: 1, tries: 3, state: nil, memories: [], priorAttempt: nil, budget: 4_000,
                                  dir: "/work/tree", gate: gate, rules: ["Rule one of the loop."], clean: clean)
    }

    @Test func loopQueryUsesTaskTitleAndCheckNotPacketBoilerplate() {
        let p = packet(title: "Quokka widget seed", check: "swift test --filter QuokkaSeedTests")
        let q = TaskPacket.retrievalQuery(p)
        #expect(q?.contains("Quokka widget seed") == true && q?.contains("QuokkaSeedTests") == true, "\(String(describing: q))")
        for boiler in ["autonomous", "autônomo", "decide", "commit", "attempt", "tentativa", "push", "land", "worktree", "After your turn", "Depois do seu turno"] {
            #expect(q?.contains(boiler) != true, "boilerplate word \(boiler) in \(String(describing: q))")
        }
        // the old query: the packet's own first terms are boilerplate
        #expect(MemoryService.significantTerms(p).prefix(8).contains { ["autonomous", "autônomo", "tentativa", "attempt", "ninguém", "nobody"].contains($0.lowercased()) })
    }

    @Test func theGateIsNotPartOfTheQuery() {
        let q = TaskPacket.retrievalQuery(packet(title: "Seed", check: "make check", gate: "scripts/gate-everything.sh"))
        #expect(q?.contains("make check") == true && q?.contains("gate-everything") != true)
    }

    @Test func aTitleWithQuotesAndACommaStaysWhole() {
        let q = TaskPacket.retrievalQuery(packet(title: "Fix \"seed\", then widen", check: "true"))
        #expect(q?.contains("Fix \"seed\", then widen") == true, "\(String(describing: q))")
    }

    @Test func notAPacketIsNil() {
        #expect(TaskPacket.retrievalQuery("fix the quokka widget please") == nil)
        #expect(TaskPacket.retrievalQuery("") == nil)
    }

    @Test func emptyTitleAndCheckStillYieldANonEmptyQuery() {
        let p = packet(title: "", check: nil)
        #expect(TaskPacket.retrievalQuery(p) == nil, "nothing of the task to query with")
        #expect(!CommandRouter.hookQuery(prompt: p, loop: true, engine: true).isEmpty)
        #expect(CommandRouter.hookQuery(prompt: p, loop: true, engine: true) == p, "falls back to the prompt")
        // one of the two is enough
        #expect(TaskPacket.retrievalQuery(packet(title: "", check: "swift build"))?.contains("swift build") == true)
        #expect(TaskPacket.retrievalQuery(packet(title: "Only title", check: nil))?.contains("Only title") == true)
    }

    @Test func onlyALoopTerminalWithTheEngineOnUsesIt() {
        let p = packet(title: "Quokka widget seed", check: "swift test --filter Quokka")
        let task = TaskPacket.retrievalQuery(p)
        #expect(CommandRouter.hookQuery(prompt: p, loop: true, engine: true) == task)
        #expect(CommandRouter.hookQuery(prompt: p, loop: true, engine: false) == p, "COLLIE_CONTEXT=off: the prompt, byte for byte")
        #expect(CommandRouter.hookQuery(prompt: p, loop: false, engine: true) == p, "an interactive prompt is never rewritten")
        #expect(CommandRouter.hookQuery(prompt: "just a prompt", loop: true, engine: true) == "just a prompt")
    }
}
