import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// b1: the daemon's folders from before the rename (`andar-landing/`, `andar-warnings/`) are still read; writes go to
/// the new ones only (`bay-landing/`, `bay-warnings/`).
@Suite struct BayLegacyFilesTests {
    private func tempRoot() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("bay-legacy-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private func write(_ o: [String: Any], _ dir: URL, _ id: UUID) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: o).write(to: dir.appendingPathComponent("\(id.uuidString).json"))
    }
    private func oldWarning(_ id: UUID, message: String = "old") -> [String: Any] {
        ["andarId": id.uuidString, "paddockPath": "/p", "motivo": "base-desfeita", "baseCommit": "b", "markerKept": false, "message": message]
    }
    private func ls(_ d: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? [] }

    @Test func theFoldersReadAreTheNewThenTheOld() throws {
        let root = URL(fileURLWithPath: "/d")
        #expect(BayLandMarker.dirs(daemonRoot: root).map(\.lastPathComponent) == ["bay-landing", "andar-landing"])
        #expect(BayOrphanWarning.dirs(daemonRoot: root).map(\.lastPathComponent) == ["bay-warnings", "andar-warnings"])
        #expect(BayLegacy.dirs(root, "bays").map(\.lastPathComponent) == ["bays", "andares"])
    }

    @Test func anOldWarningShowsOnceAndGoesWhenDismissed() throws {
        let root = try tempRoot(), id = UUID(), old = root.appendingPathComponent("andar-warnings")
        defer { try? FileManager.default.removeItem(at: root) }
        try write(oldWarning(id), old, id)
        #expect(BayOrphanWarning.all(daemonRoot: root).map(\.bayId) == [id])
        #expect(BayOrphanWarning.load(id, daemonRoot: root)?.message == "old")
        BayOrphanWarning.remove(id, daemonRoot: root)
        #expect(BayOrphanWarning.all(daemonRoot: root).isEmpty && ls(old).isEmpty)
    }

    @Test func oneBayInBothFoldersIsTheNewOnesOnce() throws {
        let root = try tempRoot(), id = UUID()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(oldWarning(id), root.appendingPathComponent("andar-warnings"), id)
        let w = BayOrphanWarning(bayId: id, paddockPath: "/p", motivo: "m", baseCommit: "b", markerKept: true, message: "new")
        #expect(w.save(daemonRoot: root))
        #expect(ls(root.appendingPathComponent("bay-warnings")) == ["\(id.uuidString).json"], "written in the new folder")
        #expect(BayOrphanWarning.all(daemonRoot: root) == [w] && BayOrphanWarning.load(id, daemonRoot: root) == w)
        BayOrphanWarning.remove(id, daemonRoot: root)
        #expect(BayOrphanWarning.all(daemonRoot: root).isEmpty, "dismissed from both")
    }

    @Test func anOldMarkerLoadsAndASaveGoesToTheNewFolder() throws {
        let root = try tempRoot(), id = UUID()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(["andar": id.uuidString, "paddockPath": "/p", "branch": "collie/p", "baseCommit": "b", "andarHead": "h"],
                  root.appendingPathComponent("andar-landing"), id)
        let m = try #require(BayLandMarker.load(id, daemonRoot: root))
        #expect(m.bay == id && m.bayHead == "h" && m.made == nil)
        #expect(m.save(daemonRoot: root))
        #expect(FileManager.default.fileExists(atPath: BayLandMarker.file(id, daemonRoot: root).path))
        BayLandMarker.remove(id, daemonRoot: root)
        #expect(BayLandMarker.load(id, daemonRoot: root) == nil && ls(root.appendingPathComponent("andar-landing")).isEmpty)
    }

    /// The real start repair on a marker in the old folder: a landing of an old bay cut off after its apply is undone
    /// exactly as one in the new folder, and the old marker goes.
    @Test func anOldMarkerOfACutOffLandingIsUndoneAtStart() async throws {
        try await withLegacyRig { r in
            let id = UUID()
            try await r.oldBay("x", state: "pronto", id: id, commit: "x.txt")
            let base = try r.git(r.f.paddock, "rev-parse", "refs/heads/collie/p"), head = try r.git(r.f.repo, "rev-parse", "collie/andar/x")
            guard case .applied(_, let made) = await BayMergeSim.apply(mode: .merge, in: r.f.paddock, base: base, bayHead: head, message: "m", host: r.host) else {
                Issue.record("not applied"); return
            }
            await r.stop()
            let old = r.paths.root.appendingPathComponent("andar-landing")
            try write(["andar": id.uuidString, "paddockPath": r.paddock.path, "branch": "collie/p", "baseCommit": base, "andarHead": head, "made": made], old, id)
            try await r.start()
            #expect(try r.git(r.f.paddock, "rev-parse", "refs/heads/collie/p") == base, "the cut-off landing undone")
            #expect(ls(old).isEmpty, "the old marker removed")
            #expect(ls(r.paths.root.appendingPathComponent("bay-landing")).isEmpty)
            let a = try #require(await r.d.router.legacyBays().first { $0.id == id })
            #expect(a.state == .pronto && a.branch == "collie/andar/x")
        }
    }
}
