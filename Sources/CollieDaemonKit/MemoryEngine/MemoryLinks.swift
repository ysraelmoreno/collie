import Foundation
import CollieCore

/// What a memory's text points at.
enum MemoryLinks {
    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]{}<>,;\"'`|*="))

    /// A cited chunk as a repo-relative path: no `./` prefix, no `:line`, no sentence punctuation at the end (a leading
    /// dot stays: `.github`, `.gitignore`).
    static func cleanPath(_ chunk: String) -> String {
        var p = Substring(chunk)
        while let last = p.last, ".:!?".contains(last) { p = p.dropLast() }
        if let r = p.range(of: "(:[0-9]+)+$", options: .regularExpression) { p = p[..<r.lowerBound] }
        while p.hasPrefix("./") { p = p.dropFirst(2) }
        return String(p)
    }

    /// The `about-file` targets of `r`: its `path`, and whatever its title and body cite that exists in `root`.
    static func files(of r: MemoryRecord, root: URL) -> Set<String> {
        cited(by: r).filter { repoPathExists($0, root: root) }
    }

    /// What `r` names as a file (its `path`, the paths in its title and body), whether or not it exists anywhere.
    static func cited(by r: MemoryRecord) -> Set<String> {
        Set((cited(in: r.title + "\n" + r.body) + [r.path.map(cleanPath) ?? ""]).filter { !$0.isEmpty && $0 != "." })
    }

    /// The path-like chunks of `text`, cleaned (`cleanPath`); a bare word is no citation, even when a folder is called that.
    static func cited(in text: String) -> [String] {
        text.components(separatedBy: separators).map(cleanPath).filter { $0.contains("/") || $0.contains(".") }
    }

    /// The memories `r` cites by full id or by its first 8 characters (only an unambiguous one), among `ids` (lowercase).
    static func citations(of r: MemoryRecord, among ids: [String]) -> Set<String> {
        let text = (r.title + "\n" + r.body).lowercased()
        let pattern = "\\b[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\\b|\\b[0-9a-f]{8}\\b"
        var out: Set<String> = [], from = text.startIndex
        while let m = text.range(of: pattern, options: .regularExpression, range: from..<text.endIndex) {
            let hits = ids.filter { $0.hasPrefix(text[m]) }
            if hits.count == 1, hits[0] != r.id.uuidString.lowercased() { out.insert(hits[0]) }
            from = m.upperBound
        }
        return out
    }

    /// A declared link's edge in the graph (engine §3 names, plus `relacionada` between memories).
    static let edgeType: [MemoryLink.Kind: String] = [.relacionada: "relacionada", .substitui: "supersedes", .contradiz: "contradicts", .cita: "cites"]

    static func edges(of r: MemoryRecord, ids: [String], root: URL?) -> Set<GraphEdge> {
        let id = r.id.uuidString.lowercased()
        var out = Set(citations(of: r, among: ids).map { GraphEdge(src: id, type: "cites", dst: $0) })
        if let root { out.formUnion(files(of: r, root: root).map { GraphEdge(src: id, type: "about-file", dst: $0) }) }
        if let old = r.supersedes { out.insert(GraphEdge(src: id, type: "supersedes", dst: old.uuidString.lowercased())) }
        // a supersession recorded only on the old side (`supersededBy`) is the same proof, seen from the other end
        if let by = r.supersededBy?.uuidString.lowercased(), ids.contains(by) { out.insert(GraphEdge(src: by, type: "supersedes", dst: id)) }
        // the links the agent declared, to a memory that still exists (a hand edit may name a gone one)
        for l in r.links where ids.contains(l.id.uuidString.lowercased()) {
            out.insert(GraphEdge(src: id, type: edgeType[l.type]!, dst: l.id.uuidString.lowercased()))
        }
        return out
    }
}
