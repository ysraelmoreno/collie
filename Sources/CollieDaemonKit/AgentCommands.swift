import Foundation
import CollieProtocol

extension CommandRouter {
    /// `agents.*` (ob-2): the app's alone (admin token, not from a terminal). `install` replies `{job}` at once; the rest
    /// of the job is read with `agents.status`.
    func agentsCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        try await adminOnly(r, peer: peer)
        switch r.command {
        case "agents.status": return try agentsJSON(await agents.status())
        case "agents.install": return .object(["job": try agentsJSON(await agents.start(id: try agentsArg(r, "id")))])
        case "agents.cancel":
            await agents.cancel()
            return .object([:])
        case "agents.which": return try agentsJSON(await agents.which(bin: try agentsArg(r, "bin")))
        default:
            throw ProtocolError(code: .notFound, message: "unknown command '\(r.command)'")
        }
    }

    private func agentsArg(_ r: Request, _ name: String) throws(ProtocolError) -> String {
        guard case .string(let s)? = r.args[name] else { throw ProtocolError(code: .invalidArgs, message: "missing '\(name)'") }
        return s
    }

    private func agentsJSON<T: Encodable>(_ v: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v))
    }
}
