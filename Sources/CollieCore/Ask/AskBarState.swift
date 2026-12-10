import Foundation

/// The `@` mode of the palette, without the view: typing → planning → plan (or question / failed) → running.
/// Effects are what the app must do; the state never runs anything itself.
public struct AskBarState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case typing, planning, plan(AskPlan), question(String), failed(String), running([AskStepState])
    }
    public enum Event: Sendable {
        case submit, edit(String), escape, planned(ticket: Int, AskPlan), planFailed(ticket: Int, String)
        case step(Int, AskStepState), finished
    }
    public enum Effect: Equatable, Sendable { case plan(text: String, ticket: Int), cancelPlan, run([AskStep]), close, goTo(String) }

    public private(set) var phase: Phase = .typing
    public private(set) var text: String
    /// The planning call being waited for; an answer with another ticket is late and dropped.
    private var ticket = 0
    private var steps: [AskStep] = []
    public private(set) var finished = false

    public init(text: String = "") { self.text = text }

    public mutating func apply(_ e: Event) -> [Effect] {
        switch (phase, e) {
        case (.typing, .edit(let s)), (.question, .edit(let s)), (.failed, .edit(let s)):
            text = s
            if !s.hasPrefix("@") { phase = .typing }   // back to the command list
            return []
        case (.typing, .submit), (.question, .submit), (.failed, .submit):
            guard text.hasPrefix("@") else { return [] }
            let request = text.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !request.isEmpty else { return [] }
            ticket += 1
            phase = .planning
            return [.plan(text: request, ticket: ticket)]
        case (.typing, .escape):
            return [.close]
        case (.question, .escape), (.failed, .escape), (.plan, .escape):
            phase = .typing
            return []
        case (.planning, .escape):
            phase = .typing
            return [.cancelPlan]
        case (.planning, .planned(let t, let plan)) where t == ticket:
            if let q = plan.question { phase = .question(q) }
            else if plan.steps.isEmpty { phase = .failed(tr("o plano veio vazio", "the plan came back empty")) }
            else { phase = .plan(plan) }
            return []
        case (.planning, .planFailed(let t, let message)) where t == ticket:
            phase = .failed(message)
            return []
        case (.plan(let plan), .submit):
            steps = plan.steps
            finished = false
            phase = .running(Array(repeating: .pending, count: steps.count))
            return [.run(steps)]
        case (.running(var states), .step(let i, let s)) where states.indices.contains(i):
            states[i] = s
            phase = .running(states)
            return []
        case (.running(let states), .finished):
            let clean = !states.contains { if case .failed = $0 { true } else if case .undelivered = $0 { true } else { false } }
            guard clean else { finished = true; return [] }  // stays open to show what failed
            let target = steps.first { $0.action == "paddock.create" }?.args["name"]
                ?? steps.first { $0.action == "go.to" }?.args["paddock"]
            reset()
            return [.close] + (target.map { [.goTo($0)] } ?? [])
        case (.running, .escape):
            // Closing does not stop the run; once it has finished (with failures) the bar starts over.
            if finished { reset() }
            return [.close]
        default:
            return []
        }
    }

    private mutating func reset() {
        phase = .typing
        text = ""
        steps = []
        finished = false
    }
}
