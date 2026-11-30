import Foundation

public enum PromptInjector {
    private static let pasteStart = "\u{1B}[200~"
    private static let pasteEnd = "\u{1B}[201~"

    public static func sanitize(_ prompt: String) -> String {
        var s = prompt.replacingOccurrences(of: pasteStart, with: "")
            .replacingOccurrences(of: pasteEnd, with: "")
        s.unicodeScalars.removeAll { $0.value < 0x20 && $0 != "\n" && $0 != "\t" || $0.value == 0x7F }
        return s
    }

    /// The Enter of a non-raw prompt, written apart from `payload`: a TUI takes text and Enter arriving as one chunk as a
    /// paste, so unbracketed the Enter is a line break and the prompt stays in its input (claude 2.1.314: 3 of 3).
    public static let submit = Data("\r".utf8)
    /// The least wait before that Enter; rv-1: then it waits for the paste's echo (`echoed`), bounded by the caller.
    public static let submitDelay: TimeInterval = 0.2

    /// rv-1: `screen` (ANSI stripped) shows `prompt` pasted: Claude's `[Pasted text` marker, or the start of its first
    /// line (16 characters: a box narrower than that wraps it). An empty prompt has nothing to wait for.
    // ponytail: substring heuristic; a TUI that redraws the text with cursor moves between letters is not seen, and the
    // Enter goes at the caller's limit, as before this wait
    public static func echoed(_ prompt: String, in screen: String) -> Bool {
        if screen.contains("[Pasted text") { return true }
        let first = sanitize(prompt).split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard let first else { return true }
        return screen.contains(String(first.prefix(16)))
    }

    /// `bracketed`: wrap in bracketed-paste markers; only when the target enabled `ESC[?2004h`.
    public static func payload(_ prompt: String, raw: Bool, bracketed: Bool = true) -> Data {
        if !raw {
            let s = sanitize(prompt)
            return Data((bracketed ? pasteStart + s + pasteEnd : s).utf8)
        }
        var out = Data()
        let b = Array(prompt.utf8)
        var i = 0
        while i < b.count {
            guard b[i] == UInt8(ascii: "\\"), i + 1 < b.count else { out.append(b[i]); i += 1; continue }
            switch b[i + 1] {
            case UInt8(ascii: "n"): out.append(0x0A); i += 2
            case UInt8(ascii: "t"): out.append(0x09); i += 2
            case UInt8(ascii: "e"): out.append(0x1B); i += 2
            case UInt8(ascii: "\\"): out.append(UInt8(ascii: "\\")); i += 2
            case UInt8(ascii: "x"):
                if i + 3 < b.count, let v = UInt8(String(decoding: b[(i + 2)...(i + 3)], as: UTF8.self), radix: 16) {
                    out.append(v); i += 4
                } else { out.append(b[i]); i += 1 }
            default: out.append(b[i]); i += 1
            }
        }
        return out
    }
}
