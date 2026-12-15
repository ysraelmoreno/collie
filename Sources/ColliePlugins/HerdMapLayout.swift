import CoreGraphics
import CollieCore

extension HerdDoc {
    /// Only what the map draws (who is where and leashed to whom): no texts, so no `{file}` has to be read. Never applied.
    public var mapHerd: Herd {
        Herd(id: "map", name: name,
             terminals: terminals.map { HerdTerminal(key: $0.key, preset: $0.preset, isShepherd: $0.isShepherd, frame: $0.frame) },
             panels: panels, leashes: leashes)
    }
}

/// The herd's map: where each terminal and panel is drawn, from the same frames the apply uses (`withGridFrames`).
public enum HerdMapLayout {
    /// By key, one scale for both axes, centered in `size`.
    public static func fit(_ herd: Herd, in size: CGSize) -> [String: CGRect] {
        let placed = herd.withGridFrames
        let frames = placed.terminals.compactMap { t in t.frame.map { (t.key, $0) } }
            + placed.panels.compactMap { p in p.frame.map { (p.key, $0) } }
        let rects = frames.map { ($0.0, CGRect(x: $0.1.x, y: $0.1.y, width: $0.1.w, height: $0.1.h)) }
        guard let first = rects.first?.1, size.width > 0, size.height > 0 else { return [:] }
        let all = rects.reduce(first) { $0.union($1.1) }
        guard all.width > 0, all.height > 0 else { return [:] }
        let scale = min(size.width / all.width, size.height / all.height)
        let left = (size.width - all.width * scale) / 2, top = (size.height - all.height * scale) / 2
        return Dictionary(rects.map { key, r in
            (key, CGRect(x: left + (r.minX - all.minX) * scale, y: top + (r.minY - all.minY) * scale,
                         width: r.width * scale, height: r.height * scale))
        }, uniquingKeysWith: { _, last in last })
    }
}
