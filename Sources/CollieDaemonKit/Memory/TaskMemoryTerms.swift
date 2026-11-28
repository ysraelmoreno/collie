import Foundation
import CollieCore

/// mb1: what a loop task's agent should `collie memory search` first. Pure and deterministic: identifiers of the title
/// and of the spec's header (`_`, camelCase, letters and digits, `Name.ext`, a path), the spec path's file and folder,
/// and each `--scope` path's file and folder (`Sources/Foo/Bar.swift` → `bar`, `foo`); lowercased, no repeat, no noise
/// word, nothing that looks like a secret, at most `maxTerms`. Plain words are left out (a title's prose searches badly).
enum TaskMemoryTerms {
    static let maxTerms = 4, minChars = 3, maxChars = 40
    static let noise: Set<String> = ["task", "fix", "test", "tests", "docs", "doc", "sources", "src", "spec", "specs"]
    /// The loop prompt's line is at most this many UTF-8 bytes (`line`).
    static let lineMaxBytes = 400

    static func terms(title: String, specPath: String?, scope: [String]?, header: String? = nil) -> [String] {
        var out: [String] = []
        func add(_ raw: Substring) {
            let t = raw.lowercased()
            guard out.count < maxTerms, (minChars...maxChars).contains(t.count), !noise.contains(t), !out.contains(t),
                  t.contains(where: \.isLetter) else { return }
            out.append(t)
        }
        for text in [title, header ?? ""] {
            for tok in tokens(text) {
                if tok.contains("/") { pathParts(tok).forEach(add) } else if isIdentifier(tok) { add(stem(tok)) }
            }
        }
        for p in [specPath].compactMap({ $0 }) + (scope ?? []) where !secretLike(Substring(p)) { pathParts(Substring(p)).forEach(add) }
        return out
    }

    /// The loop prompt's memory line; nil without a term. Only the command and the terms: no memory text.
    static func line(_ terms: [String]) -> String? {
        var ts = terms
        while !ts.isEmpty {
            let list = ts.joined(separator: ", ")
            let l = tr("Memória: antes de editar, rode `collie memory search \"<termo>\"` (sugeridos: \(list)); leia o que for usar com `collie memory get <id>` e cite o id (8 letras) no Resultado.",
                       "Memory: before editing, run `collie memory search \"<term>\"` (suggested: \(list)); read what you use with `collie memory get <id>` and cite the id (8 letters) in the Result.")
            if l.utf8.count <= lineMaxBytes { return l }
            ts.removeLast()
        }
        return nil
    }

    /// Whitespace/punctuation-separated runs, a trailing `.`/`:`/`,` dropped and a `:<digits>` line suffix too; a run
    /// that looks like a secret is dropped whole.
    private static func tokens(_ s: String) -> [Substring] {
        s.split { !($0.isLetter || $0.isNumber || "_./-=:".contains($0)) }.compactMap { raw in
            var t = raw
            while let c = t.last, ".:,-".contains(c) { t = t.dropLast() }
            if let i = t.lastIndex(of: ":"), t[t.index(after: i)...].allSatisfy(\.isNumber) { t = t[..<i] }   // `File.swift:184`
            return t.isEmpty || secretLike(t) ? nil : t
        }
    }

    /// `=`, a `:` left in it, or a hex run ≥ 16.
    static func secretLike(_ t: Substring) -> Bool {
        if t.contains("=") || t.contains(":") { return true }
        var run = 0
        for c in t { run = c.isHexDigit ? run + 1 : 0; if run >= 16 { return true } }
        return false
    }

    private static func isIdentifier(_ t: Substring) -> Bool {
        let letters = t.contains(where: \.isLetter)
        if t.contains("_") || (letters && t.contains(where: \.isNumber)) { return true }
        if t.contains("."), let ext = t.split(separator: ".").last, ext.count <= 5, ext.allSatisfy(\.isLetter), letters { return true }
        return zip(t, t.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
    }

    /// `Bar.swift` → `Bar`.
    private static func stem(_ t: Substring) -> Substring {
        guard let i = t.lastIndex(of: "."), i != t.startIndex else { return t }
        return t[..<i]
    }

    /// A path's file stem, then its folder.
    private static func pathParts(_ p: Substring) -> [Substring] {
        let parts = p.split(separator: "/").filter { $0 != "." && $0 != ".." }
        return [parts.last.map(stem), parts.dropLast().last].compactMap { $0 }
    }
}
