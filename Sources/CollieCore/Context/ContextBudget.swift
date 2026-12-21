import Foundation

/// C3 (docs/superpowers/specs/2026-12-18-context-layer-contract.md): one budget per injection channel, in tokens.
public enum ContextChannel: String, Codable, Sendable, CaseIterable { case orientation, memory, rules, commandOutput, packet, state }

public enum ContextBudget {
    /// One estimate everywhere (the same as `MemoryEvent.estimate`): UTF-8 bytes ÷ 4, rounded up.
    public static func tokens(_ s: String) -> Int { (s.utf8.count + 3) / 4 }

    /// Initial values; calibrated by the baseline (W0.1) and only ever allowed to shrink the injected total.
    public static func limit(_ c: ContextChannel) -> Int {
        switch c {
        case .orientation: return 400
        case .memory: return 1500
        case .rules: return 600
        case .commandOutput: return 1500
        case .packet: return 3000
        case .state: return 1000
        }
    }

    /// The channel's limit in bytes (4 bytes per token, the inverse of `tokens`).
    public static func bytes(_ c: ContextChannel) -> Int { limit(c) * 4 }

    /// Revision 1, item 6: the orientation cap in characters is `min(limit, the current character cap)` so the
    /// injected total never goes up. `currentCharCap` is the cap in force today (`CollieOrientation.limit`, 1500).
    public static func orientationCharCap(currentCharCap: Int) -> Int { min(limit(.orientation) * 4, currentCharCap) }

    /// `s` cut to at most `maxBytes` UTF-8 bytes, never inside a character.
    public static func cut(_ s: String, maxBytes: Int) -> String {
        guard s.utf8.count > maxBytes else { return s }
        var out = ""; var n = 0
        for ch in s { let b = ch.utf8.count; if n + b > maxBytes { break }; out.append(ch); n += b }
        return out
    }

    /// `s` cut to whole lines: the lines that fit in `maxBytes` (a non-positive budget: nothing), never half of one.
    public static func cutLines(_ s: String, maxBytes: Int) -> String {
        guard s.utf8.count > maxBytes else { return s }
        guard maxBytes > 0 else { return "" }
        var out = ""
        for l in s.split(separator: "\n") {
            let add = l + "\n"
            if out.utf8.count + add.utf8.count > maxBytes { break }
            out += add
        }
        return out
    }

    /// The session-start head inside `cap`: the recall and board texts (`rest`, in order, each cut by whole lines to what is left)
    /// then the state (≤ 2048 B, what `rest` leaves). Cut order when `cap` is tight: the state first, then the later of `rest`.
    /// `used` counts 2 bytes of separator per part; it never exceeds `max(0, cap)`. What is left of `cap` is the memory index's.
    public static func fitHead(state: String, rest: [String], cap: Int) -> (head: [String], used: Int) {
        var left = Swift.max(0, cap), kept: [String] = []
        for t in rest {
            let c = cutLines(t, maxBytes: left - 2)
            if !c.isEmpty { kept.append(c); left -= c.utf8.count + 2 }
        }
        let st = cutLines(state, maxBytes: Swift.min(2048, left - 2))
        let head = (st.isEmpty ? [] : [st]) + kept
        return (head, head.reduce(0) { $0 + $1.utf8.count + 2 })
    }

    /// Cleaning function a caller passes in (`RerailText.clean` lives in CollieDaemonKit, which CollieCore can't import):
    /// (text, max bytes) -> clean text. The type's own byte cap is enforced after it either way.
    public typealias Cleaner = @Sendable (String, Int) -> String

    /// `clean`, then cut to `maxBytes`.
    static func field(_ s: String, _ maxBytes: Int, _ clean: Cleaner) -> String { cut(clean(s, maxBytes), maxBytes: maxBytes) }
}
