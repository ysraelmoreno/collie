import Foundation
import CryptoKit
import CollieCore

/// W0.1 measurement (context-layer contract, plan M1 T4): one JSONL line per injection/output event in
/// `<root>/metrics/context.jsonl`. Counts and bytes only, never text. Always written; `budgetOn` says whether the engine ran (false only under `COLLIE_CONTEXT=off`).
enum ContextMetrics {
    struct Entry: Codable, Equatable {
        var at: Double
        var channel: String      // a `ContextChannel.rawValue` or "session"
        var `where`: String      // start | compact | checklist | focus | rules | output
        var source: String       // the command
        var agent: String        // claude | codex | cursor | other
        var model: String?       // e.g. "composer-2.5"; nil: unknown
        var paddock: String      // short hash, never the name
        var bytesIn: Int, bytesOut: Int, tokensIn: Int, tokensOut: Int
        var wrapped: Bool, budgetOn: Bool
        var ref: String?
    }

    /// An `Entry` measured from the texts (`textIn` before any budget, `textOut` what reaches the agent).
    static func entry(channel: String, where w: String, source: String, agent: String, model: String?, paddock: String?,
                      textIn: String, textOut: String, wrapped: Bool, budgetOn: Bool, ref: String? = nil, at: Date = Date()) -> Entry {
        Entry(at: at.timeIntervalSince1970.rounded(), channel: channel, where: w, source: source, agent: agent, model: model,
              paddock: hash(paddock), bytesIn: textIn.utf8.count, bytesOut: textOut.utf8.count,
              tokensIn: ContextBudget.tokens(textIn), tokensOut: ContextBudget.tokens(textOut),
              wrapped: wrapped, budgetOn: budgetOn, ref: ref)
    }

    static func hash(_ paddock: String?) -> String {
        SHA256.hash(data: Data((paddock ?? "").utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()

    /// S9: past this the file moves to `context.jsonl.1` (the one old file, replaced) and a new one starts.
    static let maxBytes = 8 * 1024 * 1024

    /// Appends one line (0600, dir 0700, `O_APPEND|O_NOFOLLOW`, same mould as `Sandbox.record`). Never fails the caller.
    static func record(_ e: Entry, root: URL, maxBytes: Int = maxBytes) {
        guard var data = try? encoder.encode(e) else { return }
        data.append(0x0A)
        let dir = root.appendingPathComponent("metrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = dir.appendingPathComponent("context.jsonl").path
        var st = stat()
        // ponytail: two writers racing here may both rename; one old file lost at worst, it is a measurement
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, Int(st.st_size) + data.count > maxBytes { _ = rename(path, path + ".1") }
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }
}
