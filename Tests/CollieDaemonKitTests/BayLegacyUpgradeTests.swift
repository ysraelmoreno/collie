import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// b1: the owner's daemon restarted on a workspace written before the rename loses nothing: the bay (`pronto`, with its
/// pre-check and card), a terminal in it, a landing marker and a warning in the old folders, the paddock's
/// `collie-work.json` with the old key; and saving it back writes only the new keys.
@Suite struct BayLegacyUpgradeTests {
    /// Every key of `v`, at any depth.
    private func allKeys(_ v: Any) -> Set<String> {
        if let o = v as? [String: Any] { return Set(o.keys).union(o.values.flatMap { allKeys($0) }) }
        if let a = v as? [Any] { return Set(a.flatMap { allKeys($0) }) }
        return []
    }

    @Test func anOldWorkspaceComesUpWholeAndIsWrittenBackWithTheNewKeys() async throws {
        try await withLegacyRig { r in
            let id = UUID(), term = UUID(), gone = UUID(), card = UUID()
            let tree = String(repeating: "c", count: 40)
            // the old bay `x`, `pronto`, with its pre-check and its card (old keys inside too), and no daemon running after
            let row = try await r.oldBay("x", state: "pronto", id: id, commit: "x.txt", extra: { head, base in [
                "precheck": ["baseCommit": base, "andarHead": head, "treeHash": tree, "mode": "merge", "tests": "swift test", "at": 0, "verdict": "verde"],
                "decision": ["id": card.uuidString, "andarHead": head, "baseCommit": base, "treeHash": tree, "reasons": ["r"], "curator": [String](), "createdAt": 0],
            ] }, startAfter: false)
            let path = try #require(row["path"] as? String), base = try #require(row["base"] as? String)
            let head = try r.git(r.f.repo, "rev-parse", "collie/andar/x")
            // a terminal standing in it, with the old key
            var o = try r.wsJSON()
            o["terminals"] = ((o["terminals"] as? [Any]) ?? []) + [[
                "id": term.uuidString, "name": "a", "preset": "shell", "cwd": path, "isShepherd": false,
                "paddockId": r.paddock.id.uuidString, "andarId": id.uuidString,
            ] as [String: Any]]
            try r.writeWS(o)
            // a landing of `x` cut off after its apply (no daemon in between: the file stays as written): its marker in the old folder
            let tip = try r.git(r.f.paddock, "rev-parse", "refs/heads/collie/p")
            guard case .applied(_, let made) = await BayMergeSim.apply(mode: .merge, in: r.f.paddock, base: tip, bayHead: head, message: "m", host: r.host) else {
                Issue.record("not applied"); return
            }
            try #"{"andares": {"maxChecks": 3}}"#.write(to: r.f.paddock.appendingPathComponent("collie-work.json"), atomically: true, encoding: .utf8)
            let fm = FileManager.default, oldMarkers = r.paths.root.appendingPathComponent("andar-landing")
            try fm.createDirectory(at: oldMarkers, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["andar": id.uuidString, "paddockPath": r.paddock.path, "branch": "collie/p",
                                                        "baseCommit": tip, "andarHead": head, "made": made])
                .write(to: oldMarkers.appendingPathComponent("\(id.uuidString).json"))
            // a warning of another (gone) bay in the old folder
            let oldWarnings = r.paths.root.appendingPathComponent("andar-warnings")
            try fm.createDirectory(at: oldWarnings, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["andarId": gone.uuidString, "paddockPath": r.paddock.path, "motivo": "base-desfeita",
                                                        "baseCommit": "b", "markerKept": false, "message": "the old warning"])
                .write(to: oldWarnings.appendingPathComponent("\(gone.uuidString).json"))
            // the old file still has the old keys; the daemon comes up on it
            #expect(try r.wsJSON()["andares"] != nil)
            try await r.start()

            let a = try #require(await r.d.router.legacyBays().first { $0.id == id }, "the bay is there")
            #expect(a.name == "x" && a.branch == "collie/andar/x" && a.path == path && a.base == base, "same id, old branch, old path")
            #expect(a.state == .pronto && a.precheck?.bayHead == head && a.decision?.id == card && a.decision?.bayHead == head)
            #expect(await r.d.router.legacyTerminal(term)?.bayId == id, "the terminal still in the bay")
            #expect(try r.git(r.f.paddock, "rev-parse", "refs/heads/collie/p") == tip, "the marker repaired: the cut-off landing undone")
            #expect(((try? fm.contentsOfDirectory(atPath: oldMarkers.path)) ?? []).isEmpty, "and removed from the old folder")
            #expect(BayOrphanWarning.all(daemonRoot: r.paths.root).map(\.message) == ["the old warning"], "the warning shows, once")
            let got = await r.call("bay.get", ["name": .string("x")])
            guard case .object(let g)? = got.result, case .object(let b)? = g["bay"] else { Issue.record("\(got)"); return }
            #expect(b["invalid"] == nil && b["missing"] == nil && b["decision"] != nil, "\(b)")
            let cfg = try await r.d.router.workConfig(r.s)
            guard case .object(let c) = cfg, case .string(let text)? = c["output"] else { Issue.record("\(cfg)"); return }
            #expect(text.contains("bays.maxChecks: 3"), "\(text)")

            // saved back: only the new keys (the old names stay only as values: the bay's own branch and path)
            try await r.d.router.legacyPersist()
            let keys = allKeys(try r.wsJSON())
            #expect(keys.isDisjoint(with: Set(BayLegacy.legacyKeys.values)), "\(keys.intersection(Set(BayLegacy.legacyKeys.values)))")
            #expect(keys.contains("bays") && keys.contains("bayId") && keys.contains("bayHead"))
        }
    }
}
