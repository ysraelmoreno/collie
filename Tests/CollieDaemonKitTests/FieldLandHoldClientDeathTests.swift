import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A pid no process has (`kill(pid, 0)` is ESRCH): the client gone.
private let deadPid = pid_t(Int32.max)

extension CommandRouter {
    func fldProbe(_ p: (@Sendable () async -> Void)?) { fieldLandProbe = p }
    func fldSetField(_ id: UUID, _ f: FieldRef) {
        guard let i = ws.terminals.firstIndex(where: { $0.id == id }) else { return }
        ws.terminals[i].field = f
    }
    /// The `work` of each wait `id` holds now (the hold's: the field's terminal).
    func fldHoldWorks(_ id: UUID) -> [UUID] { ownWaits[id]?.values.map(\.work) ?? [] }
}

/// What a probe saw inside the land: who is busy, how many holds the Shepherd has, on what.
private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var b: [String?] = [], h: [Int] = [], w: [[UUID]] = [], n = 0
    func add(_ busy: String?, _ works: [UUID]) { lock.withLock { b.append(busy); h.append(works.count); w.append(works) } }
    func next() -> Int { lock.withLock { n += 1; return n } }
    var busy: [String?] { lock.withLock { b } }
    var holds: [Int] { lock.withLock { h } }
    var works: [[UUID]] { lock.withLock { w } }
}

/// d7-2: the `field land` hold (`landField(asRequest: true)`) is one of `ownWaits`, as `bay.land`'s (r5-7): a dead
/// client or a tool call since, and the Shepherd counts as in its turn again; released on every exit. The rig is
/// `ShepherdLandRig` (r5-6's), with a field agent F whose field is cut from the paddock's HEAD.
@Suite(.serialized, .timeLimit(.minutes(5))) struct FieldLandHoldClientDeathTests {
    /// A field `name` with `file` committed, and its agent's record (in the field's tree, so never busy in the paddock).
    private func field(_ r: ShepherdLandRig, _ name: String, _ file: String = "a.txt", _ text: String = "a\n") async throws -> (Lane, UUID) {
        let lane = try await LaneWorktree.createField(repoRoot: r.f.repo, base: try r.head(), name: name, owner: UUID(), host: LoopFakeHost(dir: r.f.repo))
        try r.commit(file, text, in: lane.path)
        let rec = TerminalRecord(id: UUID(), name: "F-\(name)", preset: .shell, command: nil, cwd: lane.path.path, isShepherd: false,
                                 paddockId: r.paddock.id, projectRoot: lane.path.path)
        await r.d.router.selfBusyInsert(rec)
        await r.d.router.fldSetField(rec.id, FieldRef(name: name, branch: lane.branch, base: lane.base, path: lane.path.path, state: .ready))
        return (lane, rec.id)
    }

    /// P's `field land` as the socket runs it: one request open for the whole call, `pid` the client.
    private func land(_ r: ShepherdLandRig, _ p: TerminalRecord, _ lane: Lane, _ f: UUID, pid: pid_t = getpid(), asRequest: Bool = true) async -> FieldLand.Outcome {
        let router = r.d.router
        await router.requestBegan(p.id)
        let out = await CommandRouter.$requestPeer.withValue(pid) {
            await router.landField(lane, terminal: f, by: p.id, asRequest: asRequest)
        }
        await router.requestEnded(p.id)
        return out
    }

    /// The probe: `before`, then who is busy and P's holds are kept; with `cancel`, the land is cancelled there.
    private func probe(_ r: ShepherdLandRig, _ p: TerminalRecord, _ seen: Seen, cancel: Bool,
                       before: @escaping @Sendable () async -> Void = {}) async {
        let d = r.d, paddock = r.paddock.id, dir = r.dir
        await d.router.fldProbe {
            await before()
            seen.add(await d.router.fieldPaddockBusy(paddock: paddock, dir: dir, shepherd: p.id), await d.router.fldHoldWorks(p.id))
            if cancel { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }

    @Test func liveClientOnlyWaitingLands() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let (lane, f) = try await field(r, "ok")
            let seen = Seen(), before = try r.head()
            await probe(r, p, seen, cancel: false)
            let out = await land(r, p, lane, f)
            let after = try r.head()
            #expect(out == .landed(sha: after) && after != before, "\(out)")
            #expect(seen.busy == [nil] && seen.works == [[f]], "inside: P held on the field's terminal, nobody busy")
            #expect(await r.d.router.fldHoldWorks(p.id).isEmpty)
            #expect(await r.paddockBusy(p.id) == "P", "released: P in its turn counts again")
        }
    }

    @Test func deadClientDoesNotLandUnderTheShepherd() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let (lane, f) = try await field(r, "dead")
            let seen = Seen(), before = try r.head()
            await probe(r, p, seen, cancel: true)
            let out = await land(r, p, lane, f, pid: deadPid)
            #expect(seen.busy == ["P"] && seen.holds == [1], "the hold is there but no longer counts")
            guard case .waiting = out else { Issue.record("\(out)"); return }
            #expect(try r.head() == before, "nothing landed under P")
            #expect(await r.d.router.fldHoldWorks(p.id).isEmpty)
        }
    }

    @Test func toolCallAfterTheHoldMakesTheShepherdBusy() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let (lane, f) = try await field(r, "tool")
            let seen = Seen(), before = try r.head(), d = r.d, id = p.id
            await probe(r, p, seen, cancel: true) { await d.router.selfBusyToolCalled(id) }
            let out = await land(r, p, lane, f)
            #expect(seen.busy == ["P"] && seen.holds == [1], "a tool call since the hold: a real turn")
            guard case .waiting = out else { Issue.record("\(out)"); return }
            #expect(try r.head() == before)
        }
    }

    @Test func twoLandsOfOneShepherdHoldApart() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let (l1, f1) = try await field(r, "one", "one.txt")
            let (l2, f2) = try await field(r, "two", "two.txt")
            let seen = Seen(), d = r.d, paddock = r.paddock.id, dir = r.dir
            let second = { @Sendable in
                await CommandRouter.$requestPeer.withValue(getpid()) { await d.router.landField(l2, terminal: f2, by: p.id, asRequest: true) }
            }
            // the first land's probe runs the second inside it: both holds up, then the second ends first
            await d.router.fldProbe {
                let n = seen.next()
                seen.add(await d.router.fieldPaddockBusy(paddock: paddock, dir: dir, shepherd: p.id), await d.router.fldHoldWorks(p.id))
                if n == 1 {
                    let out = await second()
                    #expect(out == .landed(sha: (try? r.head()) ?? ""), "\(out)")
                    seen.add(nil, await d.router.fldHoldWorks(p.id))
                }
            }
            let out = await land(r, p, l1, f1)
            #expect(out == .landed(sha: try r.head()), "\(out)")
            #expect(seen.holds == [1, 2, 1], "ending the second leaves the first's hold")
            #expect(seen.works.last == [f1])
            #expect(await d.router.fldHoldWorks(p.id).isEmpty, "both ended: no hold")
        }
    }

    @Test func conflictReleasesTheHold() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let (lane, f) = try await field(r, "c", "f.txt", "from the field\n")
            try r.commit("f.txt", "from the paddock\n", in: r.f.paddock)
            let seen = Seen(), before = try r.head()
            await probe(r, p, seen, cancel: false)
            let out = await land(r, p, lane, f)
            guard case .conflict = out else { Issue.record("\(out)"); return }
            #expect(seen.holds == [1])
            #expect(try r.head() == before, "undone")
            #expect(await r.d.router.fldHoldWorks(p.id).isEmpty)
        }
    }

    @Test func cancelReleasesTheHold() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let (lane, f) = try await field(r, "cancel")
            let seen = Seen()
            await probe(r, p, seen, cancel: true)
            let task = Task { await land(r, p, lane, f) }
            _ = await task.value
            #expect(seen.holds == [1])
            #expect(await r.d.router.fldHoldWorks(p.id).isEmpty)
        }
    }

    @Test func notAsRequestHoldsNothing() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let (lane, f) = try await field(r, "app")
            let seen = Seen(), before = try r.head()
            await probe(r, p, seen, cancel: true)
            let out = await land(r, p, lane, f, asRequest: false)
            #expect(seen.busy == ["P"] && seen.holds == [0], "no request, no hold: P in its turn blocks")
            guard case .waiting = out else { Issue.record("\(out)"); return }
            #expect(try r.head() == before)
        }
    }

    @Test func noFieldLandHoldsLeftInSources() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let hits = files.filter { $0.pathExtension == "swift" && ((try? String(contentsOf: $0, encoding: .utf8))?.contains("fieldLand" + "Holds") ?? false) }
        #expect(!files.isEmpty && hits.isEmpty, "\(hits)")
    }
}
