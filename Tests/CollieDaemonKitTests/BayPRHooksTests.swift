import Testing
import Foundation
@testable import CollieDaemonKit

/// f6-1: the hooks dir the owner's push may run (spec bays-6/f6-1). The push integration sits in BayPRCommandsTests.swift
/// (an extension of this suite, next to its private repository rig).
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayPRHooksTests {
    /// A repo-like tree: `<root>/repo/.git/hooks` and the working tree `<root>/repo`.
    final class Tree {
        let root: URL, common: URL, work: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("prhooks-\(UUID().uuidString.prefix(8))")
            work = root.appendingPathComponent("repo"); common = work.appendingPathComponent(".git")
            for d in ["hooks", "hooks-evil", "hooks2", "x"] {
                try FileManager.default.createDirectory(at: common.appendingPathComponent(d), withIntermediateDirectories: true)
            }
            try FileManager.default.createDirectory(at: work.appendingPathComponent(".husky"), withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }
        func c(_ p: String) -> String { common.appendingPathComponent(p).path }
    }

    @Test func commonHooksIsTrusted() throws {
        let t = try Tree()
        #expect(BayPRHooks.trusted(hooksDir: t.c("hooks"), commonDir: t.common.path))
    }
    @Test func huskyInTheWorkingTreeIsNot() throws {
        let t = try Tree()
        #expect(!BayPRHooks.trusted(hooksDir: t.work.appendingPathComponent(".husky").path, commonDir: t.common.path))
    }
    @Test func textPrefixIsNotEnough() throws {
        let t = try Tree()
        #expect(!BayPRHooks.trusted(hooksDir: t.c("hooks-evil"), commonDir: t.common.path))
    }
    @Test func siblingIsNot() throws {
        let t = try Tree()
        #expect(!BayPRHooks.trusted(hooksDir: t.c("hooks2"), commonDir: t.common.path))
    }
    @Test func dotDotOutOfHooksIsNot() throws {
        let t = try Tree()
        #expect(!BayPRHooks.trusted(hooksDir: t.c("hooks") + "/../x", commonDir: t.common.path))
    }
    @Test func hooksSymlinkToTheWorkingTreeIsNot() throws {
        let t = try Tree()
        let hooks = t.common.appendingPathComponent("hooks")
        try FileManager.default.removeItem(at: hooks)
        try FileManager.default.createSymbolicLink(at: hooks, withDestinationURL: t.work.appendingPathComponent(".husky"))
        #expect(!BayPRHooks.trusted(hooksDir: hooks.path, commonDir: t.common.path))
    }
    @Test func emptyOrMissingIsNot() throws {
        let t = try Tree()
        #expect(!BayPRHooks.trusted(hooksDir: "", commonDir: t.common.path))
        #expect(!BayPRHooks.trusted(hooksDir: t.c("hooks"), commonDir: ""))
        #expect(!BayPRHooks.trusted(hooksDir: t.c("nope"), commonDir: t.common.path))
    }
    @Test func trailingSlashOnCommonIsTrusted() throws {
        let t = try Tree()
        #expect(BayPRHooks.trusted(hooksDir: t.c("hooks"), commonDir: t.common.path + "/"))
        #expect(BayPRHooks.trusted(hooksDir: t.c("hooks") + "/", commonDir: t.common.path + "//"))
    }
    @Test func hooksIgnoredTextInBothLanguages() throws {
        let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/CollieDaemonKit/BayPRCommands.swift").standardizedFileURL, encoding: .utf8)
        #expect(src.contains("ficam fora do .git e não foram executados; rode-os você no terminal"))
        #expect(src.contains("sit outside .git and were not run; run them yourself in the terminal"))
    }
}
