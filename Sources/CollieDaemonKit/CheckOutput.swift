import Foundation

enum CheckOutput {
    static let defaultLines = 60
    private static let spinners: Set<Character> = ["✻", "✽", "✶", "✳", "✢", "◐", "◓", "◑", "◒"]

    static func trim(_ text: String) -> String {
        var out: [String] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw.reversed().drop(while: \.isWhitespace).reversed())
            if line.isEmpty {
                if let last = out.last, !last.isEmpty { out.append(line) }
                continue
            }
            if let j = out.lastIndex(where: { !$0.isEmpty }), key(out[j]) == key(line) { out.removeSubrange(j...) }
            out.append(line)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.isEmpty ? "" : out.joined(separator: "\n") + "\n"
    }

    private static func key(_ line: String) -> String {
        guard let first = line.first, isSpinner(first) else { return line }
        return String(line.drop(while: { isSpinner($0) || $0 == " " }).filter { !$0.isNumber })
    }

    private static func isSpinner(_ c: Character) -> Bool {
        spinners.contains(c) || c.unicodeScalars.allSatisfy { (0x2800...0x28FF).contains($0.value) }
    }
}
