import SwiftUI
import CollieCore

public struct CollieIconButton: View {
    public let symbol: String
    public let label: String
    public let help: String
    let kind: CollieButtonStyle.Kind
    let action: () -> Void

    public init?(symbol: String, label: String, help: String, kind: CollieButtonStyle.Kind = .quiet, action: @escaping () -> Void) {
        guard Self.accepts(symbol: symbol, label: label, help: help) else { return nil }
        self.symbol = symbol; self.label = label; self.help = help; self.kind = kind; self.action = action
    }

    public init?(_ icon: CollieIcon, label: String? = nil, help: String, kind: CollieButtonStyle.Kind = .quiet, action: @escaping () -> Void) {
        guard !icon.keepsText else { return nil }
        self.init(symbol: icon.symbol, label: label ?? icon.label, help: help, kind: kind, action: action)
    }

    public static func accepts(symbol: String, label: String, help: String) -> Bool {
        ![symbol, label, help].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol).accessibilityHidden(true)
        }
        .buttonStyle(CollieButtonStyle(kind, iconOnly: true))
        .help(help)
        .accessibilityLabel(Text(label))
    }
}

public struct CollieButton: View {
    let title: String
    let symbol: String?
    let kind: CollieButtonStyle.Kind
    let action: () -> Void

    public init(_ title: String, icon: CollieIcon? = nil, kind: CollieButtonStyle.Kind = .secondary, action: @escaping () -> Void) {
        self.init(title, symbol: icon?.symbol, kind: kind, action: action)
    }

    public init(_ title: String, symbol: String?, kind: CollieButtonStyle.Kind = .secondary, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.kind = kind; self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: CollieSpace.s) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title)
            }
        }
        .buttonStyle(CollieButtonStyle(kind))
    }
}

public struct CollieChip: View {
    let text: String
    let tier: CollieTier
    let help: String?
    let showsSymbol: Bool
    let tooltip: Bool

    public init(_ text: String, tier: CollieTier = .neutral, help: String? = nil, symbol: Bool = false) {
        self.init(text, tier: tier, help: help, symbol: symbol, tooltip: true)
    }

    init(_ text: String, tier: CollieTier, help: String?, symbol: Bool, tooltip: Bool) {
        self.text = text; self.tier = tier; self.help = help; self.showsSymbol = symbol; self.tooltip = tooltip
    }

    public static func spoken(_ text: String, _ tier: CollieTier) -> String {
        tier.spoken.isEmpty ? text : "\(text), \(tier.spoken)"
    }

    public var body: some View {
        if let tip = tip { face.help(tip) } else { face }
    }

    var tip: String? { tooltip ? help ?? text : help }

    @ViewBuilder private var face: some View {
        let shape = RoundedRectangle(cornerRadius: CollieRadius.chip)
        HStack(spacing: CollieSpace.xs) {
            if showsSymbol { Image(systemName: tier.symbol).accessibilityHidden(true) }
            Text(text)
        }
        .collieText(.label).foregroundStyle(tier.color).lineLimit(1).fixedSize()
        .padding(.horizontal, CollieSpace.s).padding(.vertical, CollieSpace.xxs)
        .background(shape.fill(tier == .neutral ? Color.clear : tier.tint))
        .overlay(shape.strokeBorder(tier.color.opacity(CollieOpacity.outline), lineWidth: CollieStroke.hairline))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Self.spoken(text, tier)))
    }
}

public struct CollieBanner<Actions: View>: View {
    let tier: CollieTier
    let title: String
    let message: String?
    let actions: Actions

    public init(_ tier: CollieTier, _ title: String, message: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.tier = tier; self.title = title; self.message = message; self.actions = actions()
    }

    public static func spoken(_ tier: CollieTier, _ title: String, _ message: String?) -> String {
        [tier.spoken, title, message ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: CollieRadius.field)
        HStack(alignment: .firstTextBaseline, spacing: CollieSpace.m) {
            Image(systemName: tier.symbol).foregroundStyle(tier.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: CollieSpace.xxs) {
                Text(title).collieText(.bodyStrong).foregroundStyle(tier == .neutral ? CollieRole.text : tier.color)
                if let message { Text(message).collieText(.mono).foregroundStyle(CollieRole.textSecondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(Self.spoken(tier, title, message)))
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, CollieSpace.l).padding(.vertical, CollieSpace.m)
        .background(shape.fill(tier.tint))
        .overlay(shape.strokeBorder(tier.color.opacity(CollieOpacity.outline), lineWidth: CollieStroke.hairline))
    }
}

extension CollieBanner where Actions == EmptyView {
    public init(_ tier: CollieTier, _ title: String, message: String? = nil) {
        self.init(tier, title, message: message) { EmptyView() }
    }
}

public struct CollieCard<Content: View>: View {
    let tier: CollieTier?
    let elevation: CollieElevation
    let content: Content

    public init(tier: CollieTier? = nil, elevation: CollieElevation = .flat, @ViewBuilder content: () -> Content) {
        self.tier = tier; self.elevation = elevation; self.content = content()
    }

    public var body: some View {
        content
            .padding(CollieSpace.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .collieCard(tier: tier, elevation: elevation)
    }
}

public struct CollieSection<Trailing: View, Content: View>: View {
    let title: String
    let trailing: Trailing
    let content: Content

    public init(_ title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title; self.trailing = trailing(); self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: CollieSpace.m) {
            HStack(spacing: CollieSpace.m) {
                Text(title.uppercased()).collieText(.overline).foregroundStyle(CollieRole.muted)
                    .accessibilityAddTraits(.isHeader)
                trailing
            }
            content
        }
    }
}

extension CollieSection where Trailing == EmptyView {
    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, trailing: { EmptyView() }, content: content)
    }
}

public struct CollieKeyValueRow: View {
    let key: String
    let value: String
    let tier: CollieTier?

    public init(_ key: String, _ value: String, tier: CollieTier? = nil) {
        self.key = key; self.value = value; self.tier = tier
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: CollieSpace.m) {
            Text(key).collieText(.caption).foregroundStyle(CollieRole.muted)
            Text(value).collieText(.mono).foregroundStyle(tier?.color ?? CollieRole.textSecondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

public struct CollieEmptyState<Action: View>: View {
    let symbol: String?
    let title: String
    let message: String?
    let action: Action

    public init(symbol: String? = nil, _ title: String, message: String? = nil, @ViewBuilder action: () -> Action) {
        self.symbol = symbol; self.title = title; self.message = message; self.action = action()
    }

    public var body: some View {
        VStack(spacing: CollieSpace.m) {
            if let symbol {
                Image(systemName: symbol).font(CollieTextStyle.heading.font).foregroundStyle(CollieRole.muted).accessibilityHidden(true)
            }
            Text(title).collieText(.bodyStrong).foregroundStyle(CollieRole.textSecondary)
            if let message {
                Text(message).collieText(.caption).foregroundStyle(CollieRole.muted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action
        }
        .frame(maxWidth: .infinity)
        .padding(CollieSpace.xl)
    }
}

extension CollieEmptyState where Action == EmptyView {
    public init(symbol: String? = nil, _ title: String, message: String? = nil) {
        self.init(symbol: symbol, title, message: message) { EmptyView() }
    }

    public init(symbol: String? = nil, noun: CollieNoun, message: String? = nil) {
        self.init(symbol: symbol, noun.none, message: message)
    }
}

extension CollieEmptyState where Action == CollieButton {
    public init(symbol: String? = nil, _ title: String, message: String? = nil, action label: String, icon: CollieIcon? = .new,
                perform: @escaping () -> Void) {
        self.init(symbol: symbol, title, message: message) { CollieButton(label, icon: icon, kind: .primary, action: perform) }
    }

    public init(symbol: String? = nil, noun: CollieNoun, message: String? = nil, action label: String, icon: CollieIcon? = .new,
                perform: @escaping () -> Void) {
        self.init(symbol: symbol, noun.none, message: message, action: label, icon: icon, perform: perform)
    }
}
