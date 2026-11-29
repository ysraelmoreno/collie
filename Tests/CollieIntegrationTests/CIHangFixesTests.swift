import Testing
import Foundation
import Darwin
@testable import CollieDaemonKit

private let pkg = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func source(_ rel: String) throws -> String { try String(contentsOf: pkg.appendingPathComponent(rel), encoding: .utf8) }

/// c11-1 (CI run 46241651829): a blocking `waitUntilExit` in a `defer`, the FakeHelper's accept loop outliving `stop()`,
/// and a daemon `git status` holding `index.lock` under a concurrent `git add`.
@Suite struct CIHangFixesTests {
    @Test func gitRunnerTurnsOptionalLocksOff() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-c111-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let git = dir.appendingPathComponent("git")   // named git: the env a real git would get
        try "#!/bin/sh\nprintf '%s' \"$GIT_OPTIONAL_LOCKS\"\n".write(to: git, atomically: true, encoding: .utf8)
        chmod(git.path, 0o755)
        let r = try await GitRunner.$testExecutable.withValue(git) { try await GitRunner.run(["status"], in: dir) }
        #expect(r.stdout == "0", "GIT_OPTIONAL_LOCKS=\(r.stdout)")
    }

    @Test func aDaemonStatusNeverLocksTheIndexUnderAConcurrentAdd() async throws {
        let dir = URL(fileURLWithPath: FileManager.default.temporaryDirectory.appendingPathComponent("collie-c111-\(UUID().uuidString.prefix(8))").path)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for a in [["init", "-b", "main"], ["config", "user.name", "T"], ["config", "user.email", "t@t"]] {
            #expect(try await GitRunner.run(a, in: dir).status == 0)
        }
        for i in 0..<200 { try "\(i)\n".write(to: dir.appendingPathComponent("f\(i).txt"), atomically: true, encoding: .utf8) }
        #expect(try await GitRunner.run(["add", "."], in: dir).status == 0)
        for round in 0..<10 {
            // new content, same index stat: a status would refresh (and lock) the index were the lock not optional-off
            for i in 0..<200 { try "\(i) \(round)\n".write(to: dir.appendingPathComponent("f\(i).txt"), atomically: true, encoding: .utf8) }
            async let st = GitRunner.run(["status", "--porcelain"], in: dir)
            async let add = GitRunner.run(["add", "."], in: dir)
            let (s, a) = try await (st, add)
            #expect(s.status == 0, "status: \(s.stderr)")
            #expect(a.status == 0, "add (round \(round)): \(a.stderr)")
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git/index.lock").path))
    }

    /// Every `defer { … }` block in Tests/: none waits with `waitUntilExit()` (the run loop of `run()`'s thread).
    @Test func noDeferWaitsUntilExit() throws {
        let tests = pkg.appendingPathComponent("Tests")
        let needle = "waitUntil" + "Exit()"
        var hits: [String] = []
        for case let f as URL in FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)! where f.pathExtension == "swift" && f.lastPathComponent != "CIHangFixesTests.swift" {
            let text = try String(contentsOf: f, encoding: .utf8)
            let lines = text.components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                guard let r = line.range(of: "defer {") else { continue }
                var depth = 0, body = "", j = i, rest = String(line[r.lowerBound...])
                scan: while j < lines.count {
                    for ch in rest {
                        body.append(ch)
                        if ch == "{" { depth += 1 } else if ch == "}" { depth -= 1; if depth == 0 { break scan } }
                    }
                    j += 1; rest = j < lines.count ? "\n" + lines[j] : ""
                }
                if body.contains(needle) { hits.append("\(f.path.replacingOccurrences(of: pkg.path + "/", with: "")):\(i + 1)") }
            }
        }
        #expect(hits.isEmpty, "defer with \(needle): \(hits)")
    }

    @Test func theFakeHelperAcceptLoopEndsOnceStopped() throws {
        let s = try source("Tests/CollieDaemonKitTests/DeviceHelperTests.swift")
        #expect(s.contains("private var stopped = false"))
        #expect(s.contains("&& !isStopped { continue }"), "the loop continues on ECONNABORTED only when not stopped")
        #expect(s.contains("lock.withLock { stopped = true }") && s.contains("shutdown(lfd, SHUT_RDWR); close(lfd)"))
    }

    @Test func theShHelperRetriesOnIndexLock() throws {
        let s = try source("Tests/CollieDaemonKitTests/PaddockManagerTests.swift")
        #expect(s.contains("for _ in 0..<20 where r.status == 128 && r.stderr.contains(\"index.lock\")"))
    }

    @Test(.timeLimit(.minutes(1))) func reapSigkillsAChildThatIgnoresSigterm() throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "trap '' TERM; echo ready; exec sleep 30"]
        let o = Pipe(); p.standardOutput = o
        try p.run()
        _ = o.fileHandleForReading.availableData   // the trap is set
        let pid = p.processIdentifier, t0 = ContinuousClock.now
        reap(p, grace: .seconds(1))
        #expect(ContinuousClock.now - t0 < .seconds(5))
        #expect(kill(pid, 0) != 0, "still alive")
    }
}
