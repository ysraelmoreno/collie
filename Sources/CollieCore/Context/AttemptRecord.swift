import Foundation

/// C7 (module 3, task 5): what one attempt left, one line of `<root>/attempts/<work id>.jsonl` (`AttemptLog` writes it,
/// module 4's dreaming and the unified index read it). The struct itself is W0.2's (`TaskPacketTypes.swift`).
extension AttemptRecord {
    public enum Outcome: String, Codable, Sendable, CaseIterable { case done, failed, deferred, rotated }
    /// Revision 1, item 4: lines younger than this are never pruned.
    public static let retention: TimeInterval = 30 * 86_400

    /// The encoder every line is written with: sorted keys, ISO 8601 dates, one line (no newline inside).
    public static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e
    }
    public static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    /// The record as one JSONL line, without the newline. nil: it does not encode (never happens with valid dates).
    public func line() -> String? { (try? Self.encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } }

    /// Every record of a `.jsonl` text, oldest first; a line that does not decode (a torn write, a hand edit) is skipped.
    public static func lines(_ text: String) -> [AttemptRecord] {
        let d = decoder
        return text.split(separator: "\n").compactMap { try? d.decode(AttemptRecord.self, from: Data($0.utf8)) }
    }
}
