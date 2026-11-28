import Foundation
import CollieCore

/// Bays p6-2: what the daemon reads from the output of `git push` (pure: text in, value out; no process, no network).
/// The text after `remote:` is written by the server, so nothing in it is trusted: a link only becomes a link when it
/// points to the remote's own host, over HTTPS, without credential, with the shape of a PR-creation page.
enum PushOutput {
    enum Rejection: Sendable, Equatable {
        /// The base (or the branch) is protected on the server: the server's line, cleaned.
        case protected(String)
        /// Any other refusal (auth, network, user hook, non-fast-forward): the first error line, cleaned.
        case other(String)
    }

    static let maxURL = 2048

    static func lines(_ s: String) -> [Substring] {
        s.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
    }

    /// The web host of a remote: `ssh.dev.azure.com` is served at `dev.azure.com` (same rule as p6-1).
    static func webHost(_ r: GitRemote) -> String { r.host == "ssh.dev.azure.com" ? "dev.azure.com" : r.host }

    /// The first `https://` token on a `remote:` line that is a PR-creation page on the remote's own host; nil for none
    /// (the caller builds it with `GitForge.newPullRequestURL`). Nothing is decoded or rewritten.
    static func pullRequestURL(in output: String, remote: GitRemote) -> URL? {
        let host = webHost(remote)
        for line in lines(output) where line.hasPrefix("remote:") {
            for raw in line.dropFirst("remote:".count).split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                var t = Substring(raw)
                while let last = t.last, ".,)>".contains(last) { t = t.dropLast() }
                if let url = acceptedURL(String(t), host: host) { return url }
            }
        }
        return nil
    }

    static func acceptedURL(_ t: String, host: String) -> URL? {
        let prefix = "https://"
        guard t.count <= maxURL, t.hasPrefix(prefix),
              !t.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F
                  || [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) })
        else { return nil }
        let afterScheme = t.dropFirst(prefix.count)
        let authority = afterScheme.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard !authority.contains("@"),
              let c = URLComponents(string: t), c.scheme == "https", c.user == nil, c.password == nil,
              c.host?.lowercased() == host, c.port == nil || c.port == 443 else { return nil }
        let path = c.percentEncodedPath
        let dotDot = path.split(separator: "/").contains { [".", "..", "%2e%2e", ".%2e", "%2e."].contains($0.lowercased()) }
        let shape = path.contains("/pull/new/") || path.hasSuffix("/-/merge_requests/new") || path.hasSuffix("/pullrequestcreate")
        guard !dotDot, shape else { return nil }
        return URL(string: t)
    }

    /// The closed catalog of server messages meaning "protected branch" (matched without case).
    static func isProtected(_ line: String) -> Bool {
        let l = line.lowercased()
        let patterns = ["gh006", "protected branch hook declined", "protected branch update failed",
                        "not allowed to push code to protected branches", "tf402455"]
        return patterns.contains { l.contains($0) } || (l.contains("you must use a pull request") && l.contains("not permitted"))
    }

    /// The refusal in a push output, or nil when nothing was refused. Only the server's and git's own error lines are
    /// read (`remote:`, `! [remote rejected]`, `! [rejected]`, `error:`, `fatal:`): an echoed commit message never counts.
    static func rejection(in output: String) -> Rejection? {
        var first: String?
        for raw in lines(output) {
            let line = String(raw), low = line.lowercased()
            let lead = low.drop { $0 == " " || $0 == "\t" }
            let isRemote = low.hasPrefix("remote:")
            let isRejected = lead.hasPrefix("! [remote rejected]") || lead.hasPrefix("! [rejected]")
            let isError = low.hasPrefix("error:") || low.hasPrefix("fatal:")
            guard isRemote || isRejected || isError else { continue }
            if isProtected(line) { return .protected(RerailText.clean(line, max: 500)) }
            let remoteError = isRemote && low.contains("error:")
            if first == nil, isRejected || isError || remoteError { first = RerailText.clean(line, max: 500) }
        }
        return first.map(Rejection.other)
    }

    /// `scheme://user:token@` → `scheme://***@` (the userinfo of any URL in the text).
    static let credential = try? NSRegularExpression(pattern: "([A-Za-z][A-Za-z0-9+.-]*://)[^/@\\s]+@")

    /// What the app shows of a push output: credentials replaced by `***`, control and bidi removed, repeated blank
    /// lines collapsed, cut at `limit` characters with "…" and "(truncado)".
    static func shown(_ output: String, limit: Int = 2000) -> String {
        // Format characters (bidi, zero-width) go first, so none can split a credential away from the redaction.
        let noFormat = String(String.UnicodeScalarView(output.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        // Fails closed: without the regex (a constant pattern, exercised by the tests) nothing is shown.
        guard let credential else { return "" }
        let redacted = credential.stringByReplacingMatches(
            in: noFormat, range: NSRange(noFormat.startIndex..., in: noFormat), withTemplate: "$1***@")
        var out: [String] = []
        for raw in lines(redacted) {
            let line = RerailText.plain(String(raw)).trimmingCharacters(in: .whitespaces).isEmpty ? "" : RerailText.plain(String(raw))
            if line.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(line)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        let text = out.joined(separator: "\n")
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…\n" + tr("(truncado)", "(truncated)")
    }
}
