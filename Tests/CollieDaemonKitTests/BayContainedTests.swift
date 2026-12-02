import Testing
import Foundation
import CollieCore
import CollieClient
import CollieProtocol
@testable import CollieDaemonKit

/// A throwaway repository: `main` with one commit, the bay's branch cut from it (`base` its birth sha, as `bay new`).
private struct Repo {
    let dir: URL
    var base = ""
    let branch = "collie/bay/x"

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("bay-contained-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try run("init", "-q", "-b", "main")
        try commit("README")
        base = try run("rev-parse", "HEAD")
        try run("branch", branch)
    }

    @discardableResult func run(_ args: String...) throws -> String {
        guard let out = Self.git(Array(args), in: dir) else { throw ProtocolError(code: .internal, message: "git \(args) failed") }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit(_ file: String) throws {
        try "\(file)\n".write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try run("add", ".")
        try run("commit", "-qm", file)
    }
    /// `n` commits on the bay's branch, `main` back checked out.
    func bayCommits(_ n: Int, from k: Int = 0) throws {
        try run("checkout", "-q", branch)
        for i in k..<(k + n) { try commit("bay\(i).txt") }
        try run("checkout", "-q", "main")
    }
    var bay: Bay { Bay(name: "x", paddockId: UUID(), branch: branch, base: base, path: dir.path, createdAt: Date(timeIntervalSince1970: 1)) }
    var git: BayContained.Git { let d = dir; return { args in Self.git(args, in: d) } }
    func contained() async -> Bool { await BayContained.check(bay: bay, git: git) }
    func remove() { try? FileManager.default.removeItem(at: dir) }

    static func git(_ args: [String], in dir: URL) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
        p.environment = ["HOME": dir.path, "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

private func withRepo(_ body: (Repo) async throws -> Void) async throws {
    let r = try Repo()
    defer { r.remove() }
    try await body(r)
}

/// bl-4: a bay whose work is already in the base (computed, never stored).
@Suite struct BayContainedTests {
    @Test func mergedByMergeCommitIsContained() async throws {
        try await withRepo { r in
            try r.bayCommits(3)
            try r.commit("main-moved.txt")   // the base moved too: a real merge commit, never a fast-forward
            try r.run("merge", "-q", "--no-ff", "-m", "merge bay", r.branch)
            #expect(await r.contained())
        }
    }

    @Test func oneCommitPastTheBaseIsNotContained() async throws {
        try await withRepo { r in
            try r.bayCommits(3)
            try r.run("merge", "-q", "--no-ff", "-m", "merge bay", r.branch)
            try r.bayCommits(1, from: 3)
            #expect(await r.contained() == false)
        }
    }

    @Test func bayWithoutCommitsIsNotContained() async throws {
        try await withRepo { r in
            // the branch is the base itself (an ancestor, trivially): still the pre-check's `.empty`, never hidden
            #expect(await r.contained() == false)
            try r.commit("main-moved.txt")
            #expect(await r.contained() == false)
        }
    }

    @Test func fastForwardIsContained() async throws {
        try await withRepo { r in
            try r.bayCommits(2)
            try r.run("merge", "-q", "--ff-only", r.branch)
            #expect(await r.contained())
        }
    }

    /// A squash merge copies the bay's change in a new commit: the bay's own commits are not ancestors of the base, so it is
    /// not contained and no discard is offered (the owner still sees the bay; `bay drop` stays theirs to run).
    @Test func squashMergeIsNotContained() async throws {
        try await withRepo { r in
            try r.bayCommits(2)
            try r.run("merge", "-q", "--squash", r.branch)
            try r.run("commit", "-qm", "squash bay")
            #expect(await r.contained() == false)
        }
    }

    @Test func gitFailureIsFalse() async throws {
        try await withRepo { r in
            try r.bayCommits(1)
            try r.run("merge", "-q", "--ff-only", r.branch)
            try r.run("branch", "-D", r.branch)   // the bay's branch gone
            #expect(await r.contained() == false)
            var old = r.bay; old.base = ""          // a record without its birth sha
            #expect(await BayContained.check(bay: old, git: r.git) == false)
            #expect(await BayContained.check(bay: r.bay, git: { _ in nil }) == false)
        }
    }

    @Test func messageNamesTheBaseBranch() async throws {
        try await withRepo { r in
            #expect(await BayContained.baseName(git: r.git) == "main")
            #expect(await BayContained.baseName(git: { _ in nil }) == tr("a base", "the base"))
            let m = BayContained.message(bay: "x", base: "main")
            #expect(m.contains("'x'") && m.contains("main") && m.contains("bay drop"))
        }
    }

    /// No new persisted field: an old record decodes and writes back without `contained`.
    @Test func oldBayRecordRoundTrips() throws {
        let old = #"{"id":"\#(UUID().uuidString)","name":"generative-ui","paddockId":"\#(UUID().uuidString)","branch":"collie/bay/generative-ui","base":"abc","path":"/tmp/x","createdAt":1,"state":"bloqueado"}"#
        let a = try JSONDecoder().decode(Bay.self, from: Data(old.utf8))
        #expect(a.state == .bloqueado && a.name == "generative-ui")
        let back = try JSONEncoder().encode(a)
        #expect(!String(decoding: back, as: UTF8.self).contains("contained"))
        #expect(try JSONDecoder().decode(Bay.self, from: back) == a)
    }

    @Test func listRowCarriesContained() {
        let row: JSONValue = .object(["name": .string("x"), "state": .string("bloqueado"), "contained": .bool(true)])
        #expect(BayInfo(row)?.contained == true)
        #expect(BayInfo(.object(["name": .string("x")]))?.contained == false)   // an older daemon: absent is false
    }
}
