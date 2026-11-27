import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private typealias V = FactoryVerification
private typealias D = FactoryDoctor

private func cfg(_ json: String) throws -> ProjectWorkConfig {
    switch ProjectWorkConfig.parse(Data(json.utf8)) {
    case .success(let ok): return ok.config
    case .failure(let e): Issue.record("\(e.message)"); throw e
    }
}
private func profile(_ json: String) throws -> Result<FactoryProfile, FactoryProfile.ProfileError> {
    FactoryProfile.parse(try JSONSerialization.jsonObject(with: Data(json.utf8)))
}
private func layer(_ r: D.Report, _ l: D.Layer) -> D.LayerScore { r.layers.first { $0.layer == l }! }
private func run(_ area: String, _ command: String, passed: Bool = true) -> V.Run {
    V.Run(area: area, command: command, passed: passed, exitCode: passed ? 0 : 1, date: "2026-11-27T10:00:00Z", seconds: 3)
}
private func parseError(_ json: String) -> String? {
    if case .failure(let e) = V.parse(Data(json.utf8)) { return e.message }
    return nil
}
/// A folder the test removes at the end (with `.git`, so it is its own project root).
private func project(_ body: (URL) async throws -> Void) async throws {
    let dir = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory)).appendingPathComponent("fver-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await body(dir)
}
private let twoScenarios = """
{"areas": {"api": "swift test", "web-ui": "npm test"},
 "factory": {"version": 1, "verification": {"scenarios": [{"area": "api", "command": "scripts/api.sh"}, {"area": "web-ui", "command": "scripts/web.sh", "timeout": 30}]}}}
"""
/// A fake clock: each call moves 2 s on.
private final class Clock: @unchecked Sendable {
    var t = Date(timeIntervalSince1970: 1_795_000_000)
    func now() -> Date { defer { t += 2 }; return t }
}
private final class Calls: @unchecked Sendable { var list: [String] = [] }

@Suite struct FactoryVerificationTests {
    // MARK: the profile

    @Test func scenarioTimeoutParses() throws {
        func scen(_ extra: String) -> String { #"{"version": 1, "verification": {"scenarios": [{"area": "api", "command": "x"\#(extra)}]}}"# }
        guard case .success(let p) = try profile(scen(#", "timeout": 30"#)) else { Issue.record("timeout 30"); return }
        #expect(p.scenarios == [FactoryProfile.Scenario(area: "api", command: "x", timeout: 30)])
        guard case .success(let d) = try profile(scen("")) else { Issue.record("no timeout"); return }
        #expect(d.scenarios[0].timeout == 120)
        for bad in ["0", "601"] {
            guard case .failure(let e) = try profile(scen(#", "timeout": \#(bad)"#)) else { Issue.record("\(bad)"); continue }
            #expect(e.message.contains("factory.verification.scenarios[0].timeout") && e.message.contains("1 a 600"), "\(e.message)")
        }
    }

    // MARK: the results file

    @Test func resultsRoundTripByteForByte() throws {
        let r = V.Results(runs: [run("api", "scripts/api.sh"), run("web-ui", "scripts/web.sh", passed: false)])
        let text = r.render()
        #expect(text.hasSuffix("}\n"))
        guard case .success(let back) = V.parse(Data(text.utf8)) else { Issue.record("parse"); return }
        #expect(back == r && back.render() == text)
    }

    @Test func resultsRefusedWithThePath() {
        let ok = #"{"area": "api", "command": "x", "passed": true, "exitCode": 0, "date": "d", "seconds": 1"#
        #expect(parseError(#"{"version": 1, "runs": [\#(ok), "extra": 1}]}"#)?.contains("runs[0].extra") == true)
        #expect(parseError(#"{"version": 2, "runs": []}"#)?.contains("version") == true)
        let notBool = ok.replacingOccurrences(of: #""passed": true"#, with: #""passed": 1"#)
        #expect(parseError(#"{"version": 1, "runs": [\#(notBool)}]}"#)?.contains("runs[0].passed") == true)
        let long = ok.replacingOccurrences(of: #""command": "x""#, with: #""command": ""# + String(repeating: "a", count: 1001) + #"""#)
        #expect(parseError(#"{"version": 1, "runs": [\#(long)}]}"#)?.contains("runs[0].command") == true)
        #expect(parseError(#"{"version": 1, "runs": [\#(ok)}]}"#) == nil)
    }

    @Test func stateOfAScenario() {
        let r = V.Results(runs: [run("api", "a.sh"), run("web", "w.sh", passed: false), run("cli", "old.sh")])
        #expect(V.state(of: .init(area: "api", command: "a.sh"), in: r) == .passed)
        #expect(V.state(of: .init(area: "web", command: "w.sh"), in: r) == .failed)
        #expect(V.state(of: .init(area: "cli", command: "new.sh"), in: r) == .stale)
        #expect(V.state(of: .init(area: "db", command: "d.sh"), in: r) == .never)
        #expect(V.state(of: .init(area: "api", command: "a.sh"), in: nil) == .never)
    }

    // MARK: the doctor

    @Test func doctorWithoutScenariosIsAsBefore() throws {
        let c = try cfg(#"{"factory": {"version": 1}}"#)
        let r = D.score(D.Snapshot(config: c, verification: V.Results(runs: [run("api", "x")])))
        #expect(layer(r, .verification).score == 0 && layer(r, .verification) == layer(D.score(D.Snapshot(config: c)), .verification))
    }

    @Test func doctorScenariosNeverRunScore2() throws {
        let c = try cfg(#"{"factory": {"version": 1, "verification": {"scenarios": [{"area": "api", "command": "a.sh"}, {"area": "cli", "command": "c.sh"}]}}}"#)
        let v = layer(D.score(D.Snapshot(config: c)), .verification)
        #expect(v.score == 2 && v.evidence.contains("cenário api nunca executado") && v.nextAction.contains { $0.contains("collie factory verify") })
        let stale = layer(D.score(D.Snapshot(config: c, verification: V.Results(runs: [run("api", "a.sh"), run("cli", "old.sh")]))), .verification)
        #expect(stale.score == 2 && stale.evidence.contains("cenário cli mudou depois da última execução"))
    }

    @Test func doctorFailedScenarioScore1() throws {
        let c = try cfg(#"{"factory": {"version": 1, "verification": {"scenarios": [{"area": "api", "command": "a.sh"}, {"area": "cli", "command": "c.sh"}]}}}"#)
        let v = layer(D.score(D.Snapshot(config: c, verification: V.Results(runs: [run("api", "a.sh", passed: false), run("cli", "c.sh")]))), .verification)
        #expect(v.score == 1 && v.evidence.contains("cenário api falhou na última execução"))
    }

    @Test func doctorAllPassedScore3Or2WithBareUI() throws {
        let c = try cfg(#"{"factory": {"version": 1, "verification": {"scenarios": [{"area": "api", "command": "a.sh"}]}}}"#)
        let res = V.Results(runs: [run("api", "a.sh")])
        let v = layer(D.score(D.Snapshot(config: c, verification: res)), .verification)
        #expect(v.score == 3 && v.nextAction.isEmpty)
        let ui = try cfg(#"{"areas": {"web-ui": "npm test"}, "factory": {"version": 1, "verification": {"scenarios": [{"area": "api", "command": "a.sh"}]}}}"#)
        #expect(layer(D.score(D.Snapshot(config: ui, verification: res)), .verification).score == 2)
    }

    @Test func doctorInvalidFileLowersOnlyVerification() async throws {
        try await project { dir in
            try Data(#"{"factory": {"version": 1, "verification": {"scenarios": [{"area": "api", "command": "a.sh"}]}}}"#.utf8).write(to: dir.appendingPathComponent("collie-work.json"))
            guard case .success(let before) = FactoryDoctorReader.snapshot(root: dir) else { Issue.record("snapshot"); return }
            let folder = dir.appendingPathComponent(".collie/factory")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"version": 1, "runs": [], "x": 1}"#.utf8).write(to: folder.appendingPathComponent("verification-results.json"))
            guard case .success(let after) = FactoryDoctorReader.snapshot(root: dir) else { Issue.record("snapshot with bad file"); return }
            #expect(after.verificationError?.contains("verification-results.json") == true)
            let a = D.score(before), b = D.score(after)
            for l in D.Layer.allCases where l != .verification { #expect(layer(a, l) == layer(b, l), "\(l)") }
            #expect(layer(b, .verification).score == layer(a, .verification).score - 1)
            // a valid file is read
            try Data(V.Results(runs: [run("api", "a.sh")]).render().utf8).write(to: folder.appendingPathComponent("verification-results.json"))
            guard case .success(let good) = FactoryDoctorReader.snapshot(root: dir) else { Issue.record("snapshot good"); return }
            #expect(layer(D.score(good), .verification).score == 3)
        }
    }

    // MARK: factory.verify (the daemon's half, fake run and clock)

    @Test func verifyRecordsEveryScenario() async throws {
        let s = try cfg(twoScenarios).factory!.scenarios, clock = Clock()
        let o = try await FactoryVerify.run(s, area: nil, previous: .init(), now: clock.now) { sc async throws(ProtocolError) in
            ProcessResult(status: sc.area == "api" ? 0 : 3, stdout: "", stderr: "quebrou", truncated: false)
        }
        #expect(!o.passed && o.results.runs.map(\.area) == ["api", "web-ui"])
        #expect(o.results.runs[1].exitCode == 3 && !o.results.runs[1].passed && o.results.runs[0].passed && o.results.runs[0].seconds == 2)
        #expect(o.results.runs[0].date == "2026-11-18T11:06:40Z" && o.output.contains("falhou (código 3"))
    }

    @Test func verifyAreaRunsOnlyItAndKeepsTheOther() async throws {
        let s = try cfg(twoScenarios).factory!.scenarios, calls = Calls()
        let prev = V.Results(runs: [run("api", "scripts/api.sh", passed: false), run("web-ui", "scripts/web.sh", passed: false)])
        let o = try await FactoryVerify.run(s, area: "web-ui", previous: prev, now: Clock().now) { sc async throws(ProtocolError) in
            calls.list.append(sc.area); return ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
        }
        #expect(calls.list == ["web-ui"] && o.passed)
        #expect(o.results.runs.count == 2 && o.results.runs[0] == prev.runs[0] && o.results.runs[1].passed)
        await #expect(throws: ProtocolError.self) {
            _ = try await FactoryVerify.run(s, area: "db", previous: prev, now: Clock().now) { _ async throws(ProtocolError) in ProcessResult(status: 0, stdout: "", stderr: "", truncated: false) }
        }
    }

    @Test func verifyTimeoutFailsAtTheLimit() async throws {
        let s = try cfg(twoScenarios).factory!.scenarios
        let o = try await FactoryVerify.run(s, area: "web-ui", previous: .init(), now: Clock().now) { _ async throws(ProtocolError) in
            throw ProtocolError(code: .timeout, message: "timeout")
        }
        #expect(!o.passed && o.results.runs[0].seconds == 30 && o.results.runs[0].exitCode == V.timeoutExit && o.output.contains("timeout"))
    }

    @Test func verifyWithoutScenariosIsNotFound() async {
        do {
            _ = try await FactoryVerify.run([], area: nil, previous: .init(), now: Clock().now) { _ async throws(ProtocolError) in ProcessResult(status: 0, stdout: "", stderr: "", truncated: false) }
            Issue.record("ran")
        } catch { #expect(error.code == .notFound && error.message.contains("factory.verification.scenarios")) }
    }

    /// Timeouts adding up past what the CLI waits are refused before anything runs (the results would be lost); --area fits.
    @Test func verifyOverTheClientTimeoutRefusedUpFront() async throws {
        let s = (0..<30).map { FactoryProfile.Scenario(area: "a\($0)", command: "s\($0).sh") }, calls = Calls()
        #expect(s.reduce(0) { $0 + $1.timeout } > FactoryVerify.budget)
        do {
            _ = try await FactoryVerify.run(s, area: nil, previous: .init(), now: Clock().now) { sc async throws(ProtocolError) in
                calls.list.append(sc.command); return ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
            }
            Issue.record("ran past the client timeout")
        } catch { #expect(error.code == .invalidArgs && error.message.contains("--area")) }
        #expect(calls.list.isEmpty)
        let o = try await FactoryVerify.run(s, area: "a3", previous: .init(), now: Clock().now) { _ async throws(ProtocolError) in
            ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
        }
        #expect(o.passed && o.results.runs.count == 1)
    }

    @Test func verifyOverTheRunLimitRefused() async throws {
        let s = try cfg(twoScenarios).factory!.scenarios
        let prev = V.Results(runs: (0..<100).map { run("old", "c\($0).sh") })
        do {
            _ = try await FactoryVerify.run(s, area: "api", previous: prev, now: Clock().now) { _ async throws(ProtocolError) in ProcessResult(status: 0, stdout: "", stderr: "", truncated: false) }
            Issue.record("merged past 100")
        } catch { #expect(error.code == .invalidArgs && error.message.contains("100")) }
    }

    /// The router's runner: with terminal sandboxes on and no profile for the terminal, refused and nothing runs.
    @Test func verifyWithoutSandboxProfileRunsNothing() async throws {
        let collie = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory)).appendingPathComponent("fver-sb-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: collie.appendingPathComponent("sandbox"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: collie) }
        let s = try cfg(twoScenarios).factory!.scenarios, calls = Calls()
        do {
            _ = try await FactoryVerify.run(s, area: nil, previous: .init(), now: Clock().now) { sc async throws(ProtocolError) in
                try await FactoryRatchet.measure(sc.command, in: collie, sandboxHome: collie.appendingPathComponent("home"), terminal: UUID(), sandboxed: true,
                                                 collieRoot: collie, shell: "/bin/zsh", user: [:]) { (c, _, _, _) async throws(ProtocolError) in
                    calls.list.append(c); return ProcessResult(status: 0, stdout: "", stderr: "", truncated: false)
                }
            }
            Issue.record("ran")
        } catch { #expect(error.code == .unavailable) }
        #expect(calls.list.isEmpty)
    }

    /// The wiring: a free terminal under terminal sandboxes gets `.unavailable` from the router and nothing runs.
    @Test func routerRefusesAFreeTerminalWhenSandboxed() async throws {
        let home = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory)).appendingPathComponent("fver-home-\(UUID().uuidString.prefix(8))")
        let proj = home.appendingPathComponent("code/proj")
        try FileManager.default.createDirectory(at: proj.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let marker = proj.appendingPathComponent("ran").path
        let work = #"{"factory": {"version": 1, "verification": {"scenarios": [{"area": "api", "command": "touch \#(marker)"}]}}}"#
        try Data(work.utf8).write(to: proj.appendingPathComponent("collie-work.json"))
        try await withDaemon(configure: { $0.sandboxHome = home }) { d, p in
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                              args: ["name": .string("F"), "preset": .string("shell"), "cwd": .string(proj.path), "sandbox": .string("free")]))
            guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { Issue.record("\(r)"); return }
            let token = try await tokenOf(d, id)
            let res = try await send(p, Request(id: "c", terminalId: id, token: token, command: "factory.verify", args: [:]))
            #expect(res.error?.code == .unavailable, "\(res)")
        }
        #expect(!FileManager.default.fileExists(atPath: marker))
        #expect(!FileManager.default.fileExists(atPath: proj.appendingPathComponent(V.resultsPath).path))
    }

    // MARK: the CLI's half

    @Test func terminalRefusedAndCommandRegistered() throws {
        #expect(RatchetCLI.refusal("factory.verify", ["terminal": .string("x")]) != nil)
        #expect(RatchetCLI.refusal("factory.verify", [:]) == nil)
        #expect(Commands.spec("factory.verify")?.exposedToMCP == false)
        let r = try ArgvParser.parse(["factory", "verify", "--area", "api"])
        #expect(r.command == "factory.verify" && r.args["area"] == .string("api"))
    }

    @Test func cliWritesTheResultsAndExits1OnFailure() async throws {
        try await project { dir in
            var errs: [String] = []
            let text = V.Results(runs: [run("api", "a.sh", passed: false)]).render()
            let answer: JSONValue = .object(["output": .string("x"), "passed": .bool(false), "root": .string(dir.path), "newResults": .string(text)])
            let (o, code) = RatchetCLI.handleVerify(answer, cwd: dir.path, err: { errs.append($0) })
            #expect(code == 1 && errs.isEmpty && o != .null)
            let written = try String(contentsOf: dir.appendingPathComponent(V.resultsPath), encoding: .utf8)
            #expect(written == text)
            let other: JSONValue = .object(["passed": .bool(true), "root": .string("/tmp"), "newResults": .string(text)])
            #expect(RatchetCLI.handleVerify(other, cwd: dir.path, err: { errs.append($0) }).1 == 1 && errs.count == 1)
        }
    }

    @Test func resultsWriterIsConfined() async throws {
        try await project { dir in
            let folder = dir.appendingPathComponent(".collie/factory")
            let files: () throws -> [String] = { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
            try FactoryResultsWriter.write("a\n", root: dir.path, rel: V.resultsPath)   // creates .collie/factory
            try FactoryResultsWriter.write("b\n", root: dir.path, rel: FactoryBait.resultsPath)
            #expect(try files() == ["bait-results.json", "verification-results.json"])
            #expect(try String(contentsOf: dir.appendingPathComponent(V.resultsPath), encoding: .utf8) == "a\n")
            for rel in ["scripts/x.json", ".collie/factory/other.json", "../verification-results.json"] {
                #expect(throws: FactoryResultsWriter.Failure.self, "\(rel)") { try FactoryResultsWriter.write("x", root: dir.path, rel: rel) }
            }
            #expect(throws: FactoryResultsWriter.Failure.self) { try FactoryResultsWriter.write("x", root: "relativo", rel: V.resultsPath) }
            // a link as the file: refused, its target untouched, no temporary left
            let outside = dir.appendingPathComponent("outside.json")
            try Data("intocado".utf8).write(to: outside)
            try FileManager.default.removeItem(at: dir.appendingPathComponent(V.resultsPath))
            try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(V.resultsPath), withDestinationURL: outside)
            #expect(throws: FactoryResultsWriter.Failure.self) { try FactoryResultsWriter.write("x", root: dir.path, rel: V.resultsPath) }
            #expect(try String(contentsOf: outside, encoding: .utf8) == "intocado")
            let left = try files()
            #expect(left == ["bait-results.json", "verification-results.json"])
            // a link as the folder: refused, nothing written where it points
            let elsewhere = dir.appendingPathComponent("elsewhere")
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try FileManager.default.removeItem(at: folder)
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
            #expect(throws: FactoryResultsWriter.Failure.self) { try FactoryResultsWriter.write("x", root: dir.path, rel: V.resultsPath) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
        }
    }
}
