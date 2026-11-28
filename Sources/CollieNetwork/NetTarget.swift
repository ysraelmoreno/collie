import Foundation

/// What a capture session is bound to, by a stable string id (the `NetworkService` session key, `Flow.target`,
/// `--target`): an Android emulator (`emulator-5554`, its serial, as before targets existed), an iOS simulator
/// (`sim:<UDID>`), every booted simulator at once (`sim:*`), a Collie terminal (`term:<uuid>`) or the whole computer
/// (`host`). Any other text, an unknown kind from a newer build included, is `nil`: callers skip it, never fail.
public enum NetTarget: Hashable, Sendable {
    case emulator(String), simulator(String), terminal(UUID), host, allSims

    public var id: String {
        switch self {
        case .emulator(let serial): serial
        case .simulator(let udid): "sim:" + udid
        case .allSims: "sim:*"
        case .terminal(let id): "term:" + id.uuidString
        case .host: "host"
        }
    }

    public init?(id: String) {
        if id == "host" { self = .host; return }
        if id == "sim:*" { self = .allSims; return }
        if id.hasPrefix("sim:") {
            let udid = String(id.dropFirst(4))
            guard !udid.isEmpty, !udid.contains(":") else { return nil }
            self = .simulator(udid); return
        }
        if id.hasPrefix("term:") {
            guard let u = UUID(uuidString: String(id.dropFirst(5))) else { return nil }
            self = .terminal(u); return
        }
        guard id.hasPrefix("emulator-"), id.count > "emulator-".count else { return nil }
        self = .emulator(id)
    }

    /// `emulator`, `simulator` (`sim:*` too), `terminal` or `host`.
    public var kind: String {
        switch self {
        case .emulator: "emulator"
        case .simulator, .allSims: "simulator"
        case .terminal: "terminal"
        case .host: "host"
        }
    }

    /// A short, language-neutral name (CollieNetwork has no `tr`); `network.targets` gives the localized one.
    public var label: String {
        switch self {
        case .emulator(let serial): serial
        case .simulator(let udid): "sim " + udid.prefix(8)
        case .allSims: "sim *"
        case .terminal(let id): "term " + id.uuidString.prefix(8)
        case .host: "host"
        }
    }
}
