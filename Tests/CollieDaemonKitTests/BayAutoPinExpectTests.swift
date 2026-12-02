import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let strictFile = #"{"smoke":"echo smoke","factory":{"version":1,"land":{"mode":"merge","auto":{"maxFiles":5,"maxLines":100,"denyPaths":["secret/**"]},"curator":true}}}"#
/// What an agent commits between the owner's `--show` and the click.
private let looseFile = #"{"smoke":"true","factory":{"version":1,"land":{"mode":"merge","auto":{"maxFiles":500,"maxLines":20000,"denyPaths":[]},"curator":false}}}"#

/// r5-9 (rev-w5h, rev-w5i): the pin writes only the hash the owner saw (`expect`), never the HEAD at the click.
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayAutoPinExpectTests {
    private func shownHash(_ r: PinRig) async throws -> String {
        guard case .string(let h)? = pinObj(try await r.admin(["show": .bool(true)]))["hash"] else { throw ProtocolError(code: .internal, message: "no hash") }
        return h
    }

    /// bl-3: `--show` says whether validated landing is on, from where, and whether `factory` already exists.
    @Test func showCarriesTheLandRuleState() async throws {
        try await withPinRig(strictFile) { r in
            guard case .object(let l)? = pinObj(try await r.admin(["show": .bool(true)]))["landRule"] else { Issue.record("no landRule"); return }
            #expect(l["on"] == .bool(true) && l["hasFactory"] == .bool(true) && l["branch"] == .string("collie/p"), "\(l)")
            try r.commit("collie-work.json", #"{"smoke":"true","factory":{"version":1}}"#, in: r.f.paddock)
            guard case .object(let off)? = pinObj(try await r.admin(["show": .bool(true)]))["landRule"] else { Issue.record("no landRule"); return }
            #expect(off["on"] == .bool(false) && off["hasFactory"] == .bool(true), "\(off)")
        }
    }

    @Test func expectEqualPins() async throws {
        try await withPinRig(strictFile) { r in
            let h = try await shownHash(r)
            let out = try await r.admin(["expect": .string(h)])
            #expect(out.ok && pinObj(out)["pinned"] == .bool(true) && pinObj(out)["hash"] == .string(h), "\(out)")
            #expect(await r.pin == h)
        }
    }

    @Test func ruleChangedBetweenShowAndPinIsAConflict() async throws {
        try await withPinRig(strictFile) { r in
            let h = try await shownHash(r)
            try r.commit("collie-work.json", looseFile, in: r.f.paddock)
            let out = try await r.admin(["expect": .string(h)])
            #expect(out.error?.code == .conflict && out.error?.message.contains("recarregue") == true, "\(out)")
            #expect(await r.pin == nil)
        }
    }

    /// An existing pin stays as it was when a stale `expect` is refused.
    @Test func conflictKeepsTheOldPin() async throws {
        try await withPinRig(strictFile) { r in
            #expect(try await r.admin().ok)
            let old = try #require(await r.pin)
            let h = try await shownHash(r)
            try r.commit("collie-work.json", looseFile, in: r.f.paddock)
            #expect(try await r.admin(["expect": .string(h)]).error?.code == .conflict)
            #expect(await r.pin == old)
            #expect(try await r.admin(["expect": .string(String(repeating: "0", count: 64))]).error?.code == .conflict)
            #expect(await r.pin == old)
        }
    }

    @Test func withoutExpectIsAnError() async throws {
        try await withPinRig(strictFile) { r in
            let out = try await r.admin(["paddock": .string(r.paddock.id.uuidString)])
            #expect(!out.ok && out.error?.code == .invalidArgs && out.error?.message.contains("expect") == true, "\(out)")
            #expect(await r.pin == nil)
        }
    }

    @Test func clearNeedsNoExpect() async throws {
        try await withPinRig(strictFile) { r in
            #expect(try await r.admin().ok)
            let out = try await r.admin(["clear": .bool(true)])
            #expect(out.ok && pinObj(out)["pinned"] == .bool(false), "\(out)")
            #expect(await r.pin == nil)
        }
    }

    @Test func terminalTokenIsUnauthorizedEvenWithExpect() async throws {
        try await withPinRig(strictFile) { r in
            let h = try await shownHash(r)
            let out = try await r.asTerminal("admin.paddock.auto-pin", ["paddock": .string(r.paddock.id.uuidString), "expect": .string(h)])
            #expect(out.error?.code == .unauthorized, "\(out)")
            #expect(await r.pin == nil)
        }
    }

    @Test func expectIsAParamOfTheAdminCommandOnly() throws {
        let spec = try #require(Commands.all.first { $0.name == "admin.paddock.auto-pin" })
        #expect(spec.params.contains { $0.name == "expect" } && !spec.exposedToMCP)
    }
}
