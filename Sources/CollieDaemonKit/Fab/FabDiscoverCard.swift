import Foundation
import CollieCore
import CollieProtocol

extension CommandRouter {
    static let fabDiscoverApp = "fab-discover"

    func fabDiscoverArgv(provider: String, server: String?, discover: String?, root: URL) throws(ProtocolError) -> [String]? {
        switch provider {
        case "command":
            return FabFeedBuilder.argv(discover)
        case "mcp":
            guard let server, !server.isEmpty else { return nil }
            let s = try MCPConfig.resolve(server: server, project: root)
            return [s.command] + s.args
        default:
            return nil
        }
    }

    func fabDiscoverConfirm(_ argv: [String], provider: String, root: URL) async throws(ProtocolError) {
        let p = ws.paddocks.first(where: { $0.repoRoot == root.path && !$0.isFolder }) ?? ws.paddocks.first(where: { $0.repoRoot == root.path })
        let text = tr("Descobrir a fonte \(FabIntake.clean(provider, max: 20)) roda um programa do projeto fora do sandbox:",
                      "Discovering the \(FabIntake.clean(provider, max: 20)) source runs a project program outside the sandbox:")
            + "\n" + FabAllowText.mark + FabAllowText.argv(argv)
        let card = AppCard(kind: .confirm, paddock: p?.id ?? UUID(), paddockName: p?.name ?? FabIntake.clean(root.lastPathComponent, max: 64),
                           app: Self.fabDiscoverApp, name: tr("Descobrir fonte", "Discover source"), base: nil, call: text, by: nil)
        guard await confirmCard(card, wait: config.loopCardWait) else {
            throw ProtocolError(code: .unauthorized, message: tr("descoberta negada pelo dono", "discovery denied by the owner"))
        }
    }
}
