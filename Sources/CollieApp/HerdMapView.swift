import SwiftUI
import CollieCore
import ColliePlugins
import CollieTheme

/// The herd as the canvas will have it: terminals, panels and leashes, placed by `HerdMapLayout`. Everything a herd says
/// is shown verbatim (never as markdown): it may come from someone else's file.
struct HerdMapView: View {
    let herd: Herd
    var selected: String? = nil
    var onSelect: ((String) -> Void)? = nil

    /// Room around the nodes, also for a leash that dips under a row.
    private static let inset: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let room = CGSize(width: max(geo.size.width - 2 * Self.inset, 0), height: max(geo.size.height - 2 * Self.inset, 0))
            let rects = HerdMapLayout.fit(herd, in: room).mapValues { $0.offsetBy(dx: Self.inset, dy: Self.inset) }
            ZStack(alignment: .topLeading) {
                leashes(rects).stroke(Color.collieSecondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    .accessibilityHidden(true)
                ForEach(herd.terminals, id: \.key) { t in
                    if let r = rects[t.key] { node(t.key, detail: t.preset.rawValue, shepherd: t.isShepherd, panel: false, r) }
                }
                ForEach(herd.panels, id: \.key) { p in
                    if let r = rects[p.key] { node(p.key, detail: p.pluginId, shepherd: false, panel: true, r) }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.collieSunken))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.collieBorder, lineWidth: 1))
    }

    private func leashes(_ rects: [String: CGRect]) -> Path {
        Path { path in
            for pair in herd.leashes where pair.count == 2 {
                guard let a = rects[pair[0]], let b = rects[pair[1]] else { continue }
                if abs(a.midY - b.midY) < 1 {   // same row: under it, so it does not run behind the ones between
                    path.move(to: CGPoint(x: a.midX, y: a.maxY))
                    path.addQuadCurve(to: CGPoint(x: b.midX, y: b.maxY), control: CGPoint(x: (a.midX + b.midX) / 2, y: a.maxY + 2 * Self.inset))
                } else {
                    path.move(to: CGPoint(x: a.midX, y: a.midY))
                    path.addLine(to: CGPoint(x: b.midX, y: b.midY))
                }
            }
        }
    }

    private func node(_ key: String, detail: String, shepherd: Bool, panel: Bool, _ r: CGRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        let chosen = key == selected
        let linked = herd.leashes.compactMap { pair in
            pair.count == 2 && pair.contains(key) ? pair.first { $0 != key } : nil
        }
        let face = VStack(spacing: 1) {
            Text(verbatim: key).font(.collieMono(11, .medium)).foregroundStyle(Color.collieText)
            Text(verbatim: detail).font(.collieMono(10)).foregroundStyle(Color.collieMuted)
            if shepherd { Text(tr("Pastor", "Shepherd")).font(.collieMono(10, .medium)).foregroundStyle(Color.collieAccent) }
        }
        .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 4)
        .frame(width: r.width, height: r.height).clipped()
        .background(shape.fill(panel ? Color.collieRaised : Color.collieSurface))
        .overlay(shape.strokeBorder(chosen || shepherd ? Color.collieAccent : Color.collieBorder, lineWidth: chosen ? 2 : 1))
        .contentShape(shape)
        // without `onSelect` a node is only read, not a button
        return Group {
            if let onSelect {
                Button { onSelect(key) } label: { face }.buttonStyle(.plain)
            } else {
                face.accessibilityElement(children: .combine)
            }
        }
        .help(Text(verbatim: "\(key) · \(detail)"))
        .accessibilityValue(Text(verbatim: linked.isEmpty ? tr("sem guias", "no leashes")
            : tr("ligado a ", "connected to ") + linked.joined(separator: ", ")))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .position(x: r.midX, y: r.midY)
    }
}
