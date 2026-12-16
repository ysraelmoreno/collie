import Foundation
import CollieCore
import CollieProtocol

extension CommandRouter {
    func orientationText(for me: TerminalRecord, agent: String, memoryTask: Bool = false, candidates: Int = 0) async -> String {
        let paddockName = me.paddockId.flatMap { id in ws.paddocks.first { $0.id == id }?.name }
        let myLot = ws.lot(of: me.id)
        return CollieOrientation.text(
            terminal: me.name, isShepherd: me.isShepherd, paddock: paddockName,
            peers: ConnectionGraph.reachable(from: me.id, in: ws).map(\.name),
            panels: ConnectionGraph.reachablePanels(from: me.id, in: ws).map { ($0.name, $0.pluginId) },
            paddockPanels: ws.panels.filter { $0.paddockId != nil && $0.paddockId == me.paddockId }.map { ($0.name, $0.pluginId) },
            designFirst: ws.designFirst, lot: myLot.map { ($0.name, $0.goal) }, morePanels: !PluginRegistry.externalSpecs.isEmpty,
            agent: agent,
            sharedFolder: await sharedFolder(me),
            figcraftAvailable: { if case .installed = engineState() { true } else { false } }(), memoryTask: memoryTask, candidates: candidates,
            parent: me.isShepherd ? me.summonedBy.flatMap { up in ws.terminals.first { $0.id == up }?.name } : nil,
            field: me.field?.name, bay: me.bayId.flatMap { id in ws.bays.first { $0.id == id }?.name },
            net: me.net == true)
    }

    func launchOrientation(_ rec: TerminalRecord) async -> String? {
        let agent = Self.agentName(rec)
        guard agent == "codex", !reviewerHooksBare(rec) else { return nil }
        let mcp = ProcessInfo.processInfo.environment["COLLIE_CODEX_MCP"] == "1"
        return await orientationText(for: rec, agent: agent, memoryTask: mcp && CollieSettings.load(config.paths.root).cursorMemoryMode == .full)
    }
}
