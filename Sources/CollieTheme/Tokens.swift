import SwiftUI
import CollieCore

public enum CollieTier: String, CaseIterable, Sendable {
    case neutral, info, attention, danger, accent

    public var color: Color {
        switch self {
        case .neutral: .collieMuted
        case .info: .collieSecondary
        case .attention: .collieAttention
        case .danger: .collieDanger
        case .accent: .collieAccent
        }
    }

    public var tint: Color { color.opacity(CollieOpacity.tint) }

    public var paletteKey: KeyPath<Palette, RGB> {
        switch self {
        case .neutral: \.muted
        case .info: \.secondary
        case .attention: \.attention
        case .danger: \.danger
        case .accent: \.accent
        }
    }

    public var spoken: String {
        switch self {
        case .neutral: ""
        case .info: tr("informação", "information")
        case .attention: tr("atenção", "needs care")
        case .danger: tr("perigo", "danger")
        case .accent: tr("destaque", "highlight")
        }
    }
}

public enum CollieRole {
    public static var background: Color { .collieBackground }
    public static var surface: Color { .collieSurface }
    public static var sunken: Color { .collieSunken }
    public static var raised: Color { .collieRaised }
    public static var text: Color { .collieText }
    public static var textSecondary: Color { .collieTextSecondary }
    public static var muted: Color { .collieMuted }
    public static var accent: Color { .collieAccent }
    public static var onAccent: Color { .collieOnAccent }
    public static var border: Color { .collieBorder }
    public static var borderSoft: Color { .collieBorderSoft }
    public static var scrim: Color { .collieScrim }

    public static var palette: [(name: String, key: KeyPath<Palette, RGB>)] {
        [("background", \.background), ("surface", \.surface), ("sunken", \.sunken), ("raised", \.raised),
         ("text", \.text), ("textSecondary", \.textSecondary), ("muted", \.muted), ("accent", \.accent),
         ("onAccent", \.onAccent), ("border", \.border), ("borderSoft", \.borderSoft), ("scrim", \.scrim)]
    }
}

public enum CollieOpacity {
    public static let tint: Double = 0.12
    public static let disabled: Double = 0.45
    public static let pressed: Double = 0.8
    public static let outline: Double = 0.5

    public static var all: [(name: String, value: Double)] {
        [("tint", tint), ("disabled", disabled), ("pressed", pressed), ("outline", outline)]
    }
}

public enum CollieTextStyle: String, CaseIterable, Sendable {
    case overline, micro, caption, label, mono, footnote, small, body, bodyStrong, itemTitle, title, heading

    public static let sheetTitle: CollieTextStyle = .heading

    public enum Family: String, Sendable { case ui, mono }

    public var family: Family {
        switch self {
        case .overline, .micro, .caption, .label, .mono: .mono
        case .footnote, .small, .body, .bodyStrong, .itemTitle, .title, .heading: .ui
        }
    }

    public var size: CGFloat {
        switch self {
        case .micro: 10
        case .overline, .caption, .label, .footnote: 11
        case .mono, .small: 12
        case .body, .bodyStrong: 13
        case .itemTitle: 14
        case .title: 16
        case .heading: 18
        }
    }

    public var weight: Font.Weight {
        switch self {
        case .label, .bodyStrong: .medium
        case .itemTitle, .title, .heading: .semibold
        default: .regular
        }
    }

    public var weightName: String {
        switch self {
        case .label, .bodyStrong: "medium"
        case .itemTitle, .title, .heading: "semibold"
        default: "regular"
        }
    }

    public var font: Font { family == .mono ? .collieMono(size, weight) : .collieUI(size, weight) }

    public var kerning: CGFloat { self == .overline ? 1.2 : 0 }
}

public enum CollieSpace {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 6
    public static let m: CGFloat = 8
    public static let ml: CGFloat = 10
    public static let l: CGFloat = 12
    public static let xl: CGFloat = 16
    public static let xxl: CGFloat = 20

    public static var all: [(name: String, value: CGFloat)] {
        [("xxs", xxs), ("xs", xs), ("s", s), ("m", m), ("ml", ml), ("l", l), ("xl", xl), ("xxl", xxl)]
    }
}

public enum CollieRadius {
    public static let chip: CGFloat = 6
    public static let row: CGFloat = 8
    public static let control: CGFloat = 9
    public static let field: CGFloat = 10
    public static let card: CGFloat = 12
    public static let panel: CGFloat = 14

    public static var all: [(name: String, value: CGFloat)] {
        [("chip", chip), ("row", row), ("control", control), ("field", field), ("card", card), ("panel", panel)]
    }
}

public enum CollieStroke {
    public static let hairline: CGFloat = 1
    public static let focus: CGFloat = 2

    public static var all: [(name: String, value: CGFloat)] { [("hairline", hairline), ("focus", focus)] }
}

public enum CollieDensity: String, CaseIterable, Sendable {
    case regular, compact

    public var controlSize: ControlSize { self == .regular ? .regular : .small }
    public var controlHeight: CGFloat { self == .regular ? 32 : 26 }
    public var iconSize: CGFloat { 12 }
    public var labelSize: CGFloat { self == .regular ? 13 : 12 }
    public var horizontalPadding: CGFloat { self == .regular ? 14 : CollieSpace.ml }

    public init(_ size: ControlSize) {
        switch size {
        case .mini, .small: self = .compact
        default: self = .regular
        }
    }
}

public enum CollieElevation: String, CaseIterable, Sendable {
    case flat, raised, floating

    var radius: CGFloat {
        switch self {
        case .flat: 0
        case .raised: 4
        case .floating: 16
        }
    }

    var y: CGFloat {
        switch self {
        case .flat: 0
        case .raised: 1
        case .floating: 6
        }
    }

    var opacity: Double {
        switch self {
        case .flat: 0
        case .raised: 0.25
        case .floating: 0.4
        }
    }
}

extension View {
    public func collieText(_ style: CollieTextStyle) -> some View { font(style.font).kerning(style.kerning) }
    public func collieDensity(_ d: CollieDensity) -> some View { controlSize(d.controlSize) }
    public func collieElevation(_ e: CollieElevation) -> some View {
        shadow(color: CollieRole.scrim.opacity(e.opacity), radius: e.radius, y: e.y)
    }
}
