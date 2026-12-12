import Testing
import Foundation
import CryptoKit
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Acceptance of task d1 (docs/superpowers/specs/dense-embedding/d1-model-store.md), written before it, through the
/// daemon's commands only (`memory.engine dense ...`). The loop's tasks must make these pass and must not edit this file.
private struct Rig {
    var d: Daemon, p: Paths

    func dense(_ op: String, _ args: [String: JSONValue] = [:]) async throws -> [String: JSONValue] {
        var a = args; a["action"] = .string("dense"); a["op"] = .string(op)
        let r = try await send(p, Request(id: "d", token: d.adminToken, command: "memory.engine", args: a), timeoutSeconds: 60)
        guard r.ok, case .object(let o)? = r.result else { throw ProtocolError(code: .internal, message: "\(op): \(r.error?.message ?? "no object")") }
        return o
    }


    /// Proof that the install path works at all, so a refusal below means something: a good archive installs, then goes away.
    func installAndRemoveAControl() async throws {
        let c = try Fixture(); defer { c.cleanup() }
        let a = try c.archive()
        let r = try await dense("install", ["from": .string(a.url.path), "sha256": .string(a.sha)])
        #expect(r["installed"] == .bool(true), "control install failed: \(r)")
        _ = try await dense("remove")
    }

    /// One boolean of a reply.
    func flag(_ op: String, _ key: String, _ args: [String: JSONValue] = [:]) async throws -> Bool? {
        if case .bool(let b)? = try await dense(op, args)[key] { return b }
        return nil
    }

    /// The reply's error text, nil when the command worked.
    func denseError(_ op: String, _ args: [String: JSONValue] = [:]) async throws -> String? {
        var a = args; a["action"] = .string("dense"); a["op"] = .string(op)
        let r = try await send(p, Request(id: "d", token: d.adminToken, command: "memory.engine", args: a), timeoutSeconds: 60)
        return r.ok ? nil : (r.error?.message ?? "error")
    }

    /// Files under `<root>/models` (relative), to see that a refused install leaves nothing behind.
    func modelFiles() -> [String] {
        // Resolve links on both sides: the enumerator reports /private/var/... for a /var/... base.
        let base = p.root.appendingPathComponent("models").resolvingSymlinksInPath()
        let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
        return (e?.compactMap { ($0 as? URL)?.resolvingSymlinksInPath().path.replacingOccurrences(of: base.path + "/", with: "") } ?? []).sorted()
    }
}

private func withDenseRig(_ body: (Rig) async throws -> Void) async throws {
    try await withDaemon { d, p in try await body(Rig(d: d, p: p)) }
}

private func bool(_ v: JSONValue?) -> Bool? { if case .bool(let b)? = v { b } else { nil } }
private func string(_ v: JSONValue?) -> String? { if case .string(let s)? = v { s } else { nil } }

/// An archive in the layout of spec d1 §Archive: `model.mlpackage/`, `tokenizer/tokenizer.json`, `tokenizer/config.json`.
private struct Fixture {
    var dir: URL
    init(files: [String: String] = ["model.mlpackage/Manifest.json": "{}", "model.mlpackage/Data/weights.bin": "w",
                                   "tokenizer/tokenizer.json": "{}", "tokenizer/config.json": "{}", "LICENSE": "Apache-2.0"]) throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dense-fixture-\(UUID().uuidString)")
        for (name, text) in files {
            let url = dir.appendingPathComponent("tree").appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
    var tree: URL { dir.appendingPathComponent("tree") }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }

    /// `tar -czf archive.tgz -C tree <members>`; `extra` goes before the members (e.g. `-P`).
    func archive(_ members: [String] = ["."], extra: [String] = [], from: URL? = nil) throws -> (url: URL, sha: String) {
        let out = dir.appendingPathComponent("a-\(UUID().uuidString).tgz")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-czf", out.path] + extra + ["-C", (from ?? tree).path] + members
        p.environment = ["COPYFILE_DISABLE": "1"]
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0, "tar failed")
        let sha = SHA256.hash(data: try Data(contentsOf: out)).map { String(format: "%02x", $0) }.joined()
        return (out, sha)
    }
}

@Suite(.serialized) struct DenseModelStoreTests {
    @Test func statusStartsAbsentAndOff() async throws {
        try await withDenseRig { rig in
            let s = try await rig.dense("status")
            #expect(bool(s["installed"]) == false && bool(s["enabled"]) == false, "\(s)")
            #expect(string(s["state"]) == "absent" && !(string(s["model"]) ?? "").isEmpty, "\(s)")
        }
    }

    @Test func installFromAnArchiveWithTheRightShaInstalls() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let a = try f.archive()
        try await withDenseRig { rig in
            let r = try await rig.dense("install", ["from": .string(a.url.path), "sha256": .string(a.sha)])
            #expect(bool(r["installed"]) == true, "\(r)")
            let s = try await rig.dense("status")
            #expect(bool(s["installed"]) == true && string(s["state"]) == "installed", "\(s)")
            let files = rig.modelFiles()
            #expect(files.contains { $0.hasSuffix("model.mlpackage/Manifest.json") } && files.contains { $0.hasSuffix("tokenizer/tokenizer.json") }, "\(files)")
            #expect(files.allSatisfy { $0 == "dense" || $0.hasPrefix("dense/") }, "\(files)")
        }
    }

    @Test func aWrongShaInstallsNothing() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let a = try f.archive()
        try await withDenseRig { rig in
            let bad = String(repeating: "0", count: 64)
            let r1 = try await rig.denseError("install", ["from": .string(a.url.path), "sha256": .string(bad)])
            #expect(r1 != nil)
            let r2 = try await rig.flag("status", "installed")
            #expect(r2 == false)
            #expect(rig.modelFiles().isEmpty, "\(rig.modelFiles())")
        }
    }

    @Test func anArchiveMissingTheTokenizerIsRefused() async throws {
        let f = try Fixture(files: ["model.mlpackage/Manifest.json": "{}"]); defer { f.cleanup() }
        let a = try f.archive()
        try await withDenseRig { rig in
            let r3 = try await rig.denseError("install", ["from": .string(a.url.path), "sha256": .string(a.sha)])
            #expect(r3 != nil)
            let r4 = try await rig.flag("status", "installed")
            #expect(r4 == false)
            #expect(rig.modelFiles().isEmpty, "\(rig.modelFiles())")
        }
    }

    @Test func aSymlinkInTheArchiveIsRefused() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try FileManager.default.createSymbolicLink(at: f.tree.appendingPathComponent("tokenizer/evil"), withDestinationURL: URL(fileURLWithPath: "/etc"))
        let a = try f.archive()
        try await withDenseRig { rig in
            try await rig.installAndRemoveAControl()
            let r5 = try await rig.denseError("install", ["from": .string(a.url.path), "sha256": .string(a.sha)])
            #expect(r5 != nil)
            #expect(rig.modelFiles().isEmpty, "\(rig.modelFiles())")
        }
    }

    @Test func anAbsolutePathInTheArchiveIsRefusedAndWritesNothingOutside() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let outside = f.dir.appendingPathComponent("outside"), marker = outside.appendingPathComponent("planted.txt")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "x".write(to: marker, atomically: true, encoding: .utf8)
        let a = try f.archive([marker.path], extra: ["-P"], from: f.dir)
        try FileManager.default.removeItem(at: marker)
        try await withDenseRig { rig in
            try await rig.installAndRemoveAControl()
            let r6 = try await rig.denseError("install", ["from": .string(a.url.path), "sha256": .string(a.sha)])
            #expect(r6 != nil)
            #expect(!FileManager.default.fileExists(atPath: marker.path), "an absolute entry was extracted where it said")
            #expect(rig.modelFiles().isEmpty, "\(rig.modelFiles())")
        }
    }

    @Test func enableNeedsAnInstalledModelAndSticks() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let a = try f.archive()
        try await withDenseRig { rig in
            let r7 = try await rig.denseError("enable", ["value": .string("on")])
            #expect(r7 != nil)
            let r8 = try await rig.flag("status", "enabled")
            #expect(r8 == false)
            _ = try await rig.dense("install", ["from": .string(a.url.path), "sha256": .string(a.sha)])
            let r9 = try await rig.flag("enable", "enabled", ["value": .string("on")])
            #expect(r9 == true)
            let r10 = try await rig.flag("status", "enabled")
            #expect(r10 == true)
            let r11 = try await rig.flag("enable", "enabled", ["value": .string("off")])
            #expect(r11 == false)
            let r12 = try await rig.denseError("enable", ["value": .string("maybe")])
            #expect(r12 != nil)
        }
    }

    @Test func removeDeletesTheModelAndTurnsItOff() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let a = try f.archive()
        try await withDenseRig { rig in
            _ = try await rig.dense("install", ["from": .string(a.url.path), "sha256": .string(a.sha)])
            _ = try await rig.dense("enable", ["value": .string("on")])
            _ = try await rig.dense("remove")
            let s = try await rig.dense("status")
            #expect(bool(s["installed"]) == false && bool(s["enabled"]) == false && string(s["state"]) == "absent", "\(s)")
            #expect(rig.modelFiles().isEmpty, "\(rig.modelFiles())")
        }
    }

    @Test func aFailedSecondInstallKeepsTheFirstWorking() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let good = try f.archive()
        try await withDenseRig { rig in
            _ = try await rig.dense("install", ["from": .string(good.url.path), "sha256": .string(good.sha)])
            let before = rig.modelFiles()
            let r13 = try await rig.denseError("install", ["from": .string(good.url.path), "sha256": .string(String(repeating: "f", count: 64))])
            #expect(r13 != nil)
            let r14 = try await rig.flag("status", "installed")
            #expect(r14 == true)
            #expect(rig.modelFiles() == before, "\(rig.modelFiles()) vs \(before)")
        }
    }

    @Test func installFromAMissingFileOrWithNothingToInstallIsAnError() async throws {
        try await withDenseRig { rig in
            try await rig.installAndRemoveAControl()
            let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).tgz").path
            let r15 = try await rig.denseError("install", ["from": .string(missing), "sha256": .string(String(repeating: "a", count: 64))])
            #expect(r15 != nil)
            let r16 = try await rig.denseError("install")
            #expect(r16 != nil)   // neither `from` nor a published download: nothing to install
            #expect(rig.modelFiles().isEmpty)
        }
    }
}
