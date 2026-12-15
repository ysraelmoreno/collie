import Foundation
import Testing
import CollieCore
@testable import ColliePlugins

@Suite struct HerdMapLayoutTests {
    private let size = CGSize(width: 600, height: 190)
    private func inside(_ r: CGRect) -> Bool { CGRect(origin: .zero, size: size).insetBy(dx: -0.001, dy: -0.001).contains(r) }

    @Test func fitKeepsEverythingInside() throws {
        let herd = Herd(id: "x", name: "X", terminals: (0..<20).map { HerdTerminal(key: "t\($0)", preset: .shell, isShepherd: $0 == 0) })
        let fit = HerdMapLayout.fit(herd, in: size)
        let rects = Array(fit.values)
        #expect(rects.count == 20 && rects.allSatisfy(inside))
        for (i, a) in rects.enumerated() {
            for b in rects.dropFirst(i + 1) { #expect(a.intersection(b).isEmpty, "\(a) × \(b)") }
        }
        // one scale for both axes: sizes and distances keep the proportions of the frames that are applied
        let frames = Dictionary(uniqueKeysWithValues: herd.withGridFrames.terminals.map { ($0.key, $0.frame!) })
        let origin = try #require(fit["t0"]), from = try #require(frames["t0"])
        let scale = origin.width / from.w
        for (key, r) in fit {
            let f = try #require(frames[key])
            #expect(abs(r.minX - origin.minX - (f.x - from.x) * scale) < 0.001 && abs(r.minY - origin.minY - (f.y - from.y) * scale) < 0.001)
            #expect(abs(r.width - f.w * scale) < 0.001 && abs(r.height - f.h * scale) < 0.001)
        }
    }

    @Test func panelsAndNegativePlacesFit() {
        let herd = Herd(id: "x", name: "X",
                        terminals: [HerdTerminal(key: "a", preset: .shell, frame: HerdFrame(x: -5000, y: -300, w: 640, h: 400))],
                        panels: [HerdPanel(key: "web", pluginId: "browser", frame: HerdFrame(x: 900, y: 2000, w: 500, h: 500))])
        let fit = HerdMapLayout.fit(herd, in: size)
        #expect(Set(fit.keys) == ["a", "web"] && fit.values.allSatisfy(inside))
    }

    @Test func aDocDrawsWithoutItsFiles() {
        let frame = HerdFrame(x: 10, y: 20, w: 640, h: 400)
        let doc = HerdDoc(name: "x", context: [.file("c.md")], terminals: [
            HerdDocTerminal(key: "a", preset: .codex, isShepherd: true, rules: [.file("r.md")], frame: frame),
            HerdDocTerminal(key: "b", preset: .custom, command: "make"),
        ], panels: [HerdPanel(key: "w", pluginId: "browser")], leashes: [["a", "w"]])
        let herd = doc.mapHerd
        #expect(herd.terminals.map(\.key) == ["a", "b"] && herd.terminals.map(\.preset) == [.codex, .custom])
        #expect(herd.terminals.map(\.isShepherd) == [true, false] && herd.terminals[0].frame == frame)
        #expect(herd.panels == doc.panels && herd.leashes == doc.leashes)
        #expect(Set(HerdMapLayout.fit(herd, in: size).keys) == ["a", "b", "w"])
    }

    @Test func nothingToShow() {
        #expect(HerdMapLayout.fit(Herd(id: "x", name: "X", terminals: []), in: size).isEmpty)
        #expect(HerdMapLayout.fit(Herd.factory[0], in: .zero).isEmpty)
    }
}
