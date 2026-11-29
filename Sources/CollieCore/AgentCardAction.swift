import Foundation

/// cd1-1: the closed list of what a card can ask for. No action takes a command, script, file path or HTML: a card
/// button names one of these and the daemon decides what it does.
public enum AgentCardAction: Sendable, Equatable {
    /// Tells the creating terminal `{card, node, action, values?}` as data (slice 2).
    case notifyAgent
    /// `service.start` / stop / restart of the referenced App (only in `kind: "process"`, top-level `actions`).
    case processStart, processStop, processRestart
    /// Opens a loopback URL the agent gave (already accepted by `loopbackURL`).
    case openURL(URL)
    /// `open-url` of a `kind: "process"` card: the App's own port, resolved by the daemon (slice 4), never an agent URL.
    case openAppURL
    /// Copies this (cleaned, ≤ 4096 characters, ≤ 100 lines) text.
    case copy(String)
    case dismiss

    /// One row of the action list: the wire name, whether a `buttons` node of `kind: "card"` takes it, and its case in
    /// the top-level `actions` of `kind: "process"` (nil: not valid there).
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let inCard: Bool
        public let inProcess: AgentCardAction?
    }

    /// The one list of actions, in the order of the spec. `names`, the process defaults and `buttons()` derive from it.
    /// A card case that carries data (`openURL`, `copy`) is built by `buttons()` from the node's fields.
    public static let table: [Entry] = [
        Entry(name: "notify-agent", inCard: true, inProcess: nil),
        Entry(name: "process.start", inCard: false, inProcess: .processStart),
        Entry(name: "process.stop", inCard: false, inProcess: .processStop),
        Entry(name: "process.restart", inCard: false, inProcess: .processRestart),
        Entry(name: "open-url", inCard: true, inProcess: .openAppURL),
        Entry(name: "copy", inCard: true, inProcess: nil),
        Entry(name: "dismiss", inCard: true, inProcess: .dismiss),
    ]

    /// The wire names, in the order they are listed in the spec.
    public static let names = table.map(\.name)

    /// The loopback hosts as written in a URL authority (IPv6 in brackets).
    static let loopbackHosts = ["127.0.0.1", "localhost", "[::1]"]
    static func validPort(_ n: Int) -> Bool { (1...65535).contains(n) }

    static let maxURL = 2048

    /// The URL only when it is http(s) to 127.0.0.1, localhost or [::1], with no user, a port 1–65535 (or none) and no
    /// dot segment; nil for anything else. The rigor of `PushOutput.acceptedURL`: the authority text is checked before
    /// `URLComponents` (that is what refuses `127.0.0.1@evil.com`), then the parsed scheme, user, password and host
    /// agree with it, so `localhost.evil.com`, `127.1` and `2130706433` never pass.
    public static func loopbackURL(_ s: String) -> URL? {
        guard s.count <= maxURL,
              !s.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F
                  || [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) })
        else { return nil }
        let scheme: String
        if s.hasPrefix("http://") { scheme = "http" } else if s.hasPrefix("https://") { scheme = "https" } else { return nil }
        let authority = s.dropFirst(scheme.count + 3).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard !authority.contains("@") else { return nil }
        let hostText: Substring, portText: Substring?
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            hostText = authority[...close]
            let rest = authority[authority.index(after: close)...]
            if rest.isEmpty { portText = nil } else if rest.hasPrefix(":") { portText = rest.dropFirst() } else { return nil }
        } else if let colon = authority.firstIndex(of: ":") {
            hostText = authority[..<colon]
            portText = authority[authority.index(after: colon)...]
        } else {
            hostText = authority
            portText = nil
        }
        guard loopbackHosts.contains(hostText.lowercased()) else { return nil }
        if let p = portText {
            guard !p.isEmpty, p.count <= 5, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p), validPort(n)
            else { return nil }
        }
        guard let c = URLComponents(string: s), c.scheme == scheme, c.user == nil, c.password == nil,
              let host = c.host?.lowercased()
        else { return nil }
        // Foundation may give the IPv6 host with or without its brackets.
        let bracketed = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard loopbackHosts.contains(bracketed) else { return nil }
        let dotDot = c.percentEncodedPath.split(separator: "/")
            .contains { [".", "..", "%2e", "%2e%2e", ".%2e", "%2e."].contains($0.lowercased()) }
        guard !dotDot else { return nil }
        return URL(string: s)
    }

    /// True when `s` at least starts like a URL (`scheme:`): decides `card.bad_url` against `card.url_not_loopback`.
    static func looksLikeURL(_ s: String) -> Bool {
        guard let colon = s.firstIndex(of: ":"), let first = s.first, first.isASCII, first.isLetter else { return false }
        return s[..<colon].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }
    }
}
