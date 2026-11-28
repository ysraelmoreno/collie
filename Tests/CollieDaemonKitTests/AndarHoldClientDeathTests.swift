import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// A pid no process has (`kill(pid, 0)` is ESRCH): the client gone.
private let deadPid = pid_t(Int32.max)

/// r5-7: the Shepherd's `andar.land` hold keeps its client's pid and the activity `seq`, and goes through `ownWaits`'
/// filter: a dead client or a tool call since, and the Shepherd counts as in its turn again. The rig is
/// `ShepherdLandRig` (r5-6's); only the death cases live here.
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarHoldClientDeathTests {
    /// Inside the land call (the pre-check's runner): `before` runs, then who is busy and the hold are kept; with
    /// `cancel`, the land is cancelled there (as `andar cancel`), so a busy tree ends it now instead of waiting.
    private func land(_ r: ShepherdLandRig, _ p: TerminalRecord, pid: pid_t, cancel: Bool,
                      before: @escaping @Sendable () async -> Void = {}) async throws -> (Response, ShepherdSeen) {
        let seen = ShepherdSeen(), d = r.d, paddock = r.paddock.id, dir = r.dir
        await d.router.selfBusyRunner(ShepherdProbeRunner {
            await before()
            seen.add(await d.router.fieldPaddockBusy(paddock: paddock, dir: dir, shepherd: p.id), await d.router.selfBusyHolds(p.id))
            if cancel { await d.router.selfBusyCancelLand("x") }
        })
        try await r.makeAndar()
        return (await r.landAsRequest(p, pid: pid), seen)
    }

    @Test func liveClientOnlyWaitingLands() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let before = try r.head()
            let (out, seen) = try await land(r, p, pid: getpid(), cancel: false)
            guard case .object(let o)? = out.result else { Issue.record("\(out)"); return }
            #expect(out.ok && o["landed"] == .bool(true), "\(out)")
            let after = try r.head()
            #expect(after != before)
            #expect(seen.busy == [nil] && seen.holds == [1])
        }
    }

    @Test func deadClientMakesTheShepherdBusy() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let before = try r.head()
            let (out, seen) = try await land(r, p, pid: deadPid, cancel: true)
            #expect(seen.busy == ["P"] && seen.holds == [1], "the hold is there but no longer counts")
            let after = try r.head(), st = await r.d.router.selfBusyAndar("x")?.state
            #expect(after == before && st != .aterrissado, "\(out)")   // nothing landed under P
            let held = await r.d.router.selfBusyHolds(p.id)
            #expect(held == nil)
        }
    }

    @Test func unknownClientPidDoesNotHold() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let (_, seen) = try await land(r, p, pid: 0, cancel: true)   // 0: a peer the socket could not tell
            #expect(seen.busy == ["P"])
        }
    }

    @Test func toolCallAfterTheHoldMakesTheShepherdBusy() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let before = try r.head(), d = r.d, id = p.id
            let (out, seen) = try await land(r, p, pid: getpid(), cancel: true) { await d.router.selfBusyToolCalled(id) }
            #expect(seen.busy == ["P"] && seen.holds == [1], "a tool call since the hold: a real turn")
            let after = try r.head(), st = await r.d.router.selfBusyAndar("x")?.state
            #expect(after == before && st != .aterrissado, "\(out)")
        }
    }

    @Test func holdFilterIsTheOwnWaitsOne() {
        let w = CommandRouter.OwnWait(work: UUID(), pid: getpid(), seq: 5)
        #expect(CommandRouter.liveWaits([w], on: w.work, lastToolCall: 4) == 1)
        #expect(CommandRouter.liveWaits([w], on: w.work, lastToolCall: 5) == 0)
        #expect(CommandRouter.liveWaits([w], on: w.work, lastToolCall: nil, alive: { _ in false }) == 0)
        #expect(CommandRouter.clientAlive(deadPid) == false && CommandRouter.clientAlive(0) == false)
    }
}
