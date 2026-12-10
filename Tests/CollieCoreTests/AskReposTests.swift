import Foundation
import Testing
import CollieCore

struct AskReposTests {
    /// base/{live-show/.git, live-show/react/.git, live-show/api/.git, live-show/.hidden/.git, other/.git, plain/}
    static func tree() throws -> String {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("askrepos-\(UUID().uuidString)")
            .standardizedFileURL.path
        for d in ["live-show/.git", "live-show/react/.git", "live-show/api/.git", "live-show/.hidden/.git",
                  "other/.git", "plain"] {
            try fm.createDirectory(atPath: "\(base)/\(d)", withIntermediateDirectories: true)
        }
        return base
    }

    @Test func rootChildrenAndSiblings() throws {
        let b = try Self.tree(); defer { try? FileManager.default.removeItem(atPath: b) }
        // root first, then git children (no .hidden), then git siblings (no plain)
        #expect(AskRepos.candidates(roots: ["\(b)/live-show"]) ==
            ["\(b)/live-show", "\(b)/live-show/api", "\(b)/live-show/react", "\(b)/other"])
    }

    @Test func aNestedChildRootSeesItsSiblings() throws {
        let b = try Self.tree(); defer { try? FileManager.default.removeItem(atPath: b) }
        let got = AskRepos.candidates(roots: ["\(b)/live-show/react"])
        #expect(got == ["\(b)/live-show/react", "\(b)/live-show/api"])
        #expect(!got.contains("\(b)/live-show/.hidden"))
    }

    @Test func noDuplicatesAndLimit() throws {
        let b = try Self.tree(); defer { try? FileManager.default.removeItem(atPath: b) }
        let all = AskRepos.candidates(roots: ["\(b)/live-show", "\(b)/live-show/react", "\(b)/other/"])
        #expect(all == ["\(b)/live-show", "\(b)/live-show/api", "\(b)/live-show/react", "\(b)/other"])
        #expect(AskRepos.candidates(roots: ["\(b)/live-show"], limit: 2) == ["\(b)/live-show", "\(b)/live-show/api"])
    }

    @Test func pathsWrittenInTheRequest() {
        #expect(AskRepos.paths(in: "repos em /a/live-show/. um para `~/b/react`, outro (/c/api); x/y não, / não") ==
            ["/a/live-show/", "~/b/react", "/c/api"])
    }

    @Test func missingRootIsIgnored() throws {
        let b = try Self.tree(); defer { try? FileManager.default.removeItem(atPath: b) }
        #expect(AskRepos.candidates(roots: ["\(b)/nope", "\(b)/other"]) == ["\(b)/other", "\(b)/live-show"])
        #expect(AskRepos.candidates(roots: ["\(b)/live-show/nope"]).isEmpty)
    }
}
