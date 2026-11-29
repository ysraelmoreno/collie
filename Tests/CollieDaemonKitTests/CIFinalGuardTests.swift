import Testing
import Foundation

/// c9-4: the three tests left in the CI. `occupy` takes a port another shard already holds (1), the attributes test
/// adds only `.gitattributes` (2), the MCP tool list follows the product (3). Shape checks that read the fixed tests
/// by `#filePath`, so the next drift shows up here first.
@Suite struct CIFinalGuardTests {
    private static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static let root = dir.deletingLastPathComponent().deletingLastPathComponent()
    private static func text(_ file: String) throws -> String {
        try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
    }
    /// From `start` to the first `end` after it.
    private static func slice(_ t: String, _ start: String, _ end: String) throws -> String {
        let s = try #require(t.range(of: start), "\(start) not found")
        let rest = t[s.upperBound...]
        return String(rest[..<(rest.range(of: end)?.lowerBound ?? rest.endIndex)])
    }
    private static func git(_ args: [String]) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", root.path] + args
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0, "git \(args)")
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
    /// b29401df: the c9-4 spec commit, the base this task started from. The CI checkout is shallow (one commit), so the
    /// tests that diff against it run only when it exists (c10-1): disabled without the history, never green by mistake.
    static let base = "b29401df"
    /// `git cat-file -e <sha>^{commit}` exits 0: the condition of every test that diffs against a fixed commit.
    static func hasCommit(_ sha: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", root.path, "cat-file", "-e", "\(sha)^{commit}"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }  // no git to ask: the history is not there either
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    @Test func occupyToleratesAPortAlreadyTaken() throws {
        let f = try Self.slice(Self.text("FigcraftServerTests.swift"), "func occupy(", "\n}\n")
        #expect(f.contains("errno == EADDRINUSE") && f.contains("return -1"), "\(f)")
        #expect(f.contains("#expect(ok == 0 && listen(fd, 1) == 0)"), "any other error still records an issue")
        for file in ["FigcraftServerTests.swift", "DesignCommandTests.swift"] {
            let t = try Self.text(file)
            #expect(!t.contains("defer { close(held) }") && !t.contains("        close(held)"), "\(file) closes an invalid fd")
        }
        let s = try Self.slice(Self.text("DesignCommandTests.swift"), "func storedLinkFollowsServerPort(", "@Test")
        #expect(s.contains("(held < 0 || now != before)"), "the move stays asserted whenever the port was held")
    }

    @Test func attributesTestAddsOnlyTheAttributesFile() throws {
        let t = try Self.text("WorkLoopReviewTests.swift")
        let h = try Self.slice(t, "private func commitAttributes(", "\n}\n")
        #expect(h.contains(#"["add", ".gitattributes"]"#) && !h.contains(#""add", ".""#), "\(h)")
        let b = try Self.slice(t, "func reviewSnapshotIgnoresTheCommitsAttributes(", "@Test")
        #expect(b.contains("commitAttributes(") && !b.contains(#"commit(".gitattributes""#), "\(b)")
    }

    @Test func sharedCommitHelperUnchanged() throws {
        let h = try Self.slice(Self.text("PaddockManagerTests.swift"), "func commit(_ file: String", "\n}\n")
        #expect(h.contains(#"sh(["add", "."], dir)"#), "\(h)")
    }

    @Test(.enabled(if: CIFinalGuardTests.hasCommit(CIFinalGuardTests.base), "needs the git history (b29401df)"))
    func sharedCommitHelperUnchangedSinceBase() throws {
        #expect(try Self.git(["diff", "b29401df", "--", "Tests/CollieDaemonKitTests/PaddockManagerTests.swift"]).isEmpty)
    }

    @Test func mcpListIsUniqueAndWellFormed() throws {
        let t = try String(contentsOf: Self.root.appendingPathComponent("Tests/CollieIntegrationTests/MCPTests.swift"), encoding: .utf8)
        let list = try Self.slice(t, "static let coreTools: [String] = [", "]")
        let names = list.split(separator: "\"").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
        #expect(names.count > 50 && Set(names).count == names.count)
        #expect(names.allSatisfy { $0.range(of: #"^[a-z]+(_[a-z-]+)*$"#, options: .regularExpression) != nil }, "\(names)")
        // what the product gained since the list was last written (c9-4, run 46228510739)
        for n in ["device_flow", "device_run", "harness_check", "harness_explain", "work_plan_lint", "work_prd_show"] {
            #expect(names.contains(n), "\(n)")
        }
        // network_* and quadro_* follow reach (`COLLIE_NET`, a reached panel): never in the no-daemon list
        #expect(!names.contains("network_status") && !names.contains("quadro_board"), "\(names)")
    }

    @Test func sourcesUnchanged() throws {
        #expect(try Self.git(["diff", "--name-only", "HEAD", "--", "Sources"]).isEmpty)
    }

    @Test(.enabled(if: CIFinalGuardTests.hasCommit(CIFinalGuardTests.base), "needs the git history (b29401df)"))
    func sourcesUnchangedSinceBase() throws {
        #expect(try Self.git(["diff", "--name-only", "b29401df", "HEAD", "--", "Sources"]).isEmpty)
    }
}
