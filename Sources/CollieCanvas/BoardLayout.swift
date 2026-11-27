import CoreGraphics

/// w2-5: the Todos tab stacks one board per context (the prototype's `computeFL`: `y += height + 34`). Pure and
/// idempotent; a board's height comes only from its own content, so a context that grows moves only the boards below.
public enum BoardLayout {
    public struct Context: Equatable {
        public var id: AnyHashable
        /// The union of the context's node frames; nil when it has none.
        public var content: CGRect?
        public init(id: AnyHashable, content: CGRect?) { self.id = id; self.content = content }
    }

    public struct Board: Equatable {
        public var id: AnyHashable
        public var rect: CGRect
        /// What a node of this context gains to be drawn in the board (display only: frames never change).
        public var shift: CGSize
        public init(id: AnyHashable, rect: CGRect, shift: CGSize) { self.id = id; self.rect = rect; self.shift = shift }
    }

    /// The boards in the order given (the sidebar's), from y = 0 down. `shift` takes `content.origin` to the board's
    /// inner corner (`pad` in, under the `header`); an empty context is `emptyHeight` tall with a zero shift.
    public static func stack(_ contexts: [Context], width: CGFloat, gap: CGFloat = 34, header: CGFloat = 48, pad: CGFloat = 16,
                             emptyHeight: CGFloat = 200) -> [Board] {
        var y: CGFloat = 0
        return contexts.map { c in
            let content = c.content.flatMap(usable)
            let height = content.map { header + pad + $0.height + pad } ?? emptyHeight
            let rect = CGRect(x: 0, y: y, width: width, height: height)
            let shift = content.map { CGSize(width: rect.minX + pad - $0.minX, height: rect.minY + header + pad - $0.minY) } ?? .zero
            y = rect.maxY + gap
            return Board(id: c.id, rect: rect, shift: shift)
        }
    }

    /// A rect a board can hold: finite, not null (the union of nothing); else the context counts as empty (no NaN out).
    private static func usable(_ r: CGRect) -> CGRect? {
        guard !r.isNull, [r.origin.x, r.origin.y, r.width, r.height].allSatisfy(\.isFinite) else { return nil }
        return r.standardized
    }
}
