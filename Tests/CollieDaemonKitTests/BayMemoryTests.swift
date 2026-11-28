import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func bayMemAdd(_ p: Paddock) { ws.paddocks.append(p) }
    func bayMemInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
}

private func git(_ args: [String], _ dir: URL) async throws {
    let r = try await GitRunner.run(args, in: dir)
    #expect(r.status == 0, "git \(args): \(r.stderr)")
}

private func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

/// A real repository with a paddock `p`, two bays of it (`x`, `y`), a field and a lane, each its own git worktree;
/// a service whose `bayHome` reads an `BayHomes` over a workspace holding the two bays.
private struct Repo {
    let root: URL, paddock: URL, x: URL, y: URL, field: URL, lane: URL
    let homes: BayHomes, mem: MemoryService
    var ws: Workspace

    static func make() async throws -> Repo {
        let root = try await makeRepo(), dir = root.appendingPathComponent(".collie/paddocks")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func wt(_ name: String, _ branch: String) async throws -> URL {
            let u = dir.appendingPathComponent(name)
            try await git(["worktree", "add", "-q", "-b", branch, u.path], root)
            return URL(fileURLWithPath: SignedAppCheck.realPath(u))
        }
        let p = try await wt("p", "collie/p")
        let x = try await wt(LaneWorktree.bayDirPrefix + "x", LaneWorktree.bayBranchPrefix + "x")
        let y = try await wt(LaneWorktree.bayDirPrefix + "y", LaneWorktree.bayBranchPrefix + "y")
        let f = try await wt(LaneWorktree.fieldDirPrefix + "f", LaneWorktree.fieldBranchPrefix + "f")
        let l = try await wt(LaneWorktree.dirPrefix + "l", LaneWorktree.branchPrefix + "l")
        let pad = Paddock(id: UUID(), name: "p", repoRoot: root.path, path: p.path, branch: "collie/p", baseBranch: "main")
        var ws = Workspace(id: UUID(), name: "w", paddocks: [pad])
        for (n, u) in [("x", x), ("y", y)] {
            ws.bays.append(Bay(name: n, paddockId: pad.id, branch: LaneWorktree.bayBranchPrefix + n, base: "main", path: u.path, createdAt: Date()))
        }
        let homes = BayHomes(ws)
        let mem = MemoryService(globalDir: FileManager.default.temporaryDirectory.appendingPathComponent("am-\(UUID().uuidString)/memory"),
                                bayHome: { homes.home(of: $0) })
        return Repo(root: root, paddock: p, x: x, y: y, field: f, lane: l, homes: homes, mem: mem, ws: ws)
    }
}

private func rec(_ title: String) -> MemoryRecord {
    MemoryRecord(kind: .decision, subject: "db-\(title)", title: title, body: "postgres pool sizing for \(title)")
}

@discardableResult
private func save(_ m: MemoryService, _ cwd: URL, _ r: MemoryRecord) async throws -> RepoMemory {
    let s = await m.repo(for: cwd.path)
    _ = try await s.run { try $0.store.save(r) }
    return s
}

private func titles(_ m: MemoryService, _ cwd: URL, _ query: String) async throws -> [String] {
    try await m.repo(for: cwd.path).run { try $0.requireIndex().search(query, limit: 10).map(\.record.title) }
}

/// Bays a3: the project memory is the same in every bay of a paddock (stage 0 of the design).
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayMemoryTests {
    @Test func saveInBayWritesToThePaddockStore() async throws {
        let r = try await Repo.make()
        let s = try await save(r.mem, r.x, rec("Pool"))
        #expect(s.root?.path == r.paddock.path)
        #expect(s.store.dir.path == r.paddock.appendingPathComponent(".collie/memory").path)
        let files = try FileManager.default.subpathsOfDirectory(atPath: s.store.dir.path).filter { $0.hasSuffix(".md") }
        #expect(!files.isEmpty)
        #expect(!exists(r.x.appendingPathComponent(".collie/memory")))
    }

    @Test func paddockMemoryIsFoundFromTheBayAndBack() async throws {
        let r = try await Repo.make()
        try await save(r.mem, r.paddock, rec("FromPaddock"))
        try await save(r.mem, r.x, rec("FromBay"))
        #expect(try await titles(r.mem, r.x, "postgres").contains("FromPaddock"))
        #expect(try await titles(r.mem, r.paddock, "postgres").contains("FromBay"))
    }

    @Test func aSecondBaySeesTheSameMemory() async throws {
        let r = try await Repo.make()
        try await save(r.mem, r.x, rec("Shared"))
        #expect(await r.mem.repo(for: r.y.path) === r.mem.repo(for: r.x.path))
        #expect(try await titles(r.mem, r.y, "postgres").contains("Shared"))
    }

    @Test func bayContextInjectionCarriesThePaddockMemories() async throws {
        let r = try await Repo.make()
        try await save(r.mem, r.paddock, rec("Injected"))
        let stores = await r.mem.readable(r.x.path)
        #expect(stores.first?.root?.path == r.paddock.path)
        let text = await r.mem.contextText(cwd: r.x.path, paddock: "p").text
        #expect(text.contains("Injected"), "\(text)")
    }

    @Test(arguments: ["field", "lane", "plain"]) func otherCwdsKeepTheirOwnStore(_ which: String) async throws {
        let r = try await Repo.make()
        let cwd = which == "field" ? r.field : which == "lane" ? r.lane : URL(fileURLWithPath: SignedAppCheck.realPath(try await makeRepo()))
        try await save(r.mem, r.paddock, rec("PaddockOnly"))
        let s = try await save(r.mem, cwd, rec("Own"))
        #expect(s.root?.path == cwd.path)
        #expect(exists(cwd.appendingPathComponent(".collie/memory")))
        #expect(try await !titles(r.mem, cwd, "postgres").contains("PaddockOnly"))
    }

    @Test func droppedBayResolvesByItsOwnWorktreeAgain() async throws {
        var r = try await Repo.make()
        let shared = await r.mem.repo(for: r.x.path)
        #expect(shared.root?.path == r.paddock.path)
        // `bay drop`: the record goes, the worktree goes, the cache under it is evicted
        r.ws.bays.removeAll { $0.name == "x" }
        r.homes.set(r.ws)
        try await git(["worktree", "remove", "--force", r.x.path], r.root)
        await r.mem.evict(under: r.x.path)
        #expect(await r.mem.isCached(root: r.paddock.path))   // the paddock's store stays open
        // the old cwd comes back as a repository of its own
        try FileManager.default.createDirectory(at: r.x, withIntermediateDirectories: true)
        try await git(["init", "-q", "-b", "main"], r.x)
        let again = await r.mem.repo(for: r.x.path)
        #expect(again !== shared)
        #expect(again.root?.path == r.x.path)
        #expect(await r.mem.repo(for: r.y.path) === shared)   // the other bay still shares
    }

    @Test func routerMapsAnBayItMadeAndForgetsItOnDrop() async throws {
        let f = try FakeHome(git: true, socket: false)
        let d = try Daemon(config: testConfig(Paths(root: f.collie), UUID()))
        try await d.start()
        do {
            let p = Paddock(id: UUID(), name: "p", repoRoot: f.repo.path, path: f.paddock.path, branch: "collie/p", baseBranch: "main")
            await d.router.bayMemAdd(p)
            let path = SignedAppCheck.realPath(f.paddock)
            let s = TerminalRecord(id: UUID(), name: "S", preset: .shell, command: nil, cwd: path, isShepherd: true, paddockId: p.id, projectRoot: path)
            await d.router.bayMemInsert(s)
            func call(_ cmd: String) async throws -> JSONValue {
                try await d.router.shepherd(Request(id: "m", terminalId: s.id.uuidString, command: cmd, args: ["name": .string("z")]), from: s.id)
            }
            _ = try await call("bay.new")
            let bay = SignedAppCheck.realPath(f.repo.appendingPathComponent(".collie/paddocks/bay-z"))
            let m = await d.router.memory.repo(for: bay)
            #expect(m.root?.path == path)
            _ = try await call("bay.drop")
            #expect(d.router.bayHomes.home(of: bay) == nil)
            #expect(await d.router.memory.repo(for: bay) !== m)   // gone from the cache (the cwd no longer is a repo)
        } catch { await d.stop(); throw error }
        await d.stop()
    }
}
