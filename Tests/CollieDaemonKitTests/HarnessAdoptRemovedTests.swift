import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// ha-3 (docs/superpowers/specs/harness-adopt/ha-3.md): after ha-2 the harness in force is the one committed at the
/// worktree's HEAD, so hb1's adoption is dead code and is gone: no `harness.adopt` command, no `HarnessPin`, no
/// `harness-pins/` folder, no warning that sends anyone to adopt. Old pin files on disk are ignored, never read.

/// The repository's `Sources`, found from this file (Tests/CollieDaemonKitTests/<this>.swift).
private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources")

/// `file:line: text` of every Swift line in `Sources` holding one of `needles` outside a comment.
private func codeLines(containing needles: [String]) throws -> [String] {
    let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var hits: [String] = []
    for case let u as URL in files where u.pathExtension == "swift" {
        let text = try String(contentsOf: u, encoding: .utf8)
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            let code = line.range(of: " // ").map { String(line[..<$0.lowerBound]) } ?? String(line)
            if needles.contains(where: { code.contains($0) }) { hits.append("\(u.lastPathComponent):\(i + 1): \(trimmed)") }
        }
    }
    return hits
}

@Suite struct HarnessAdoptRemovedTests {
    @Test func adoptIsNotACommandAnywhere() {
        #expect(Commands.spec("harness.adopt") == nil)
        #expect(!Commands.all.contains { $0.name == "harness.adopt" })
        let mcp = MCPSchema.tools(shepherd: true).compactMap { t -> String? in
            if case .object(let o) = t, case .string(let n)? = o["name"] { n } else { nil }
        }
        #expect(!mcp.isEmpty && !mcp.contains { $0.contains("adopt") && $0.contains("harness") }, "\(mcp.filter { $0.contains("harness") })")
    }

    @Test func theCLIDoesNotKnowHarnessAdopt() {
        #expect(throws: (any Error).self) { try ArgvParser.parse(["harness", "adopt"]) }
        #expect((try? ArgvParser.parse(["harness", "explain", "ls"]))?.command == "harness.explain")
    }

    @Test func theRouterAnswersUnknownCommandEvenToTheAdmin() async throws {
        try await withDaemon { d, p in
            let r = try await send(p, Request(id: "a", token: d.adminToken, command: "harness.adopt", args: ["clear": .bool(true)]))
            #expect(!r.ok && r.error?.code == .invalidArgs, "\(r)")
            #expect(r.error?.message.contains("Unknown command 'harness.adopt'") == true, "\(r)")
            #expect(!FileManager.default.fileExists(atPath: p.root.appendingPathComponent("harness-pins").path))
        }
    }

    @Test func noPinSymbolOrFolderIsLeftInSources() throws {
        #expect(FileManager.default.fileExists(atPath: sources.appendingPathComponent("CollieDaemonKit/HarnessHead.swift").path),
                "Sources not found from #filePath: \(sources.path)")
        #expect(try codeLines(containing: ["HarnessPin", "harness-pins"]) == [])
    }

    @Test func noMessageSendsAnyoneToAdopt() throws {
        // hb1's warnings ("a harness do HEAD é mais frouxa ...", "peça `harness.adopt` ao dono") and the bait's "base adotada"
        #expect(try codeLines(containing: ["harness.adopt", "harness adopt", "mais frouxa", "base adotada", "adopted base"]) == [])
    }

    @Test func harnessInitSaysTheCommitIsWhatCounts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("har-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{ "version": 1, "gate": "true" }"#.utf8).write(to: root.appendingPathComponent("collie-work.json"))
        var outs: [String] = []
        let code = HarnessInitCLI.run(args: [:], cwd: root.path, env: [:], out: { outs.append($0) }, err: { Issue.record("\($0)") })
        let text = outs.joined(separator: "\n")
        #expect(code == 0, "\(text)")
        #expect(!text.contains("adopt") && !text.contains("hb1"), "\(text)")
        #expect(text.contains("a partir do commit") || text.contains("from that commit on"), "\(text)")
    }

    @Test func theHookSeesOnlyTheCommittedRead() {
        // `HarnessHook.Loaded` lost hb1's `.pinned`: a file's read or an unreadable one, nothing in between
        let c = ProjectWorkConfig()
        #expect(HarnessHook.Loaded.file(c).config == c)
        #expect(HarnessHook.Loaded.file(nil).config == nil && HarnessHook.Loaded.unreadable("x").config == nil)
    }
}
