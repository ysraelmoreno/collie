import CollieCore
import Testing

struct AskBarStateTests {
    static let plan = AskPlan(steps: [
        AskStep(action: "paddock.create", args: ["name": "front", "repo": "/r/react"]),
        AskStep(action: "agent.open", args: ["paddock": "front", "name": "front", "preset": "claude", "task": "X"]),
    ])

    /// A bar showing `plan`, after one planning call (ticket 1).
    static func planned() -> AskBarState {
        var bar = AskBarState()
        _ = bar.apply(.edit("@ abra o front"))
        _ = bar.apply(.submit)
        _ = bar.apply(.planned(ticket: 1, plan))
        return bar
    }

    static func running() -> AskBarState {
        var bar = planned()
        _ = bar.apply(.submit)
        return bar
    }

    @Test func submitStartsPlanning() {
        var bar = AskBarState()
        _ = bar.apply(.edit("@ abra o front"))
        #expect(bar.apply(.submit) == [.plan(text: "abra o front", ticket: 1)])
        #expect(bar.phase == .planning)
    }

    @Test func emptyRequestDoesNothing() {
        var bar = AskBarState()
        _ = bar.apply(.edit("@   "))
        #expect(bar.apply(.submit) == [])
        #expect(bar.phase == .typing)
        _ = bar.apply(.edit("abra o front"))  // no @: a command filter, not a request
        #expect(bar.apply(.submit) == [])
        #expect(bar.phase == .typing)
    }

    @Test func escapeWhilePlanningCancelsAndDropsTheLateAnswer() {
        var bar = AskBarState()
        _ = bar.apply(.edit("@ abra o front"))
        _ = bar.apply(.submit)
        #expect(bar.apply(.escape) == [.cancelPlan])
        #expect(bar.phase == .typing)
        #expect(bar.text == "@ abra o front")
        _ = bar.apply(.planned(ticket: 1, Self.plan))
        #expect(bar.phase == .typing)
        // a new call: the old ticket's answer is still dropped, the new one is shown
        #expect(bar.apply(.submit) == [.plan(text: "abra o front", ticket: 2)])
        _ = bar.apply(.planFailed(ticket: 1, "timeout"))
        _ = bar.apply(.planned(ticket: 1, Self.plan))
        #expect(bar.phase == .planning)
        _ = bar.apply(.planned(ticket: 2, Self.plan))
        #expect(bar.phase == .plan(Self.plan))
    }

    @Test func confirmRunsThePlan() {
        var bar = Self.planned()
        #expect(bar.apply(.submit) == [.run(Self.plan.steps)])
        #expect(bar.phase == .running([.pending, .pending]))
        _ = bar.apply(.step(0, .done))
        #expect(bar.phase == .running([.done, .pending]))
    }

    @Test func escapeOnThePlanGoesBackToTheText() {
        var bar = Self.planned()
        #expect(bar.apply(.escape) == [])
        #expect(bar.phase == .typing)
        #expect(bar.text == "@ abra o front")
    }

    @Test func questionKeepsTheText() {
        var bar = AskBarState()
        _ = bar.apply(.edit("@ abra o front"))
        _ = bar.apply(.submit)
        _ = bar.apply(.planned(ticket: 1, AskPlan(steps: [], question: "Qual repositório?")))
        #expect(bar.phase == .question("Qual repositório?"))
        #expect(bar.text == "@ abra o front")
        _ = bar.apply(.edit("@ abra o front em /r/react"))
        #expect(bar.apply(.submit) == [.plan(text: "abra o front em /r/react", ticket: 2)])
    }

    @Test func planFailureKeepsTheTextAndRetries() {
        var bar = AskBarState()
        _ = bar.apply(.edit("@ abra o front"))
        _ = bar.apply(.submit)
        _ = bar.apply(.planFailed(ticket: 1, "limite de uso"))
        #expect(bar.phase == .failed("limite de uso"))
        #expect(bar.text == "@ abra o front")
        #expect(bar.apply(.submit) == [.plan(text: "abra o front", ticket: 2)])
    }

    @Test func cleanFinishClosesAndGoes() {
        var bar = Self.running()
        _ = bar.apply(.step(0, .done))
        _ = bar.apply(.step(1, .done))
        #expect(bar.apply(.finished) == [.close, .goTo("front")])
        #expect(bar.phase == .typing)
        #expect(bar.text == "")
    }

    @Test func cleanFinishGoesToTheGoToPaddock() {
        var bar = AskBarState()
        _ = bar.apply(.edit("@ vá para o back"))
        _ = bar.apply(.submit)
        _ = bar.apply(.planned(ticket: 1, AskPlan(steps: [AskStep(action: "go.to", args: ["paddock": "back"])])))
        _ = bar.apply(.submit)
        _ = bar.apply(.step(0, .done))
        #expect(bar.apply(.finished) == [.close, .goTo("back")])
    }

    @Test func failureStaysOpen() {
        var bar = Self.running()
        _ = bar.apply(.step(0, .failed("worktree já existe")))
        _ = bar.apply(.step(1, .skipped))
        #expect(bar.apply(.finished) == [])
        #expect(bar.phase == .running([.failed("worktree já existe"), .skipped]))

        var undelivered = Self.running()
        _ = undelivered.apply(.step(0, .done))
        _ = undelivered.apply(.step(1, .undelivered("approval prompt open")))
        #expect(undelivered.apply(.finished) == [])
        #expect(undelivered.phase == .running([.done, .undelivered("approval prompt open")]))
    }

    @Test func escapeWhileRunningCloses() {
        var bar = Self.running()
        #expect(bar.apply(.escape) == [.close])
        // the run goes on: reopening shows it, and its steps still land
        #expect(bar.phase == .running([.pending, .pending]))
        _ = bar.apply(.step(0, .done))
        #expect(bar.phase == .running([.done, .pending]))
        #expect(bar.apply(.submit) == [])
        _ = bar.apply(.edit("@ outra coisa"))
        #expect(bar.text == "@ abra o front")
    }

    @Test func escapeAfterAFailedFinishStartsOver() {
        var bar = Self.running()
        _ = bar.apply(.step(0, .failed("worktree já existe")))
        _ = bar.apply(.finished)
        #expect(bar.apply(.escape) == [.close])
        #expect(bar.phase == .typing)
        #expect(bar.text == "")
        _ = bar.apply(.edit("@ abra o back"))
        #expect(bar.apply(.submit) == [.plan(text: "abra o back", ticket: 2)])
        #expect(bar.phase == .planning)
    }

    @Test func droppingTheAtAfterAQuestionGoesBackToTheCommands() {
        var bar = AskBarState()
        _ = bar.apply(.edit("@abra"))
        _ = bar.apply(.submit)
        _ = bar.apply(.planned(ticket: 1, AskPlan(steps: [], question: "qual?")))
        _ = bar.apply(.edit("@abra o react"))
        #expect(bar.phase == .question("qual?"))
        _ = bar.apply(.edit("termi"))
        #expect(bar.phase == .typing)
    }
}
