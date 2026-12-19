import SwiftUI
import CollieTheme
import CollieCore

/// The "Novidades do Collie" sheet: the tour's sheet (700 wide, 46 pt header and footer, 250 pt art column), with the
/// version and date in the header instead of the tabs, and "Ver changelog completo" and "Entendi" in the footer.
/// ← and → change highlight, Esc closes, Return is "Entendi". Nothing animates, as in the tour.
@MainActor struct WhatsNewView: View {
    let update: WhatsNew.Update
    /// A highlight's button: the host keeps the action and runs it when this sheet is gone (as the tour's).
    let run: (FeatureTour.Action) -> Void
    /// Closed in any way: the host writes the id to `whatsnew.seen`.
    let closed: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var index = 0
    @FocusState private var focused: Bool

    private var items: [WhatsNew.Highlight] { update.highlights }
    private var current: WhatsNew.Highlight { items[min(index, items.count - 1)] }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            slide
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            footer
        }
        .frame(width: 700, height: 400).background(Color.collieSurface)
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.leftArrow) { show(index - 1); return .handled }
        .onKeyPress(.rightArrow) { show(index + 1); return .handled }
        .onAppear { focused = true }
        .onDisappear { closed(update.id) }
        .onChange(of: index) {
            AccessibilityNotification.Announcement(tr("\(current.title). \(index + 1) de \(items.count)", "\(current.title). \(index + 1) of \(items.count)")).post()
        }
    }

    private func show(_ i: Int) { index = min(max(i, 0), items.count - 1) }

    // MARK: header

    private var header: some View {
        HStack(spacing: 10) {
            Text(tr("Novidades do Collie", "What's new in Collie")).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
                .accessibilityAddTraits(.isHeader)
            chip(update.version)
            Text(update.dateText).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.collieMuted)
                    .frame(width: 26, height: 26).contentShape(.rect)
            }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction).help(tr("Fechar (Esc)", "Close (Esc)")).accessibilityLabel(tr("Fechar", "Close"))
        }
        .padding(.leading, 16).padding(.trailing, 12).frame(height: 46)
    }

    private func chip(_ s: String) -> some View {
        Text(s).font(.collieMono(11.5)).foregroundStyle(Color.collieText)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Color.collieSunken, in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.collieBorder, lineWidth: 1))
    }

    // MARK: highlight

    private var slide: some View {
        let h = current
        return HStack(spacing: 0) {
            ZStack {
                Color.collieSunken; DotGrid()
                if let d = h.drawing { ArtCanvas(drawing: d) }
                else if let art = h.art { FeatureArt(kind: art) }
                else if let s = h.symbol { Image(systemName: s).font(.system(size: 54, weight: .light)).foregroundStyle(Color.collieAccent) }
            }
            .frame(width: 250).accessibilityHidden(true)
            Rectangle().fill(Color.collieBorder).frame(width: 1)
            VStack(alignment: .leading, spacing: 10) {
                Text(h.kind.title.uppercased()).font(.collieMono(11)).kerning(0.7).foregroundStyle(Color.collieAccent)
                Text(h.title).font(.collieUI(21, .semibold)).foregroundStyle(Color.collieText).accessibilityAddTraits(.isHeader)
                Text(h.body).font(.collieUI(13.5)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true)
                if let how = h.how {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(tr("Como chamar", "How to call it")).font(.collieUI(12)).foregroundStyle(Color.collieMuted)
                        chip(how)
                    }
                }
                if let go = h.shortcut {
                    Button("\(go.label) →") { run(go.action); dismiss() }
                        .buttonStyle(CollieButtonStyle(.secondary)).controlSize(.small).padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 10) {
            if items.count > 1 {
                nav("chevron.left", tr("Anterior", "Previous"), enabled: index > 0) { show(index - 1) }
                HStack(spacing: 0) { dots }
                nav("chevron.right", tr("Próximo", "Next"), enabled: index < items.count - 1) { show(index + 1) }
                Text(tr("\(index + 1) de \(items.count)", "\(index + 1) of \(items.count)")).font(.collieMono(11)).monospacedDigit()
                    .foregroundStyle(Color.collieMuted).frame(minWidth: 44, alignment: .leading)
            }
            Spacer(minLength: 0)
            Button(tr("Ver changelog completo", "See full changelog")) { openURL(update.changelogURL) }   // the sheet stays
                .buttonStyle(.link).font(.collieUI(12.5))
            Button(tr("Entendi", "Got it")) { dismiss() }
                .buttonStyle(CollieButtonStyle(.primary)).controlSize(.small).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 14).frame(height: 46)
    }

    @ViewBuilder private var dots: some View {
        ForEach(items.indices, id: \.self) { n in
            let on = n == index
            Button { show(n) } label: {
                Capsule().fill(on ? Color.collieAccent : .collieBorder).frame(width: on ? 18 : 7, height: 7)
                    .padding(.horizontal, 2.5).frame(height: 24).contentShape(.rect)
            }
            .buttonStyle(.plain).help(items[n].title).accessibilityLabel(items[n].title)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    private func nav(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.collieText)
                .frame(width: 30, height: 26)
                .background(Color.collieRaised, in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.collieBorder, lineWidth: 1))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.35).accessibilityLabel(label)
    }
}

extension WhatsNew {
    /// `CFBundleShortVersionString`; DEBUG builds take COLLIE_WHATSNEW_VERSION (an unbundled build has no version).
    static var runningVersion: String {
        #if DEBUG
        if let v = ProcessInfo.processInfo.environment["COLLIE_WHATSNEW_VERSION"] { return v }
        #endif
        return UpdateInstaller.installedVersion
    }
}

/// The launch check and the Help menu's way in, outside `ContentView.body` (it is at the type-checker's limit).
struct WhatsNewHost: ViewModifier {
    /// No other sheet is up (the ⌘K rule): the launch opens nothing over one.
    let canOpen: () -> Bool
    let present: (String) -> Void
    let openTour: () -> Void

    func body(content: Content) -> some View {
        content
            .task {
                let d = UserDefaults.standard
                let state = WhatsNewState(seen: WhatsNewSeen.load(d))
                // a fresh install: the key was never written and the service was never agreed to (the consent sheet is up)
                let fresh = WhatsNewSeen.isUnset(d) && !d.bool(forKey: Config.consentKey)
                switch state.launch(version: WhatsNew.runningVersion, freshInstall: fresh, now: Date()) {
                case .open(let id): if canOpen() { present(id) }
                case .markSeen(let ids): WhatsNewSeen.save(state.seen.union(ids), d)
                case .none: break
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: WhatsNew.openNotification)) { n in
                if let id = n.object as? String, canOpen() { present(id) }
            }
            .onReceive(NotificationCenter.default.publisher(for: WhatsNew.tourNotification)) { _ in if canOpen() { openTour() } }
    }
}

/// Ajuda: "Novidades do Collie…", "Novidades anteriores" (one item per earlier update) and "O que o Collie faz…".
/// Over another sheet or dialog an item is dropped, like ⌘K.
struct HelpMenu: View {
    var body: some View {
        let state = WhatsNewState(seen: [])
        let version = WhatsNew.runningVersion
        Button(tr("Novidades do Collie…", "What's new in Collie…")) { post(WhatsNew.openNotification, state.latest(in: version)?.id) }
            .disabled(state.latest(in: version) == nil)
        let earlier = state.earlier(in: version)
        if !earlier.isEmpty {
            Menu(tr("Novidades anteriores", "Earlier updates")) {
                ForEach(earlier) { u in Button("\(u.version) · \(u.dateText)") { post(WhatsNew.openNotification, u.id) } }
            }
        }
        Divider()
        Button(tr("O que o Collie faz…", "What Collie does…")) { post(WhatsNew.tourNotification, nil) }
    }

    private func post(_ name: Notification.Name, _ object: String?) {
        guard !NSApp.windows.contains(where: { $0.isSheet && $0.isVisible }) else { return }
        NotificationCenter.default.post(name: name, object: object)
    }
}
