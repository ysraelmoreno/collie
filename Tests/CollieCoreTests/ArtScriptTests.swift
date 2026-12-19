import Foundation
import Testing
@testable import CollieCore

/// The What's new art language (docs/release.md, "Arte dos destaques"): statements, layout helpers, errors and limits,
/// and the fidelity of the converted Feature Tour arts against the geometry `FeatureArt` draws in Swift.
@Suite struct ArtScriptTests {
    private func ops(_ s: String) throws -> [ArtOp] { try ArtScript.parse(s).ops }
    private func error(_ s: String) -> ArtError? {
        do { _ = try ArtScript.parse(s); return nil } catch { return error as? ArtError }
    }
    private func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, r: Double = 7, fill: ArtColor? = nil,
                      stroke: ArtColor? = nil, lw: Double = 1.5, dash: [Double] = [], alpha: Double = 1) -> ArtOp {
        .rect(x: x, y: y, w: w, h: h, r: r, fill: fill, stroke: stroke, lw: lw, dash: dash, alpha: alpha)
    }
    private func p(_ x: Double, _ y: Double) -> ArtPoint { ArtPoint(x, y) }

    // MARK: layer 1

    @Test func primitivesMirrorTheTourHelpers() throws {
        let o = try ops("""
        art 190x150   # the Tour's space
        dots
        box 1 2 30 20; box 1 2 30 20 accent
        bar 5 6 20; bar 5 6 20 attention
        rect 0 0 10 10 r=3 fill=sunken stroke=border lw=1 dash=5,4 alpha=0.5
        disc 9 9 4; disc 9 9 4 stroke=muted lw=1
        text "olá" | "hi" 3 4 9 text
        text "só" 3 4 9
        """)
        #expect(o == [
            .dots,
            rect(1, 2, 30, 20, fill: .surface, stroke: .border), rect(1, 2, 30, 20, fill: .surface, stroke: .accent),
            rect(5, 6, 20, 4, r: 2, fill: .border), rect(5, 6, 20, 4, r: 2, fill: .attention),
            rect(0, 0, 10, 10, r: 3, fill: .sunken, stroke: .border, lw: 1, dash: [5, 4], alpha: 0.5),
            .disc(cx: 9, cy: 9, r: 4, fill: .accent, stroke: nil, lw: 2), .disc(cx: 9, cy: 9, r: 4, fill: nil, stroke: .muted, lw: 1),
            .text(pt: "olá", en: "hi", x: 3, y: 4, size: 9, color: .text), .text(pt: "só", en: "só", x: 3, y: 4, size: 9, color: .muted),
        ])
    }

    @Test func linesPolysCurvesArcs() throws {
        let o = try ops("""
        line 0 0 10 0 / 5 5 5 9 border
        poly 0 0 4 0 4 4 close stroke=attention fill=raised lw=1.5
        curve 1 2 -> 3 4 via 5 6, 7 8
        arc 10 10 5 0 90 steps=2
        """)
        #expect(o[0] == .path([.move(p(0, 0)), .line(p(10, 0)), .move(p(5, 5)), .line(p(5, 9))], fill: nil, stroke: .border, lw: 2, dash: []))
        #expect(o[1] == .path([.move(p(0, 0)), .line(p(4, 0)), .line(p(4, 4)), .close], fill: .raised, stroke: .attention, lw: 1.5, dash: []))
        #expect(o[2] == .path([.move(p(1, 2)), .curve(to: p(3, 4), c1: p(5, 6), c2: p(7, 8))], fill: nil, stroke: .accent, lw: 2, dash: []))
        guard case .path(let segs, _, .accent?, 2, _) = o[3], segs.count == 3, case .move(let a) = segs[0], case .line(let b) = segs[2] else {
            Issue.record("arc \(o[3])"); return
        }
        #expect(abs(a.x - 15) < 1e-9 && abs(a.y - 10) < 1e-9 && abs(b.x - 10) < 1e-9 && abs(b.y - 15) < 1e-9)
    }

    // MARK: layer 2

    @Test func anchorsAndConnect() throws {
        let o = try ops("""
        box a 10 10 40 20
        box b 100 60 40 20
        box c 10 100 40 20
        line a.right b.left
        connect a -> b
        connect a -> c border
        connect a.top -> b.top
        """)
        #expect(o[3] == .path([.move(p(50, 20)), .line(p(100, 70))], fill: nil, stroke: .accent, lw: 2, dash: []))
        #expect(o[4] == .path([.move(p(50, 20)), .line(p(75, 20)), .line(p(75, 70)), .line(p(100, 70))], fill: nil, stroke: .accent, lw: 2, dash: []))
        #expect(o[5] == .path([.move(p(30, 30)), .line(p(30, 100))], fill: nil, stroke: .border, lw: 2, dash: []))
        #expect(o[6] == .path([.move(p(30, 10)), .line(p(30, 35)), .line(p(120, 35)), .line(p(120, 60))], fill: nil, stroke: .accent, lw: 2, dash: []))
    }

    @Test func rowAndColPlaceChildrenWithTheGap() throws {
        let o = try ops("""
        row gap 10 {
          box a 5 20 30 10
          box b 0 20 30 10
          col gap 4 {
            bar 0 20 12
            bar 0 0 12
          }
        }
        line b.right 200 25
        """)
        #expect(Array(o.prefix(4)) == [rect(5, 20, 30, 10, fill: .surface, stroke: .border), rect(45, 20, 30, 10, fill: .surface, stroke: .border),
                                       rect(85, 20, 12, 4, r: 2, fill: .border), rect(85, 28, 12, 4, r: 2, fill: .border)])
        #expect(o[4] == .path([.move(p(75, 25)), .line(p(200, 25))], fill: nil, stroke: .accent, lw: 2, dash: []))   // moved anchor
    }

    @Test func listAndLane() throws {
        #expect(try ops("list 10 20 50 items 2 gap=12 attention") == [
            .disc(cx: 10, cy: 20, r: 4, fill: .attention, stroke: nil, lw: 2), rect(20, 18, 40, 4, r: 2, fill: .border),
            .disc(cx: 10, cy: 32, r: 4, fill: .attention, stroke: nil, lw: 2), rect(20, 30, 40, 4, r: 2, fill: .border),
        ])
        #expect(try ops(#"lane l 14 16 76 118 "feat/a" accent; line l.bottom 0 0"#) == [
            rect(14, 16, 76, 118, r: 10, stroke: .accent, dash: [5, 4]), .text(pt: "feat/a", en: "feat/a", x: 24, y: 126, size: 9, color: .accent),
            .path([.move(p(52, 134)), .line(p(0, 0))], fill: nil, stroke: .accent, lw: 2, dash: []),
        ])
    }

    // MARK: errors and limits

    @Test func errorsCarryTheirLine() {
        let cases: [(String, Int, String)] = [
            ("box 1 2 3 4\nsquiggle 1 2", 2, "unknown statement"),
            ("\n\nbox 1 2 3 4 purple", 3, "unknown word"),
            ("rect 1 2 3 4 fill=purple", 1, "unknown color"),
            ("bar 1 2 3 accent attention", 1, "more than one color"),
            ("bar 1 2", 1, "missing a number"),
            ("bar 1 2 3 4", 1, "too many values"),
            ("bar 1 2 -3", 1, "positive"),
            ("box 1 2 3 4 r=2", 1, "unknown option r="),
            ("box 1 2 3 99999", 1, "within"),
            ("line 1 2", 1, "two points"),
            ("line a.right 1 2", 1, "unknown name"),
            ("box a 1 2 3 4\nline a.middle 1 2", 2, "anchor"),
            ("box a 1 2 3 4\nbox a 1 2 3 4", 2, "already used"),
            ("text \"open 1 2 9", 1, "unterminated"),
            ("box 1 2 3 4 close", 1, "does not apply"),
            ("box 1 2 3 4\nart 190x150", 2, "first statement"),
            ("art 9000x150", 1, "art WxH"),
            ("row gap 4 {\nbox 1 2 3 4", 1, "without \"}\""),
            ("box 1 2 3 4\n}", 2, "without a block"),
            ("row 4 {\n}", 1, "a block is"),
            ("disc 1 2 3 accent fill=border", 1, "together"),
            ("rect 1 2 3 4 alpha=2", 1, "alpha"),
        ]
        for (src, line, msg) in cases {
            let e = error(src)
            #expect(e?.line == line && e?.message.contains(msg) == true, "\(src.debugDescription): \(String(describing: e))")
        }
    }

    @Test func limits() {
        #expect(error(String(repeating: "bar 1 2 3\n", count: ArtScript.maxOps + 1))?.message.contains("draw ops") == true)
        #expect(error(String(repeating: "# x\n", count: ArtScript.maxBytes / 4 + 1))?.message.contains("bytes") == true)
        let deep = String(repeating: "row gap 1 {\n", count: ArtScript.maxDepth + 1) + String(repeating: "}\n", count: ArtScript.maxDepth + 1)
        #expect(error(deep)?.message.contains("nested") == true)
        #expect(error("text \"\(String(repeating: "a", count: ArtScript.maxText + 1))\" 1 2 9")?.message.contains("longer") == true)
        #expect(error("arc 1 2 3 0 90 steps=999")?.message.contains("steps") == true)
    }

    // MARK: files and fidelity

    private static let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("docs/whatsnew")
    private func file(_ path: String) throws -> ArtDrawing {
        try ArtScript.parse(String(contentsOf: Self.docs.appendingPathComponent(path), encoding: .utf8))
    }

    @Test func everyArtFileParses() throws {
        let files = try #require(FileManager.default.enumerator(atPath: Self.docs.path)).compactMap { $0 as? String }.filter { $0.hasSuffix(".art") }
        #expect(files.count >= 8)
        for f in files {
            let d = try file(f)
            #expect(d.width == 190 && d.height == 150 && !d.ops.isEmpty, "\(f)")
        }
    }

    /// `FeatureArt`'s calls (Sources/CollieApp/FeatureTourView.swift) copied as they are, producing the ops they draw.
    private struct Tour {
        let acc = ArtColor.accent, att = ArtColor.attention, sec = ArtColor.secondary, bd = ArtColor.border, sf = ArtColor.surface
        var ops: [ArtOp] = []
        typealias Pt = (Double, Double)
        mutating func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ stroke: ArtColor? = nil) { ArtRect(x, y, w, h, fill: sf, stroke: stroke ?? bd) }
        mutating func bar(_ x: Double, _ y: Double, _ w: Double, _ c: ArtColor? = nil) { ArtRect(x, y, w, 4, r: 2, fill: c ?? bd) }
        mutating func ArtRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, r: Double = 7, fill: ArtColor? = nil, stroke: ArtColor? = nil,
                              lw: Double = 1.5, dash: [Double] = [], opacity: Double = 1) {
            ops.append(.rect(x: x, y: y, w: w, h: h, r: r, fill: fill, stroke: stroke, lw: lw, dash: dash, alpha: opacity))
        }
        mutating func ArtDisc(_ cx: Double, _ cy: Double, _ r: Double, fill: ArtColor? = nil, stroke: ArtColor? = nil, lw: Double = 2) {
            ops.append(.disc(cx: cx, cy: cy, r: r, fill: fill, stroke: stroke, lw: lw))
        }
        mutating func ArtInk(poly runs: [[Pt]], close: Bool = false, stroke: ArtColor, fill: ArtColor? = nil, lw: Double = 2, dash: [Double] = []) {
            var segs: [ArtSegment] = []
            for run in runs {
                segs.append(.move(ArtPoint(run[0].0, run[0].1))); segs += run.dropFirst().map { .line(ArtPoint($0.0, $0.1)) }
                if close { segs.append(.close) }
            }
            ops.append(.path(segs, fill: fill, stroke: stroke, lw: lw, dash: dash))
        }
        mutating func ArtInk(curveFrom a: Pt, c1: Pt, c2: Pt, to b: Pt, stroke: ArtColor) {
            ops.append(.path([.move(ArtPoint(a.0, a.1)), .curve(to: ArtPoint(b.0, b.1), c1: ArtPoint(c1.0, c1.1), c2: ArtPoint(c2.0, c2.1))],
                             fill: nil, stroke: stroke, lw: 2, dash: []))
        }
        mutating func ArtText(_ t: String, _ x: Double, _ y: Double, _ s: Double, _ c: ArtColor) {
            ops.append(.text(pt: t, en: t, x: x, y: y, size: s, color: c))
        }
    }

    @Test func convertedArtsDrawWhatTheTourDraws() throws {
        var t = Tour()
        // canvas
        t.box(14, 18, 70, 46); t.box(104, 84, 70, 46)
        t.bar(22, 28, 30, t.acc); t.bar(22, 38, 46); t.bar(112, 94, 30, t.acc); t.bar(112, 104, 46)
        t.ArtInk(curveFrom: (84, 41), c1: (120, 41), c2: (70, 107), to: (104, 107), stroke: t.acc)
        t.ArtDisc(84, 41, 4, fill: t.acc); t.ArtDisc(104, 107, 4, fill: t.acc)
        #expect(try file("tour/canvas.art").ops == t.ops); t.ops = []

        // paddock: the lane statement draws each label right after its outline; nothing overlaps, so compare as a set
        t.ArtRect(14, 16, 76, 118, r: 10, stroke: t.acc, dash: [5, 4]); t.ArtRect(100, 16, 76, 118, r: 10, stroke: t.bd, dash: [5, 4])
        t.box(24, 30, 56, 34); t.box(24, 74, 56, 34); t.box(110, 30, 56, 34)
        t.ArtText("feat/a", 24, 126, 9, t.acc); t.ArtText("fix/b", 110, 126, 9, .muted)
        let paddock = try file("tour/paddock.art").ops
        #expect(paddock.count == t.ops.count && paddock.allSatisfy(t.ops.contains) && t.ops.allSatisfy(paddock.contains)); t.ops = []

        // work
        t.box(26, 16, 138, 118)
        t.ArtDisc(44, 40, 6, fill: t.acc); t.bar(58, 38, 84)
        t.ArtDisc(44, 66, 6, fill: t.acc); t.bar(58, 64, 64)
        t.ArtDisc(44, 92, 6, stroke: t.att); t.bar(58, 90, 90, t.att)
        t.ArtDisc(44, 116, 6, stroke: t.bd); t.bar(58, 114, 50)
        #expect(try file("tour/work.art").ops == t.ops); t.ops = []

        // orient
        t.box(14, 20, 98, 110); t.bar(24, 34, 40, t.acc); t.bar(24, 46, 70); t.bar(24, 58, 56); t.bar(24, 70, 64)
        t.box(124, 40, 54, 34, t.acc); t.bar(132, 52, 30, t.acc); t.bar(132, 62, 22)
        t.ArtInk(poly: [[(112, 57), (124, 57)]], stroke: t.acc)
        t.ArtText("codex", 24, 120, 9, .muted); t.ArtText("cursor", 128, 92, 9, .muted)
        #expect(try file("1.4.0/orient.art").ops == t.ops); t.ops = []

        // factory
        t.box(10, 58, 40, 34); t.box(76, 18, 40, 30); t.box(76, 60, 40, 30); t.box(76, 102, 40, 30); t.box(142, 58, 40, 34, t.acc)
        t.ArtInk(poly: [[(50, 75), (60, 75), (60, 33), (76, 33)], [(60, 75), (76, 75)], [(60, 75), (60, 117), (76, 117)],
                        [(116, 33), (128, 33), (128, 75), (142, 75)], [(116, 75), (142, 75)], [(116, 117), (128, 117), (128, 75)]], stroke: t.acc)
        t.bar(18, 72, 24, t.acc); t.bar(150, 72, 24, t.acc)
        #expect(try file("unreleased/factory.art").ops == t.ops); t.ops = []

        // triage
        t.box(10, 58, 44, 34); t.bar(18, 70, 28, t.sec); t.bar(18, 80, 20)
        t.ArtInk(poly: [[(95, 50), (119, 75), (95, 100), (71, 75)]], close: true, stroke: t.att, fill: .raised, lw: 1.5)
        t.ArtInk(poly: [[(54, 75), (71, 75)], [(119, 75), (129, 75), (129, 36), (143, 36)], [(129, 75), (143, 75)],
                        [(129, 75), (129, 114), (143, 114)]], stroke: t.bd)
        t.box(143, 24, 38, 24); t.box(143, 63, 38, 24, t.acc); t.box(143, 102, 38, 24); t.bar(150, 74, 24, t.acc)
        t.ArtInk(poly: [[(119, 75), (143, 75)]], stroke: t.acc)
        #expect(try file("unreleased/triage.art").ops == t.ops); t.ops = []

        // context
        t.box(14, 16, 162, 30)
        t.ArtRect(24, 28, 142, 6, r: 3, fill: .sunken, stroke: t.bd, lw: 1); t.ArtRect(24, 28, 92, 6, r: 3, fill: t.acc)
        t.box(14, 58, 76, 76); t.bar(24, 70, 40, t.sec); t.bar(24, 82, 56); t.bar(24, 94, 48); t.bar(24, 106, 52)
        t.box(100, 58, 76, 76, t.att); t.bar(110, 70, 40, t.att); t.bar(110, 82, 56); t.bar(110, 94, 30)
        #expect(try file("unreleased/context.art").ops == t.ops); t.ops = []

        // refs (the dashed rule is `poly(...).stroke(bd, lineWidth 1.5, dash [4, 3])`)
        t.box(14, 14, 110, 96); t.bar(24, 26, 80); t.bar(24, 36, 90); t.bar(24, 46, 70); t.bar(24, 56, 86)
        t.ArtRect(15, 64, 108, 45, r: 0, fill: t.sf, opacity: 0.85)
        t.bar(24, 72, 60)
        t.ArtInk(poly: [[(24, 92), (104, 92)]], stroke: t.bd, lw: 1.5, dash: [4, 3])
        t.ArtRect(96, 104, 82, 24, r: 12, fill: .raised, stroke: t.acc)
        t.ArtText("r-7f3a91c2", 104, 120, 10, t.acc)
        #expect(try file("unreleased/refs.art").ops == t.ops)
    }
}
