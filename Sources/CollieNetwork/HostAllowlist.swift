import Foundation

/// n5: the `host` mode's allowlist (`--only api.example.com,*.example.dev`): host globs, never a regex from the user.
/// A glob is dot-separated labels of `a-z`, `0-9`, `-` and `*`; `*` stands for any run of those characters inside one
/// label (it never crosses a dot: `*.dev` is `x.dev`, not `x.y.dev`). The regex given to mitmdump (`allow_hosts`) is
/// derived here, anchored, every `.` escaped, with an optional `:port` (mitmproxy may match `host:port`).
public enum HostAllowlist {
    public static let maxGlobs = 50

    public struct Invalid: Error, Equatable, Sendable { public let message: String }

    /// The globs, trimmed and lowercased (a trailing dot dropped); refused: none, too many, an empty label, any other
    /// character (regex syntax included), or no fixed label at all (`*`, `*.*`: that is not a list).
    public static func normalize(_ globs: [String]) throws(Invalid) -> [String] {
        let list = globs.map { g -> String in
            var s = g.trimmingCharacters(in: .whitespaces).lowercased()
            if s.hasSuffix(".") { s.removeLast() }
            return s
        }.filter { !$0.isEmpty }
        guard !list.isEmpty else { throw Invalid(message: "the allowlist is empty: pass --only host1,*.dev") }
        guard list.count <= maxGlobs else { throw Invalid(message: "at most \(maxGlobs) hosts in --only (got \(list.count))") }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-*")
        for g in list {
            guard g.count <= 253, g.allSatisfy({ allowed.contains($0) || $0 == "." }) else {
                throw Invalid(message: "'\(g)' is not a host glob (letters, digits, '-', '.', '*' only; no regex)")
            }
            let labels = g.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 }) else {
                throw Invalid(message: "'\(g)' has an empty or too long label")
            }
            guard labels.contains(where: { $0.contains { $0 != "*" } }) else {
                throw Invalid(message: "'\(g)' matches any host: name at least one label (e.g. *.example.dev)")
            }
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    /// One anchored regex for every glob (already `normalize`d or not: it normalizes again).
    public static func regex(_ globs: [String]) throws(Invalid) -> String {
        let alts = try normalize(globs).map { g in
            g.split(separator: ".", omittingEmptySubsequences: false)
                .map { $0.map { $0 == "*" ? "[a-z0-9-]*" : String($0) }.joined() }
                .joined(separator: "\\.")
        }
        return "^(?:" + alts.joined(separator: "|") + ")(?::[0-9]+)?$"
    }

    /// Whether `host` (a hostname, maybe `host:port`) is on the list `regex` was made from; case-insensitive, as mitmproxy.
    public static func matches(_ host: String, regex: String) -> Bool {
        guard let rx = try? NSRegularExpression(pattern: regex, options: [.caseInsensitive]) else { return false }
        return rx.firstMatch(in: host, range: NSRange(host.startIndex..., in: host)) != nil
    }
}
