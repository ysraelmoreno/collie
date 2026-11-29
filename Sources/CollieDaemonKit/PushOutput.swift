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
            if isProtected(line) { return .protected(cut(line)) }
            let remoteError = isRemote && low.contains("error:")
            if first == nil, isRejected || isError || remoteError { first = cut(line) }
        }
        return first.map(Rejection.other)
    }

    /// f6-4: a server line as it is stored and shown: credentials masked (`shown`) before the cut at 500, so a
    /// `https://u:TOKEN@` crossing character 500 never loses its `@` and leaks part of the token.
    static func cut(_ line: String) -> String { RerailText.clean(shown(line, limit: 500), max: 500) }

    /// `scheme://user:token@` → `scheme://***@` (the userinfo of any URL in the text): the same matches as the old
    /// `([A-Za-z][A-Za-z0-9+.-]*://)[^/@\s]+@`, found by one linear pass (f6-2: that regex was O(n²) on a long line
    /// without spaces, so a hostile server froze the daemon). Each scalar is walked back at most once (a scheme run
    /// stops at the `/` of the previous `://`) and forward at most twice.
    static func redacted(_ text: String) -> String {
        let u = Array(text.unicodeScalars)
        func isLetter(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
        func isScheme(_ c: Unicode.Scalar) -> Bool { isLetter(c) || ("0"..."9").contains(c) || c == "+" || c == "." || c == "-" }
        var out = String.UnicodeScalarView()
        var copied = 0, i = 0
        while i + 2 < u.count {
            guard u[i] == ":", u[i + 1] == "/", u[i + 2] == "/" else { i += 1; continue }
            var s = i
            while s > copied, isScheme(u[s - 1]) { s -= 1 }
            while s < i, !isLetter(u[s]) { s += 1 }
            var e = i + 3
            while e < u.count, u[e] != "/", u[e] != "@", !u[e].properties.isWhitespace { e += 1 }
            if s < i, e > i + 3, e < u.count, u[e] == "@" {
                out.append(contentsOf: u[copied..<(i + 3)])
                out.append(contentsOf: "***@".unicodeScalars)
                copied = e + 1
                i = e + 1
            } else {
                i += 3
            }
        }
        out.append(contentsOf: u[copied...])
        return String(out)
    }

    /// What the app shows of a push output: credentials replaced by `***`, control and bidi removed, repeated blank
    /// lines collapsed, cut at `limit` characters with "…" and "(truncado)". Only the first `limit * 4` characters are
    /// ever read (f6-2): the rest of a huge output is never processed, and the token the cut splits is dropped whole,
    /// so a credential cut before its `@` never shows half.
    static func shown(_ output: String, limit: Int = 2000) -> String {
        var input = Substring(output), cut = false
        if let end = output.index(output.startIndex, offsetBy: min(limit, Int.max / 4) * 4, limitedBy: output.endIndex),
           end < output.endIndex {
            cut = true
            input = output[..<end]
            input = input[..<(input.lastIndex(where: { $0.isWhitespace }) ?? input.startIndex)]
        }
        // Format characters (bidi, zero-width) go first, so none can split a credential away from the redaction.
        let noFormat = String(String.UnicodeScalarView(input.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        let redacted = redacted(noFormat)
        var out: [String] = []
        for raw in lines(redacted) {
            let line = RerailText.plain(String(raw)).trimmingCharacters(in: .whitespaces).isEmpty ? "" : RerailText.plain(String(raw))
            if line.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(line)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        let text = out.joined(separator: "\n")
        guard cut || text.count > limit else { return text }
        return String(text.prefix(limit)) + "…\n" + tr("(truncado)", "(truncated)")
    }
}
