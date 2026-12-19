import Foundation
import CollieCore

/// M1 T9/T10: the SessionStart text, measured per channel (always) and pruned (only behind `context.budget`).
extension CommandRouter {
    /// `context.budget` of the terminal's project (`collie-work.json` at its root); off for no file, a refused file or a config error.
    func contextBudgetOn(_ me: TerminalRecord) -> Bool {
        let root = URL(fileURLWithPath: me.projectRoot ?? me.cwd)
        guard case .loaded(let data) = WorkConfigFile.read(root: root), case .success(let ok) = ProjectWorkConfig.parse(data) else { return false }
        return ContextSwitches.budget(project: ok.config)
    }

    /// One `ContextMetrics` line per channel the agent received at session start (never any text). `in == out` here: these
    /// channels are cut upstream, so the pre-budget size is not known; `bytesOut` is what the agent got.
    func recordInjection(_ me: TerminalRecord, source: String, where w: String, budgetOn: Bool, _ channels: [(channel: String, text: String)]) {
        let paddock = me.paddockId.flatMap { id in ws.paddocks.first { $0.id == id }?.name }
        for c in channels {
            ContextMetrics.record(ContextMetrics.entry(channel: c.channel, where: c.channel == "rules" ? "rules" : w, source: source,
                                                       agent: Self.agentName(me), model: me.model, paddock: paddock,
                                                       textIn: c.text, textOut: c.text, wrapped: false, budgetOn: budgetOn),
                                  root: config.paths.root)
        }
    }

    /// The rules the terminal got (file `AgentLaunch.rulesFile`), only for measuring; empty when it has none.
    func rulesText(_ me: TerminalRecord) -> String {
        (try? String(contentsOf: AgentLaunch.rulesFile(me.id, in: hooksDir), encoding: .utf8)) ?? ""
    }
}
