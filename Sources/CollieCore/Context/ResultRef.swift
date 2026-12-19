import Foundation

/// C1: a handle to a stored command result, valid only inside the paddock that made it.
public struct ResultRef: Codable, Hashable, Sendable {
    public var id: String   // "r-" + 8 lowercase hex
    public init(id: String) { self.id = id }
    public init() { self.id = "r-" + String(format: "%08x", UInt32.random(in: .min ... .max)) }
    public var isValid: Bool {
        id.utf8.count == 10 && id.hasPrefix("r-") && id.dropFirst(2).allSatisfy { "0123456789abcdef".contains($0) }
    }
}

public struct StoredResult: Codable, Sendable, Equatable {
    public static let fullMaxBytes = 256 * 1024
    public static let cutMarker = "\n… [cortado]"
    public var ref: ResultRef; public var paddock: UUID; public var source: String   // e.g. "collie_run", "work_wait"
    public var createdAt: Date; public var bytes: Int
    public var summary: String          // already clean and inside its cap
    public var index: [String]          // short lines: titles, ids, paths
    public var full: String             // already clean; hard cap 256 KiB, cut with a marker (init does it)
    public init(ref: ResultRef, paddock: UUID, source: String, createdAt: Date, bytes: Int, summary: String, index: [String], full: String) {
        self.ref = ref; self.paddock = paddock; self.source = source; self.createdAt = createdAt; self.bytes = bytes
        self.summary = summary; self.index = index
        self.full = full.utf8.count <= Self.fullMaxBytes ? full
            : ContextBudget.cut(full, maxBytes: Self.fullMaxBytes - Self.cutMarker.utf8.count) + Self.cutMarker
    }
}
