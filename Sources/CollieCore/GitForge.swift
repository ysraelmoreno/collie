import Foundation

/// A git remote URL, parsed. Pure: no process, no network, no file.
/// The credential (userinfo) of the raw string is dropped while parsing and never stored,
/// so no field and no `String(describing:)` can leak a token.
public struct GitRemote: Sendable, Equatable {
    public enum Scheme: String, Sendable, Equatable { case https, http, ssh, scp, git }

    /// Lowercased host.
    public let host: String
    /// Path segments, percent-decoded, without empty segments and without the final `.git`.
    public let path: [String]
    public let scheme: Scheme
    public let port: Int?

    static let maxLength = 2048

    /// Accepts `https://[userinfo@]host[:port]/a/b(.git)`, `http://`, `ssh://[user@]host[:port]/a/b`, `git://`
    /// and scp-like `[user@]host:a/b`. Returns nil for empty or blank strings, local paths (`/x`, `./x`, `file://`),
    /// control characters, more than 2048 characters, an empty or malformed host, and `..` in a segment.
    public static func parse(_ raw: String) -> GitRemote? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, raw.count <= maxLength,
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }

        let scheme: Scheme
        let authority: Substring
        let rest: Substring
        if let sep = s.range(of: "://") {
            guard let sch = Scheme(rawValue: s[..<sep.lowerBound].lowercased()), sch != .scp else { return nil }
            scheme = sch
            let after = s[sep.upperBound...]
            let slash = after.firstIndex(of: "/") ?? after.endIndex
            authority = after[..<slash]
            rest = after[slash...]
        } else {
            // scp-like: a `:` before any `/`; a leading `/` or `.` is a local path.
            guard let first = s.first, first != "/", first != ".", let colon = s.firstIndex(of: ":") else { return nil }
            if let slash = s.firstIndex(of: "/"), slash < colon { return nil }
            scheme = .scp
            authority = s[..<colon]
            rest = s[s.index(after: colon)...]
        }

        // Drop userinfo (credential) up to the last `@`.
        let hostPort = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
        var host = Substring(hostPort)
        var port: Int?
        if scheme != .scp, let colon = hostPort.lastIndex(of: ":") {
            host = hostPort[..<colon]
            guard let p = Int(hostPort[hostPort.index(after: colon)...]), (1...65535).contains(p) else { return nil }
            port = p
        }
        let h = host.lowercased()
        guard !h.isEmpty, h.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "." || $0 == "-" }),
              !h.hasPrefix("."), !h.hasPrefix("-") else { return nil }

        var segments: [String] = []
        for part in rest.split(separator: "/", omittingEmptySubsequences: true) {
            guard let seg = String(part).removingPercentEncoding, !seg.isEmpty, seg != "..", seg != ".",
                  !seg.contains("/"),
                  !seg.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
            segments.append(seg)
        }
        if let last = segments.last, last.lowercased().hasSuffix(".git") {
            let trimmed = String(last.dropLast(4))
            if trimmed.isEmpty { segments.removeLast() } else { segments[segments.count - 1] = trimmed }
        }
        return GitRemote(host: h, path: segments, scheme: scheme, port: port)
    }
}

/// The hosting provider of a remote, and the page where its pull request is opened.
///
/// Decision (p6-1): the provider is detected only by exact host. GitHub Enterprise, self-hosted GitLab,
/// Bitbucket, Gitea and lookalikes (`notgithub.com`, `github.com.evil.io`) are `unknown`; a self-hosted
/// provider will come in by configuration in a future wave, never by guessing from part of the name.
public enum GitForge: Sendable, Equatable {
    case github, gitlab, azure, unknown

    /// Where the owner goes to open the pull request.
    public enum Page: Sendable, Equatable {
        case url(String)
        /// No PR URL could be built. `remotePage` is the remote's own web page when the remote was
        /// `https`/`http` (without credential and `.git`); nil for `ssh`/`scp`/`git` (converting would be guessing).
        case none(remotePage: String?)
    }

    public static func detect(_ r: GitRemote) -> GitForge {
        switch r.host {
        case "github.com": return .github
        case "gitlab.com": return .gitlab
        case "dev.azure.com", "ssh.dev.azure.com": return .azure
        default: return azureOrg(r.host) != nil ? .azure : .unknown
        }
    }

    /// `<org>.visualstudio.com` → `<org>` (a single label before the suffix).
    static func azureOrg(_ host: String) -> String? {
        let suffix = ".visualstudio.com"
        guard host.hasSuffix(suffix) else { return nil }
        let org = String(host.dropLast(suffix.count))
        return org.isEmpty || org.contains(".") ? nil : org
    }

    static let bayPrefix = "collie/bay/"

    /// `collie/bay/<name>`, name `^[a-z0-9][a-z0-9-]{0,39}$`.
    static func isBayBranch(_ b: String) -> Bool {
        guard b.hasPrefix(bayPrefix) else { return false }
        let name = b.dropFirst(bayPrefix.count)
        guard let first = name.first, (1...40).contains(name.count), first != "-" else { return false }
        return name.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" }
    }

    /// Percent-encodes everything outside `A-Za-z0-9-._~` (plus `/` when `keepSlash`), as UTF-8 `%XX`.
    static func encode(_ s: String, keepSlash: Bool) -> String {
        var out = ""
        for byte in s.utf8 {
            let c = Character(Unicode.Scalar(byte))
            if byte < 0x80, c.isLetter || c.isNumber || "-._~".contains(c) || (keepSlash && c == "/") {
                out.append(c)
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    static func join(_ segments: [String]) -> String {
        segments.map { encode($0, keepSlash: false) }.joined(separator: "/")
    }

    /// The URL where the PR from `branch` (a bay branch) into `target` (the base branch; only Azure uses it) is created.
    /// Host normalized to HTTPS; port and credential never go into the URL.
    public static func newPullRequestURL(remote: GitRemote, branch: String, target: String) -> Page {
        let forge = detect(remote)
        guard forge != .unknown else { return .none(remotePage: remotePage(remote)) }
        guard isBayBranch(branch) else { return .none(remotePage: nil) }
        let b = encode(branch, keepSlash: true)
        let p = remote.path
        switch forge {
        case .github:
            guard p.count == 2 else { return .none(remotePage: nil) }
            return .url("https://github.com/\(join(p))/pull/new/\(b)")
        case .gitlab:
            guard p.count >= 2 else { return .none(remotePage: nil) }
            return .url("https://gitlab.com/\(join(p))/-/merge_requests/new?merge_request[source_branch]=\(b)")
        case .azure:
            guard isSafeTarget(target), let (org, proj, repo) = azureParts(remote) else { return .none(remotePage: nil) }
            return .url("https://dev.azure.com/\(join([org, proj]))/_git/\(join([repo]))/pullrequestcreate"
                + "?sourceRef=\(b)&targetRef=\(encode(target, keepSlash: true))")
        case .unknown:
            return .none(remotePage: nil)
        }
    }

    static func isSafeTarget(_ t: String) -> Bool {
        !t.isEmpty && !t.contains("..") && !t.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    }

    static func azureParts(_ r: GitRemote) -> (String, String, String)? {
        let p = r.path
        switch r.host {
        case "dev.azure.com":
            guard p.count == 4, p[2] == "_git" else { return nil }
            return (p[0], p[1], p[3])
        case "ssh.dev.azure.com":
            guard p.count == 4, p[0] == "v3" else { return nil }
            return (p[1], p[2], p[3])
        default:
            guard let org = azureOrg(r.host) else { return nil }
            var q = p
            if q.count == 4, q[0].lowercased() == "defaultcollection" { q.removeFirst() }
            guard q.count == 3, q[1] == "_git" else { return nil }
            return (org, q[0], q[2])
        }
    }

    /// The remote's own web page for an unknown provider: only for `https`/`http`, keeping its scheme and port
    /// (it is the remote's address, not a guess), without credential and `.git`.
    static func remotePage(_ r: GitRemote) -> String? {
        guard r.scheme == .https || r.scheme == .http else { return nil }
        let port = r.port.map { ":\($0)" } ?? ""
        let path = r.path.isEmpty ? "" : "/" + join(r.path)
        return "\(r.scheme.rawValue)://\(r.host)\(port)\(path)"
    }
}
