import SwiftUI

public struct CollieButtonStyle: ButtonStyle {
    public enum Kind { case primary, secondary, quiet, attention }
    let kind: Kind
    let iconOnly: Bool
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    public init(_ kind: Kind = .secondary, iconOnly: Bool = false) { self.kind = kind; self.iconOnly = iconOnly }

    public func makeBody(configuration: Configuration) -> some View {
        let density = CollieDensity(controlSize)
        let shape = RoundedRectangle(cornerRadius: CollieRadius.control)
        let height: CGFloat = controlSize == .large ? 40 : density.controlHeight
        configuration.label
            .font(.collieUI(iconOnly ? density.iconSize : density.labelSize, .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, iconOnly ? 0 : density.horizontalPadding)
            .frame(width: iconOnly ? height : nil, height: height)
            .background(shape.fill(bg))
            .overlay(shape.strokeBorder(kind == .secondary ? CollieRole.border : .clear, lineWidth: CollieStroke.hairline))
            .opacity(!isEnabled ? CollieOpacity.disabled : configuration.isPressed ? CollieOpacity.pressed : 1)
            .contentShape(shape)
    }
    private var fg: Color {
        switch kind {
        case .primary: .collieOnAccent
        case .secondary: .collieText
        case .quiet: .collieMuted
        case .attention: .collieBackground
        }
    }
    private var bg: Color {
        switch kind {
        case .primary: .collieAccent
        case .attention: .collieAttention
        default: .clear
        }
    }
}

/// A text field on `sunken` with a `border` outline, `accent` while focused (a plain field draws no system ring).
public struct CollieField: ViewModifier {
    let mono: Bool
    @FocusState private var focused: Bool
    public init(mono: Bool = false) { self.mono = mono }
    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        content.textFieldStyle(.plain).focused($focused)
            .font(mono ? .collieMono(13) : .collieUI(14)).foregroundStyle(Color.collieText)
            .padding(.horizontal, 12).frame(height: 36)
            .background(shape.fill(Color.collieSunken))
            .overlay(shape.strokeBorder(focused ? Color.collieAccent : .collieBorder, lineWidth: focused ? 2 : 1))
    }
}
extension View {
    public func collieField(mono: Bool = false) -> some View { modifier(CollieField(mono: mono)) }
}

public struct CollieCardStyle: ViewModifier {
    var highlight: Color?
    var elevation: CollieElevation = .flat
    public init(highlight: Color? = nil) { self.highlight = highlight }
    public init(tier: CollieTier?, elevation: CollieElevation = .flat) { self.highlight = tier?.color; self.elevation = elevation }
    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: CollieRadius.card)
        content.background(shape.fill(CollieRole.surface))
            .overlay(shape.strokeBorder(highlight ?? CollieRole.border, lineWidth: CollieStroke.hairline))
            .collieElevation(elevation)
    }
}
extension View {
    public func collieCard(highlight: Color? = nil) -> some View { modifier(CollieCardStyle(highlight: highlight)) }
    public func collieCard(tier: CollieTier?, elevation: CollieElevation = .flat) -> some View {
        modifier(CollieCardStyle(tier: tier, elevation: elevation))
    }
}

public struct CollieTag: View {
    public enum Tone: CaseIterable, Sendable {
        case neutral, accent, attention, secondary, danger

        public var tier: CollieTier {
            switch self {
            case .neutral: .neutral
            case .accent: .accent
            case .attention: .attention
            case .secondary: .info
            case .danger: .danger
            }
        }
    }
    let text: String, tone: Tone
    public init(_ text: String, tone: Tone) { self.text = text; self.tone = tone }
    public var body: some View { CollieChip(text, tier: tone.tier, help: nil, symbol: false, tooltip: false) }
}

public struct PanelHeader<Trailing: View>: View {
    let title: String, subtitle: String?, trailing: Trailing
    public init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing()
    }
    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: CollieSpace.xxs) {
                    Text(title).collieText(.sheetTitle).foregroundStyle(CollieRole.text)
                    if let subtitle = CollieCopy.subtitle(subtitle, under: title) {
                        Text(subtitle).collieText(.mono).foregroundStyle(CollieRole.muted)
                    }
                }
                Spacer()
                trailing
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Rectangle().fill(Color.collieBorder).frame(height: 1)
        }
    }
}

public struct PanelFooter: View {
    let leading: String, trailing: String?
    public init(_ leading: String, trailing: String? = nil) { self.leading = leading; self.trailing = trailing }
    public var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            HStack {
                Text(leading); Spacer(); if let trailing = CollieCopy.subtitle(trailing, under: leading) { Text(trailing) }
            }
            .font(.collieMono(12)).foregroundStyle(Color.collieMuted)
            .padding(.horizontal, 20).padding(.vertical, 8)
        }
    }
}

public struct ChoiceCard<Preview: View>: View {
    let title: String, subtitle: String, selected: Bool, action: () -> Void, preview: Preview
    public init(_ title: String, subtitle: String, selected: Bool, action: @escaping () -> Void, @ViewBuilder preview: () -> Preview) {
        self.title = title; self.subtitle = subtitle; self.selected = selected; self.action = action; self.preview = preview()
    }
    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                if Preview.self != EmptyView.self { preview.frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 8)) }
                Text(title).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
                Text(subtitle).font(.collieMono(12)).foregroundStyle(Color.collieMuted).multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(selected ? Color.collieRaised : .clear))
            .overlay(shape.strokeBorder(selected ? Color.collieAccent : .collieBorder, lineWidth: selected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)   // system focus ring is kept
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
extension PanelHeader where Trailing == EmptyView {
    public init(_ title: String, subtitle: String? = nil) { self.init(title, subtitle: subtitle) { EmptyView() } }
}

public struct CollieRowButtonStyle: ButtonStyle {
    let selected: Bool
    let padded: Bool
    public init(selected: Bool = false, padded: Bool = true) { self.selected = selected; self.padded = padded }
    public func makeBody(configuration: Configuration) -> some View {
        CollieRowButtonBody(configuration: configuration, selected: selected, padded: padded)
    }
}

private struct CollieRowButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let padded: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var focused

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CollieRadius.row)
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, padded ? CollieSpace.m : 0)
            .padding(.vertical, padded ? CollieSpace.s : 0)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(focused ? CollieRole.accent : .clear, lineWidth: CollieStroke.focus))
            .contentShape(shape)
            .opacity(!isEnabled ? CollieOpacity.disabled : configuration.isPressed ? CollieOpacity.pressed : 1)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var fill: Color {
        if selected { return CollieRole.accent.opacity(CollieOpacity.tint) }
        return hovering || configuration.isPressed ? CollieRole.raised : .clear
    }
}

extension View {
    public func collieRowButton(selected: Bool = false, padded: Bool = true) -> some View {
        buttonStyle(CollieRowButtonStyle(selected: selected, padded: padded))
    }
}
