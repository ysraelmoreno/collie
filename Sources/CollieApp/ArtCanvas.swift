import SwiftUI
import CollieCore
import CollieTheme

/// Draws an `ArtDrawing` (CollieCore `ArtScript`, the What's new art language) as `FeatureArt` draws the Tour's: the same
/// shapes, line widths and caps, with the theme's colors resolved at draw time (dark, light and custom themes).
struct ArtCanvas: View {
    let drawing: ArtDrawing

    var body: some View {
        Canvas { ctx, size in
            for op in drawing.ops { draw(op, in: &ctx, size: size) }
        }
        .frame(width: drawing.width, height: drawing.height)
    }

    static func color(_ c: ArtColor) -> Color {
        switch c {
        case .accent: .collieAccent
        case .attention: .collieAttention
        case .secondary: .collieSecondary
        case .border: .collieBorder
        case .muted: .collieMuted
        case .text: .collieText
        case .surface: .collieSurface
        case .sunken: .collieSunken
        case .raised: .collieRaised
        case .background: .collieBackground
        }
    }

    private func draw(_ op: ArtOp, in ctx: inout GraphicsContext, size: CGSize) {
        func shade(_ c: ArtColor) -> GraphicsContext.Shading { .color(Self.color(c)) }
        switch op {
        case .dots:
            for x in stride(from: CGFloat(7), to: size.width, by: 14) {
                for y in stride(from: CGFloat(7), to: size.height, by: 14) {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2)), with: shade(.border))
                }
            }
        case .rect(let x, let y, let w, let h, let r, let fill, let stroke, let lw, let dash, let alpha):
            var c = ctx; c.opacity = alpha
            let p = Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
            if let fill { c.fill(p, with: shade(fill)) }
            if let stroke { c.stroke(p, with: shade(stroke), style: StrokeStyle(lineWidth: lw, dash: dash.map { CGFloat($0) })) }
        case .disc(let cx, let cy, let r, let fill, let stroke, let lw):
            let p = Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            if let fill { ctx.fill(p, with: shade(fill)) }
            if let stroke { ctx.stroke(p, with: shade(stroke), lineWidth: lw) }
        case .path(let segs, let fill, let stroke, let lw, let dash):
            var p = Path()
            for s in segs {
                switch s {
                case .move(let q): p.move(to: CGPoint(x: q.x, y: q.y))
                case .line(let q): p.addLine(to: CGPoint(x: q.x, y: q.y))
                case .curve(let q, let c1, let c2):
                    p.addCurve(to: CGPoint(x: q.x, y: q.y), control1: CGPoint(x: c1.x, y: c1.y), control2: CGPoint(x: c2.x, y: c2.y))
                case .close: p.closeSubpath()
                }
            }
            if let fill { ctx.fill(p, with: shade(fill)) }
            // ArtInk's round caps; a dashed line keeps the butt caps of the Tour's dashed strokes
            let style = dash.isEmpty ? StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
                                     : StrokeStyle(lineWidth: lw, dash: dash.map { CGFloat($0) })
            if let stroke, lw > 0 { ctx.stroke(p, with: shade(stroke), style: style) }
        case .text(let pt, let en, let x, let y, let s, let c):
            ctx.draw(Text(tr(pt, en)).font(.collieMono(s)).foregroundStyle(Self.color(c)), at: CGPoint(x: x, y: y - s), anchor: .topLeading)
        }
    }
}
