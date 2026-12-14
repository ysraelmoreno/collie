import Foundation

/// Per-terminal Rules.md (design 2026-12-11): the files live under `<CollieRoot>/rules/`, outside any repository and outside the
/// sandbox's write profile (the whole Collie root is closed to a terminal). Layers: the paddock's (`paddocks/<id>.md`, the
/// pasture's `pasture.md`), the repo's own optional `.collie/rules.md`, and the terminal's (`terminals/<id>.md`),
/// followed by its initial context (`terminals/<id>.context.md`, from a herd).
public struct RulesStore: Sendable {
    public let root: URL
    public init(collieRoot: URL) { root = collieRoot.appendingPathComponent("rules") }

    public static let repoRelativePath = ".collie/rules.md"
    /// One file's read cap (a bigger one is cut; the composer's own cap is 16 KiB for the total).
    static let readCap = 256 * 1024

    public func paddockFile(_ id: UUID?) -> URL {
        id.map { root.appendingPathComponent("paddocks/\($0.uuidString).md") } ?? root.appendingPathComponent("pasture.md")
    }
    public func terminalFile(_ id: UUID) -> URL { root.appendingPathComponent("terminals/\(id.uuidString).md") }
    public func contextFile(_ id: UUID) -> URL { root.appendingPathComponent("terminals/\(id.uuidString).context.md") }
    public func repoFile(projectRoot: String) -> URL { URL(fileURLWithPath: projectRoot).appendingPathComponent(Self.repoRelativePath) }

    /// The file's text, "" when there is none.
    public func read(_ file: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? h.close() }
        let d = (try? h.read(upToCount: Self.readCap)) ?? Data()
        return String(decoding: d, as: UTF8.self)
    }
    /// Writes `text` (0600, dir 0700); blank text removes the file.
    public func write(_ text: String, to file: URL) throws {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try? FileManager.default.removeItem(at: file); return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
    public func removeTerminal(_ id: UUID) { for f in [terminalFile(id), contextFile(id)] { try? FileManager.default.removeItem(at: f) } }
    public func removePaddock(_ id: UUID) { try? FileManager.default.removeItem(at: paddockFile(id)) }
}

public struct RulesComposer: Sendable {
    public static let projectHeader = "# Collie rules: project"
    public static let terminalHeader = "# Collie rules: this terminal"
    public static let contextHeader = "# Collie context"
    /// Total size cap of the composed text, in bytes.
    public static let limit = 16 * 1024

    public let store: RulesStore
    public init(store: RulesStore) { self.store = store }

    public struct Result: Sendable, Equatable { public var text: String?; public var truncated: Bool }

    /// The text a launch hands to the agent, or nil when there is none. `scrub` removes known secrets from each layer.
    public func compose(terminal: TerminalRecord, paddock: UUID?, projectRoot: String?, own: String? = nil, context: String? = nil,
                        scrub: @Sendable (String) -> String = { $0 }) -> String? {
        detailed(terminal: terminal, paddock: paddock, projectRoot: projectRoot, own: own, context: context, scrub: scrub).text
    }

    /// `own` and `context` stand in for the terminal's two files (nil: they are read).
    public func detailed(terminal: TerminalRecord, paddock: UUID?, projectRoot: String?, own: String? = nil, context: String? = nil,
                         scrub: @Sendable (String) -> String = { $0 }) -> Result {
        func clean(_ s: String) -> String { scrub(s).trimmingCharacters(in: .whitespacesAndNewlines) }
        func layer(_ f: URL) -> String { clean(store.read(f)) }
        func lines(_ s: String) -> [String] { s.isEmpty ? [] : s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
        var project: [String] = []
        if terminal.rulesInheritProject ?? true {
            project = [layer(store.paddockFile(paddock)), projectRoot.map { layer(store.repoFile(projectRoot: $0)) } ?? ""]
                .filter { !$0.isEmpty }
        }
        var projectLines = lines(project.joined(separator: "\n\n"))
        var termLines = lines(own.map(clean) ?? layer(store.terminalFile(terminal.id)))
        var contextLines = lines(context.map(clean) ?? layer(store.contextFile(terminal.id)))
        func render() -> String? {
            var parts: [String] = []
            if !projectLines.isEmpty { parts.append(Self.projectHeader + "\n" + projectLines.joined(separator: "\n")) }
            if !termLines.isEmpty { parts.append(Self.terminalHeader + "\n" + termLines.joined(separator: "\n")) }
            if !contextLines.isEmpty { parts.append(Self.contextHeader + "\n" + contextLines.joined(separator: "\n")) }
            return parts.isEmpty ? nil : parts.joined(separator: "\n\n") + "\n"
        }
        var truncated = false
        // whole lines off the end: the project's layer first, then (only if still over) the terminal's, the context last
        while let t = render(), t.utf8.count > Self.limit {
            truncated = true
            var excess = t.utf8.count - Self.limit   // drop at least that many bytes, then measure again (a header may go too)
            if !projectLines.isEmpty {
                while excess > 0, let l = projectLines.popLast() { excess -= l.utf8.count + 1 }
            } else if !termLines.isEmpty {
                while excess > 0, let l = termLines.popLast() { excess -= l.utf8.count + 1 }
            } else if !contextLines.isEmpty {
                while excess > 0, let l = contextLines.popLast() { excess -= l.utf8.count + 1 }
            } else { break }
        }
        return Result(text: render(), truncated: truncated)
    }
}
