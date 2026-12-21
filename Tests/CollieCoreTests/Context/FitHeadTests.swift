import Testing
@testable import CollieCore

@Suite struct FitHeadTests {
    private let state = (0..<40).map { "state line \($0) " + String(repeating: "s", count: 40) }.joined(separator: "\n")
    private let recall = (0..<10).map { "recall \($0) " + String(repeating: "r", count: 40) }.joined(separator: "\n")
    private let board = (0..<10).map { "board \($0) " + String(repeating: "b", count: 40) }.joined(separator: "\n")

    @Test func roomyCapKeepsEverythingUnderItsOwnCaps() {
        let (head, used) = ContextBudget.fitHead(state: state, rest: [recall, board], cap: 4096)
        #expect(head.count == 3 && head[1] == recall && head[2] == board)
        #expect(head[0].utf8.count <= 2048 && used <= 4096)
    }

    @Test func tightCapCutsStateFirstThenTheLaterRest() {
        let (head, used) = ContextBudget.fitHead(state: state, rest: [recall, board], cap: 600)
        #expect(used <= 600)
        #expect(head.contains(recall), "the work's recall is kept whole while it fits")
        #expect(!head.contains(state))
    }

    @Test func smallCapCutsTheRecallAndBoardToo() {
        let (head, used) = ContextBudget.fitHead(state: state, rest: [recall, board], cap: 200)
        #expect(used <= 200 && head.allSatisfy { !$0.isEmpty })
    }

    @Test func nonPositiveCapKeepsNothingAndNeverGoesNegative() {
        for cap in [0, -50] {
            let (head, used) = ContextBudget.fitHead(state: state, rest: [recall, board], cap: cap)
            #expect(head.isEmpty && used == 0)
        }
    }
}
