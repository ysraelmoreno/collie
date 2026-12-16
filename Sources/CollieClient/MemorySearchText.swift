import Foundation
import CollieCore
import CollieProtocol

public enum MemorySearchText {
    static let snippetMax = 160, titleMax = 120

    public static func text(_ v: JSONValue) -> String? {
        guard case .array(let rows) = v else { return nil }
        if rows.isEmpty { return tr("Nenhuma memória encontrada.", "No memory matches.") + "\n" }
        return rows.map { row -> String in
            guard case .object(let o) = row else { return "" }
            func str(_ k: String) -> String { if case .string(let s)? = o[k] { return s }; return "" }
            var head = "\(str("id").lowercased()) \(str("kind")) \(cut(str("title"), titleMax))"
            var tags: [String] = []
            if !str("lot").isEmpty { tags.append("lot \(str("lot"))") }
            if !str("status").isEmpty && str("status") != "active" { tags.append(str("status")) }
            if !str("enforced").isEmpty { tags.append(str("enforced")) }
            if !tags.isEmpty { head += " [" + tags.joined(separator: ", ") + "]" }
            let snippet = cut(str("body"), snippetMax)
            return head + "\n" + (snippet.isEmpty ? "" : "  " + snippet + "\n")
        }.joined()
    }

    static func cut(_ s: String, _ max: Int) -> String {
        let flat = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count <= max ? flat : String(flat.prefix(max - 1)) + "…"
    }
}
