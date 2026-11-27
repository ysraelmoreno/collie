import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func dropSafeAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func dropSafeInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func dropSafeAndares() -> [Andar] { ws.andares }
    func dropSafeSetBase(_ name: String, _ base: String) {
        if let i = ws.andares.firstIndex(where: { $0.name == name }) { ws.andares[i].base = base }
    }
    func dropSafeSetCap(_ n: Int) { fieldWipCap = n }
    func dropSafeSetProbe(_ p: (@Sendable (String) async -> Void)?) { fieldProbe = p }
    func dropSafeDropping() -> Set<UUID> { andarDropping }
}

private func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

private actor Seen {
    var replies: [Response] = []
    func add(_ r: Response) { replies.append(r) }
}

/// Sends `cmd` as the Shepherd `s` straight to the router (usable from a probe: no Rig captured).
private func send(_ router: CommandRouter, _ s: UUID, _ cmd: String, _ args: [String: JSONValue]) async -> Response {
    do { return Response(id: "m", ok: true, result: try await router.shepherd(Request(id: "m", terminalId: s.uuidString, command: cmd, args: args), from: s)) }
    catch let e as ProtocolError { return Response(id: "m", ok: false, error: e) }
    catch { return Response(id: "m", ok: false, error: ProtocolError(code: .internal, message: "\(error)")) }
}

/// The `AndarTerminalTests` rig (terminals sandboxed: `summon --andar` exists only then).
private final class Rig {
    let f: FakeHome, paths: Paths, paddock: Paddock
    let d: Daemon
    var s: TerminalRecord!

    init() async throws {
        f = try FakeHome(git: true, socket: false)
        paths = Paths(root: f.collie)
        var c = testConfig(paths, UUID()); c.sandboxHome = f.home
        d = try Daemon(config: c)
        paddock = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
        try await d.start()
        await d.router.dropSafeAdd(paddock)
        let path = SignedAppCheck.realPath(f.paddock)
        s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: paddock.id, projectRoot: path)
        await d.router.dropSafeInsert(s)
    }
    func call(_ cmd: String, _ args: [String: JSONValue] = [:]) async -> Response { await send(d.router, s.id, cmd, args) }
    func new(_ name: String) async { let out = await call("andar.new", ["name": .string(name)]); #expect(out.ok, "\(out)") }
    func drop(_ name: String, _ extra: [String: JSONValue] = [:]) async -> Response {
        await call("andar.drop", ["name": .string(name)].merging(extra) { $1 })
    }
    func andar(_ name: String) -> URL { f.repo.appendingPathComponent(".collie/paddocks/andar-\(name)") }
    var patches: URL { f.collie.appendingPathComponent("andares") }
    func hasBranch(_ b: String) async throws -> Bool {
        try await GitRunner.run(["show-ref", "--verify", "--quiet", "refs/heads/\(b)"], in: f.repo).status == 0
    }
    func commit(_ file: String, _ text: String, in dir: URL) throws {
        try text.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try FakeHome.git(["add", "."], in: dir)
        try FakeHome.git(["commit", "-qm", file], in: dir)
    }
    /// The refusal kept everything: the branch, the worktree with its commit, the andar on record.
    func kept(_ name: String, _ out: Response, file: String) async throws {
        #expect(out.error?.message.contains("drop recusado") == true, "\(out)")
        #expect(try await hasBranch("collie/andar/\(name)"))
        #expect(exists(andar(name).appendingPathComponent(file)))
        #expect(await d.router.dropSafeAndares().map(\.name) == [name])
        #expect(await d.router.dropSafeDropping().isEmpty, "the mark goes with the refusal")
    }
}

private func withRig(_ body: (Rig) async throws -> Void) async throws {
    let r = try await Rig()
    do { try await body(r) } catch { await r.d.stop(); throw error }
    await r.d.stop()
}

/// x1: `andar drop` (and `field drop`) never `branch -D` over commits it could not save as a patch; patches never
/// overwrite one another; a drop in flight refuses `summon --andar` and a second drop.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarDropSafetyTests {
    @Test func diffOverCapRefusesDrop() async throws {
        try await withRig { r in
            await r.new("x")
            try r.commit("big.txt", String(repeating: "x\n", count: 2048), in: r.andar("x"))
            await r.d.router.dropSafeSetCap(256)
            try await r.kept("x", await r.drop("x"), file: "big.txt")
            // the cap back up: the same drop goes through and keeps the commits as a patch
            await r.d.router.dropSafeSetCap(64 << 20)
            let out = await r.drop("x")
            #expect(out.ok, "\(out)")
            #expect(try String(contentsOf: r.patches.appendingPathComponent("x-1.patch"), encoding: .utf8).contains("+x"))
        }
    }

    @Test func failingGitRefusesDrop() async throws {
        try await withRig { r in
            await r.new("x")
            try r.commit("a.txt", "a\n", in: r.andar("x"))
            // a base git cannot read: the commits cannot be counted nor diffed
            await r.d.router.dropSafeSetBase("x", String(repeating: "0", count: 39) + "1")
            try await r.kept("x", await r.drop("x"), file: "a.txt")
        }
    }

    @Test func failingWriteRefusesDrop() async throws {
        try await withRig { r in
            await r.new("x")
            try r.commit("a.txt", "a\n", in: r.andar("x"))
            // a file where the patches' folder goes: the patch cannot be written
            try "not a folder\n".write(to: r.patches, atomically: true, encoding: .utf8)
            try await r.kept("x", await r.drop("x"), file: "a.txt")
        }
    }

    @Test func noCommitsNoDiffDropsPlain() async throws {
        try await withRig { r in
            await r.new("x")
            let out = await r.drop("x")
            #expect(out.ok, "\(out)")
            guard case .object(let o)? = out.result else { Issue.record("\(out)"); return }
            #expect(o["patch"] == nil && o["wip"] == nil, "\(o)")
            let branch = try await r.hasBranch("collie/andar/x")
            #expect(!branch && !exists(r.andar("x")))
            #expect(await r.d.router.dropSafeAndares().isEmpty)
        }
    }

    @Test func smallDiffKeepsPatchAndRemovesBranch() async throws {
        try await withRig { r in
            await r.new("x")
            try r.commit("a.txt", "small\n", in: r.andar("x"))
            let out = await r.drop("x")
            guard case .object(let o)? = out.result, case .string(let patch)? = o["patch"] else { Issue.record("\(out)"); return }
            #expect(try String(contentsOf: URL(fileURLWithPath: patch), encoding: .utf8).contains("+small"))
            let branch = try await r.hasBranch("collie/andar/x")
            #expect(!branch && !exists(r.andar("x")))
        }
    }

    @Test func twoDropsOfOneNameKeepTwoPatches() async throws {
        try await withRig { r in
            for (i, text) in ["first", "second"].enumerated() {
                await r.new("x")
                try r.commit("a.txt", "\(text)\n", in: r.andar("x"))
                try "\(text) wip\n".write(to: r.andar("x").appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
                let out = await r.drop("x")
                #expect(out.ok, "\(i): \(out)")
            }
            let p = r.patches
            func read(_ n: String) throws -> String { try String(contentsOf: p.appendingPathComponent(n), encoding: .utf8) }
            #expect(try read("x-1.patch").contains("+first") && read("x-2.patch").contains("+second"))
            #expect(try read("x-wip.patch").contains("+first wip") && read("x-wip-2.patch").contains("+second wip"))
        }
    }

    @Test func summonIntoAndarBeingDroppedRefused() async throws {
        try await withRig { r in
            await r.new("x")
            let seen = Seen(), router = r.d.router, s = r.s.id
            await router.dropSafeSetProbe { step in
                guard step == "andar.drop" else { return }
                await seen.add(await send(router, s, "summon", ["name": .string("w"), "preset": .string("custom"),
                                                                 "command": .string("/bin/cat"), "andar": .string("x")]))
            }
            let out = await r.drop("x")
            #expect(out.ok, "\(out)")
            let replies = await seen.replies
            #expect(replies.count == 1 && replies[0].error?.message.contains("sendo descartado") == true, "\(replies)")
        }
    }

    @Test func secondDropAtOnceRefused() async throws {
        try await withRig { r in
            await r.new("x")
            try r.commit("a.txt", "a\n", in: r.andar("x"))
            let seen = Seen(), router = r.d.router, s = r.s.id
            await router.dropSafeSetProbe { step in
                guard step == "andar.drop" else { return }
                await seen.add(await send(router, s, "andar.drop", ["name": .string("x")]))
            }
            let out = await r.drop("x")
            #expect(out.ok, "\(out)")
            let replies = await seen.replies
            #expect(replies.count == 1 && replies[0].error?.message.contains("já está sendo descartado") == true, "\(replies)")
            #expect(exists(r.patches.appendingPathComponent("x-1.patch")) && !exists(r.patches.appendingPathComponent("x-2.patch")))
            #expect(await router.dropSafeDropping().isEmpty)
        }
    }

    @Test func fieldDropOverCapRefused() async throws {
        try await withRig { r in
            let git = await r.d.router.fieldGit(r.paddock)
            let base = try await GitRunner.run(["rev-parse", "HEAD"], in: r.f.paddock).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let lane = try await LaneWorktree.createField(repoRoot: r.f.repo, base: base, name: "bob", owner: UUID(), host: git)
            try r.commit("big.txt", String(repeating: "x\n", count: 2048), in: lane.path)
            await r.d.router.dropSafeSetCap(256)
            let out = await r.call("field.drop", ["name": .string("bob")])
            #expect(out.error?.message.contains("drop recusado") == true, "\(out)")
            #expect(try await r.hasBranch("collie/field/bob") && exists(lane.path.appendingPathComponent("big.txt")))
            await r.d.router.dropSafeSetCap(64 << 20)
            let again = await r.call("field.drop", ["name": .string("bob")])
            guard case .object(let o)? = again.result, case .string(let patch)? = o["patch"] else { Issue.record("\(again)"); return }
            #expect(try String(contentsOf: URL(fileURLWithPath: patch), encoding: .utf8).contains("+x"))
            let branch = try await r.hasBranch("collie/field/bob")
            #expect(!branch)
        }
    }
}
