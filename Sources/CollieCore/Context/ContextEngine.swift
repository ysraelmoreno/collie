import Foundation

/// Contract revision 3, D9: the context engines (budget, state, packet, rotation, dreaming) are part of the daemon, not
/// a per-project setting. No `collie-work.json` key and no `curator/config.json` key turns them on or off.
///
/// The one emergency brake lives outside the user's repository: `COLLIE_CONTEXT=off` in the environment of `collied`,
/// read once at start. It exists for the owner to stop the engines without a rebuild if one misbehaves in production.
public enum ContextEngine {
    /// `true` unless `collied` was started with `COLLIE_CONTEXT=off`. Read once; a process restart picks up a change.
    public static let enabled: Bool = isEnabled(environment: ProcessInfo.processInfo.environment)

    /// The pure rule, for tests: only the exact value `off` (any case) turns the engines off.
    public static func isEnabled(environment: [String: String]) -> Bool {
        environment["COLLIE_CONTEXT"]?.lowercased() != "off"
    }
}
