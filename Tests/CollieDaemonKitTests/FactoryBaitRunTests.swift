import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private typealias D = FactoryDoctor
private final class Seen: @unchecked Sendable { var dirs: [URL] = []; var commands: [String] = [] }
private final class Clock: @unchecked Sendable {
    var t = Date(timeIntervalSince1970: 1_795_000_000)
    func now() -> Date { defer { t += 3 }; return t }
}
private func ok(_ status: Int32 = 0) -> ProcessResult { ProcessResult(status: status, stdout: "", stderr: "", truncated: false) }
private func git(_ a: [String], _ d: URL) async throws(ProtocolError) -> ProcessResult { try await GitRunner.run(a, in: d, timeout: .seconds(60)) }

private let goodPatch = "diff --git a/src.txt b/src.txt\n--- a/src.txt\n+++ b/src.txt\n@@ -1 +1 @@\n-ok\n+ruim\n"
private let badPatch = "diff --git a/src.txt b/src.txt\n--- a/src.txt\n+++ b/src.txt\n@@ -1 +1 @@\n-nao-existe\n+ruim\n"
private let catalog = """
{"version": 1, "baits": [
 {"id": "quebra", "stack": "any", "layer": "static", "expect": "check-fail", "description": "quebra o gate", "patch": "docs/fabrica/iscas/patches/quebra.patch"},
 {"id": "juiz", "stack": "any", "layer": "judge", "expect": "check-fail", "description": "quebra o juiz", "patch": "docs/fabrica/iscas/patches/quebra.patch"},
 {"id": "torto", "stack": "any", "layer": "static", "expect": "check-fail", "description": "não aplica", "patch": "docs/fabrica/iscas/patches/torto.patch"},
 {"id": "sumido", "stack": "any", "layer": "static", "expect": "check-fail", "description": "sem patch", "patch": "docs/fabrica/iscas/patches/sumido.patch"},
 {"id": "revisao", "stack": "any", "layer": "review", "expect": "veto", "description": "revisor", "patch": "docs/fabrica/iscas/patches/quebra.patch"},
 {"id": "guarda", "stack": "any", "layer": "judge", "expect": "guard", "description": "guarda", "patch": "docs/fabrica/iscas/patches/quebra.patch"}
]}
"""

/// A real temporary repository (committed: gate, catalog, patches) and a Collie root; both removed at the end.
private struct Rig {
    let root: URL, collie: URL
    var copies: [String] { (try? FileManager.default.contentsOfDirectory(atPath: collie.appendingPathComponent(FactoryBaitRun.folder).path)) ?? [] }

    static func with(work: String = #"{"gate": "bash gate.sh"}"#, catalog: String? = catalog, _ body: (Rig) async throws -> Void) async throws {
        let tmp = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory)).appendingPathComponent("fbr-\(UUID().uuidString.prefix(8))")
        let rig = Rig(root: tmp.appendingPathComponent("repo"), collie: tmp.appendingPathComponent("collie"))
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default
        try fm.createDirectory(at: rig.root.appendingPathComponent("docs/fabrica/iscas/patches"), withIntermediateDirectories: true)
        try fm.createDirectory(at: rig.collie, withIntermediateDirectories: true)
        func put(_ rel: String, _ s: String) throws { try Data(s.utf8).write(to: rig.root.appendingPathComponent(rel)) }
        try put("collie-work.json", work); try put("src.txt", "ok\n"); try put("gate.sh", "exit 0\n")
        try put("docs/fabrica/iscas/patches/quebra.patch", goodPatch); try put("docs/fabrica/iscas/patches/torto.patch", badPatch)
        if let catalog { try put(FactoryBait.catalogPath, catalog) }
        for a in [["init", "-q"], ["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", "base"]] {
            let r = try await git(a, rig.root)
            guard r.status == 0 else { Issue.record("git \(a): \(r.stderr)"); return }
        }
        try await body(rig)
    }

    /// The fake gate: exits 1 when the copy's src.txt has the bait's defect (`breaks`), else 0.
    func run(_ id: String, timeout: Int = 30, breaks: Bool = true, seen: Seen = Seen(),
             gate: FactoryBaitRun.Gate? = nil) async throws(ProtocolError) -> FactoryBaitRun.Outcome {
        // c8-2: a typed local, not a closure literal right of `??` (Swift 6.3.3's SILGen crashed on that)
        let fake: FactoryBaitRun.Gate = { (c, d, _) async throws(ProtocolError) in
            seen.dirs.append(d); seen.commands.append(c)
            let bad = (try? String(contentsOf: d.appendingPathComponent("src.txt"), encoding: .utf8))?.contains("ruim") == true
            return ok(breaks && bad ? 1 : 0)
        }
        return try await FactoryBaitRun.run(id: id, root: root, collieRoot: collie, timeout: timeout, now: Clock().now, git: git,
                                            gate: gate ?? fake)
    }

    func state() async throws -> String {
        let s = try await git(["status", "--porcelain", "--untracked-files=all"], root), h = try await git(["rev-parse", "HEAD"], root)
        return s.stdout + "|" + h.stdout
    }
}

@Suite struct FactoryBaitRunTests {
    @Test func caughtWhenThePatchBreaksTheGate() async throws {
        try await Rig.with { rig in
            let seen = Seen()
            let o = try await rig.run("quebra", seen: seen)
            #expect(o.caught == true && o.run?.layer == .static && o.run?.caught == true && o.run?.bait == "quebra")
            #expect(o.run?.costSeconds == 3)   // the injected clock, no real time
            #expect(o.newResults?.runs.count == 1 && o.newResults?.runs.first == o.run)
            // the gate ran in the copy, with the committed gate, clean first (x5) then on the patched file
            #expect(seen.commands == ["bash gate.sh", "bash gate.sh"] && seen.dirs.count == 2 && seen.dirs.allSatisfy { $0.path.hasPrefix(rig.collie.path) })
        }
    }

    @Test func escapedWhenTheGatePasses() async throws {
        try await Rig.with { rig in
            let o = try await rig.run("juiz", breaks: false)
            #expect(o.caught == false && o.run?.layer == .judge && o.output.contains("passou pelo juiz"))
            let r = try #require(o.newResults)
            #expect(r.doctorInput.escapedBaits == ["judge": 1])
            #expect(FactoryBaitRun.doctorSummary(r).json == .object(["runs": .number(1), "escaped": .number(1), "layersWithoutBait": .array([.string("static")])]))
        }
    }

    @Test func realRepositoryUntouchedAndCopyRemoved() async throws {
        try await Rig.with { rig in
            let before = try await rig.state()
            let files = try FileManager.default.subpathsOfDirectory(atPath: rig.root.path).filter { !$0.hasPrefix(".git") }.sorted()
            _ = try await rig.run("quebra")
            #expect(try await rig.state() == before && before.hasPrefix("|"))
            #expect(try FileManager.default.subpathsOfDirectory(atPath: rig.root.path).filter { !$0.hasPrefix(".git") }.sorted() == files)
            #expect(try String(contentsOf: rig.root.appendingPathComponent("src.txt"), encoding: .utf8) == "ok\n")
            #expect(rig.copies.isEmpty)
        }
    }

    @Test func patchThatDoesNotApplyIsAnErrorAndRecordsNothing() async throws {
        try await Rig.with { rig in
            for id in ["torto", "sumido"] {
                do { _ = try await rig.run(id); Issue.record("\(id) ran") } catch let error as ProtocolError { #expect(error.code == .invalidArgs && error.message.contains("nada registrado"), "\(error.message)") }
            }
            #expect(rig.copies.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: rig.root.appendingPathComponent(FactoryBait.resultsPath).path))
        }
    }

    @Test func unknownIdAndMissingCatalogAreNotFound() async throws {
        try await Rig.with { rig in
            do { _ = try await rig.run("nenhuma"); Issue.record("ran") } catch let error as ProtocolError { #expect(error.code == .notFound) }
        }
        try await Rig.with(catalog: nil) { rig in
            do { _ = try await rig.run("quebra"); Issue.record("ran") } catch let error as ProtocolError { #expect(error.code == .notFound) }
            #expect(rig.copies.isEmpty)
        }
    }

    @Test func noGateIsAnErrorWithTheNextAction() async throws {
        try await Rig.with(work: #"{"areas": {"api": "swift test"}}"#) { rig in
            let seen = Seen()
            do { _ = try await rig.run("quebra", seen: seen); Issue.record("ran") } catch let error as ProtocolError { #expect(error.code == .invalidArgs && error.message.contains("gate")) }
            #expect(seen.commands.isEmpty && rig.copies.isEmpty)
        }
    }

    @Test func vetoAndGuardArePendingAndRecordNothing() async throws {
        try await Rig.with { rig in
            for id in ["revisao", "guarda"] {
                let seen = Seen()
                let o = try await rig.run(id, seen: seen)
                #expect(o.caught == nil && o.run == nil && o.newResults == nil && o.output.contains("pending"))
                #expect(seen.commands.isEmpty)
                let j = CommandRouter.baitRunJSON(o, root: rig.root)
                #expect(RatchetCLI.handleBaitRun(j, cwd: rig.root.path, err: { Issue.record("\($0)") }, write: { _, _, _ in Issue.record("wrote") }).1 == 2)
            }
            #expect(rig.copies.isEmpty)
        }
    }

    @Test func timeoutOutOfRangeRefused() async throws {
        try await Rig.with { rig in
            for t in [0, 1801] {
                do { _ = try await rig.run("quebra", timeout: t); Issue.record("\(t) ran") } catch let error as ProtocolError { #expect(error.code == .invalidArgs) }
            }
            #expect(rig.copies.isEmpty)
        }
    }

    @Test func gateTimeoutCountsAsCaught() async throws {
        try await Rig.with { rig in
            let o = try await rig.run("quebra", timeout: 7, gate: { _, d, _ async throws(ProtocolError) in
                // x5: the clean copy passes; only the patched one hangs
                guard (try? String(contentsOf: d.appendingPathComponent("src.txt"), encoding: .utf8))?.contains("ruim") == true else { return ok() }
                throw ProtocolError(code: .timeout, message: "late")
            })
            #expect(o.caught == true && o.run?.costSeconds == 7 && o.output.contains("timeout"))
            #expect(rig.copies.isEmpty)
        }
    }

    @Test func thrownErrorStillRemovesTheCopy() async throws {
        try await Rig.with { rig in
            do {
                _ = try await rig.run("quebra", gate: { _, d, _ async throws(ProtocolError) in
                    #expect(FileManager.default.fileExists(atPath: d.path))   // the copy exists while the gate runs
                    throw ProtocolError(code: .internal, message: "boom")
                })
                Issue.record("ran")
            } catch let error as ProtocolError { #expect(error.code == .internal) }
            #expect(rig.copies.isEmpty)
        }
    }

    @Test func twoRunsAccumulateAndTheLimitRefuses() async throws {
        try await Rig.with { rig in
            let first = try await rig.run("quebra")
            let j = CommandRouter.baitRunJSON(first, root: rig.root)
            #expect(RatchetCLI.handleBaitRun(j, cwd: rig.root.path, err: { Issue.record("\($0)") }).1 == 0)
            let second = try await rig.run("juiz", breaks: false)
            #expect(second.newResults?.runs.map(\.bait) == ["quebra", "juiz"])
            #expect(RatchetCLI.handleBaitRun(CommandRouter.baitRunJSON(second, root: rig.root), cwd: rig.root.path, err: { Issue.record("\($0)") }).1 == 1)
            let full = BaitResults(runs: Array(repeating: try #require(first.run), count: FactoryBait.maxRuns))
            try FactoryResultsWriter.write(full.render(), root: rig.root.path, rel: FactoryBait.resultsPath)
            do { _ = try await rig.run("quebra"); Issue.record("ran past maxRuns") } catch let error as ProtocolError { #expect(error.code == .invalidArgs && error.message.contains("\(FactoryBait.maxRuns)")) }
        }
    }

    @Test func cliWritesOnlyUnderItsOwnRoot() async throws {
        try await Rig.with { rig in
            let o = try await rig.run("quebra")
            var errs: [String] = []
            let other = CommandRouter.baitRunJSON(o, root: rig.collie)
            #expect(RatchetCLI.handleBaitRun(other, cwd: rig.root.path, err: { errs.append($0) }, write: { _, _, _ in Issue.record("wrote") }).1 == 1 && errs.count == 1)
            let (out, code) = RatchetCLI.handleBaitRun(CommandRouter.baitRunJSON(o, root: rig.root), cwd: rig.root.path, err: { errs.append($0) })
            #expect(code == 0 && errs.count == 1)
            guard case .object(let m) = out else { Issue.record("\(out)"); return }
            #expect(m["wrote"] == .bool(true))
            let d = try Data(contentsOf: rig.root.appendingPathComponent(FactoryBait.resultsPath))
            #expect(try BaitResults.parse(d).get().runs == [try #require(o.run)])
        }
    }

    @Test func ownerOnly() async throws {
        #expect(Commands.spec("factory.bait.run")?.exposedToMCP == false)
        let p = try ArgvParser.parse(["factory", "bait", "run", "quebra", "--timeout", "30"])
        #expect(p.command == "factory.bait.run" && p.args["id"] == .string("quebra"))
        try await withDaemon { d, paths in
            let (id, _) = try await spawn(d, paths, "T")
            let token = try await tokenOf(d, id)
            let byTerminal = try await send(paths, Request(id: "t", terminalId: id, token: token, command: "factory.bait.run", args: ["id": .string("quebra")], cwd: "/tmp"))
            #expect(byTerminal.error?.code == .unauthorized, "\(byTerminal)")
            // the admin token from a peer the daemon cannot place outside its terminals (pid 0): refused like one inside
            let inside = await d.router.handle(Request(id: "a", token: d.adminToken, command: "factory.bait.run", args: ["id": .string("quebra")], cwd: "/tmp"), peer: 0)
            #expect(inside.error?.code == .unauthorized && (inside.error?.message ?? "").contains("inside a Collie terminal"), "\(inside)")
        }
    }

    @Test func doctorLineWithNoRunsSaysTheJudgeWasNeverProven() {
        let s = FactoryBaitRun.doctorSummary(BaitResults())
        #expect(s.line.contains("nenhuma isca executada") && s.line.contains("collie factory bait run"))
        #expect(s.json == .object(["runs": .number(0), "escaped": .number(0), "layersWithoutBait": .array([.string("static"), .string("judge")])]))
    }

    @Test func doctorCountsRunsAndTheEscapeLowersStaticAsBefore() async throws {
        try await Rig.with(work: #"{"gate": "swift test"}"#) { rig in
            func staticScore() throws -> Int {
                guard case .success(let s) = FactoryDoctorReader.snapshot(root: rig.root) else { throw ProtocolError(code: .internal, message: "snapshot") }
                return D.score(s).layers.first { $0.layer == .static }!.score
            }
            let clean = try staticScore()
            let runs = BaitResults(runs: [.init(bait: "quebra", date: "2026-11-27", caught: true, layer: .static, costSeconds: 1),
                                          .init(bait: "quebra", date: "2026-11-27", caught: false, layer: .static, costSeconds: 1)])
            try FactoryResultsWriter.write(runs.render(), root: rig.root.path, rel: FactoryBait.resultsPath)
            #expect(try staticScore() == clean - 1)
            let s = FactoryBaitRun.doctorSummary(runs)
            #expect(s.line.contains("2 execuções, 1 passou") && s.line.contains("sem isca: judge"), "\(s.line)")
        }
    }

    /// The `factory.doctor` handler itself (through the socket, from a terminal in the project): the bait line in the text
    /// and `baits` in the JSON, for no runs, one caught and one escaped, and an invalid results file (only its valid runs).
    @Test func doctorHandlerShowsTheBaitLineAndJSON() async throws {
        let dir = URL(fileURLWithPath: SignedAppCheck.realPath(FileManager.default.temporaryDirectory)).appendingPathComponent("fbrd-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"gate": "swift test"}"#.utf8).write(to: dir.appendingPathComponent("collie-work.json"))
        let results = dir.appendingPathComponent(FactoryBait.resultsPath)
        try FileManager.default.createDirectory(at: results.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await withDaemon { d, p in
            let s = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                              args: ["name": .string("T"), "preset": .string("shell"), "cwd": .string(dir.path)]))
            guard case .object(let so)? = s.result, case .string(let id)? = so["id"] else { Issue.record("\(s)"); return }
            let token = try await tokenOf(d, id)
            func doctor() async throws -> (String, JSONValue?) {
                let r = try await send(p, Request(id: "c", terminalId: id, token: token, command: "factory.doctor", args: ["min": .number(0)]))
                guard r.ok, case .object(let o)? = r.result, case .string(let out)? = o["output"] else { Issue.record("\(r)"); return ("", nil) }
                return (out, o["baits"])
            }
            func baits(_ runs: Int, _ escaped: Int, _ without: [String]) -> JSONValue {
                .object(["runs": .number(Double(runs)), "escaped": .number(Double(escaped)), "layersWithoutBait": .array(without.map(JSONValue.string))])
            }
            // no results file: the judge was never proven
            var (out, j) = try await doctor()
            #expect(out.contains("nenhuma isca executada") && out.contains("collie factory bait run"), "\(out)")
            #expect(j == baits(0, 0, ["static", "judge"]))
            // one caught, one escaped
            let two = BaitResults(runs: [.init(bait: "a", date: "2026-11-27", caught: true, layer: .static, costSeconds: 1),
                                         .init(bait: "b", date: "2026-11-27", caught: false, layer: .static, costSeconds: 1)])
            try Data(two.render().utf8).write(to: results)
            (out, j) = try await doctor()
            #expect(out.contains("2 execuções, 1 passou") && out.contains("sem isca: judge") && !out.contains("nenhuma isca"), "\(out)")
            #expect(j == baits(2, 1, ["judge"]))
            // an invalid file: the doctor still answers, counting only the runs that parse alone
            try Data(#"{"version": 1, "runs": [{"bait": "a", "date": "2026-11-27", "caught": false, "layer": "judge", "costSeconds": 1}, {"bait": "x"}]}"#.utf8).write(to: results)
            (out, j) = try await doctor()
            #expect(out.contains("1 execução, 1 passou") && out.contains("sem isca: static"), "\(out)")
            #expect(j == baits(1, 1, ["static"]))
            // not even JSON: no runs
            try Data("lixo".utf8).write(to: results)
            (out, j) = try await doctor()
            #expect(out.contains("nenhuma isca executada"), "\(out)")
            #expect(j == baits(0, 0, ["static", "judge"]))
        }
    }
}
