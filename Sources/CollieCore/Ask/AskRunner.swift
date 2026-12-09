import CollieProtocol
import Foundation

public enum AskStepState: Equatable, Sendable { case pending, running, done, undelivered(String), failed(String), skipped }

/// Runs a confirmed plan in order. A step whose `needs` key was made by a failed or skipped step is skipped (and so
/// are the steps that depend on it); the others still run. Nothing already created is undone.
public enum AskRunner {
    public static func run(_ steps: [AskStep], host: any AskHost,
                           update: @Sendable (Int, AskStepState) async -> Void) async -> [AskStepState] {
        var states = [AskStepState](repeating: .pending, count: steps.count)
        var broken: Set<String> = []
        for (i, step) in steps.enumerated() {
            guard let action = AskCatalog.actions.first(where: { $0.id == step.action }) else {
                states[i] = .failed(tr("ação fora do catálogo: \(step.action)", "action not in the catalog: \(step.action)"))
                await update(i, states[i])
                continue
            }
            if let need = action.needs(step), broken.contains(need) {
                states[i] = .skipped
                if let made = action.makes(step) { broken.insert(made) }
                await update(i, states[i])
                continue
            }
            states[i] = .running
            await update(i, .running)
            do {
                states[i] = try await action.run(step, host).map(AskStepState.undelivered) ?? .done
            } catch {
                states[i] = .failed(message(error))
                if let made = action.makes(step) { broken.insert(made) }
            }
            await update(i, states[i])
        }
        return states
    }

    /// The daemon's own words: `ProtocolError` is not a `LocalizedError`.
    static func message(_ e: Error) -> String { (e as? ProtocolError)?.message ?? e.localizedDescription }
}
