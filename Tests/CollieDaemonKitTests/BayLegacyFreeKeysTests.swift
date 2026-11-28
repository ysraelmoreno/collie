import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// b4: a free dictionary saved before the rename (`Panel.state` in `workspace.json`) still names its bay under the old
/// key. The device lease reads it (`BayLegacy.string`), and the panel is written back with the new key only.
@Suite struct BayLegacyFreeKeysTests {
    // ponytail: the old key from the b1 table, never spelled here (the b3 sweep)
    private static let oldKey = BayLegacy.legacyKeys["bayId"]!
    let pid = UUID(), a = UUID(), other = UUID()
    var bays: [Bay] {
        [Bay(id: a, name: "A", paddockId: pid, branch: "b", base: "main", path: "/x", createdAt: Date(timeIntervalSince1970: 0)),
         Bay(id: other, name: "B", paddockId: pid, branch: "c", base: "main", path: "/x", createdAt: Date(timeIntervalSince1970: 0))]
    }
    var paddocks: [Paddock] { [Paddock(id: pid, name: "p", repoRoot: "/x", path: "/x", branch: "collie/p", baseBranch: "main")] }
    /// A device panel opened by a bay's agent: `keys` name the bay (old key, new key or both, each to its own id).
    func panel(_ keys: [String: UUID]) -> Panel {
        var st: [String: JSONValue] = ["serial": .string("e"), "paddockId": .string(pid.uuidString)]
        for (k, v) in keys { st[k] = .string(v.uuidString) }
        return Panel(id: UUID(), name: "d", pluginId: "device", placement: .dockRight, state: st)
    }
    func decide(_ p: Panel, _ requester: DeviceLease.Holder?) -> DeviceLease.Decision {
        DeviceLease.decide(serial: "e", requester: requester, panels: [p], bays: bays, paddocks: paddocks)
    }
    var paddockAgent: DeviceLease.Holder { .init(context: pid, name: "p", isBay: false) }
    var bayA: DeviceLease.Holder { .init(context: a, name: "A", isBay: true) }

    @Test func theOldKeyKeepsTheBayHoldingAgainstThePaddocksAgentAndTheApp() {
        let p = panel([Self.oldKey: a])
        #expect(DeviceLease.holder(of: p, bays: bays, paddocks: paddocks) == bayA)
        #expect(decide(p, paddockAgent) == .heldBy(bayA))
        #expect(decide(p, nil) == .heldBy(bayA), "the app (nil) is refused by a bay")
    }

    @Test func theBaysOwnAgentGetsItsDevice() {
        #expect(decide(panel([Self.oldKey: a]), bayA) == .granted)
    }

    @Test func bothKeysTheNewOneWins() {
        let p = panel(["bayId": other, Self.oldKey: a])
        #expect(DeviceLease.holder(of: p, bays: bays, paddocks: paddocks)?.context == other)
        #expect(BayLegacy.string(in: p.state, "bayId") == other.uuidString)
    }

    @Test func neitherKeyThePaddockHoldsAsBefore() {
        let p = panel([:])
        #expect(DeviceLease.holder(of: p, bays: bays, paddocks: paddocks) == paddockAgent)
        #expect(decide(p, nil) == .granted, "a paddock never holds against the app")
    }

    @Test func rewritingTheWorkspaceWritesOnlyTheNewKey() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(paths: Paths(root: root))
        var ws = Workspace(id: UUID(), name: "w", panels: [panel([Self.oldKey: a])])
        ws.bays = bays
        try await store.save(ws)   // the file as the old daemon left it
        let loaded = try await store.load(ws.id)
        #expect(loaded.panels[0].state["bayId"] == .string(a.uuidString) && loaded.panels[0].state[Self.oldKey] == nil)
        #expect(DeviceLease.holder(of: loaded.panels[0], bays: loaded.bays, paddocks: paddocks) == bayA, "after the restart")
        try await store.save(loaded)
        let text = try String(contentsOf: Paths(root: root).workspaceDir(ws.id).appendingPathComponent("workspace.json"), encoding: .utf8)
        #expect(text.contains("\"bayId\"") && !text.contains("\"\(Self.oldKey)\""), "\(text)")
        // both saved: the new one stays, the old is dropped
        let both = Panel(id: UUID(), name: "d", pluginId: "device", placement: .dockRight,
                         state: ["bayId": .string(other.uuidString), Self.oldKey: .string(a.uuidString)])
        let back = try JSONDecoder().decode(Panel.self, from: JSONEncoder().encode(both))
        #expect(back.state == ["bayId": .string(other.uuidString)])
    }

    /// No lookup of a free dictionary by an old name outside the b1 reader: `["<old>…"]`.
    @Test func noLookupByAnOldKeyOutsideTheLegacyReader() throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let olds = Set(BayLegacy.legacyKeys.values).sorted().map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let re = try NSRegularExpression(pattern: #"\[\s*"(?:"# + olds + #")[A-Za-z]*"\s*\]"#)
        var bad: [String] = []
        let e = FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)
        var walked = 0
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "swift", let text = try? String(contentsOf: u, encoding: .utf8) else { continue }
            walked += 1
            guard u.lastPathComponent != "BayLegacy.swift" else { continue }
            for (i, line) in text.components(separatedBy: "\n").enumerated()
            where re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                bad.append("\(u.lastPathComponent):\(i + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(walked > 200, "walked \(walked) files")
        #expect(bad.isEmpty, "\(bad)")
        // the pattern itself bites
        let probe = "x = state[\"\(Self.oldKey)\"]"
        #expect(re.firstMatch(in: probe, range: NSRange(probe.startIndex..., in: probe)) != nil)
    }
}
