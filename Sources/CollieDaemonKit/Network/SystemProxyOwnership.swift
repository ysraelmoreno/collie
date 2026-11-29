import Foundation
import CollieNetwork

/// d7-1: who may undo the Mac's one system proxy. Simulators and `host` share one stage; a detach while another system
/// proxy target holds the Mac must leave the Mac and the stage alone.
/// d7-3: the stage's owner is never asked (it is inferred from `sims`, empty until a simulator's `add-root-cert` works):
/// an uncertain stage never blocks the undo.
enum SystemProxyOwnership {
    /// `stage`: the one on disk (nil: nothing to undo, so the detach goes on and says `stage: absent`). `liveTargets`:
    /// targets with a session or an attach under way (any kind; only the system proxy's count, and `target` itself never
    /// does; a pending detach is not live). True: nobody else holds the Mac's proxy now.
    static func mayDetach(stage: SimulatorNetworkSetup.Stage?, target: String, liveTargets: [String]) -> Bool {
        guard stage != nil else { return true }
        return !liveTargets.contains { $0 != target && NetworkService.systemProxy($0) }
    }

    /// Who holds the Mac's proxy instead of `target`, for the skipped step: another live system proxy target, else the
    /// stage's owner.
    static func holder(stage: SimulatorNetworkSetup.Stage?, target: String, liveTargets: [String]) -> String {
        if let other = liveTargets.first(where: { $0 != target && NetworkService.systemProxy($0) }) { return other }
        guard let stage, stage.owner == SimulatorNetworkSetup.Stage.simOwner else { return NetTarget.host.id }
        return stage.sims.map { "sim:\($0)" }.joined(separator: ",")
    }
}
