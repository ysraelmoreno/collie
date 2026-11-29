import Foundation
import CollieNetwork

/// d7-1: who may undo the Mac's one system proxy. Simulators and `host` share one stage; a detach of a target that does
/// not own it (another kind's stage, or another system proxy target still live) must leave the Mac and the stage alone.
enum SystemProxyOwnership {
    /// `stage`: the one on disk (nil: nothing to undo, so the detach goes on and says `stage: absent`). `liveTargets`:
    /// targets with a session, an attach under way or a pending detach (any kind; only the system proxy's count, and
    /// `target` itself never does). True: `target` owns the stage and nobody else holds the Mac's proxy.
    static func mayDetach(stage: SimulatorNetworkSetup.Stage?, target: String, liveTargets: [String]) -> Bool {
        guard let stage else { return true }
        guard stage.owner == SimulatorNetworkSetup.Stage.owner(of: target) else { return false }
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
