import Foundation
import CollieProtocol

/// T8: `collie_run` runs in the MCP process, which doesn't know the paddock, so a large output goes to the daemon's
/// `result.put` and comes back as summary + footer. Any failure (daemon too old to know `result.put`, switch off
/// → `disabled`, a refusal, a malformed answer) leaves the text exactly as it is today.
public enum RunOverflow {
    public typealias Put = (_ source: String, _ text: String) async throws -> JSONValue

    public static func apply(_ text: String, put: Put) async -> (text: String, ref: String?) {
        guard ContextBudget.tokens(text) > ContextBudget.limit(.commandOutput) else { return (text, nil) }
        guard let answer = try? await put("collie_run", text), case .object(let o) = answer,
              case .string(let ref)? = o["ref"], ResultRef(id: ref).isValid,
              case .string(let summary)? = o["summary"], case .string(let footer)? = o["footer"] else { return (text, nil) }
        return (summary + "\n" + footer, ref)
    }
}
