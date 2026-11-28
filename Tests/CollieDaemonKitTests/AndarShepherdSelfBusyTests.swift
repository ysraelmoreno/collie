import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// r5-6: the Shepherd's own `andar.land` does not wait on itself: the call holds a wait (r5-7: one of `ownWaits`).
@Suite(.serialized, .timeLimit(.minutes(5))) struct AndarShepherdSelfBusyTests {
    @Test func shepherdInTurnAutoLandsWithinLimits() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let seen = ShepherdSeen(), d = r.d, pid = r.paddock.id, dir = r.dir
            await d.router.selfBusyRunner(ShepherdProbeRunner {
                seen.add(await d.router.fieldPaddockBusy(paddock: pid, dir: dir, shepherd: p.id), await d.router.selfBusyHolds(p.id))
            })
            try await r.makeAndar()
            let before = try r.head()
            let out = await r.landAsRequest(p)
            guard case .object(let o)? = out.result else { Issue.record("\(out)"); return }
            #expect(out.ok && o["decision"] == .string("auto") && o["landed"] == .bool(true), "\(out)")
            let after = try r.head()
            #expect(after != before && o["sha"] == .string(after))   // the paddock got the commit, not `integradorOcupado`
            let st = await d.router.selfBusyAndar("x")?.state
            #expect(st == .aterrissado)
            #expect(seen.busy == [nil] && seen.holds == [1])          // inside the call: P held, nobody busy
            let held = await d.router.selfBusyHolds(p.id), busy = await r.paddockBusy(p.id)
            #expect(held == nil && busy == "P")                       // released at the end; P in its turn counts again
        }
    }

    @Test func holdReleasedOnFailureAndOnlySkipsTheShepherd() async throws {
        try await withShepherdRig { r in
            let p = try await r.shepherdInTurn()
            let w = try await r.agent("w")
            await r.d.router.asks.promptSubmitted(w.id)   // a second terminal in a turn in the paddock's tree
            let seen = ShepherdSeen(), d = r.d, pid = r.paddock.id, dir = r.dir
            await d.router.selfBusyRunner(ShepherdProbeRunner(fail: true) {
                seen.add(await d.router.fieldPaddockBusy(paddock: pid, dir: dir, shepherd: p.id), await d.router.selfBusyHolds(p.id))
            })
            try await r.makeAndar()
            let before = try r.head()
            let out = await r.landAsRequest(p)
            #expect(!out.ok, "\(out)")                                // the land failed (its runner threw)
            let now = try r.head()
            #expect(now == before)
            #expect(seen.busy == ["w"] && seen.holds == [1])          // the hold leaves only P out: w still blocks
            let held = await d.router.selfBusyHolds(p.id)
            #expect(held == nil)                                      // released on the error too
        }
    }
}
