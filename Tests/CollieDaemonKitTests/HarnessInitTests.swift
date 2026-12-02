import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func applied(_ preset: String, _ file: String?) throws -> Data {
    try HarnessPreset.apply(preset: preset, to: file.map { Data($0.utf8) }).get()
}
private func harness(_ data: Data) throws -> HarnessConfig {
    try #require(try ProjectWorkConfig.parse(data).get().config.harness)
}
private func refusal(_ preset: String, _ file: String?) -> HarnessPreset.Refusal? {
    if case .failure(let r) = HarnessPreset.apply(preset: preset, to: file.map { Data($0.utf8) }) { r } else { nil }
}
private func tempRoot() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("hinit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: u.appendingPathComponent(".git"), withIntermediateDirectories: true)
    return u
}

@Suite struct HarnessInitTests {
    let base = "{\"version\":1,\"gate\":\"x\"}"

    // MARK: presets

    @Test func minimoHasThreeBlockDeniesAndTwoProtects() throws {
        let h = try harness(try applied("minimo", base))
        #expect(h.deny.map(\.match) == ["git push*", "*--no-verify*", "rm -rf*"])
        #expect(h.deny.allSatisfy { $0.mode == .block && $0.message != nil })
        #expect(h.protect == ["collie-work.json", "scripts/ci/**"] && h.protectMode == .block)
        #expect(h.commit == nil && h.turnEnd == nil && h.requireBefore.isEmpty)
    }

    @Test func estritoAddsCommitGateAndRequireBefore() throws {
        let h = try harness(try applied("estrito", base))
        #expect(h.commit == .init(run: "gate", mode: .block))
        #expect(h.requireBefore == [.init(match: "git push*", check: "gate")])
        #expect(h.deny.count == 3 && h.deny.allSatisfy { $0.mode == .block })
        #expect(h.turnEnd == nil)   // no areas in the file: no turnEnd
        let withAreas = try harness(try applied("estrito", "{\"version\":1,\"gate\":\"x\",\"areas\":{\"core\":\"swift test\"}}"))
        #expect(withAreas.turnEnd == .init(run: "areas", mode: .ask))
    }

    @Test func semgrepCommitsThroughSemgrep() throws {
        let h = try harness(try applied("semgrep", base))
        #expect(h.commit?.run == "semgrep --error" && h.commit?.mode == .block)
        #expect(h.deny.count == 3 && h.protect.count == 2)
    }

    @Test func jsonIsSortedTwoSpacesWithoutVersion() throws {
        for n in HarnessPreset.names {
            let t = try #require(HarnessPreset.json(n))
            #expect(!t.contains("\"version\"") && t.contains("\n  \"guardrails\""))
        }
        #expect(HarnessPreset.json("nada") == nil)
    }

    // MARK: insertion

    @Test func theOldTextStaysIntactOutsideTheInsertion() throws {
        let old = "{\n    \"version\": 1,\n    \"gate\":   \"swift build\"\n}\n"
        let new = String(decoding: try applied("minimo", old), as: UTF8.self)
        let cut = try #require(new.range(of: ",\n  \"harness\": "))
        #expect(String(new[..<cut.lowerBound]) == "{\n    \"version\": 1,\n    \"gate\":   \"swift build\"")
        #expect(new.hasSuffix("\n}\n"))
    }

    @Test func anEmptyObjectAndAFileWithAreasWork() throws {
        #expect(try harness(try applied("minimo", "{}")).deny.count == 3)
        let r = try ProjectWorkConfig.parse(try applied("minimo", "{\"areas\":{\"core\":\"swift test\"}}")).get().config
        #expect(r.areas == ["core": "swift test"] && r.harness?.protect.count == 2)
    }

    @Test func noFileBecomesVersionAndHarness() throws {
        let d = try applied("minimo", nil)
        let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
        #expect(Set(o.keys) == ["version", "harness"] && (o["version"] as? Int) == 1)
        #expect(try harness(d).deny.count == 3)
    }

    // MARK: refusals

    @Test func anExistingHarnessIsRefusedEvenEmpty() {
        #expect(refusal("minimo", "{\"harness\":{}}") == .exists)
        #expect(refusal("semgrep", "{\"version\":1,\"harness\":{\"precheck\":\"x\"}}") == .exists)
    }

    @Test func estritoWithoutGateNeedsGate() {
        #expect(refusal("estrito", "{\"version\":1}") == .needsGate)
        #expect(refusal("estrito", nil) == .needsGate)
    }

    @Test func anUnknownPresetListsTheNames() throws {
        let r = try #require(refusal("frouxo", base))
        #expect(r == .unknownPreset("frouxo"))
        #expect(HarnessPreset.names.allSatisfy { r.message.contains($0) })
    }

    @Test func badFilesAreRefused() {
        if case .invalid = refusal("minimo", "{nope") {} else { Issue.record("invalid JSON") }
        if case .invalid = refusal("minimo", "[1,2]") {} else { Issue.record("not an object") }
        if case .invalid = refusal("minimo", "{\"version\":2}") {} else { Issue.record("unsupported version") }
        let big = "{\"gate\":\"x\",\"pad\":\"" + String(repeating: "a", count: ProjectWorkConfig.maxBytes) + "\"}"
        if case .tooLarge = refusal("minimo", big) {} else { Issue.record("too large") }
        // just under the limit before, over it after the insertion
        let near = "{\"pad\":\"" + String(repeating: "a", count: ProjectWorkConfig.maxBytes - 20) + "\"}"
        if case .tooLarge = refusal("minimo", near) {} else { Issue.record("too large after") }
    }

    // MARK: the matcher with the preset

    @Test func theMatcherBlocksWhatThePresetDenies() throws {
        let h = try harness(try applied("minimo", base))
        func verdict(_ c: String) -> HarnessVerdict { HarnessMatcher.evaluate(command: c, config: h, checkPassed: { _ in true }) }
        for c in ["git push origin main", "git commit --no-verify -m x", "rm -rf build"] {
            if case .block = verdict(c) {} else { Issue.record("\(c): \(verdict(c))") }
        }
        #expect(verdict("git status") == .allow)
        #expect(HarnessMatcher.protects(path: "scripts/ci/lint.sh", config: h) != nil)
        if case .block = verdict("echo x > scripts/ci/lint.sh") {} else { Issue.record("write to scripts/ci: \(verdict("echo x > scripts/ci/lint.sh"))") }
    }

    // MARK: the CLI

    @Test func insideACollieTerminalNothingIsReadOrWritten() {
        var touched = false, errs: [String] = []
        for env in [["COLLIE_TERMINAL_ID": "t"], ["COLLIE_TOKEN": "k"]] {
            let code = HarnessInitCLI.run(args: [:], cwd: "/", env: env,
                                          read: { _ in touched = true; return nil }, write: { _, _ in touched = true },
                                          out: { _ in }, err: { errs.append($0) })
            #expect(code == 1)
        }
        #expect(!touched && errs.count == 2 && errs.allSatisfy { $0.contains("dono") || $0.contains("owner") })
    }

    @Test func outsideItWritesAndTheFileReadsBack() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("collie-work.json")
        try Data(base.utf8).write(to: file)
        var outs: [String] = []
        let code = HarnessInitCLI.run(args: ["preset": .string("estrito")], cwd: root.path, env: [:], out: { outs.append($0) }, err: { Issue.record("\($0)") })
        #expect(code == 0 && outs.joined().contains("a partir do commit") && !outs.joined().contains("adopt"))
        let h = try harness(try Data(contentsOf: file))
        #expect(h.commit?.run == "gate")
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".tmp") }
        #expect(left.isEmpty)
        // a second run: the harness exists, the file stays byte for byte
        let before = try Data(contentsOf: file)
        #expect(HarnessInitCLI.run(args: [:], cwd: root.path, env: [:], out: { _ in }, err: { _ in }) == 1)
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func printWritesNothingAndASubfolderFindsTheRoot() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = root.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        var outs: [String] = []
        let code = HarnessInitCLI.run(args: ["print": .bool(true)], cwd: sub.path, env: [:], out: { outs.append($0) }, err: { Issue.record("\($0)") })
        #expect(code == 0 && outs.joined().contains("\"harness\""))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("collie-work.json").path))
    }

    @Test func aSymlinkInPlaceOfTheFileIsRefused() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("real.json")
        try Data(base.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("collie-work.json"), withDestinationURL: target)
        var errs: [String] = []
        #expect(HarnessInitCLI.run(args: [:], cwd: root.path, env: [:], out: { _ in }, err: { errs.append($0) }) == 1)
        let kept = try Data(contentsOf: target)
        #expect(errs.count == 1 && kept == Data(base.utf8))
        #expect(throws: BaselineWriter.Failure.self) { try HarnessInitCLI.writeFile(Data("{}".utf8), root: root) }
    }

    @Test func theArgvParsesToHarnessInit() throws {
        let r = try ArgvParser.parse(["harness", "init", "--preset", "semgrep", "--print"])
        #expect(r.command == "harness.init" && r.args["preset"] == .string("semgrep") && r.args["print"] == .bool(true))
    }

    // MARK: the daemon

    @Test func theRouterRefusesItAndMCPNeverSeesIt() async throws {
        #expect(Commands.spec("harness.init")?.exposedToMCP == false)
        #expect(!"\(MCPSchema.tools(shepherd: true))".contains("harness_init"))
        try await withDaemon { d, p in
            let r = try await send(p, Request(id: "i", token: d.adminToken, command: "harness.init", args: [:]))
            #expect(!r.ok && r.error?.code == .unauthorized, "\(r)")
        }
    }
}
