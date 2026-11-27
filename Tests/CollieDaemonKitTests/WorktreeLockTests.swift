import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A door a test opens: `wait()` suspends until `open()` (no clock).
private actor Door {
    private var isOpen = false, waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() { isOpen = true; waiters.forEach { $0.resume() }; waiters = [] }
}

/// Order of entries into the lock.
private actor Log {
    var items: [String] = []
    func add(_ s: String) { items.append(s) }
}

/// A fresh key for the shared queue (a temp folder of its own: no other test shares it).
private func freshKey() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("collie-lock-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

/// Yields until `n` wait on `root`'s key (the queue's own count, never a clock).
private func waitForWaiters(_ n: Int, on root: URL) async {
    let key = SignedAppCheck.realPath(root)
    while await LaneGitQueue.shared.waitingCount(key) < n { await Task.yield() }
}

private func worktreeBranches(_ repo: URL) async throws -> Set<String> {
    let r = try await GitRunner.run(["worktree", "list", "--porcelain"], in: repo)
    #expect(r.status == 0, "worktree list: \(r.stderr)")
    return Set(r.stdout.split(separator: "\n").filter { $0.hasPrefix("branch refs/heads/") }.map { String($0.dropFirst(18)) })
}

private func head(_ repo: URL) async throws -> String {
    try await GitRunner.run(["rev-parse", "HEAD"], in: repo).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func gitFsck(_ repo: URL) async throws {
    // `worktree prune` would complain of nothing; `worktree list` reads every worktree's admin dir (commondir included)
    let r = try await GitRunner.run(["worktree", "list"], in: repo)
    #expect(r.status == 0, "worktree list: \(r.stderr)")
    #expect(!r.stderr.contains("commondir"))
}

/// w3-3: one worktree lock per repository (`LaneWorktree.serialWorktree`), the paddocks' own git included.
/// Decision (autonomous loop): the "andar new"/"andar drop"/"summon --field" of the spec are driven at the level they
/// reach git (`LaneWorktree.createAndar`/`createField`/`create`/`remove`, `PaddockManager.create`/`delete`), real git
/// in a temporary repository; the commands themselves stay covered by `AndarCommandsTests`/`FieldCommandsTests`.
@Suite(.timeLimit(.minutes(3))) struct WorktreeLockTests {
    @Test func concurrentPaddockAndarFieldLaneCreatesAllSucceed() async throws {
        let repo = try await makeRepo(), host = LoopFakeHost(dir: repo), sha = try await head(repo)
        let errors = await withTaskGroup(of: String?.self) { g in
            g.addTask { do { _ = try await PaddockManager.create(name: "p1", repoRoot: repo, createdBy: nil); return nil } catch { return "\(error)" } }
            g.addTask { do { _ = try await PaddockManager.create(name: "p2", repoRoot: repo, createdBy: nil); return nil } catch { return "\(error)" } }
            g.addTask { do { _ = try await LaneWorktree.createAndar(repoRoot: repo, base: sha, name: "a1", host: host); return nil } catch { return "\(error)" } }
            g.addTask { do { _ = try await LaneWorktree.createField(repoRoot: repo, base: sha, name: "f1", owner: UUID(), host: host); return nil } catch { return "\(error)" } }
            g.addTask { do { _ = try await LaneWorktree.create(repoRoot: repo, base: sha, work: UUID(), task: "t1", host: host); return nil } catch { return "\(error)" } }
            g.addTask { do { _ = try await LaneWorktree.createAndar(repoRoot: repo, base: sha, name: "a2", host: host); return nil } catch { return "\(error)" } }
            var out: [String] = []
            for await e in g { if let e { out.append(e) } }
            return out
        }
        #expect(errors.isEmpty, "\(errors)")
        #expect(!errors.contains { $0.contains("commondir") })
        let branches = try await worktreeBranches(repo)
        for b in ["collie/p1", "collie/p2", "collie/andar/a1", "collie/andar/a2", "collie/field/f1"] { #expect(branches.contains(b), "\(b)") }
        #expect(branches.contains { $0.hasPrefix("collie/lane/") })
        let pad = LaneWorktree.paddocksDir(repo)
        for d in ["p1", "p2", "andar-a1", "andar-a2", "field-f1"] {
            #expect(FileManager.default.fileExists(atPath: pad.appendingPathComponent("\(d)/f.txt").path), "\(d)")
        }
        try await gitFsck(repo)
    }

    @Test func paddockDeleteBesideAndarNewAndDropStaysCoherent() async throws {
        let repo = try await makeRepo(), host = LoopFakeHost(dir: repo), sha = try await head(repo)
        let p = try await PaddockManager.create(name: "gone", repoRoot: repo, createdBy: nil)
        let old = try await LaneWorktree.createAndar(repoRoot: repo, base: sha, name: "old", host: host)
        let errors = await withTaskGroup(of: String?.self) { g in
            g.addTask { do { try await PaddockManager.delete(p, force: true); return nil } catch { return "delete: \(error)" } }
            g.addTask { do { _ = try await LaneWorktree.createAndar(repoRoot: repo, base: sha, name: "new", host: host); return nil } catch { return "new: \(error)" } }
            g.addTask { do { try await LaneWorktree.remove(old, host: host); return nil } catch { return "drop: \(error)" } }
            var out: [String] = []
            for await e in g { if let e { out.append(e) } }
            return out
        }
        #expect(errors.isEmpty, "\(errors)")
        let branches = try await worktreeBranches(repo)
        #expect(branches.contains("collie/andar/new"))
        #expect(!branches.contains("collie/gone"))
        #expect(!branches.contains("collie/andar/old"))
        #expect(!FileManager.default.fileExists(atPath: p.path))
        #expect(FileManager.default.fileExists(atPath: LaneWorktree.paddocksDir(repo).appendingPathComponent("andar-new/f.txt").path))
        try await gitFsck(repo)
    }

    @Test func twoRepositoriesNeverBlockEachOther() async throws {
        let a = try freshKey(), b = try freshKey(), door = Door(), inA = Door()
        let held = Task {
            try await LaneWorktree.serialWorktree(a) { () async throws(ProtocolError) in
                await inA.open()
                await door.wait()
            }
        }
        await inA.wait()   // A's lock is held behind the door
        let got = try await LaneWorktree.serialWorktree(b) { () async throws(ProtocolError) -> String in "b" }
        #expect(got == "b", "B took its lock with A's held")
        await door.open()
        try await held.value
    }

    @Test func waitersAreServedInArrivalOrder() async throws {
        let root = try freshKey(), door = Door(), inHolder = Door(), log = Log()
        let holder = Task {
            try await LaneWorktree.serialWorktree(root) { () async throws(ProtocolError) in
                await inHolder.open()
                await door.wait()
                await log.add("0")
            }
        }
        await inHolder.wait()
        var tasks: [Task<Void, Error>] = []
        for i in 1...3 {
            tasks.append(Task { try await LaneWorktree.serialWorktree(root) { () async throws(ProtocolError) in await log.add("\(i)") } })
            await waitForWaiters(i, on: root)   // the i-th has queued before the next one is started
        }
        await door.open()
        try await holder.value
        for t in tasks { try await t.value }
        #expect(await log.items == ["0", "1", "2", "3"])
    }

    @Test func errorInBodyReleasesTheLock() async throws {
        let root = try freshKey()
        await #expect(throws: ProtocolError.self) {
            try await LaneWorktree.serialWorktree(root) { () async throws(ProtocolError) in
                throw ProtocolError(code: .invalidArgs, message: "boom")
            }
        }
        let next = try await LaneWorktree.serialWorktree(root) { () async throws(ProtocolError) -> Int in 7 }
        #expect(next == 7)
    }

    @Test func cancelledBodyReleasesTheLock() async throws {
        let root = try freshKey(), door = Door(), inBody = Door()
        let t = Task {
            try await LaneWorktree.serialWorktree(root) { () async throws(ProtocolError) in
                await inBody.open()
                await door.wait()
                if Task.isCancelled { throw ProtocolError(code: .invalidArgs, message: "cancelled") }
            }
        }
        await inBody.wait()
        let after = Task { try await LaneWorktree.serialWorktree(root) { () async throws(ProtocolError) -> Int in 1 } }
        await waitForWaiters(1, on: root)
        t.cancel()
        await door.open()
        await #expect(throws: ProtocolError.self) { try await t.value }
        #expect(try await after.value == 1, "the waiter got the lock after the cancelled body")
    }

    @Test func paddockDeleteWithAndarAndLaneTakesTheLockOnce() async throws {
        let repo = try await makeRepo(), host = LoopFakeHost(dir: repo), sha = try await head(repo)
        let p = try await PaddockManager.create(name: "host", repoRoot: repo, createdBy: nil)
        _ = try await LaneWorktree.createAndar(repoRoot: repo, base: sha, name: "up", host: host)
        _ = try await LaneWorktree.create(repoRoot: repo, base: sha, work: UUID(), task: "l", host: host)
        // a double acquire would hang here (the lock is not reentrant): the suite's time limit is the witness
        try await PaddockManager.delete(p, force: true)
        let key = SignedAppCheck.realPath(repo)
        #expect(await LaneGitQueue.shared.waitingCount(key) == 0)
        // and the lock is free afterwards
        let free = try await LaneWorktree.serialWorktree(repo) { () async throws(ProtocolError) -> Bool in true }
        #expect(free)
        let branches = try await worktreeBranches(repo)
        #expect(!branches.contains("collie/host"))
        #expect(branches.contains("collie/andar/up"))
    }

    @Test func paddockCreateWaitsForTheRepositorysLock() async throws {
        let repo = try await makeRepo(), door = Door(), inHolder = Door()
        let holder = Task {
            try await LaneWorktree.serialWorktree(repo) { () async throws(ProtocolError) in
                await inHolder.open()
                await door.wait()
            }
        }
        await inHolder.wait()
        let create = Task { try await PaddockManager.create(name: "late", repoRoot: repo, createdBy: nil) }
        await waitForWaiters(1, on: repo)   // the paddock's `worktree add` queued behind the holder
        #expect(!(try await worktreeBranches(repo)).contains("collie/late"))
        await door.open()
        try await holder.value
        let p = try await create.value
        #expect(FileManager.default.fileExists(atPath: p.path))
        // and its delete waits the same way
        let inHolder2 = Door(), door2 = Door()
        let holder2 = Task {
            try await LaneWorktree.serialWorktree(repo) { () async throws(ProtocolError) in
                await inHolder2.open()
                await door2.wait()
            }
        }
        await inHolder2.wait()
        let del = Task { try await PaddockManager.delete(p, force: true) }
        await waitForWaiters(1, on: repo)
        #expect(FileManager.default.fileExists(atPath: p.path))
        await door2.open()
        try await holder2.value
        try await del.value
        #expect(!FileManager.default.fileExists(atPath: p.path))
    }
}
